import Foundation

// UGREEN HiTune Max 5c control protocol (Jieli "JL_SPP" service, RFCOMM channel 1).
// Protocol facts were documented by the Gadgetbridge project
// (https://codeberg.org/Freeyourgadget/Gadgetbridge, PR #6854); this is an independent Swift implementation.
// See docs/PROTOCOL.md.

public enum UgreenCommand: UInt8, Sendable {
    case version = 1
    case deviceState = 4
    case equalizer = 5
    case dualConnect = 6
    case gameMode = 8
    case noiseControl = 9
    case highQuality = 11
    case promptLanguage = 12
    case factoryReset = 14
    case promptVolume = 17
    case spatialAudio = 18
    case wearDetection = 19
}

public enum CRC16 {
    /// CRC-16/MODBUS: poly 0xA001 (reflected 0x8005), init 0xFFFF.
    public static func modbus<S: Sequence>(_ bytes: S) -> UInt16 where S.Element == UInt8 {
        var crc: UInt16 = 0xFFFF
        for byte in bytes {
            crc ^= UInt16(byte)
            for _ in 0..<8 {
                crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xA001 : crc >> 1
            }
        }
        return crc
    }
}

// MARK: - Noise control

public enum NoiseMode: String, CaseIterable, Codable, Sendable {
    case off, transparency, cancelling
}

public enum AncDepth: String, CaseIterable, Codable, Sendable {
    case adaptive, light, medium, deep

    var highNibble: UInt8 {
        switch self {
        case .deep: 0xA0
        case .medium: 0xB0
        case .light: 0xC0
        case .adaptive: 0xD0
        }
    }
}

public struct NoiseControl: Equatable, Codable, Sendable {
    public var mode: NoiseMode
    /// Which ANC depth is used when `mode == .cancelling`. The headphones remember it across modes.
    public var depth: AncDepth

    public init(mode: NoiseMode, depth: AncDepth = .adaptive) {
        self.mode = mode
        self.depth = depth
    }

    /// High nibble = ANC depth, low nibble = mode (0 off, 1 ANC, 2 transparency).
    public var rawValue: UInt8 {
        let low: UInt8 = switch mode {
        case .off: 0
        case .cancelling: 1
        case .transparency: 2
        }
        return depth.highNibble | low
    }

    public init(rawValue: UInt8) {
        switch rawValue & 0xF0 {
        case 0xA0: depth = .deep
        case 0xB0: depth = .medium
        case 0xC0: depth = .light
        default: depth = .adaptive
        }
        switch rawValue & 0x0F {
        case 0: mode = .off
        case 2: mode = .transparency
        default: mode = .cancelling
        }
    }
}

// MARK: - On-device EQ presets (the headphones' own DSP)

public enum DevicePreset: UInt8, CaseIterable, Codable, Sendable, Identifiable {
    case classic = 0, jazz = 1, electronic = 2, pop = 3, classical = 4, rock = 5, bass = 6, treble = 7

    public var id: UInt8 { rawValue }

    public var displayName: String {
        switch self {
        case .classic: "Default"
        case .jazz: "Jazz"
        case .electronic: "Electronic"
        case .pop: "Pop"
        case .classical: "Classical"
        case .rock: "Rock"
        case .bass: "Bass"
        case .treble: "Treble"
        }
    }
}

// MARK: - Packets

public enum UgreenPacket {
    public static let requestHeader: [UInt8] = [0xAA, 0xBB, 0xCC]
    public static let responseHeader: [UInt8] = [0xDD, 0xEE, 0xFF]
    public static let reportHeader: [UInt8] = [0x85, 0x86, 0x87]

    /// AA BB CC | cmd | len | data… | crc16 (LE) over cmd+len+data
    public static func encode(_ command: UgreenCommand, _ data: [UInt8]) -> [UInt8] {
        let body = [command.rawValue, UInt8(data.count)] + data
        let crc = CRC16.modbus(body)
        return requestHeader + body + [UInt8(crc & 0xFF), UInt8(crc >> 8)]
    }

