import AppKit
import Combine
import MaxwellCore
import SwiftUI

/// A Dynamic Island–style panel that grows out of the MacBook notch (or a pill under the menu bar
/// on screens without one) for short, glanceable headphone events.
@MainActor
final class NotchHUD: ObservableObject {
    struct Message: Equatable {
        var icon: String
        var title: String
        var subtitle: String?
        var tint: Color = .white
        var battery: Int?
    }

    @Published private(set) var message: Message?
    @Published private(set) var expanded = false
    @Published var hovering = false { didSet { hovering ? collapseWork?.cancel() : scheduleCollapse(after: 1.2) } }
    @Published private(set) var notchSize = CGSize(width: 200, height: 32)
    @Published private(set) var hasNotch = true

    private var panel: NSPanel?
    private var collapseWork: DispatchWorkItem?
    private var hideWork: DispatchWorkItem?
    private var bag: Set<AnyCancellable> = []
    private weak var model: AppModel?
    private var lastConnection: HeadphoneLink.Connection?
    private var warnedBattery: Set<Int> = []

    static let panelSize = CGSize(width: 460, height: 150)

    // MARK: Wiring

    func attach(to model: AppModel) {
        self.model = model
        let link = model.headphones
        link.$connection
            .removeDuplicates()
            .sink { [weak self] c in self?.connectionChanged(c) }
            .store(in: &bag)
        link.reports
            .receive(on: DispatchQueue.main)
            .sink { [weak self] e in self?.report(e) }
            .store(in: &bag)
        link.$state
            .compactMap(\.battery)
            .removeDuplicates()
            .sink { [weak self] b in self?.batteryChanged(b) }
            .store(in: &bag)
    }

    private var enabled: Bool { model?.showsNotchHUD ?? false }

