import Combine
import Foundation
import IOBluetooth
import MaxwellCore
import os

private let log = Logger(subsystem: "dev.maxwell.app", category: "bluetooth")

/// Talks to the Max 5c's control channel (Jieli SPP over RFCOMM).
@MainActor
final class HeadphoneLink: NSObject, ObservableObject {
    enum Connection: Equatable {
        case notPaired
        case disconnected
        case connecting
        case connected
        /// macOS's Braille service grabbed the control channel (happens when the Mac starts the connection).
        case blocked
        case unavailable(String)
    }

    /// Reconnect the headphones automatically to win the control channel back, when nothing is playing.
    var autoTakeover = true

    @Published private(set) var connection: Connection = .disconnected
    @Published private(set) var state = DeviceState()
    @Published private(set) var deviceName = "HiTune Max 5c"

    private var device: IOBluetoothDevice?
    private var channel: IOBluetoothRFCOMMChannel?
    private var parser = UgreenFrameParser()
    private var connectNote: IOBluetoothUserNotification?
    private var disconnectNote: IOBluetoothUserNotification?
    private var refreshTimer: Timer?
    private var started = false

    static func isTarget(_ name: String?) -> Bool {
        guard let name else { return false }
        return name.range(of: #"hitune\s*max\s*5\s*c"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    func start() {
        guard !started else { return }
        started = true
        connectNote = IOBluetoothDevice.register(forConnectNotifications: self, selector: #selector(deviceConnected(_:device:)))
        findDevice()
    }

    func reconnect() {
        closeChannel()
        if device?.isConnected() == true { takeOverChannel() } else { findDevice() }
    }

    private func findDevice() {
        let paired = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice]) ?? []
        guard let dev = paired.first(where: { Self.isTarget($0.name) }) else {
            connection = .notPaired
            return
        }
        device = dev
        deviceName = Self.prettyName(dev.name)
        if dev.isConnected() {
            openChannel()
        } else {
            connection = .disconnected
        }
    }

    static func prettyName(_ raw: String?) -> String {
        guard let raw else { return "HiTune Max 5c" }
        return raw.replacingOccurrences(of: "UGREEN ", with: "")
            .replacingOccurrences(of: "Max5c", with: "Max 5c")
    }

    @objc private func deviceConnected(_ note: IOBluetoothUserNotification, device dev: IOBluetoothDevice) {
        guard Self.isTarget(dev.name) else { return }
        log.info("headphones connected")
        device = dev
        // Open right away: if the Mac started this connection, macOS's Braille service races us for the channel.
        if connection != .connected && !takingOver { openChannel() }
    }

    @objc private func deviceDisconnected(_ note: IOBluetoothUserNotification, device dev: IOBluetoothDevice) {
        log.info("headphones disconnected")
        closeChannel()
        if !takingOver {
            connection = .disconnected
            autoTakeoverDone = false
        }
    }

    private func controlChannelID(for dev: IOBluetoothDevice) -> BluetoothRFCOMMChannelID {
        for case let record as IOBluetoothSDPServiceRecord in dev.services ?? [] {
            let name = record.getServiceName() ?? ""
            var id: BluetoothRFCOMMChannelID = 0
            if name.uppercased().contains("SPP"), record.getRFCOMMChannelID(&id) == kIOReturnSuccess {
                return id
            }
        }
        return 1
    }

    private var openTimeout: DispatchWorkItem?
    private var takingOver = false
    private var autoTakeoverDone = false

    private func openChannel() {
        guard let dev = device, dev.isConnected() else { connection = .disconnected; return }
        guard channel == nil else { return }
        connection = .connecting
        disconnectNote?.unregister()
        disconnectNote = dev.register(forDisconnectNotification: self, selector: #selector(deviceDisconnected(_:device:)))
        let id = controlChannelID(for: dev)
        var ch: IOBluetoothRFCOMMChannel?
        let result = dev.openRFCOMMChannelAsync(&ch, withChannelID: id, delegate: self)
        log.info("open RFCOMM channel \(id) -> \(result)")
        guard result == kIOReturnSuccess else {
            channelFailed()
            return
        }
        channel = ch
        // When the channel is already taken, macOS never calls back. Treat silence as failure.
        openTimeout?.cancel()
        let timeout = DispatchWorkItem { [weak self] in
            guard let self, self.connection == .connecting, self.channel?.isOpen() != true else { return }
            self.channelFailed()
        }
        openTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: timeout)
    }

    private func channelFailed() {
        openTimeout?.cancel()
        channel?.setDelegate(nil)
        channel = nil
        guard device?.isConnected() == true else { connection = .disconnected; return }
        let othersPlaying = CA.othersArePlaying(except: CA.ownProcessObject())
        if autoTakeover && !autoTakeoverDone && !takingOver && !othersPlaying {
            autoTakeoverDone = true
            takeOverChannel()
        } else {
            log.info("control channel busy (Braille service)")
            connection = .blocked
        }
    }

