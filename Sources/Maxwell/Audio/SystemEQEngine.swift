import AudioToolbox
import CoreAudio
import Foundation
import MaxwellCore
import os

private let log = Logger(subsystem: "dev.maxwell.app", category: "engine")

/// System-wide EQ without a virtual audio driver:
/// a Core Audio process tap captures (and mutes) everything headed to the headphones,
/// and a private aggregate device plays it back to them through `EQProcessor`.
@MainActor
final class SystemEQEngine: ObservableObject {
    enum Status: Equatable {
        case off
        case waitingForDevice
        case running(device: String, sampleRate: Double)
        case failed(String)
    }

    @Published private(set) var status: Status = .off
    /// Audio is playing but the tap delivers silence: usually "System Audio Recording" permission is off.
    @Published private(set) var looksBlocked = false

    let processor = EQProcessor()
    let spatial = SpatialRenderer()
    @Published private(set) var spatialAvailable = true
    /// The Max 5c is plugged in over USB-C. It then works as a USB sound card and turns
    /// Bluetooth off, so there is no control channel: EQ and stage work, headphone controls don't.
    @Published private(set) var connectedOverUSB = false

    /// Which output devices get the EQ. Default: only the Max 5c.
    var appliesToAllDevices = false { didSet { scheduleReconcile() } }

    private var wantsRunning = false
    private var preset: EQPreset?
    private var bypassed = false
    private var eqEnabled = false
    private var stage = SoundStage.default

    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var runningDevice = AudioObjectID(kAudioObjectUnknown)
    private var runningDeviceUID: String?
    private var watchedDevice = AudioObjectID(kAudioObjectUnknown)
    private let ioQueue = DispatchQueue(label: "dev.maxwell.io", qos: .userInteractive)
    private var reconcileWork: DispatchWorkItem?
    private var ticks = 0
    private var watchdog: Timer?
    private var listenersInstalled = false

    static func isTarget(name: String) -> Bool {
        name.range(of: #"hitune\s*max\s*5\s*c"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    // MARK: Public API

    func update(eqEnabled: Bool, preset: EQPreset?, bypassed: Bool, stage: SoundStage) {
        installListenersIfNeeded()
        self.preset = preset
        self.bypassed = bypassed
        self.eqEnabled = eqEnabled
        self.stage = stage
        let enabled = eqEnabled || stage.isEnabled
        let changedIntent = enabled != wantsRunning
        wantsRunning = enabled
        pushConfiguration()
        if changedIntent { scheduleReconcile(delay: enabled ? 0 : 0.06) }   // let the bypass fade finish
    }

    var currentOutputName: String? { CA.name(of: CA.defaultOutputDevice) }

    // MARK: Reconcile

    private func pushConfiguration() {
        let rate = runningDevice != kAudioObjectUnknown ? max(CA.nominalSampleRate(of: aggregateID), 8_000) : 48_000
        processor.configure(preset: preset, sampleRate: rate, active: wantsRunning && eqEnabled && !bypassed)
        var effective = stage
        effective.isEnabled = wantsRunning && stage.isEnabled && !bypassed
        spatial.apply(effective)
    }

    private func scheduleReconcile(delay: TimeInterval = 0.25) {
        reconcileWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.reconcile() }
        }
        reconcileWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func reconcile() {
        let usb = CA.objectList(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDevices).contains {
            CA.transportType(of: $0) == kAudioDeviceTransportTypeUSB && Self.isTarget(name: CA.name(of: $0) ?? "")
        }
        if usb != connectedOverUSB {
            connectedOverUSB = usb
            log.info("Max 5c over USB-C: \(usb)")
        }
        let device = CA.defaultOutputDevice
        let name = CA.name(of: device) ?? ""
        let deviceOK = device != kAudioObjectUnknown && (appliesToAllDevices || Self.isTarget(name: name))
        watch(device)

        guard wantsRunning else {
            stop()
            status = .off
            return
        }
        guard deviceOK else {
            stop()
            status = .waitingForDevice
            return
        }
        if runningDevice == device, procID != nil,
           CA.uid(of: device) == runningDeviceUID {
            return
        }
        stop()
        do {
            try start(device: device)
            let rate = CA.nominalSampleRate(of: aggregateID)
            status = .running(device: name, sampleRate: rate)
            pushConfiguration()
            log.info("EQ running on \(name, privacy: .public) @ \(rate) Hz")
        } catch {
            stop()
            status = .failed(error.localizedDescription)
            log.error("EQ start failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func start(device: AudioObjectID) throws {
        guard let outputUID = CA.uid(of: device) else { throw CoreAudioError(step: "Read output device", status: -1) }
        let own = CA.ownProcessObject()
        let exclude: [AudioObjectID] = own == kAudioObjectUnknown ? [] : [own]

        let tapDesc = CATapDescription(excludingProcesses: exclude, deviceUID: outputUID, stream: 0)
        tapDesc.uuid = UUID()
        tapDesc.name = "Maxwell EQ"
        tapDesc.isPrivate = true
        tapDesc.muteBehavior = .mutedWhenTapped
        var tap = AudioObjectID(kAudioObjectUnknown)
        try caCheck(AudioHardwareCreateProcessTap(tapDesc, &tap), "Create audio tap")
        tapID = tap

        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Maxwell EQ",
            kAudioAggregateDeviceUIDKey: "dev.maxwell.aggregate.\(UUID().uuidString)",
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapUIDKey: tapDesc.uuid.uuidString,
                kAudioSubTapDriftCompensationKey: true,
            ]],
        ]
        var agg = AudioObjectID(kAudioObjectUnknown)
        try caCheck(AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &agg), "Create aggregate device")
        aggregateID = agg

