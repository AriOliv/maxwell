import AudioToolbox
import CoreAudio
import Foundation
import MaxwellCore
import os

private let log = Logger(subsystem: "dev.maxwell.app", category: "spatial")

/// Places the left and right channels as two virtual speakers around the head, using Apple's
/// AUSpatialMixer (binaural HRTF rendering). Runs after the EQ, on the IO thread.
final class SpatialRenderer: @unchecked Sendable {
    static let maxFrames = 4_096

    private var unit: AudioUnit?
    private(set) var sampleRate: Double = 48_000
    private(set) var algorithmName = "—"

    // Planar scratch: input L, input R, output L, output R.
    private let scratch: UnsafeMutablePointer<Float>
    private let renderList: UnsafeMutableAudioBufferListPointer
    private var sampleTime: Double = 0

    private let lock: UnsafeMutablePointer<os_unfair_lock>
    private var pendingWet = 0.0
    private var targetWet = 0.0
    private var wet = 0.0

    init() {
        scratch = .allocate(capacity: Self.maxFrames * 4)
        scratch.initialize(repeating: 0, count: Self.maxFrames * 4)
        renderList = AudioBufferList.allocate(maximumBuffers: 2)
        lock = .allocate(capacity: 1)
        lock.initialize(to: os_unfair_lock())
    }

    deinit {
        dispose()
        scratch.deallocate()
        free(renderList.unsafeMutablePointer)
        lock.deallocate()
    }

    private var inL: UnsafeMutablePointer<Float> { scratch }
    private var inR: UnsafeMutablePointer<Float> { scratch + Self.maxFrames }
    private var outL: UnsafeMutablePointer<Float> { scratch + Self.maxFrames * 2 }
    private var outR: UnsafeMutablePointer<Float> { scratch + Self.maxFrames * 3 }

    // MARK: Setup (main thread, while audio is stopped)