    public static func getVersion() -> [UInt8] { encode(.version, [0]) }
    public static func getState() -> [UInt8] { encode(.deviceState, [0]) }
    public static func setNoise(_ noise: NoiseControl) -> [UInt8] { encode(.noiseControl, [noise.rawValue]) }
    public static func setDevicePreset(_ preset: DevicePreset) -> [UInt8] { encode(.equalizer, [preset.rawValue]) }
    public static func setGameMode(_ on: Bool) -> [UInt8] { encode(.gameMode, [on ? 1 : 0]) }
    public static func setHighQuality(_ on: Bool) -> [UInt8] { encode(.highQuality, [on ? 1 : 0]) }
    public static func setSpatialAudio(_ on: Bool) -> [UInt8] { encode(.spatialAudio, [on ? 1 : 0]) }
    public static func setDualConnect(_ on: Bool) -> [UInt8] { encode(.dualConnect, [on ? 1 : 0]) }
    public static func setWearDetection(_ on: Bool) -> [UInt8] { encode(.wearDetection, [on ? 1 : 0]) }
    public static func setPromptVolume(_ level: Int) -> [UInt8] {
        encode(.promptVolume, [UInt8(min(max(level, 0), 15))])  // 0 mutes the prompts
    }
}

// MARK: - Incoming events

public enum UgreenEvent: Equatable, Sendable {
    case battery(Int)
    case noise(NoiseControl)
    case devicePreset(DevicePreset)
    case dualConnect(Bool)
    case gameMode(Bool)
    case highQuality(Bool)
    case spatialAudio(Bool)
    case promptVolume(Int)
    case firmware(String)
}

public struct DeviceState: Equatable, Sendable {
    public var battery: Int?
    public var noise: NoiseControl?
    public var devicePreset: DevicePreset?
    public var dualConnect: Bool?
    public var gameMode: Bool?
    public var highQuality: Bool?
    public var spatialAudio: Bool?
    public var promptVolume: Int?
    public var firmware: String?

    public init() {}

    public mutating func apply(_ event: UgreenEvent) {
        switch event {
        case .battery(let v): battery = v
        case .noise(let v): noise = v
        case .devicePreset(let v): devicePreset = v
        case .dualConnect(let v): dualConnect = v
        case .gameMode(let v): gameMode = v
        case .highQuality(let v):
            highQuality = v
            // LDAC excludes low-latency and multipoint on this model.
            if v { gameMode = false; dualConnect = false }
        case .spatialAudio(let v): spatialAudio = v
        case .promptVolume(let v): promptVolume = v
        case .firmware(let v): firmware = v
        }
    }
}

/// Reassembles frames from the RFCOMM byte stream. Not thread-safe; feed from one queue.
public struct UgreenFrameParser {
    private var buffer: [UInt8] = []
    public private(set) var crcErrors = 0

    public init() {}

    public mutating func feed(_ bytes: [UInt8]) -> [UgreenEvent] {
        feedTagged(bytes).map(\.event)
    }

