import CoreAudio
import Foundation
import os

/// Real-time safe biquad chain. `configure` is called from the main thread;
/// `render` runs on the Core Audio IO thread and never allocates or blocks.
public final class EQProcessor: @unchecked Sendable {
    public static let maxSections = EQPreset.maxBands
    public static let maxChannels = 8

    private let lock: UnsafeMutablePointer<os_unfair_lock>

    // Written by the main thread under `lock`.
    private let pendingCoeffs: UnsafeMutablePointer<Double>
    private var pendingCount = 0
    private var pendingGain = 1.0
    private var pendingWet = 0.0
    private var hasPending = false

    // Owned by the render thread.
    private let coeffs: UnsafeMutablePointer<Double>
    private var count = 0
    private var targetGain = 1.0
    private var gain = 1.0
    private var targetWet = 0.0
    private var wet = 0.0
    private let state: UnsafeMutablePointer<Double>
    private let inPtrs: UnsafeMutablePointer<UnsafeMutablePointer<Float>?>
    private let inStrides: UnsafeMutablePointer<Int>
    private let outPtrs: UnsafeMutablePointer<UnsafeMutablePointer<Float>?>
    private let outStrides: UnsafeMutablePointer<Int>

    /// [0] = input peak, [1] = output peak of the last buffer, [2] = sample rate seen by render.
    /// Read by the UI for meters; torn reads are harmless.
    public let meters: UnsafeMutablePointer<Float>

    /// Incremented on every render callback; lets the engine notice a stalled audio path.
    public let renderCount: UnsafeMutablePointer<UInt64>

    public private(set) var sampleRate: Double = 48_000

    public init() {
        lock = .allocate(capacity: 1)
        lock.initialize(to: os_unfair_lock())
        pendingCoeffs = .allocate(capacity: Self.maxSections * 5)
        pendingCoeffs.initialize(repeating: 0, count: Self.maxSections * 5)
        coeffs = .allocate(capacity: Self.maxSections * 5)
        coeffs.initialize(repeating: 0, count: Self.maxSections * 5)
        state = .allocate(capacity: Self.maxSections * Self.maxChannels * 2)
        state.initialize(repeating: 0, count: Self.maxSections * Self.maxChannels * 2)
        inPtrs = .allocate(capacity: Self.maxChannels)
        inPtrs.initialize(repeating: nil, count: Self.maxChannels)
        outPtrs = .allocate(capacity: Self.maxChannels)
        outPtrs.initialize(repeating: nil, count: Self.maxChannels)
        inStrides = .allocate(capacity: Self.maxChannels)
        inStrides.initialize(repeating: 1, count: Self.maxChannels)
        outStrides = .allocate(capacity: Self.maxChannels)
        outStrides.initialize(repeating: 1, count: Self.maxChannels)
        meters = .allocate(capacity: 3)
        meters.initialize(repeating: 0, count: 3)
        renderCount = .allocate(capacity: 1)
        renderCount.initialize(to: 0)
    }

    deinit {
        lock.deallocate(); pendingCoeffs.deallocate(); coeffs.deallocate(); state.deallocate()
        inPtrs.deallocate(); outPtrs.deallocate(); inStrides.deallocate(); outStrides.deallocate(); meters.deallocate(); renderCount.deallocate()
    }

    /// Main thread. `active == false` crossfades to the dry signal (bypass / A-B compare).
    public func configure(preset: EQPreset?, sampleRate: Double, active: Bool) {
        self.sampleRate = sampleRate
        let bands = (preset?.bands ?? []).filter(\.isEnabled).prefix(Self.maxSections)
        let gainDB = preset?.totalGain(sampleRate: sampleRate) ?? 0
        os_unfair_lock_lock(lock)
        for (i, band) in bands.enumerated() {
            let c = BiquadCoefficients(band: band, sampleRate: sampleRate)
            pendingCoeffs[i * 5 + 0] = c.b0
            pendingCoeffs[i * 5 + 1] = c.b1
            pendingCoeffs[i * 5 + 2] = c.b2
            pendingCoeffs[i * 5 + 3] = c.a1
            pendingCoeffs[i * 5 + 4] = c.a2
        }
        pendingCount = bands.count
        pendingGain = pow(10, gainDB / 20)
        pendingWet = active ? 1 : 0
        hasPending = true
        os_unfair_lock_unlock(lock)
    }

