import MaxwellCore
import SwiftUI

/// Top-down map: your head in the middle, the left and right speakers around it. Drag them.
struct StageCanvas: View {
    let stage: SoundStage
    var interactive = true
    var mirrored = true
    var active = true
    var level: () -> Float = { 0 }
    var onChange: ((SpeakerPosition, SpeakerPosition) -> Void)? = nil

    @State private var dragging: Side?
    enum Side { case left, right }

    static let maxDistance = SpeakerPosition.distanceRange.upperBound

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            let center = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            let radius = side / 2 - (interactive ? 22 : 10)
            TimelineView(.animation(minimumInterval: 1 / 30, paused: !active)) { timeline in
                Canvas { ctx, _ in
                    drawRings(ctx, center, radius)
                    let t = timeline.date.timeIntervalSinceReferenceDate
                    for (pos, color) in [(stage.left, Color.accentColor), (stage.right, Color.orange)] {
                        drawSpeaker(ctx, pos, color, center, radius, time: t)
                    }
                    drawHead(ctx, center, radius)
                }
            }
            .contentShape(Rectangle())
            .gesture(interactive ? drag(center, radius) : nil)
            .overlay(alignment: .top) {
                if interactive {
                    Text("Front").font(.caption2.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 2)
                }
            }
            .overlay(alignment: .bottom) {
                if interactive {
                    Text("Behind").font(.caption2.weight(.semibold)).foregroundStyle(.secondary).padding(.bottom, 2)
                }
            }
        }
        .aspectRatio(1, contentMode: .fit)
    }

    // MARK: Geometry (sqrt scale gives the near field more room)

    private func point(_ p: SpeakerPosition, _ c: CGPoint, _ r: CGFloat) -> CGPoint {
        let t = CGFloat(sqrt(min(p.distance, Self.maxDistance) / Self.maxDistance))
        // The thumbnail keeps speakers clear of the head; the editor uses the exact (invertible) scale.
        let rr = interactive ? r * t : r * (0.42 + 0.58 * t)
        let a = p.azimuth * .pi / 180
        return CGPoint(x: c.x + rr * CGFloat(sin(a)), y: c.y - rr * CGFloat(cos(a)))
    }

    private func position(at pt: CGPoint, _ c: CGPoint, _ r: CGFloat, elevation: Double) -> SpeakerPosition {
        let dx = Double(pt.x - c.x), dy = Double(c.y - pt.y)
        let norm = min(hypot(dx, dy) / Double(r), 1)
        let distance = max(norm * norm * Self.maxDistance, SpeakerPosition.distanceRange.lowerBound)
        var az = atan2(dx, dy) * 180 / .pi
        if NSEvent.modifierFlags.contains(.shift) { az = (az / 15).rounded() * 15 }   // snap to 15°
        return SpeakerPosition(azimuth: az, distance: (distance * 10).rounded() / 10, elevation: elevation).clamped()
    }

    // MARK: Drawing

    private func drawRings(_ ctx: GraphicsContext, _ c: CGPoint, _ r: CGFloat) {
        for d in [0.5, 1.0, 2.0, 3.0, 5.0] {
            let rr = r * CGFloat(sqrt(d / Self.maxDistance))
            let rect = CGRect(x: c.x - rr, y: c.y - rr, width: 2 * rr, height: 2 * rr)
            ctx.stroke(Path(ellipseIn: rect), with: .color(.primary.opacity(d == 1 ? 0.16 : 0.08)),
                       style: StrokeStyle(lineWidth: 1, dash: d == 5 ? [] : [3, 4]))
            if interactive && d != 0.5 {
                ctx.draw(Text(d == 5 ? "5 m" : "\(Int(d)) m").font(.system(size: 9)).foregroundColor(.secondary),
                         at: CGPoint(x: c.x + rr * 0.72 + 12, y: c.y + rr * 0.72), anchor: .leading)
            }
        }
        var cross = Path()
        cross.move(to: CGPoint(x: c.x, y: c.y - r)); cross.addLine(to: CGPoint(x: c.x, y: c.y + r))
        cross.move(to: CGPoint(x: c.x - r, y: c.y)); cross.addLine(to: CGPoint(x: c.x + r, y: c.y))
        ctx.stroke(cross, with: .color(.primary.opacity(0.06)), lineWidth: 1)
    }

    private func drawHead(_ ctx: GraphicsContext, _ c: CGPoint, _ r: CGFloat) {
        let s = interactive ? max(r * 0.09, 9) : r * 0.16
        var nose = Path()
        nose.move(to: CGPoint(x: c.x - s * 0.35, y: c.y - s * 0.85))
        nose.addLine(to: CGPoint(x: c.x, y: c.y - s * 1.35))
        nose.addLine(to: CGPoint(x: c.x + s * 0.35, y: c.y - s * 0.85))
        ctx.fill(nose, with: .color(.primary.opacity(0.55)))
        for dx in [-1.0, 1.0] {
            let ear = CGRect(x: c.x + CGFloat(dx) * s - s * 0.22, y: c.y - s * 0.35, width: s * 0.44, height: s * 0.7)
            ctx.fill(Path(roundedRect: ear, cornerRadius: s * 0.2), with: .color(.primary.opacity(0.55)))
        }
        ctx.fill(Path(ellipseIn: CGRect(x: c.x - s, y: c.y - s, width: 2 * s, height: 2 * s)), with: .color(.primary.opacity(0.75)))
    }

    private func drawSpeaker(_ ctx: GraphicsContext, _ p: SpeakerPosition, _ color: Color, _ c: CGPoint, _ r: CGFloat, time: Double) {
        let pt = point(p, c, r)
        // Sound travelling to the head.
        var ray = Path(); ray.move(to: pt); ray.addLine(to: c)
        ctx.stroke(ray, with: .color(color.opacity(active ? 0.35 : 0.12)), style: StrokeStyle(lineWidth: 1.5, dash: [2, 5]))
        if active {
            let energy = CGFloat(min(max(level() * 2.5, 0.15), 1))
            for k in 0..<3 {
                let phase = (time * 0.9 + Double(k) / 3).truncatingRemainder(dividingBy: 1)
                let rr = CGFloat(10 + phase * 26) * (0.6 + energy * 0.6)
                ctx.stroke(Path(ellipseIn: CGRect(x: pt.x - rr, y: pt.y - rr, width: 2 * rr, height: 2 * rr)),
                           with: .color(color.opacity((1 - phase) * 0.35 * Double(energy))), lineWidth: 1.5)
            }
        }
        let size: CGFloat = interactive ? 15 : 5.5
        ctx.fill(Path(ellipseIn: CGRect(x: pt.x - size, y: pt.y - size, width: 2 * size, height: 2 * size)),
                 with: .color(color.opacity(active ? 1 : 0.5)))
        if interactive {
            ctx.stroke(Path(ellipseIn: CGRect(x: pt.x - size, y: pt.y - size, width: 2 * size, height: 2 * size)),
                       with: .color(.white.opacity(0.9)), lineWidth: 2)
            let label = color == .orange ? "R" : "L"
            ctx.draw(Text(label).font(.system(size: 12, weight: .bold)).foregroundColor(.white), at: pt)
        }
    }

    // MARK: Interaction

    private func drag(_ c: CGPoint, _ r: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { v in
                if dragging == nil {
                    let dl = hypot(v.startLocation.x - point(stage.left, c, r).x, v.startLocation.y - point(stage.left, c, r).y)
                    let dr = hypot(v.startLocation.x - point(stage.right, c, r).x, v.startLocation.y - point(stage.right, c, r).y)
                    guard min(dl, dr) < 28 else { return }
                    dragging = dl <= dr ? .left : .right
                }
                guard let side = dragging else { return }
                let moved = position(at: v.location, c, r, elevation: side == .left ? stage.left.elevation : stage.right.elevation)
                var mirror = moved
                mirror.azimuth = -moved.azimuth
                switch side {
                case .left: onChange?(moved, mirrored ? mirror : stage.right)
                case .right: onChange?(mirrored ? mirror : stage.left, moved)
                }
            }
            .onEnded { _ in dragging = nil }
    }
}

