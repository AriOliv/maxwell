import MaxwellCore
import SwiftUI

/// Frequency-response plot. Interactive mode: drag nodes, double-click to add a band.
struct CurveView: View {
    let preset: EQPreset
    var interactive = false
    var dimmed = false
    var compact = false
    @Binding var selectedBand: UUID?
    var onChange: ((EQBand) -> Void)? = nil
    var onAdd: ((EQBand) -> Void)? = nil

    @State private var dragging: UUID?

    static let minF = 20.0, maxF = 20_000.0
    var gainSpan: Double { compact ? 12 : 15 }

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let plot = PlotGeometry(size: size, gainSpan: gainSpan, inset: compact ? 0 : 28)
            ZStack(alignment: .topLeading) {
                Canvas { ctx, _ in
                    drawGrid(ctx, plot)
                    drawCurve(ctx, plot)
                    if interactive || !compact { drawNodes(ctx, plot) }
                }
                if interactive, let id = dragging ?? selectedBand, let band = preset.bands.first(where: { $0.id == id }) {
                    readout(band, plot)
                }
            }
            .contentShape(Rectangle())
            .gesture(interactive ? dragGesture(plot) : nil)
            .simultaneousGesture(interactive ? addGesture(plot) : nil)
        }
        .opacity(dimmed ? 0.45 : 1)
        .animation(.easeOut(duration: 0.18), value: dimmed)
    }

    // MARK: Drawing

    private func drawGrid(_ ctx: GraphicsContext, _ p: PlotGeometry) {
        let lineColor = Color.primary.opacity(0.08)
        for f in [20.0, 50, 100, 200, 500, 1_000, 2_000, 5_000, 10_000, 20_000] {
            let x = p.x(f)
            var path = Path(); path.move(to: CGPoint(x: x, y: p.rect.minY)); path.addLine(to: CGPoint(x: x, y: p.rect.maxY))
            ctx.stroke(path, with: .color(lineColor), lineWidth: 1)
            if !compact {
                ctx.draw(Text(Self.formatHz(f, short: true)).font(.system(size: 9)).foregroundColor(.secondary),
                         at: CGPoint(x: x, y: p.rect.maxY + 9), anchor: .center)
            }
        }
        let step = compact ? 6.0 : 5.0
        for g in stride(from: -gainSpan, through: gainSpan, by: step) {
            let y = p.y(g)
            var path = Path(); path.move(to: CGPoint(x: p.rect.minX, y: y)); path.addLine(to: CGPoint(x: p.rect.maxX, y: y))
            ctx.stroke(path, with: .color(g == 0 ? Color.primary.opacity(0.22) : lineColor), lineWidth: g == 0 ? 1 : 0.5)
            if !compact {
                ctx.draw(Text(g > 0 ? "+\(Int(g))" : "\(Int(g))").font(.system(size: 9)).foregroundColor(.secondary),
                         at: CGPoint(x: p.rect.minX - 6, y: y), anchor: .trailing)
            }
        }
    }

    private func curvePath(_ p: PlotGeometry, response: (Double) -> Double) -> Path {
        var path = Path()
        let steps = max(Int(p.rect.width / 2), 64)
        for i in 0...steps {
            let f = Self.minF * pow(Self.maxF / Self.minF, Double(i) / Double(steps))
            let pt = CGPoint(x: p.x(f), y: p.y(min(max(response(f), -gainSpan * 1.3), gainSpan * 1.3)))
            if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
        }
        return path
    }

    private func drawCurve(_ ctx: GraphicsContext, _ p: PlotGeometry) {
        let accent = Color.accentColor
        // Selected band's own contribution, faint.
        if interactive, let id = selectedBand, let band = preset.bands.first(where: { $0.id == id }), band.isEnabled {
            let c = BiquadCoefficients(band: band, sampleRate: 48_000)
            let single = curvePath(p) { c.magnitudeDB(at: $0, sampleRate: 48_000) }
            var area = single
            area.addLine(to: CGPoint(x: p.rect.maxX, y: p.y(0)))
            area.addLine(to: CGPoint(x: p.rect.minX, y: p.y(0)))
            area.closeSubpath()
            ctx.fill(area, with: .color(Color.orange.opacity(0.12)))
            ctx.stroke(single, with: .color(Color.orange.opacity(0.6)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
        }
        let total = curvePath(p) { preset.bandResponse(at: $0) }
        var fill = total
        fill.addLine(to: CGPoint(x: p.rect.maxX, y: p.y(0)))
        fill.addLine(to: CGPoint(x: p.rect.minX, y: p.y(0)))
        fill.closeSubpath()
        ctx.fill(fill, with: .linearGradient(Gradient(colors: [accent.opacity(0.28), accent.opacity(0.04)]),
                                             startPoint: CGPoint(x: 0, y: p.rect.minY), endPoint: CGPoint(x: 0, y: p.rect.maxY)))
        ctx.stroke(total, with: .color(accent), style: StrokeStyle(lineWidth: compact ? 1.6 : 2, lineCap: .round, lineJoin: .round))
    }

    private func nodeGain(_ band: EQBand) -> Double { band.type.hasGain ? band.gain : preset.bandResponse(at: band.frequency) }

    private func drawNodes(_ ctx: GraphicsContext, _ p: PlotGeometry) {
        for (i, band) in preset.bands.enumerated() {
            let center = CGPoint(x: p.x(band.frequency), y: p.y(min(max(nodeGain(band), -gainSpan), gainSpan)))
            let selected = band.id == selectedBand
            let r: CGFloat = selected ? 8 : 6.5
            let rect = CGRect(x: center.x - r, y: center.y - r, width: 2 * r, height: 2 * r)
            let color: Color = !band.isEnabled ? .gray : (selected ? .orange : .accentColor)
            ctx.fill(Path(ellipseIn: rect), with: .color(color.opacity(band.isEnabled ? 1 : 0.5)))
            ctx.stroke(Path(ellipseIn: rect), with: .color(.white.opacity(0.9)), lineWidth: 1.5)
            if !compact {
                ctx.draw(Text("\(i + 1)").font(.system(size: 8, weight: .bold)).foregroundColor(.white), at: center)
            }
        }
    }

    private func readout(_ band: EQBand, _ p: PlotGeometry) -> some View {
        let x = p.x(band.frequency)
        let y = p.y(min(max(nodeGain(band), -gainSpan), gainSpan))
        var text = Self.formatHz(band.frequency, short: false)
        if band.type.hasGain { text += String(format: "  %+.1f dB", band.gain) }
        text += String(format: "  Q %.2f", band.q)
        return Text(text)
            .font(.system(size: 10, weight: .medium).monospacedDigit())
            .padding(.horizontal, 6).padding(.vertical, 3)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 5))
            .fixedSize()
            .position(x: min(max(x, p.rect.minX + 70), p.rect.maxX - 70), y: max(y - 22, p.rect.minY + 8))
            .allowsHitTesting(false)
    }

    // MARK: Gestures

    private func dragGesture(_ p: PlotGeometry) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if dragging == nil {
                    let hit = preset.bands.min(by: {
                        distance(value.startLocation, $0, p) < distance(value.startLocation, $1, p)
                    })
                    if let hit, distance(value.startLocation, hit, p) < 16 {
                        dragging = hit.id
                        selectedBand = hit.id
                    } else {
                        return
                    }
                }
                guard let id = dragging, var band = preset.bands.first(where: { $0.id == id }) else { return }
                band.frequency = p.frequency(atX: value.location.x)
                if band.type.hasGain {
                    var g = p.gain(atY: value.location.y)
                    if NSEvent.modifierFlags.contains(.shift) { g = (g * 2).rounded() / 2 }   // snap 0.5 dB
                    band.gain = g
                }
                onChange?(band.clamped())
            }
            .onEnded { _ in dragging = nil }
    }

    private func addGesture(_ p: PlotGeometry) -> some Gesture {
        SpatialTapGesture(count: 2).onEnded { value in
            guard preset.bands.count < EQPreset.maxBands else { return }
            let band = EQBand(frequency: p.frequency(atX: value.location.x), gain: (p.gain(atY: value.location.y) * 2).rounded() / 2, q: 1.0).clamped()
            onAdd?(band)
            selectedBand = band.id
        }
    }

    private func distance(_ pt: CGPoint, _ band: EQBand, _ p: PlotGeometry) -> CGFloat {
        let c = CGPoint(x: p.x(band.frequency), y: p.y(min(max(nodeGain(band), -gainSpan), gainSpan)))
        return hypot(pt.x - c.x, pt.y - c.y)
    }

    static func formatHz(_ f: Double, short: Bool) -> String {
        if f >= 1_000 {
            let k = f / 1_000
            if short { return k == k.rounded() ? "\(Int(k))k" : String(format: "%.1fk", k) }
            return String(format: k >= 10 ? "%.1f kHz" : "%.2f kHz", k)
        }
        return short ? "\(Int(f))" : "\(Int(f.rounded())) Hz"
    }
}

