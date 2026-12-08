import Foundation

// MARK: - Model

public enum FilterType: String, Codable, CaseIterable, Sendable {
    case peak, lowShelf, highShelf, lowPass, highPass

    public var displayName: String {
        switch self {
        case .peak: "Peak"
        case .lowShelf: "Low shelf"
        case .highShelf: "High shelf"
        case .lowPass: "Low-pass"
        case .highPass: "High-pass"
        }
    }

    /// Whether the gain parameter means anything for this filter.
    public var hasGain: Bool { self == .peak || self == .lowShelf || self == .highShelf }
}

public struct EQBand: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var type: FilterType
    public var frequency: Double   // Hz
    public var gain: Double        // dB
    public var q: Double
    public var isEnabled: Bool

    public init(id: UUID = UUID(), type: FilterType = .peak, frequency: Double, gain: Double = 0, q: Double = 1.0, isEnabled: Bool = true) {
        self.id = id
        self.type = type
        self.frequency = frequency
        self.gain = gain
        self.q = q
        self.isEnabled = isEnabled
    }

    public static let frequencyRange: ClosedRange<Double> = 20...20_000
    public static let gainRange: ClosedRange<Double> = -15...15
    public static let qRange: ClosedRange<Double> = 0.1...10

    public func clamped() -> EQBand {
        var b = self
        b.frequency = min(max(frequency, Self.frequencyRange.lowerBound), Self.frequencyRange.upperBound)
        b.gain = min(max(gain, Self.gainRange.lowerBound), Self.gainRange.upperBound)
        b.q = min(max(q, Self.qRange.lowerBound), Self.qRange.upperBound)
        return b
    }
}

public struct EQPreset: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var bands: [EQBand]
    /// Extra user gain in dB, applied on top of the automatic headroom.
    public var preamp: Double
    public var isBuiltIn: Bool
    public var note: String?

    public init(id: UUID = UUID(), name: String, bands: [EQBand], preamp: Double = 0, isBuiltIn: Bool = false, note: String? = nil) {
        self.id = id
        self.name = name
        self.bands = bands
        self.preamp = preamp
        self.isBuiltIn = isBuiltIn
        self.note = note
    }

    public static let maxBands = 16

    /// Response of the bands alone (no preamp) in dB.
    public func bandResponse(at frequency: Double, sampleRate: Double = 48_000) -> Double {
        bands.lazy.filter(\.isEnabled).reduce(0) {
            $0 + BiquadCoefficients(band: $1, sampleRate: sampleRate).magnitudeDB(at: frequency, sampleRate: sampleRate)
        }
    }

    /// Highest boost of the curve; used to pull the signal down so boosts never clip.
    public func peakBoost(sampleRate: Double = 48_000) -> Double {
        var peak = 0.0
        for f in Self.logFrequencies(count: 256) {
            peak = max(peak, bandResponse(at: f, sampleRate: sampleRate))
        }
        return peak
    }

    /// Automatic headroom + user preamp, in dB.
    public func totalGain(sampleRate: Double = 48_000) -> Double {
        -peakBoost(sampleRate: sampleRate) + preamp
    }

    public static func logFrequencies(count: Int, from lo: Double = 20, to hi: Double = 20_000) -> [Double] {
        (0..<count).map { lo * pow(hi / lo, Double($0) / Double(count - 1)) }
    }
}

// MARK: - Built-in presets

public extension EQPreset {
    static let flatID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!

