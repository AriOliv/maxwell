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

    /// Which output devices get the EQ. Default: only the Max 5c.
    var appliesToAllDevices = false { didSet { scheduleReconcile() } }

    private var wantsRunning = false
    private var preset: EQPreset?
    private var bypassed = false

    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var runningDevice = AudioObjectID(kAudioObjectUnknown)
    private var runningDeviceUID: String?
    private var watchedDevice = AudioObjectID(kAudioObjectUnknown)
    private let ioQueue = DispatchQueue(label: "dev.maxwell.io", qos: .userInteractive)
    private var reconcileWork: DispatchWorkItem?
    private var ticks = 0
    private var silentTicks = 0
    private var watchdog: Timer?
    private var listenersInstalled = false

    static func isTarget(name: String) -> Bool {
        name.range(of: #"hitune\s*max\s*5\s*c"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    // MARK: Public API

    func update(enabled: Bool, preset: EQPreset?, bypassed: Bool) {
        installListenersIfNeeded()
        self.preset = preset
        self.bypassed = bypassed
        let changedIntent = enabled != wantsRunning
        wantsRunning = enabled
        pushConfiguration()
        if changedIntent { scheduleReconcile(delay: enabled ? 0 : 0.06) }   // let the bypass fade finish
    }

    var currentOutputName: String? { CA.name(of: CA.defaultOutputDevice) }

    // MARK: Reconcile

    private func pushConfiguration() {
        let rate = runningDevice != kAudioObjectUnknown ? max(CA.nominalSampleRate(of: aggregateID), 8_000) : 48_000
        processor.configure(preset: preset, sampleRate: rate, active: wantsRunning && !bypassed)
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
        procID = try Self.installIOProc(on: agg, queue: ioQueue, processor: processor)
        try caCheck(AudioDeviceStart(agg, procID), "Start audio")
        runningDevice = device
        runningDeviceUID = outputUID
        silentTicks = 0
        looksBlocked = false
        startWatchdog(own: own)
    }

    private func pushConfigurationFor(aggregate: AudioObjectID) {
        let rate = max(CA.nominalSampleRate(of: aggregate), 8_000)
        processor.reset()
        processor.configure(preset: preset, sampleRate: rate, active: wantsRunning && !bypassed)
    }

    /// Built outside the main actor so the real-time block carries no actor isolation.
    private nonisolated static func installIOProc(on device: AudioObjectID, queue: DispatchQueue,
                                                  processor: EQProcessor) throws -> AudioDeviceIOProcID? {
        var id: AudioDeviceIOProcID?
        let status = AudioDeviceCreateIOProcIDWithBlock(&id, device, queue) { _, input, _, output, _ in
            processor.render(input: input, output: output)
        }
        try caCheck(status, "Install audio callback")
        return id
    }

    private func stop() {
        watchdog?.invalidate()
        watchdog = nil
        if aggregateID != kAudioObjectUnknown {
            if let procID {
                AudioDeviceStop(aggregateID, procID)
                AudioDeviceDestroyIOProcID(aggregateID, procID)
            }
            AudioHardwareDestroyAggregateDevice(aggregateID)
        }
        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
        }
        procID = nil
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        tapID = AudioObjectID(kAudioObjectUnknown)
        runningDevice = AudioObjectID(kAudioObjectUnknown)
        runningDeviceUID = nil
        looksBlocked = false
    }

    // MARK: Watchdog (permission / silent tap detection)

    private func startWatchdog(own: AudioObjectID) {
        watchdog = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let inputPeak = self.processor.meters[0]
                if inputPeak == 0, CA.othersArePlaying(except: own) {
                    self.silentTicks += 1
                } else {
                    self.silentTicks = 0
                }
                self.ticks += 1
                if self.ticks % 5 == 1 {
                    log.info("levels in=\(inputPeak) out=\(self.processor.meters[1]) othersPlaying=\(CA.othersArePlaying(except: own))")
                }
                let blocked = self.silentTicks >= 4
                if blocked != self.looksBlocked { self.looksBlocked = blocked }
            }
        }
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