    public func reset() {
        os_unfair_lock_lock(lock)
        state.update(repeating: 0, count: Self.maxSections * Self.maxChannels * 2)
        os_unfair_lock_unlock(lock)
    }

    // MARK: Render thread

    private func pullPending() {
        guard os_unfair_lock_trylock(lock) else { return }
        if hasPending {
            if pendingCount != count {
                state.update(repeating: 0, count: Self.maxSections * Self.maxChannels * 2)
            }
            coeffs.update(from: pendingCoeffs, count: Self.maxSections * 5)
            count = pendingCount
            targetGain = pendingGain
            targetWet = pendingWet
            hasPending = false
        }
        os_unfair_lock_unlock(lock)
    }

    private static func map(_ list: UnsafeMutableAudioBufferListPointer,
                            _ ptrs: UnsafeMutablePointer<UnsafeMutablePointer<Float>?>,
                            _ strides: UnsafeMutablePointer<Int>) -> (channels: Int, frames: Int) {
        var ch = 0
        var frames = Int.max
        for buffer in list {
            guard let data = buffer.mData else { continue }
            let n = max(Int(buffer.mNumberChannels), 1)
            frames = min(frames, Int(buffer.mDataByteSize) / (MemoryLayout<Float>.size * n))
            let base = data.assumingMemoryBound(to: Float.self)
            for c in 0..<n where ch < maxChannels {
                ptrs[ch] = base + c
                strides[ch] = n
                ch += 1
            }
        }
        return (ch, frames == .max ? 0 : frames)
    }

    /// IO thread. Reads Float32 from `input` (tap), writes Float32 to `output` (device).
    public func render(input: UnsafePointer<AudioBufferList>, output: UnsafeMutablePointer<AudioBufferList>) {
        renderCount.pointee &+= 1
        pullPending()
        let inList = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        let outList = UnsafeMutableAudioBufferListPointer(output)
        let (inCh, inFrames) = Self.map(inList, inPtrs, inStrides)
        let (outCh, outFrames) = Self.map(outList, outPtrs, outStrides)

        // Start from silence so unused frames/channels never play garbage.
        for buffer in outList { if let d = buffer.mData { memset(d, 0, Int(buffer.mDataByteSize)) } }
        guard inCh > 0, outCh > 0 else { meters[0] = 0; meters[1] = 0; return }

        let frames = min(inFrames, outFrames)
        let wetStep = 1.0 / max(sampleRate * 0.03, 1)   // 30 ms crossfade
        var inPeak: Float = 0
        var outPeak: Float = 0
        let n = count

        for i in 0..<frames {
            if wet < targetWet { wet = min(targetWet, wet + wetStep) } else if wet > targetWet { wet = max(targetWet, wet - wetStep) }
            gain += (targetGain - gain) * 0.002
            for oc in 0..<outCh {
                var x: Double
                if outCh == 1 && inCh >= 2 {
                    x = (Double(inPtrs[0]![i * inStrides[0]]) + Double(inPtrs[1]![i * inStrides[1]])) * 0.5
                } else {
                    let ic = min(oc, inCh - 1)
                    x = Double(inPtrs[ic]![i * inStrides[ic]])
                }
                inPeak = max(inPeak, Float(abs(x)))
                var y = x
                if n > 0 {
                    let s = state + oc * Self.maxSections * 2
                    for k in 0..<n {
                        let c = coeffs + k * 5
                        let z = s + k * 2
                        let out = c[0] * y + z[0]
                        z[0] = c[1] * y - c[3] * out + z[1]
                        z[1] = c[2] * y - c[4] * out
                        y = out
                    }
                    if !y.isFinite {
                        state.update(repeating: 0, count: Self.maxSections * Self.maxChannels * 2)
                        y = x
                    }
                }
                let mixed = x + (y * gain - x) * wet
                let clamped = Float(min(max(mixed, -1), 1))
                outPeak = max(outPeak, abs(clamped))
                outPtrs[oc]![i * outStrides[oc]] = clamped
            }
        }
        meters[0] = inPeak
        meters[1] = outPeak
        meters[2] = Float(sampleRate)
    }
}