    static let builtIns: [EQPreset] = [
        EQPreset(id: flatID, name: "Flat", bands: [], isBuiltIn: true,
                 note: "No processing. The headphones' own sound."),
        EQPreset(id: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!, name: "Clarity", bands: [
            EQBand(type: .lowShelf, frequency: 105, gain: -3.0, q: 0.7),
            EQBand(frequency: 250, gain: -1.5, q: 1.0),
            EQBand(frequency: 3_000, gain: 2.0, q: 1.0),
            EQBand(type: .highShelf, frequency: 8_000, gain: 2.0, q: 0.7),
        ], isBuiltIn: true, note: "Less boom, more detail. A starting point by ear, not a measured correction."),
        EQPreset(id: UUID(uuidString: "00000000-0000-0000-0000-000000000003")!, name: "Bass Boost", bands: [
            EQBand(type: .lowShelf, frequency: 90, gain: 5.0, q: 0.7),
            EQBand(frequency: 400, gain: -1.0, q: 1.0),
        ], isBuiltIn: true, note: "Deeper sub-bass without muddying the mids."),
        EQPreset(id: UUID(uuidString: "00000000-0000-0000-0000-000000000004")!, name: "Vocal", bands: [
            EQBand(type: .lowShelf, frequency: 120, gain: -2.0, q: 0.7),
            EQBand(frequency: 2_500, gain: 3.0, q: 0.9),
            EQBand(frequency: 5_000, gain: 1.5, q: 1.5),
        ], isBuiltIn: true, note: "Brings voices forward: podcasts, calls, video."),
        EQPreset(id: UUID(uuidString: "00000000-0000-0000-0000-000000000005")!, name: "Late Night", bands: [
            EQBand(type: .lowShelf, frequency: 80, gain: 4.0, q: 0.7),
            EQBand(type: .highShelf, frequency: 10_000, gain: 3.0, q: 0.7),
        ], isBuiltIn: true, note: "Loudness contour: fuller sound at low volume."),
        EQPreset(id: UUID(uuidString: "00000000-0000-0000-0000-000000000006")!, name: "Treble Soften", bands: [
            EQBand(frequency: 6_500, gain: -3.0, q: 2.0),
            EQBand(type: .highShelf, frequency: 10_000, gain: -2.0, q: 0.7),
        ], isBuiltIn: true, note: "Tames sibilance and fatigue on long sessions."),
    ]

    /// A 10-band graphic layout to start custom editing from.
    static func tenBand(name: String = "Custom") -> EQPreset {
        let freqs: [Double] = [32, 64, 125, 250, 500, 1_000, 2_000, 4_000, 8_000, 16_000]
        return EQPreset(name: name, bands: freqs.map { EQBand(frequency: $0, gain: 0, q: 1.41) })
    }
}

// MARK: - Biquad design (RBJ Audio EQ Cookbook)

public struct BiquadCoefficients: Equatable, Sendable {
    public var b0, b1, b2, a1, a2: Double

    public static let identity = BiquadCoefficients(b0: 1, b1: 0, b2: 0, a1: 0, a2: 0)

    public init(b0: Double, b1: Double, b2: Double, a1: Double, a2: Double) {
        self.b0 = b0; self.b1 = b1; self.b2 = b2; self.a1 = a1; self.a2 = a2
    }

    public init(band: EQBand, sampleRate fs: Double) {
        let f = min(max(band.frequency, 10), fs * 0.49)
        let q = max(band.q, 0.05)
        let w0 = 2 * Double.pi * f / fs
        let cosw = cos(w0), sinw = sin(w0)
        let alpha = sinw / (2 * q)
        let A = pow(10, band.gain / 40)
        let sqA2a = 2 * sqrt(A) * alpha
        var b0 = 1.0, b1 = 0.0, b2 = 0.0, a0 = 1.0, a1 = 0.0, a2 = 0.0
        switch band.type {
        case .peak:
            b0 = 1 + alpha * A; b1 = -2 * cosw; b2 = 1 - alpha * A
            a0 = 1 + alpha / A; a1 = -2 * cosw; a2 = 1 - alpha / A
        case .lowShelf:
            b0 = A * ((A + 1) - (A - 1) * cosw + sqA2a)
            b1 = 2 * A * ((A - 1) - (A + 1) * cosw)
            b2 = A * ((A + 1) - (A - 1) * cosw - sqA2a)
            a0 = (A + 1) + (A - 1) * cosw + sqA2a
            a1 = -2 * ((A - 1) + (A + 1) * cosw)
            a2 = (A + 1) + (A - 1) * cosw - sqA2a
        case .highShelf:
            b0 = A * ((A + 1) + (A - 1) * cosw + sqA2a)
            b1 = -2 * A * ((A - 1) + (A + 1) * cosw)
            b2 = A * ((A + 1) + (A - 1) * cosw - sqA2a)
            a0 = (A + 1) - (A - 1) * cosw + sqA2a
            a1 = 2 * ((A - 1) - (A + 1) * cosw)
            a2 = (A + 1) - (A - 1) * cosw - sqA2a
        case .lowPass:
            b0 = (1 - cosw) / 2; b1 = 1 - cosw; b2 = (1 - cosw) / 2
            a0 = 1 + alpha; a1 = -2 * cosw; a2 = 1 - alpha
        case .highPass:
            b0 = (1 + cosw) / 2; b1 = -(1 + cosw); b2 = (1 + cosw) / 2
            a0 = 1 + alpha; a1 = -2 * cosw; a2 = 1 - alpha
        }
        self.init(b0: b0 / a0, b1: b1 / a0, b2: b2 / a0, a1: a1 / a0, a2: a2 / a0)
    }