// MARK: - Full editor (main window tab)

struct SoundStageEditor: View {
    @EnvironmentObject var model: AppModel
    @AppStorage("stageMirrored") private var mirrored = true

    var stage: SoundStage { model.stage }
    var running: Bool { if case .running = model.engine.status { return true } else { return false } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Sound stage").font(.title2.weight(.semibold))
                    Text("Drag the speakers around your head. Shift snaps to 15°.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                CompareButton()
                Text("Stage").font(.callout.weight(.medium))
                Toggle("", isOn: Binding(get: { stage.isEnabled }, set: { v in model.stage.isEnabled = v }))
                    .toggleStyle(PillSwitchStyle()).labelsHidden()
            }

            HStack(alignment: .top, spacing: 20) {
                StageCanvas(stage: stage, mirrored: mirrored, active: stage.isEnabled && running && !model.comparing,
                            level: { [processor = model.engine.processor] in processor.meters[1] },
                            onChange: { l, r in model.editStage { $0.left = l; $0.right = r; $0.isEnabled = true } })
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(0.04)))
                    .frame(maxWidth: 460, maxHeight: 460)
                    .opacity(stage.isEnabled ? 1 : 0.55)

                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Presets").font(.subheadline.weight(.semibold))
                        FlowChips(items: SoundStage.presets.map { ($0.name, stage.presetName == $0.name && stage.isEnabled) }) { name in
                            if let p = SoundStage.presets.first(where: { $0.name == name }) { model.applyStagePreset(p) }
                        }
                        if let name = stage.presetName, let p = SoundStage.presets.first(where: { $0.name == name }) {
                            Text(LocalizedStringKey(p.note)).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    labeledSlider("Room", value: Binding(get: { stage.room }, set: { v in model.editStage { $0.room = v.rounded() } }),
                                  range: 0...80, text: "\(Int(stage.room))%")
                    labeledSlider("Height", value: Binding(get: { stage.left.elevation },
                                                           set: { v in model.editStage { $0.left.elevation = v.rounded(); $0.right.elevation = v.rounded() } }),
                                  range: SpeakerPosition.elevationRange, text: "\(Int(stage.left.elevation))°")
                    HStack {
                        Text("Mirror left and right").font(.callout)
                        Spacer()
                        Toggle("", isOn: $mirrored).toggleStyle(PillSwitchStyle()).labelsHidden()
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        readout("L", stage.left, .accentColor)
                        readout("R", stage.right, .orange)
                    }
                    if model.headphones.state.spatialAudio == true && stage.isEnabled {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("The headphones' own Spatial audio is on too, so the sound is processed twice.")
                                .font(.caption).fixedSize(horizontal: false, vertical: true)
                            Button("Turn off headphones' Spatial audio") { model.headphones.setSpatialAudio(false) }
                                .controlSize(.small)
                        }
                        .padding(8)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.15)))
                    }
                    if !model.engine.spatialAvailable {
                        Text("macOS's spatial mixer couldn't start on this device.").font(.caption).foregroundStyle(.red)
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: 300)
            }
            Text("Binaural rendering with Apple's spatial mixer. No head tracking: the stage turns with your head.")
                .font(.caption).foregroundStyle(.secondary)
            EngineStatusLine()
        }
        .padding(20)
    }

    private func labeledSlider(_ title: LocalizedStringKey, value: Binding<Double>, range: ClosedRange<Double>, text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.subheadline.weight(.semibold))
                Spacer()
                Text(text).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }
            Slider(value: value, in: range)
        }
    }

    private func readout(_ label: String, _ p: SpeakerPosition, _ color: Color) -> some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(label).font(.caption.weight(.bold))
            Text(Self.describe(p)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
    }

    static func describe(_ p: SpeakerPosition) -> String {
        let a = Int(abs(p.azimuth).rounded())
        let dir: String
        if a == 0 { dir = String(localized: "ahead") }
        else if a == 180 { dir = String(localized: "behind") }
        else { dir = p.azimuth > 0 ? String(localized: "\(a)° right") : String(localized: "\(a)° left") }
        return "\(dir) · " + String(format: "%.1f m", p.distance)
    }
}

