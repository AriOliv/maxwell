import CoreAudio
import Foundation
import MaxwellCore

// Minimal test runner: `swift run MaxwellSelfTest`. Works with only the Command Line Tools.
var failures = 0
func check(_ ok: Bool, _ what: String, file: String = #file, line: Int = #line) {
    if ok { print("  ✓ \(what)") } else { failures += 1; print("  ✗ \(what)  (\(file.split(separator: "/").last!):\(line))") }
}
func near(_ a: Double, _ b: Double, _ tol: Double = 0.05) -> Bool { abs(a - b) <= tol }
func hex(_ b: [UInt8]) -> String { b.map { String(format: "%02X", $0) }.joined(separator: " ") }

print("Protocol")
check(CRC16.modbus(Array("123456789".utf8)) == 0x4B37, "CRC-16/MODBUS check value")
let state = UgreenPacket.getState()
check(Array(state.prefix(6)) == [0xAA, 0xBB, 0xCC, 0x04, 0x01, 0x00], "state request header/body: \(hex(state))")
let crc = CRC16.modbus([0x04, 0x01, 0x00])
check(state[6] == UInt8(crc & 0xFF) && state[7] == UInt8(crc >> 8), "CRC is little-endian")
check(UgreenPacket.setNoise(NoiseControl(mode: .cancelling, depth: .deep))[5] == 0xA1, "deep ANC = 0xA1")
check(UgreenPacket.setNoise(NoiseControl(mode: .transparency, depth: .medium))[5] == 0xB2, "transparency keeps depth nibble")
check(UgreenPacket.setNoise(NoiseControl(mode: .off, depth: .adaptive))[5] == 0xD0, "off = 0xD0")
check(NoiseControl(rawValue: 0xC1) == NoiseControl(mode: .cancelling, depth: .light), "decode light ANC")
check(NoiseControl(rawValue: 0x02).mode == .transparency, "decode bare transparency")

func response(_ cmd: UInt8, _ payload: [UInt8]) -> [UInt8] {
    let body = [cmd, 1, UInt8(payload.count)] + payload
    let c = CRC16.modbus(body)
    return [0xDD, 0xEE, 0xFF] + body + [UInt8(c & 0xFF), UInt8(c >> 8)]
}
var parser = UgreenFrameParser()
var payload = [UInt8](repeating: 0, count: 21)
payload[0] = 77; payload[1] = 0xFF; payload[2] = 0xFF
payload[3] = 0xA1; payload[4] = 3; payload[5] = 1; payload[6] = 0; payload[7] = 1; payload[19] = 9; payload[20] = 1
let frame = response(4, payload)
// Split across two reads with garbage in front to exercise reassembly.
var events = parser.feed([0x00, 0x13] + Array(frame.prefix(7)))
check(events.isEmpty, "partial frame waits for more bytes")
events = parser.feed(Array(frame.dropFirst(7)) + [0x85, 0x86, 0x87, 0x00, 0x01, 64, 0, 0])
var s = DeviceState()
events.forEach { s.apply($0) }
check(s.noise == NoiseControl(mode: .cancelling, depth: .deep), "state: ANC deep")
check(s.devicePreset == .pop, "state: device preset pop")
check(s.highQuality == true && s.dualConnect == false && s.gameMode == false, "state: LDAC on forces multipoint/game off")
check(s.spatialAudio == true && s.promptVolume == 9, "state: spatial + prompt volume")
check(s.battery == 64, "hardware battery report after state frame")
check(parser.crcErrors == 0, "no CRC errors")
events = parser.feed(response(1, [2, 4, 0]))
check(events == [.firmware("2.4.0")], "firmware version")