    func prepare(sampleRate: Double) throws {
        dispose()
        self.sampleRate = sampleRate
        var desc = AudioComponentDescription(componentType: kAudioUnitType_Mixer, componentSubType: kAudioUnitSubType_SpatialMixer,
                                             componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0)
        guard let comp = AudioComponentFindNext(nil, &desc) else { throw CoreAudioError(step: "Find spatial mixer", status: -1) }
        var au: AudioUnit?
        try caCheck(AudioComponentInstanceNew(comp, &au), "Create spatial mixer")
        guard let au else { throw CoreAudioError(step: "Create spatial mixer", status: -1) }
        unit = au

        func set<T>(_ prop: AudioUnitPropertyID, _ scope: AudioUnitScope, _ element: AudioUnitElement, _ value: T) -> OSStatus {
            var v = value
            return AudioUnitSetProperty(au, prop, scope, element, &v, UInt32(MemoryLayout<T>.size))
        }

        var busCount: UInt32 = 2
        try caCheck(AudioUnitSetProperty(au, kAudioUnitProperty_ElementCount, kAudioUnitScope_Input, 0, &busCount, 4), "Spatial inputs")
        try caCheck(set(kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0, UInt32(Self.maxFrames)), "Spatial max frames")

        let floatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagIsNonInterleaved
        let mono = AudioStreamBasicDescription(mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM, mFormatFlags: floatFlags,
                                               mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 1,
                                               mBitsPerChannel: 32, mReserved: 0)
        var stereo = mono
        stereo.mChannelsPerFrame = 2
        try caCheck(set(kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 0, stereo), "Spatial output format")

        // Best renderer available: Apple's headphone-tuned path (uses a personalized HRTF if the
        // user set one up on their iPhone), else the high-quality generic HRTF.
        var useOutputType = true
        if set(kAudioUnitProperty_SpatialMixerOutputType, kAudioUnitScope_Global, 0, AUSpatialMixerOutputType.spatialMixerOutputType_Headphones.rawValue) != noErr {
            useOutputType = false
        }
        _ = set(kAudioUnitProperty_SpatialMixerPersonalizedHRTFMode, kAudioUnitScope_Global, 0, AUSpatialMixerPersonalizedHRTFMode.auto.rawValue)
        _ = set(kAudioUnitProperty_UsesInternalReverb, kAudioUnitScope_Global, 0, UInt32(1))
        _ = set(kAudioUnitProperty_ReverbRoomType, kAudioUnitScope_Global, 0, AUReverbRoomType.reverbRoomType_MediumRoom.rawValue)

        for bus: AudioUnitElement in 0..<2 {
            try caCheck(set(kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, bus, mono), "Spatial input format")
            var algorithm = useOutputType ? AUSpatializationAlgorithm.spatializationAlgorithm_UseOutputType : .spatializationAlgorithm_HRTFHQ
            if set(kAudioUnitProperty_SpatializationAlgorithm, kAudioUnitScope_Input, bus, algorithm.rawValue) != noErr {
                algorithm = .spatializationAlgorithm_HRTFHQ
                try caCheck(set(kAudioUnitProperty_SpatializationAlgorithm, kAudioUnitScope_Input, bus, algorithm.rawValue), "Spatial algorithm")
            }
            algorithmName = algorithm == .spatializationAlgorithm_UseOutputType ? "headphones" : "HRTF HQ"
            _ = set(kAudioUnitProperty_SpatialMixerSourceMode, kAudioUnitScope_Input, bus, AUSpatialMixerSourceMode.spatialMixerSourceMode_PointSource.rawValue)
            let flags = AUSpatialMixerRenderingFlags([.spatialMixerRenderingFlags_InterAuralDelay, .spatialMixerRenderingFlags_DistanceAttenuation])
            _ = set(kAudioUnitProperty_SpatialMixerRenderingFlags, kAudioUnitScope_Input, bus, flags.rawValue)
            _ = set(kAudioUnitProperty_3DMixerDistanceParams, kAudioUnitScope_Input, bus,
                    MixerDistanceParams(mReferenceDistance: 1, mMaxDistance: 10, mMaxAttenuation: 12))

            var callback = AURenderCallbackStruct(inputProc: spatialInputCallback, inputProcRefCon: Unmanaged.passUnretained(self).toOpaque())
            try caCheck(AudioUnitSetProperty(au, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, bus,
                                             &callback, UInt32(MemoryLayout<AURenderCallbackStruct>.size)), "Spatial input callback")
        }
        // Two sources sum at the output; leave headroom.
        AudioUnitSetParameter(au, kSpatialMixerParam_Gain, kAudioUnitScope_Output, 0, -3, 0)
        try caCheck(AudioUnitInitialize(au), "Start spatial mixer")
        log.info("spatial mixer ready (\(self.algorithmName, privacy: .public)) @ \(sampleRate) Hz")
    }

    func dispose() {
        if let unit {
            AudioUnitUninitialize(unit)
            AudioComponentInstanceDispose(unit)
        }
        unit = nil
    }

    /// Main thread. Parameter changes are thread-safe in Audio Units.
    func apply(_ stage: SoundStage) {
        os_unfair_lock_lock(lock)
        pendingWet = stage.isEnabled ? 1 : 0
        os_unfair_lock_unlock(lock)
        guard let unit else { return }
        for (bus, p) in [(AudioUnitElement(0), stage.left), (AudioUnitElement(1), stage.right)] {
            let pos = p.clamped()
            AudioUnitSetParameter(unit, kSpatialMixerParam_Azimuth, kAudioUnitScope_Input, bus, Float(pos.azimuth), 0)
            AudioUnitSetParameter(unit, kSpatialMixerParam_Elevation, kAudioUnitScope_Input, bus, Float(pos.elevation), 0)
            AudioUnitSetParameter(unit, kSpatialMixerParam_Distance, kAudioUnitScope_Input, bus, Float(pos.distance), 0)
            AudioUnitSetParameter(unit, kSpatialMixerParam_ReverbBlend, kAudioUnitScope_Input, bus, Float(min(max(stage.room, 0), 100)), 0)
        }
    }

    // MARK: Render thread

    fileprivate func provide(bus: UInt32, frames: Int, into list: UnsafeMutablePointer<AudioBufferList>) {
        let buffers = UnsafeMutableAudioBufferListPointer(list)
        guard let dst = buffers.first?.mData else { return }
        let src = bus == 0 ? inL : inR
        memcpy(dst, src, frames * MemoryLayout<Float>.size)
    }