    public func magnitudeDB(at frequency: Double, sampleRate fs: Double) -> Double {
        let w = 2 * Double.pi * frequency / fs
        let c1 = cos(w), s1 = sin(w), c2 = cos(2 * w), s2 = sin(2 * w)
        // H(e^jw) = (b0 + b1 e^-jw + b2 e^-2jw) / (1 + a1 e^-jw + a2 e^-2jw)
        let nr = b0 + b1 * c1 + b2 * c2, ni = -(b1 * s1 + b2 * s2)
        let dr = 1 + a1 * c1 + a2 * c2, di = -(a1 * s1 + a2 * s2)
        let mag2 = (nr * nr + ni * ni) / max(dr * dr + di * di, 1e-300)
        return 10 * log10(max(mag2, 1e-30))
    }
}

// MARK: - AutoEQ / Equalizer APO "ParametricEQ.txt"

public enum ParametricEQText {
    public enum ParseError: Error, LocalizedError {
        case noFilters
        public var errorDescription: String? { "No filters found. Expected AutoEQ / Equalizer APO \"Filter N: ON PK Fc … Hz Gain … dB Q …\" lines." }
    }

    /// Parses AutoEQ / Equalizer APO parametric text, e.g.
    /// `Preamp: -6.2 dB` and `Filter 1: ON PK Fc 105 Hz Gain 3.0 dB Q 0.70`.
    public static func parse(_ text: String, name: String) throws -> EQPreset {
        var preamp = 0.0
        var bands: [EQBand] = []
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#") || line.isEmpty { continue }
            let tokens = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            if line.lowercased().hasPrefix("preamp:"), tokens.count >= 2, let v = Double(tokens[1]) {
                preamp = v
                continue
            }
            guard line.lowercased().hasPrefix("filter"), let onIdx = tokens.firstIndex(where: { $0 == "ON" || $0 == "OFF" }),
                  onIdx + 1 < tokens.count else { continue }
            let enabled = tokens[onIdx] == "ON"
            let type: FilterType
            switch tokens[onIdx + 1].uppercased() {
            case "PK", "PEQ", "MODAL": type = .peak
            case "LS", "LSC", "LSQ": type = .lowShelf
            case "HS", "HSC", "HSQ": type = .highShelf
            case "LP", "LPQ": type = .lowPass
            case "HP", "HPQ": type = .highPass
            default: continue
            }
            func value(after key: String) -> Double? {
                guard let i = tokens.firstIndex(where: { $0.caseInsensitiveCompare(key) == .orderedSame }), i + 1 < tokens.count else { return nil }
                return Double(tokens[i + 1])
            }
            guard let fc = value(after: "Fc") else { continue }
            let gain = value(after: "Gain") ?? 0
            let q = value(after: "Q") ?? ((type == .lowShelf || type == .highShelf) ? 0.71 : 0.71)
            bands.append(EQBand(type: type, frequency: fc, gain: gain, q: q, isEnabled: enabled).clamped())
        }
        guard !bands.isEmpty else { throw ParseError.noFilters }
        var preset = EQPreset(name: name, bands: Array(bands.prefix(EQPreset.maxBands)))
        // Our engine adds automatic headroom, so convert APO's explicit preamp into a relative trim.
        preset.preamp = preamp + preset.peakBoost()
        if abs(preset.preamp) < 0.05 { preset.preamp = 0 }
        return preset
    }

    public static func export(_ preset: EQPreset) -> String {
        var lines = [String(format: "Preamp: %.1f dB", preset.totalGain())]
        for (i, b) in preset.bands.enumerated() {
            let code: String = switch b.type {
            case .peak: "PK"
            case .lowShelf: "LSC"
            case .highShelf: "HSC"
            case .lowPass: "LPQ"
            case .highPass: "HPQ"
            }
            lines.append(String(format: "Filter %d: %@ %@ Fc %.0f Hz Gain %.1f dB Q %.2f",
                                i + 1, b.isEnabled ? "ON" : "OFF", code, b.frequency, b.gain, b.q))
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