    /// Like `feed`, but marks events that came from unsolicited reports (`85 86 87`), i.e. the
    /// user pressed a button on the headphones or their state changed on its own.
    public mutating func feedTagged(_ bytes: [UInt8]) -> [(event: UgreenEvent, isReport: Bool)] {
        buffer.append(contentsOf: bytes)
        if buffer.count > 4096 { buffer.removeFirst(buffer.count - 4096) }
        var events: [(event: UgreenEvent, isReport: Bool)] = []
        var i = 0
        scan: while i + 5 <= buffer.count {
            let h = (buffer[i], buffer[i + 1], buffer[i + 2])
            if h == (0x85, 0x86, 0x87) {
                // 85 86 87 | seq | cmd | payload (length depends on cmd)
                let cmd = buffer[i + 4]
                let total = 5 + Self.reportPayloadLength(cmd)
                guard i + total <= buffer.count else { break scan }
                events += Self.decodeReport(cmd: cmd, payload: Array(buffer[(i + 5)..<(i + total)])).map { ($0, true) }
                i += total
            } else if h == (0xDD, 0xEE, 0xFF) {
                // DD EE FF | cmd | status | len | payload | crc16 LE
                guard i + 6 <= buffer.count else { break scan }
                let len = Int(buffer[i + 5])
                let total = 8 + len
                guard i + total <= buffer.count else { break scan }
                let expected = UInt16(buffer[i + total - 2]) | (UInt16(buffer[i + total - 1]) << 8)
                if CRC16.modbus(buffer[(i + 3)..<(i + total - 2)]) != expected { crcErrors += 1 }
                events += Self.decodeResponse(cmd: buffer[i + 3], payload: Array(buffer[(i + 6)..<(i + 6 + len)])).map { ($0, false) }
                i += total
            } else {
                i += 1
            }
        }
        buffer.removeFirst(min(i, buffer.count))
        return events
    }

    static func reportPayloadLength(_ cmd: UInt8) -> Int {
        switch cmd {
        case 1: 3
        case 8: 0
        case 9: 2
        default: 1
        }
    }

    static func battery(in payload: [UInt8]) -> Int? {
        payload.prefix(3).first(where: { $0 <= 100 }).map(Int.init)
    }

    static func decodeReport(cmd: UInt8, payload: [UInt8]) -> [UgreenEvent] {
        guard let first = payload.first else { return [] }
        switch cmd {
        case 1: return battery(in: payload).map { [.battery($0)] } ?? []
        case 2: return [.noise(NoiseControl(rawValue: first))]
        case 4: return [.gameMode(first == 1)]
        case 5: return DevicePreset(rawValue: first).map { [.devicePreset($0)] } ?? []
        case 10: return [.spatialAudio(first == 1)]
        case 12: return [.dualConnect(first == 1)]
        default: return []
        }
    }

    static func decodeResponse(cmd: UInt8, payload p: [UInt8]) -> [UgreenEvent] {
        guard let command = UgreenCommand(rawValue: cmd), let first = p.first else { return [] }
        switch command {
        case .version:
            return [.firmware(versionString(p))]
        case .deviceState:
            var e: [UgreenEvent] = []
            if let b = battery(in: p) { e.append(.battery(b)) }
            if p.count > 3 { e.append(.noise(NoiseControl(rawValue: p[3]))) }
            if p.count > 4, let preset = DevicePreset(rawValue: p[4]) { e.append(.devicePreset(preset)) }
            if p.count > 5 { e.append(.dualConnect(p[5] == 1)) }
            if p.count > 6 { e.append(.gameMode(p[6] == 1)) }
            if p.count > 7 { e.append(.highQuality(p[7] == 1)) }
            if p.count > 19, (0...15).contains(p[19]) { e.append(.promptVolume(Int(p[19]))) }
            if p.count > 20 { e.append(.spatialAudio(p[20] == 1)) }
            return e
        case .noiseControl: return [.noise(NoiseControl(rawValue: first))]
        case .equalizer: return DevicePreset(rawValue: first).map { [.devicePreset($0)] } ?? []
        case .dualConnect: return [.dualConnect(first == 1)]
        case .gameMode: return [.gameMode(first == 1)]
        case .highQuality: return [.highQuality(first == 1)]
        case .spatialAudio: return [.spatialAudio(first == 1)]
        case .promptVolume: return [.promptVolume(Int(first))]
        default: return []
        }
    }

    static func versionString(_ p: [UInt8]) -> String {
        if p.count >= 3, p[0...2].contains(where: { $0 != 0 }) { return "\(p[0]).\(p[1]).\(p[2])" }
        if p.count >= 6, p[3...5].contains(where: { $0 != 0 }) { return "\(p[3]).\(p[4]).\(p[5])" }
        let s = String(decoding: p, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
        return s.isEmpty ? "?" : s
    }
}