struct PlotGeometry {
    let rect: CGRect
    let gainSpan: Double

    init(size: CGSize, gainSpan: Double, inset: CGFloat) {
        self.gainSpan = gainSpan
        rect = CGRect(x: inset, y: inset > 0 ? 8 : 2, width: size.width - inset - (inset > 0 ? 10 : 0),
                      height: size.height - (inset > 0 ? 8 + 20 : 4))
    }

    func x(_ f: Double) -> CGFloat {
        rect.minX + rect.width * CGFloat(log(f / CurveView.minF) / log(CurveView.maxF / CurveView.minF))
    }

    func y(_ g: Double) -> CGFloat { rect.midY - CGFloat(g / gainSpan) * rect.height / 2 }

    func frequency(atX x: CGFloat) -> Double {
        let t = Double(min(max((x - rect.minX) / rect.width, 0), 1))
        let f = CurveView.minF * pow(CurveView.maxF / CurveView.minF, t)
        // Round to a sensible resolution.
        let step: Double = f < 100 ? 1 : (f < 1_000 ? 5 : (f < 10_000 ? 50 : 100))
        return (f / step).rounded() * step
    }

    func gain(atY y: CGFloat) -> Double {
        let g = Double((rect.midY - y) / (rect.height / 2)) * gainSpan
        return (g * 10).rounded() / 10
    }
}