/// Wrapping row of selectable chips.
struct FlowChips: View {
    let items: [(String, Bool)]
    let action: (String) -> Void
    var body: some View {
        FlowLayout(spacing: 6) {
            ForEach(items, id: \.0) { item in
                PresetChip(name: Bundle.main.localizedString(forKey: item.0, value: item.0, table: nil), selected: item.1) { action(item.0) }
            }
        }
    }
}

struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 300
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x + s.width > width, x > 0 { x = 0; y += rowH + spacing; rowH = 0 }
            x += s.width + spacing
            rowH = max(rowH, s.height)
        }
        return CGSize(width: width, height: y + rowH)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x + s.width > bounds.maxX, x > bounds.minX { x = bounds.minX; y += rowH + spacing; rowH = 0 }
            v.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
            x += s.width + spacing
            rowH = max(rowH, s.height)
        }
    }
}

// MARK: - Menu bar card

struct SoundStageCard: View {
    @EnvironmentObject var model: AppModel
    var openEditor: () -> Void
    var running: Bool { if case .running = model.engine.status { return true } else { return false } }

    var body: some View {
        Card {
            HStack {
                Text("Sound stage").font(.subheadline.weight(.semibold))
                Spacer()
                Toggle("", isOn: Binding(get: { model.stage.isEnabled }, set: { v in model.stage.isEnabled = v }))
                    .toggleStyle(PillSwitchStyle()).labelsHidden()
            }
            HStack(alignment: .center, spacing: 12) {
                StageCanvas(stage: model.stage, interactive: false, active: model.stage.isEnabled && running && !model.comparing,
                            level: { [processor = model.engine.processor] in processor.meters[1] })
                    .frame(width: 84, height: 84)
                    .onTapGesture(count: 2, perform: openEditor)
                FlowChips(items: SoundStage.presets.map { ($0.name, model.stage.presetName == $0.name && model.stage.isEnabled) }) { name in
                    if let p = SoundStage.presets.first(where: { $0.name == name }) { model.applyStagePreset(p) }
                }
            }
        }
    }
}