    /// Drops and re-opens the Bluetooth link, then grabs the control channel before macOS's Braille
    /// service does. Audio pauses for about three seconds.
    func takeOverChannel() {
        guard let dev = device, !takingOver else { return }
        takingOver = true
        connection = .connecting
        closeChannel()
        log.info("taking over control channel: reconnecting headphones")
        dev.closeConnection()
        waitForDisconnect(dev, attempts: 16)
    }

    private func waitForDisconnect(_ dev: IOBluetoothDevice, attempts: Int) {
        if dev.isConnected() && attempts > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in self?.waitForDisconnect(dev, attempts: attempts - 1) }
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            guard let self else { return }
            let result = dev.openConnection()
            log.info("reconnect -> \(result)")
            self.takingOver = false
            if result == kIOReturnSuccess {
                self.openChannel()
            } else {
                self.connection = .unavailable("reconnect failed (\(result))")
            }
        }
    }

    private func closeChannel() {
        refreshTimer?.invalidate()
        refreshTimer = nil
        channel?.setDelegate(nil)
        channel?.close()
        channel = nil
    }

    private func channelOpened() {
        connection = .connected
        parser = UgreenFrameParser()
        send(UgreenPacket.getState())
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in self?.send(UgreenPacket.getVersion()) }
        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.send(UgreenPacket.getState()) }
        }
    }

    /// Changes that came from the headphones themselves (button presses, battery reports).
    let reports = PassthroughSubject<UgreenEvent, Never>()

    private func received(_ bytes: [UInt8]) {
        for (event, isReport) in parser.feedTagged(bytes) {
            state.apply(event)
            if isReport { reports.send(event) }
        }
    }

    private func send(_ bytes: [UInt8]) {
        guard let channel, channel.isOpen() else { return }
        var buffer = bytes
        let result = buffer.withUnsafeMutableBytes { raw in
            channel.writeSync(raw.baseAddress, length: UInt16(raw.count))
        }
        if result != kIOReturnSuccess { log.error("write failed: \(result)") }
    }

    /// Sends a command, applies it optimistically, then asks the headphones to confirm.
    private func command(_ bytes: [UInt8], optimistic: UgreenEvent) {
        state.apply(optimistic)
        send(bytes)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.send(UgreenPacket.getState()) }
    }

    // MARK: Commands

    func setNoise(_ noise: NoiseControl) { command(UgreenPacket.setNoise(noise), optimistic: .noise(noise)) }
    func setDevicePreset(_ p: DevicePreset) { command(UgreenPacket.setDevicePreset(p), optimistic: .devicePreset(p)) }
    func setGameMode(_ on: Bool) { command(UgreenPacket.setGameMode(on), optimistic: .gameMode(on)) }
    func setHighQuality(_ on: Bool) { command(UgreenPacket.setHighQuality(on), optimistic: .highQuality(on)) }
    func setSpatialAudio(_ on: Bool) { command(UgreenPacket.setSpatialAudio(on), optimistic: .spatialAudio(on)) }
    func setDualConnect(_ on: Bool) { command(UgreenPacket.setDualConnect(on), optimistic: .dualConnect(on)) }
    func setPromptVolume(_ v: Int) { command(UgreenPacket.setPromptVolume(v), optimistic: .promptVolume(v)) }
    func refresh() { send(UgreenPacket.getState()) }

    func loadDemo() {
        connection = .connected
        deviceName = "HiTune Max 5c"
        for e: UgreenEvent in [.battery(82), .noise(NoiseControl(mode: .cancelling, depth: .adaptive)), .devicePreset(.classic),
                               .highQuality(true), .spatialAudio(false), .firmware("2.4.0")] { state.apply(e) }
    }
}

extension HeadphoneLink: IOBluetoothRFCOMMChannelDelegate {
    nonisolated func rfcommChannelOpenComplete(_ rfcommChannel: IOBluetoothRFCOMMChannel!, status error: IOReturn) {
        MainActor.assumeIsolated {
            log.info("RFCOMM open complete: \(error)")
            if error == kIOReturnSuccess {
                openTimeout?.cancel()
                channel = rfcommChannel
                channelOpened()
            } else {
                channelFailed()
            }
        }
    }

    nonisolated func rfcommChannelData(_ rfcommChannel: IOBluetoothRFCOMMChannel!, data dataPointer: UnsafeMutableRawPointer!, length dataLength: Int) {
        let bytes = Array(UnsafeRawBufferPointer(start: dataPointer, count: dataLength))
        MainActor.assumeIsolated { received(bytes) }
    }

    nonisolated func rfcommChannelClosed(_ rfcommChannel: IOBluetoothRFCOMMChannel!) {
        MainActor.assumeIsolated {
            log.info("RFCOMM closed")
            refreshTimer?.invalidate()
            channel = nil
            connection = device?.isConnected() == true ? .blocked : .disconnected
        }
    }
}