    /// Spatializes the (already equalized) device output in place.
    func process(_ output: UnsafeMutablePointer<AudioBufferList>) {
        if os_unfair_lock_trylock(lock) {
            targetWet = pendingWet
            os_unfair_lock_unlock(lock)
        }
        guard let unit, targetWet > 0 || wet > 0 else { return }
        let list = UnsafeMutableAudioBufferListPointer(output)

        // Gather up to two output channels (interleaved or planar).
        var ptrs: (UnsafeMutablePointer<Float>?, UnsafeMutablePointer<Float>?) = (nil, nil)
        var strides = (1, 1)
        var frames = Int.max
        var ch = 0
        for buffer in list {
            guard let data = buffer.mData else { continue }
            let n = max(Int(buffer.mNumberChannels), 1)
            frames = min(frames, Int(buffer.mDataByteSize) / (4 * n))
            let base = data.assumingMemoryBound(to: Float.self)
            for c in 0..<n where ch < 2 {
                if ch == 0 { ptrs.0 = base + c; strides.0 = n } else { ptrs.1 = base + c; strides.1 = n }
                ch += 1
            }
        }
        guard let left = ptrs.0, frames != .max, frames > 0 else { return }
        let right = ptrs.1 ?? left
        let rStride = ptrs.1 == nil ? strides.0 : strides.1
        frames = min(frames, Self.maxFrames)

        for i in 0..<frames {
            inL[i] = left[i * strides.0]
            inR[i] = right[i * rStride]
        }

        renderList[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(frames * 4), mData: outL)
        renderList[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(frames * 4), mData: outR)
        var flags = AudioUnitRenderActionFlags()
        var ts = AudioTimeStamp()
        ts.mSampleTime = sampleTime
        ts.mFlags = .sampleTimeValid
        sampleTime += Double(frames)
        guard AudioUnitRender(unit, &flags, &ts, 0, UInt32(frames), renderList.unsafeMutablePointer) == noErr else { return }

        let step = 1.0 / max(sampleRate * 0.04, 1)   // 40 ms crossfade
        for i in 0..<frames {
            if wet < targetWet { wet = min(targetWet, wet + step) } else if wet > targetWet { wet = max(targetWet, wet - step) }
            let w = Float(wet)
            let l = inL[i] + (outL[i] - inL[i]) * w
            let r = inR[i] + (outR[i] - inR[i]) * w
            if ptrs.1 == nil {
                left[i * strides.0] = min(max((l + r) * 0.5, -1), 1)
            } else {
                left[i * strides.0] = min(max(l, -1), 1)
                right[i * rStride] = min(max(r, -1), 1)
            }
        }
    }

    /// Offline check used by `--spatial-check`: level of each ear for a source on one side.
    func earLevels(source: SpeakerPosition, frames: Int = 4_096, blocks: Int = 12) -> (left: Double, right: Double) {
        apply(SoundStage(isEnabled: true, left: source, right: source, room: 0))
        var buffer = [Float](repeating: 0, count: frames * 2)
        var sumL = 0.0, sumR = 0.0
        var seed: UInt32 = 1
        for b in 0..<blocks {
            for i in 0..<frames {
                seed = seed &* 1_664_525 &+ 1_013_904_223
                let v = (Float(seed >> 8) / Float(1 << 24) - 0.5) * 0.4
                buffer[2 * i] = v
                buffer[2 * i + 1] = v
            }
            buffer.withUnsafeMutableBytes { raw in
                var abl = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(raw.count), mData: raw.baseAddress))
                process(&abl)
            }
            if b >= blocks / 2 {
                for i in 0..<frames { sumL += Double(buffer[2 * i] * buffer[2 * i]); sumR += Double(buffer[2 * i + 1] * buffer[2 * i + 1]) }
            }
        }
        return (10 * log10(max(sumL, 1e-12)), 10 * log10(max(sumR, 1e-12)))
    }
}

private let spatialInputCallback: AURenderCallback = { refCon, _, _, bus, frames, ioData in
    guard let ioData else { return noErr }
    let renderer = Unmanaged<SpatialRenderer>.fromOpaque(refCon).takeUnretainedValue()
    renderer.provide(bus: bus, frames: Int(frames), into: ioData)
    return noErr
}
