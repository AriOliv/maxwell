import Foundation

/// Where a virtual speaker sits around the listener's head.
/// Azimuth: degrees, 0 = straight ahead, +90 = right, ±180 = behind.
/// Distance: metres. Elevation: degrees, + = above ear level.
public struct SpeakerPosition: Codable, Equatable, Sendable {
    public var azimuth: Double
    public var distance: Double
    public var elevation: Double

    public init(azimuth: Double, distance: Double, elevation: Double = 0) {
        self.azimuth = azimuth
        self.distance = distance
        self.elevation = elevation
    }

    public static let distanceRange: ClosedRange<Double> = 0.3...5
    public static let elevationRange: ClosedRange<Double> = -40...60

    public func clamped() -> SpeakerPosition {
        var p = self
        var a = azimuth.truncatingRemainder(dividingBy: 360)
        if a > 180 { a -= 360 }
        if a < -180 { a += 360 }
        p.azimuth = a
        p.distance = min(max(distance, Self.distanceRange.lowerBound), Self.distanceRange.upperBound)
        p.elevation = min(max(elevation, Self.elevationRange.lowerBound), Self.elevationRange.upperBound)
        return p
    }

    /// Top-down position in metres: x to the right, y forward.
    public var point: (x: Double, y: Double) {
        let r = azimuth * .pi / 180
        return (distance * sin(r), distance * cos(r))
    }

    public init(x: Double, y: Double, elevation: Double = 0) {
        let d = hypot(x, y)
        self.init(azimuth: atan2(x, y) * 180 / .pi, distance: d, elevation: elevation)
    }
}

/// Virtual speaker layout for the left and right channels.
public struct SoundStage: Codable, Equatable, Sendable {
    public var isEnabled: Bool
    public var left: SpeakerPosition
    public var right: SpeakerPosition
    /// Room reflections, 0–100 (% wet).
    public var room: Double
    /// Name of the preset this layout came from, nil once edited.
    public var presetName: String?

    public init(isEnabled: Bool = false, left: SpeakerPosition, right: SpeakerPosition, room: Double, presetName: String? = nil) {
        self.isEnabled = isEnabled
        self.left = left
        self.right = right
        self.room = room
        self.presetName = presetName
    }

    public static let `default` = SoundStage.presets[0].stage

    public struct Preset: Identifiable, Sendable {
        public let name: String
        public let note: String
        public let stage: SoundStage
        public var id: String { name }
    }

    public static let presets: [Preset] = [
        Preset(name: "Speakers", note: "Two speakers in front of you, like a desk setup.",
               stage: SoundStage(left: .init(azimuth: -30, distance: 1.2), right: .init(azimuth: 30, distance: 1.2), room: 18, presetName: "Speakers")),
        Preset(name: "Wide", note: "A wider, more open stereo image.",
               stage: SoundStage(left: .init(azimuth: -65, distance: 1.5), right: .init(azimuth: 65, distance: 1.5), room: 22, presetName: "Wide")),
        Preset(name: "Front Row", note: "Close and in front, dry and detailed.",
               stage: SoundStage(left: .init(azimuth: -22, distance: 0.8), right: .init(azimuth: 22, distance: 0.8), room: 8, presetName: "Front Row")),
        Preset(name: "Hall", note: "Far away in a big room.",
               stage: SoundStage(left: .init(azimuth: -35, distance: 3.5, elevation: 10), right: .init(azimuth: 35, distance: 3.5, elevation: 10), room: 55, presetName: "Hall")),
        Preset(name: "Behind", note: "Speakers behind you.",
               stage: SoundStage(left: .init(azimuth: -150, distance: 1.5), right: .init(azimuth: 150, distance: 1.5), room: 20, presetName: "Behind")),
    ]
}