print("DSP")
let fs = 48_000.0
let peak = BiquadCoefficients(band: EQBand(frequency: 1_000, gain: 6, q: 1), sampleRate: fs)
check(near(peak.magnitudeDB(at: 1_000, sampleRate: fs), 6), "peak +6 dB at center")
check(near(peak.magnitudeDB(at: 20, sampleRate: fs), 0, 0.1), "peak ~0 dB far away")
let ls = BiquadCoefficients(band: EQBand(type: .lowShelf, frequency: 100, gain: -4, q: 0.707), sampleRate: fs)
check(near(ls.magnitudeDB(at: 20, sampleRate: fs), -4, 0.3), "low shelf -4 dB at 20 Hz")
check(near(ls.magnitudeDB(at: 100, sampleRate: fs), -2, 0.1), "low shelf -2 dB at corner")
let hp = BiquadCoefficients(band: EQBand(type: .highPass, frequency: 100, q: 0.7071), sampleRate: fs)
check(near(hp.magnitudeDB(at: 100, sampleRate: fs), -3.01, 0.1), "high-pass -3 dB at corner")

let boost = EQPreset(name: "t", bands: [EQBand(frequency: 1_000, gain: 6, q: 1)])
check(near(boost.peakBoost(), 6, 0.1), "auto headroom finds +6 dB peak")
check(near(boost.totalGain(), -6, 0.1), "total gain pulls down by the boost")

// Render a 1 kHz sine through the processor and compare against the analytic response.
let proc = EQProcessor()
proc.configure(preset: EQPreset(name: "t", bands: [EQBand(frequency: 1_000, gain: -6, q: 1)]), sampleRate: fs, active: true)
let frames = 4_800
func runSine(_ f: Double, blocks: Int) -> Double {
    var inBuf = [Float](repeating: 0, count: frames * 2)
    var outBuf = [Float](repeating: 0, count: frames * 2)
    var phase = 0.0
    var rms = 0.0
    for b in 0..<blocks {
        for i in 0..<frames { let v = Float(0.5 * sin(phase)); phase += 2 * .pi * f / fs; inBuf[2 * i] = v; inBuf[2 * i + 1] = v }
        inBuf.withUnsafeMutableBytes { ip in
            outBuf.withUnsafeMutableBytes { op in
                var inList = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(ip.count), mData: ip.baseAddress))
                var outList = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(op.count), mData: op.baseAddress))
                proc.render(input: &inList, output: &outList)
            }
        }
        if b == blocks - 1 { rms = sqrt(outBuf.enumerated().filter { $0.offset % 2 == 0 }.map { Double($0.element * $0.element) }.reduce(0, +) / Double(frames)) }
    }
    return 20 * log10(rms / (0.5 / sqrt(2)))
}
let measured = runSine(1_000, blocks: 10)
check(near(measured, -6, 0.2), String(format: "rendered 1 kHz sine at %.2f dB (expected -6)", measured))
proc.configure(preset: nil, sampleRate: fs, active: false)
check(near(runSine(1_000, blocks: 5), 0, 0.1), "bypass crossfades to unity")

print("AutoEQ text")
let apo = """
Preamp: -6.4 dB
Filter 1: ON LSC Fc 105 Hz Gain 5.5 dB Q 0.70
Filter 2: ON PK Fc 3100 Hz Gain -2.1 dB Q 1.41
Filter 3: OFF PK Fc 8000 Hz Gain 3 dB Q 2
Filter 4: ON HSC Fc 10000 Hz Gain -1.0 dB Q 0.70
"""
if let p = try? ParametricEQText.parse(apo, name: "x") {
    check(p.bands.count == 4 && p.bands[0].type == .lowShelf && !p.bands[2].isEnabled, "parses filters, types, ON/OFF")
    check(near(p.totalGain(), -6.4, 0.05), "preamp round-trips through auto headroom")
    let again = try? ParametricEQText.parse(ParametricEQText.export(p), name: "y")
    check(again?.bands.count == 4 && near(again!.bands[1].gain, -2.1), "export → parse round trip")
} else {
    check(false, "parse AutoEQ text")
}
check((try? ParametricEQText.parse("hello", name: "z")) == nil, "rejects text without filters")

print(failures == 0 ? "\nAll checks passed." : "\n\(failures) check(s) FAILED.")
exit(failures == 0 ? 0 : 1)