        pushConfigurationFor(aggregate: agg)
        do {
            try spatial.prepare(sampleRate: max(CA.nominalSampleRate(of: agg), 8_000))
            spatialAvailable = true
        } catch {
            spatial.dispose()
            spatialAvailable = false
            log.error("spatial mixer unavailable: \(error.localizedDescription, privacy: .public)")
        }
        pushConfiguration()
        procID = try Self.installIOProc(on: agg, queue: ioQueue, processor: processor, spatial: spatial)
        try caCheck(AudioDeviceStart(agg, procID), "Start audio")
        runningDevice = device
        runningDeviceUID = outputUID
        processor.meters[0] = 0
        installOverloadListener(agg)
        startWatchdog(own: own)
    }

    private func pushConfigurationFor(aggregate: AudioObjectID) {
        let rate = max(CA.nominalSampleRate(of: aggregate), 8_000)
        processor.reset()
        processor.configure(preset: preset, sampleRate: rate, active: wantsRunning && eqEnabled && !bypassed)
    }

    /// Built outside the main actor so the real-time block carries no actor isolation.
    private nonisolated static func installIOProc(on device: AudioObjectID, queue: DispatchQueue,
                                                  processor: EQProcessor, spatial: SpatialRenderer) throws -> AudioDeviceIOProcID? {
        var id: AudioDeviceIOProcID?
        let status = AudioDeviceCreateIOProcIDWithBlock(&id, device, queue) { _, input, _, output, _ in
            processor.render(input: input, output: output)
            spatial.process(output)
        }
        try caCheck(status, "Install audio callback")
        return id
    }

    private func stop() {
        watchdog?.invalidate()
        watchdog = nil
        if aggregateID != kAudioObjectUnknown {
            if let overloadListener {
                var addr = CA.address(kAudioDeviceProcessorOverload)
                AudioObjectRemovePropertyListenerBlock(aggregateID, &addr, .main, overloadListener)
                self.overloadListener = nil
            }
            if let procID {
                AudioDeviceStop(aggregateID, procID)
                AudioDeviceDestroyIOProcID(aggregateID, procID)
            }
            AudioHardwareDestroyAggregateDevice(aggregateID)
        }
        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
        }
        spatial.dispose()
        procID = nil
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        tapID = AudioObjectID(kAudioObjectUnknown)
        runningDevice = AudioObjectID(kAudioObjectUnknown)
        runningDeviceUID = nil
        looksBlocked = false
    }

    // MARK: Watchdog (self-healing + permission detection)
    //
    // macOS can leave a process tap delivering silence after the Bluetooth clock is re-anchored
    // (changing the volume, switching modes) and the aggregate device overloads. Since the tap
    // mutes the original audio, that means no sound at all. When audio is playing but the tap is
    // silent or the callback stalls, rebuild the tap + aggregate. Retries back off so apps that
    // play digital silence don't cause constant rebuilds.

    private var silentSince: Date?
    private var healBackoff: TimeInterval = 0.6
    private var heardSignal = false
    private var lastRenderCount: UInt64 = 0
    private var overloadListener: AudioObjectPropertyListenerBlock?

    private func startWatchdog(own: AudioObjectID) {
        silentSince = nil
        lastRenderCount = processor.renderCount.pointee
        watchdog = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.watchdogTick(own: own) }
        }
    }

    private func watchdogTick(own: AudioObjectID) {
        guard procID != nil else { return }
        let renders = processor.renderCount.pointee
        let stalled = renders == lastRenderCount
        lastRenderCount = renders
        let inputPeak = processor.meters[0]
        let playing = CA.othersArePlaying(except: own)

        ticks += 1
        if ticks % 20 == 1 {
            log.info("levels in=\(inputPeak) out=\(self.processor.meters[1]) playing=\(playing) stalled=\(stalled)")
        }

        if !stalled && inputPeak > 0 {
            silentSince = nil
            healBackoff = 0.6
            heardSignal = true
            if looksBlocked { looksBlocked = false }
            return
        }
        // macOS pauses the callback while nothing plays; silence or a stall only matters
        // when another app is actually sending audio.
        guard playing else { silentSince = nil; return }
        let since = silentSince ?? Date()
        silentSince = since
        let silentFor = Date().timeIntervalSince(since)
        // Never heard anything since launch and still silent: most likely the permission.
        let blocked = !heardSignal && silentFor > 4
        if blocked != looksBlocked { looksBlocked = blocked }
        if silentFor >= healBackoff {
            heal(reason: stalled ? "callback stalled" : "tap silent while audio plays")
        }
    }

    /// Tear down and rebuild the tap and aggregate device.
    private func heal(reason: String) {
        healBackoff = min(healBackoff * 2, 10)
        log.info("rebuilding audio path: \(reason, privacy: .public) (next retry in \(self.healBackoff)s)")
        silentSince = nil
        stop()
        reconcile()
    }

    private func installOverloadListener(_ aggregate: AudioObjectID) {
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                log.info("audio overload on aggregate")
                // Give it a moment to recover on its own, then check.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                    guard let self, self.procID != nil else { return }
                    if self.processor.meters[0] == 0 && CA.othersArePlaying(except: CA.ownProcessObject()) {
                        self.heal(reason: "overload left the tap silent")
                    }
                }
            }
        }
        overloadListener = listener
        var addr = CA.address(kAudioDeviceProcessorOverload)
        AudioObjectAddPropertyListenerBlock(aggregate, &addr, .main, listener)
    }

    // MARK: Device listeners

    private func installListenersIfNeeded() {
        guard !listenersInstalled else { return }
        listenersInstalled = true
        let system = AudioObjectID(kAudioObjectSystemObject)
        for selector in [kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyDevices] {
            var addr = CA.address(selector)
            AudioObjectAddPropertyListenerBlock(system, &addr, .main) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.scheduleReconcile() }
            }
        }
    }

    private var deviceListener: AudioObjectPropertyListenerBlock?

    /// Rebuild when the headphones change sample rate (e.g. switching to the call profile) or vanish.
    private func watch(_ device: AudioObjectID) {
        guard device != watchedDevice else { return }
        if watchedDevice != kAudioObjectUnknown, let deviceListener {
            for selector in [kAudioDevicePropertyNominalSampleRate, kAudioDevicePropertyDeviceIsAlive] {
                var addr = CA.address(selector)
                AudioObjectRemovePropertyListenerBlock(watchedDevice, &addr, .main, deviceListener)
            }
        }
        watchedDevice = device
        guard device != kAudioObjectUnknown else { return }
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                // Force a rebuild: sample rate or stream layout changed under us.
                self.stop()
                self.scheduleReconcile()
            }
        }
        deviceListener = listener
        for selector in [kAudioDevicePropertyNominalSampleRate, kAudioDevicePropertyDeviceIsAlive] {
            var addr = CA.address(selector)
            AudioObjectAddPropertyListenerBlock(device, &addr, .main, listener)
        }
    }

    func loadDemo() { status = .running(device: "UGREEN HiTune Max5c", sampleRate: 44_100) }

    func shutdown() {
        wantsRunning = false
        stop()
    }
}