    private func connectionChanged(_ c: HeadphoneLink.Connection) {
        defer { lastConnection = c }
        guard let model, lastConnection != nil else { return }   // skip the launch state
        switch c {
        case .connected where lastConnection != .connected:
            warnedBattery = []
            // Wait a moment for the first state frame (battery, noise mode).
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
                let s = model.headphones.state
                self?.show(Message(icon: "headphones", title: model.headphones.deviceName,
                                   subtitle: [String(localized: "Connected"), s.noise.map(Self.noiseTitle)].compactMap { $0 }.joined(separator: " · "),
                                   battery: s.battery))
            }
        case .disconnected where lastConnection == .connected:
            show(Message(icon: "headphones", title: model.headphones.deviceName, subtitle: String(localized: "Disconnected"), tint: .secondary))
        default:
            break
        }
    }

    private func report(_ e: UgreenEvent) {
        switch e {
        case .noise(let n):
            show(Message(icon: Self.noiseIcon(n), title: Self.noiseTitle(n),
                         subtitle: n.mode == .cancelling ? Self.depthTitle(n.depth) : nil, tint: n.mode == .off ? .white : .accentColor))
        case .gameMode(let on):
            show(Message(icon: "gamecontroller.fill", title: String(localized: "Low-latency game mode"), subtitle: on ? String(localized: "On") : String(localized: "Off")))
        case .spatialAudio(let on):
            show(Message(icon: "dot.radiowaves.left.and.right", title: String(localized: "Spatial audio"), subtitle: on ? String(localized: "On") : String(localized: "Off")))
        case .dualConnect(let on):
            show(Message(icon: "laptopcomputer.and.iphone", title: String(localized: "Multipoint (two devices)"), subtitle: on ? String(localized: "On") : String(localized: "Off")))
        case .devicePreset(let p):
            show(Message(icon: "slider.horizontal.3", title: String(localized: "Built-in sound"), subtitle: Bundle.main.localizedString(forKey: p.displayName, value: p.displayName, table: nil)))
        default:
            break
        }
    }

    private func batteryChanged(_ level: Int) {
        guard let model, model.headphones.connection == .connected else { return }
        for threshold in [20, 10] where level <= threshold && !warnedBattery.contains(threshold) {
            warnedBattery.insert(threshold)
            show(Message(icon: "battery.25percent", title: String(localized: "Low battery"), subtitle: model.headphones.deviceName, tint: .red, battery: level))
            return
        }
    }

    static func noiseTitle(_ n: NoiseControl) -> String {
        switch n.mode {
        case .off: String(localized: "Noise control off")
        case .transparency: String(localized: "Transparency")
        case .cancelling: String(localized: "Noise cancelling")
        }
    }

    static func depthTitle(_ d: AncDepth) -> String {
        switch d {
        case .adaptive: String(localized: "Adaptive")
        case .light: String(localized: "Light")
        case .medium: String(localized: "Medium")
        case .deep: String(localized: "Deep")
        }
    }

    static func noiseIcon(_ n: NoiseControl) -> String {
        switch n.mode {
        case .off: "circle.slash"
        case .transparency: "ear"
        case .cancelling: "waveform.path.badge.minus"
        }
    }

    /// Screenshot mode: static expanded state, no panel.
    func loadDemo(hovering: Bool) {
        hasNotch = true
        notchSize = CGSize(width: 190, height: 32)
        message = Message(icon: "waveform.path.badge.minus", title: String(localized: "Noise cancelling"), subtitle: String(localized: "Adaptive"),
                          tint: .accentColor, battery: 82)
        expanded = true
        self.hovering = hovering
        collapseWork?.cancel()
    }

    // MARK: Showing

    func preview() {
        guard let model else { return }
        let s = model.headphones.state
        show(Message(icon: "headphones", title: model.headphones.deviceName,
                     subtitle: s.noise.map(Self.noiseTitle) ?? String(localized: "Connected"), battery: s.battery), force: true)
    }

    func show(_ m: Message, force: Bool = false) {
        guard enabled || force else { return }
        ensurePanel()
        hideWork?.cancel()
        message = m
        panel?.ignoresMouseEvents = false
        panel?.orderFrontRegardless()
        withAnimation(Self.animation(expand: true)) { expanded = true }
        scheduleCollapse(after: 2.6)
    }

    private func scheduleCollapse(after delay: TimeInterval) {
        collapseWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.hovering else { return }
            withAnimation(Self.animation(expand: false)) { self.expanded = false }
            let hide = DispatchWorkItem { [weak self] in
                guard let self, !self.expanded else { return }
                self.panel?.ignoresMouseEvents = true
                self.panel?.orderOut(nil)
            }
            self.hideWork = hide
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: hide)
        }
        collapseWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    static func animation(expand: Bool) -> Animation {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { return .easeInOut(duration: 0.2) }
        return expand ? .spring(response: 0.42, dampingFraction: 0.74) : .spring(response: 0.35, dampingFraction: 0.9)
    }

    private func ensurePanel() {
        let screen = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.main ?? NSScreen.screens[0]
        hasNotch = screen.safeAreaInsets.top > 0
        if hasNotch, let l = screen.auxiliaryTopLeftArea, let r = screen.auxiliaryTopRightArea {
            notchSize = CGSize(width: screen.frame.width - l.width - r.width, height: screen.safeAreaInsets.top)
        } else {
            notchSize = CGSize(width: 0, height: 0)
        }
        let size = Self.panelSize
        let top = hasNotch ? screen.frame.maxY : screen.visibleFrame.maxY - 6
        let frame = NSRect(x: screen.frame.midX - size.width / 2, y: top - size.height, width: size.width, height: size.height)
        if let panel {
            panel.setFrame(frame, display: false)
            return
        }
        let p = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        p.isMovable = false
        p.hidesOnDeactivate = false
        p.becomesKeyOnlyIfNeeded = true
        if let model {
            p.contentView = NSHostingView(rootView: NotchHUDView(hud: self).environmentObject(model))
        }
        panel = p
    }
}

// MARK: - View

struct NotchHUDView: View {
    @ObservedObject var hud: NotchHUD
    @EnvironmentObject var model: AppModel

    var body: some View {
        let notch = hud.notchSize
        let collapsed = CGSize(width: max(notch.width, 120), height: max(notch.height, 8))
        let open = CGSize(width: hud.hovering ? 400 : 360, height: notch.height + (hud.hovering ? 106 : 58))
        let size = hud.expanded ? open : collapsed
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                NotchShape(bottomRadius: hud.expanded ? 22 : 10, topRadius: hud.hasNotch ? 8 : 0)
                    .fill(Color.black)
                    .shadow(color: .black.opacity(hud.expanded ? 0.35 : 0), radius: 12, y: 6)
                if hud.expanded, let m = hud.message {
                    content(m)
                        .padding(.top, notch.height + (hud.hasNotch ? 4 : 10))
                        .padding(.horizontal, 22)
                        .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .top)))
                }
            }
            .frame(width: size.width, height: size.height)
            .clipShape(NotchShape(bottomRadius: hud.expanded ? 22 : 10, topRadius: hud.hasNotch ? 8 : 0))
            .onHover { hud.hovering = $0 && hud.expanded }
            Spacer(minLength: 0)
        }
        .frame(width: NotchHUD.panelSize.width, height: NotchHUD.panelSize.height, alignment: .top)
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder
    private func content(_ m: NotchHUD.Message) -> some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: m.icon)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(m.tint)
                    .frame(width: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text(m.title).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                    if let sub = m.subtitle {
                        Text(sub).font(.system(size: 12)).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if let b = m.battery {
                    BatteryRing(level: b)
                }
            }
            if hud.hovering {
                QuickControls()
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }
}

/// Noise modes + EQ and stage toggles, shown when the pointer rests on the island.
private struct QuickControls: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        let link = model.headphones
        let noise = link.state.noise
        HStack(spacing: 8) {
            ForEach([(NoiseMode.off, "circle.slash"), (.transparency, "ear"), (.cancelling, "waveform.path.badge.minus")], id: \.0) { mode, icon in
                let selected = noise?.mode == mode
                Button {
                    link.setNoise(NoiseControl(mode: mode, depth: noise?.depth ?? .adaptive))
                } label: {
                    Image(systemName: icon).font(.system(size: 13, weight: .semibold))
                        .frame(width: 38, height: 28)
                        .background(Capsule().fill(selected ? Color.accentColor : Color.white.opacity(0.12)))
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .disabled(link.connection != .connected)
            }
            Spacer()
            pill("EQ", on: model.eqEnabled) { model.eqEnabled.toggle() }
            pill(String(localized: "Stage"), on: model.stage.isEnabled) { model.stage.isEnabled.toggle() }
        }
    }

    private func pill(_ title: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 11, weight: .bold))
                .padding(.horizontal, 10).frame(height: 28)
                .background(Capsule().fill(on ? Color.accentColor : Color.white.opacity(0.12)))
                .foregroundStyle(.white)
        }
        .buttonStyle(.plain)
    }
}

private struct BatteryRing: View {
    let level: Int
    var body: some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.15), lineWidth: 3)
            Circle().trim(from: 0, to: CGFloat(level) / 100)
                .stroke(level <= 15 ? Color.red : Color.green, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text("\(level)").font(.system(size: 10, weight: .bold).monospacedDigit()).foregroundStyle(.white)
        }
        .frame(width: 30, height: 30)
    }
}

/// Flat top that tucks under the notch's rounded shoulders; rounded bottom corners.
struct NotchShape: Shape {
    var bottomRadius: CGFloat
    var topRadius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(bottomRadius, topRadius) }
        set { bottomRadius = newValue.first; topRadius = newValue.second }
    }

    func path(in rect: CGRect) -> Path {
        var p = Path()
        let t = topRadius, b = min(bottomRadius, rect.height / 2, rect.width / 2)
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        // top-left shoulder curving inward
        p.addQuadCurve(to: CGPoint(x: rect.minX + t, y: rect.minY + t), control: CGPoint(x: rect.minX + t, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.minX + t, y: rect.maxY - b))
        p.addQuadCurve(to: CGPoint(x: rect.minX + t + b, y: rect.maxY), control: CGPoint(x: rect.minX + t, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.maxX - t - b, y: rect.maxY))
        p.addQuadCurve(to: CGPoint(x: rect.maxX - t, y: rect.maxY - b), control: CGPoint(x: rect.maxX - t, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.maxX - t, y: rect.minY + t))
        p.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY), control: CGPoint(x: rect.maxX - t, y: rect.minY))
        p.closeSubpath()
        return p
    }
}
