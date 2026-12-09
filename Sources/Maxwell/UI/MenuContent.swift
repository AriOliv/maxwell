import MaxwellCore
import SwiftUI

struct MenuContent: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HeaderCard()
            NoiseCard()
            EqualizerCard(openEditor: openEditor)
            SoundStageCard(openEditor: { UserDefaults.standard.set("stage", forKey: "mainTab"); openEditor() })
            FeaturesCard()
            footer
        }
        .padding(12)
        .frame(width: 340)
    }

    private func openEditor() {
        AppDelegate.shared?.showMainWindow()
    }

    private var footer: some View {
        HStack {
            Button("Open Maxwell…", action: openEditor)
            Spacer()
            Menu {
                Toggle("Apply EQ to every output device", isOn: $model.appliesToAllDevices)
                Toggle("Show headphone events at the notch", isOn: $model.showsNotchHUD)
                Button("Preview notch") { AppDelegate.shared?.hud.preview() }
                Divider()
                Button("Reconnect headphones") { model.headphones.reconnect() }
                Button("Sound & Bluetooth settings…") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.BluetoothSettings")!)
                }
                Divider()
                Link("About Maxwell", destination: URL(string: "https://github.com/AriOliv/maxwell")!)
                Button("Quit Maxwell") { model.quit() }.keyboardShortcut("q")
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .buttonStyle(.borderless)
        .font(.callout)
        .padding(.horizontal, 4)
    }
}

// MARK: - Cards

struct Card<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 8) { content }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.045)))
    }
}

struct HeaderCard: View {
    @EnvironmentObject var model: AppModel
    var link: HeadphoneLink { model.headphones }
    /// Plugged in over USB-C and not reachable over Bluetooth.
    var onUSB: Bool { model.engine.connectedOverUSB && link.connection != .connected }
    var lit: Bool { link.connection == .connected || onUSB }

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(Color.accentColor.opacity(lit ? 0.16 : 0.07))
                Image(systemName: onUSB ? "cable.connector" : "headphones")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(lit ? Color.accentColor : .secondary)
            }
            .frame(width: 42, height: 42)
            VStack(alignment: .leading, spacing: 2) {
                Text(link.deviceName).font(.headline)
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .help(onUSB ? String(localized: "Over USB-C the headphones turn Bluetooth off, so their controls (noise, battery, settings) aren't reachable. EQ and sound stage still work. Unplug to get the controls back.") : "")
            Spacer()
            if onUSB {
                EmptyView()
            } else if let battery = link.state.battery, link.connection == .connected {
                BatteryBadge(level: battery)
            } else if link.connection == .blocked {
                Button("Fix") { link.takeOverChannel() }
                    .controlSize(.small)
                    .help("Reconnects the headphones (audio pauses ~3 s) so Maxwell can reach their controls.")
            } else if case .unavailable = link.connection {
                Button { link.reconnect() } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless)
                    .help("Try again")
            } else if link.connection == .connecting {
                ProgressView().controlSize(.small)
            }
        }
        .padding(.horizontal, 4)
    }

    private var subtitle: String {
        if onUSB { return String(localized: "Connected over USB-C · controls need Bluetooth") }
        switch link.connection {
        case .notPaired: return String(localized: "Not paired with this Mac")
        case .disconnected: return String(localized: "Not connected")
        case .connecting: return String(localized: "Connecting…")
        case .blocked: return String(localized: "macOS is holding the controls")
        case .unavailable: return String(localized: "Controls unavailable — tap to retry")
        case .connected:
            var parts = [String(localized: "Connected")]
            if link.state.highQuality == true { parts.append("LDAC") }
            if let fw = link.state.firmware { parts.append("FW \(fw)") }
            return parts.joined(separator: " · ")
        }
    }
}

struct BatteryBadge: View {
    let level: Int
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).foregroundStyle(level <= 15 ? .red : .primary)
            Text("\(level)%").font(.callout.monospacedDigit().weight(.medium))
        }
        .help("Battery")
    }
    private var symbol: String {
        switch level {
        case ..<13: "battery.0percent"
        case ..<38: "battery.25percent"
        case ..<63: "battery.50percent"
        case ..<88: "battery.75percent"
        default: "battery.100percent"
        }
    }
}

struct NoiseCard: View {
    @EnvironmentObject var model: AppModel
    var link: HeadphoneLink { model.headphones }
    var noise: NoiseControl { link.state.noise ?? NoiseControl(mode: .off) }
    var enabled: Bool { link.connection == .connected && link.state.noise != nil }

    var body: some View {
        Card {
            Text("Noise control").font(.subheadline.weight(.semibold))
            HStack(spacing: 8) {
                modeButton(.off, "Off", "circle.slash")
                modeButton(.transparency, "Transparency", "ear")
                modeButton(.cancelling, "Cancelling", "waveform.path.badge.minus")
            }
            if noise.mode == .cancelling {
                Picker("Strength", selection: Binding(
                    get: { noise.depth },
                    set: { link.setNoise(NoiseControl(mode: .cancelling, depth: $0)) }
                )) {
                    Text("Adaptive").tag(AncDepth.adaptive)
                    Text("Light").tag(AncDepth.light)
                    Text("Medium").tag(AncDepth.medium)
                    Text("Deep").tag(AncDepth.deep)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.5)
        .animation(.easeInOut(duration: 0.18), value: noise.mode)
    }

    private func modeButton(_ mode: NoiseMode, _ title: LocalizedStringKey, _ icon: String) -> some View {
        let selected = enabled && noise.mode == mode
        return Button {
            link.setNoise(NoiseControl(mode: mode, depth: noise.depth))
        } label: {
            VStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 17, weight: .medium)).frame(height: 20)
                Text(title).font(.caption2.weight(.medium)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 9)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(selected ? Color.accentColor : Color.primary.opacity(0.06))
            )
            .foregroundStyle(selected ? Color.white : Color.primary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct EqualizerCard: View {
    @EnvironmentObject var model: AppModel
    var openEditor: () -> Void
    @State private var noSelection: UUID?

    var body: some View {
        Card {
            HStack {
                Text("Equalizer").font(.subheadline.weight(.semibold))
                Spacer()
                CompareButton()
                Toggle("", isOn: $model.eqEnabled).toggleStyle(PillSwitchStyle()).labelsHidden()
            }
            CurveView(preset: model.selectedPreset, dimmed: !model.eqEnabled || model.comparing, compact: true, selectedBand: $noSelection)
                .frame(height: 64)
                .onTapGesture(count: 2, perform: openEditor)
                .help("Double-click to edit")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(model.allPresets) { preset in
                        PresetChip(name: preset.displayName, selected: preset.id == model.selectedPresetID && model.eqEnabled) {
                            model.select(preset)
                        }
                    }
                    Button { model.newCustomPreset(); openEditor() } label: {
                        Image(systemName: "plus").font(.caption.weight(.semibold)).padding(.horizontal, 8).padding(.vertical, 5)
                            .background(Capsule().strokeBorder(Color.primary.opacity(0.15)))
                    }
                    .buttonStyle(.plain)
                    .help("New custom preset")
                }
                .padding(.vertical, 1)
                .padding(.trailing, 24)
            }
            .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.88),
                                         .init(color: .clear, location: 1)], startPoint: .leading, endPoint: .trailing))
            EngineStatusLine()
        }
    }
}

struct PresetChip: View {
    let name: String
    let selected: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(name)
                .font(.caption.weight(.medium))
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(Capsule().fill(selected ? Color.accentColor : Color.primary.opacity(0.07)))
                .foregroundStyle(selected ? Color.white : Color.primary)
        }
        .buttonStyle(.plain)
    }
}

/// Press and hold to hear the sound without EQ.
struct CompareButton: View {
    @EnvironmentObject var model: AppModel
    @State private var pressed = false
    var body: some View {
        Text("A/B")
            .font(.caption2.weight(.bold))
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(Capsule().fill(pressed ? Color.orange : Color.primary.opacity(0.08)))
            .foregroundStyle(pressed ? Color.white : Color.secondary)
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { _ in if !pressed { pressed = true; model.comparing = true } }
                .onEnded { _ in pressed = false; model.comparing = false })
            .help("Hold to hear without EQ")
            .opacity(model.eqEnabled ? 1 : 0)
    }
}

struct EngineStatusLine: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Circle().fill(color).frame(width: 6, height: 6)
                Text(text).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            if model.engine.looksBlocked {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Audio is playing but Maxwell receives silence. Allow it under System Audio Recording.")
                        .font(.caption).fixedSize(horizontal: false, vertical: true)
                    Button("Open Privacy Settings") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture")!)
                    }
                    .controlSize(.small)
                }
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.15)))
            }
        }
    }

    private var color: Color {
        switch model.engine.status {
        case .running: model.comparing ? .orange : .green
        case .failed: .red
        case .waitingForDevice: .yellow
        case .off: .gray
        }
    }

    private var text: String {
        switch model.engine.status {
        case .off: return String(localized: "EQ off")
        case .waitingForDevice: return String(localized: "Waiting for the headphones to be the sound output")
        case .failed(let message): return message
        case .running(_, let rate):
            let khz = String(format: "%.1f kHz", rate / 1_000)
            return model.comparing
                ? String(localized: "Comparing: EQ bypassed")
                : String(localized: "Active · \(model.selectedPreset.displayName) · \(khz)")
        }
    }
}

struct FeaturesCard: View {
    @EnvironmentObject var model: AppModel
    var link: HeadphoneLink { model.headphones }
    var connected: Bool { link.connection == .connected }

    var body: some View {
        Card {
            Text("Headphones").font(.subheadline.weight(.semibold))
            toggle("Hi-Res audio (LDAC)", "Best quality. Disables low latency and multipoint.", link.state.highQuality) { link.setHighQuality($0) }
            toggle("Low-latency game mode", nil, link.state.gameMode, disabled: link.state.highQuality == true) { link.setGameMode($0) }
            toggle("Spatial audio", nil, link.state.spatialAudio) { link.setSpatialAudio($0) }
            toggle("Multipoint (two devices)", nil, link.state.dualConnect, disabled: link.state.highQuality == true) { link.setDualConnect($0) }
            HStack {
                Text("Built-in sound").font(.callout)
                Spacer()
                Picker("", selection: Binding(
                    get: { link.state.devicePreset ?? .classic },
                    set: { link.setDevicePreset($0) }
                )) {
                    ForEach(DevicePreset.allCases) { Text(LocalizedStringKey($0.displayName)).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                .controlSize(.small)
            }
            .help("The headphones' own EQ. Maxwell's equalizer is applied on top of it.")
            HStack {
                Text("Voice prompts").font(.callout)
                Spacer()
                Picker("", selection: Binding(
                    get: { PromptLevel(volume: link.state.promptVolume) },
                    set: { link.setPromptVolume($0.volume) }
                )) {
                    ForEach(PromptLevel.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                .controlSize(.small)
            }
            .help("The voice that announces modes and battery on the headphones. Off silences it.")
        }
        .disabled(!connected)
        .opacity(connected ? 1 : 0.5)
    }

    private func toggle(_ title: LocalizedStringKey, _ hint: LocalizedStringKey?, _ value: Bool?, disabled: Bool = false,
                        set: @escaping (Bool) -> Void) -> some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.callout)
                if let hint { Text(hint).font(.caption2).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 12)
            Toggle("", isOn: Binding(get: { value ?? false }, set: set))
                .toggleStyle(PillSwitchStyle())
                .labelsHidden()
        }
        .opacity(disabled ? 0.45 : 1)
        .disabled(disabled)
    }
}

/// Voice prompt volume in four steps. The headphones take 0–15; 0 mutes them.
enum PromptLevel: CaseIterable {
    case off, low, medium, high
    init(volume: Int?) {
        switch volume ?? 9 {
        case 0: self = .off
        case 1...5: self = .low
        case 6...10: self = .medium
        default: self = .high
        }
    }
    var volume: Int { switch self { case .off: 0; case .low: 4; case .medium: 9; case .high: 15 } }
    var title: LocalizedStringKey { switch self { case .off: "Off"; case .low: "Low"; case .medium: "Medium"; case .high: "High" } }
}

/// Switch drawn in SwiftUI: always shows the accent color when on, even in inactive windows,
/// and matches the chips and buttons around it.
struct PillSwitchStyle: ToggleStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        let on = configuration.isOn
        return Capsule()
            .fill(on ? Color.accentColor : Color.primary.opacity(0.16))
            .frame(width: 34, height: 20)
            .overlay(alignment: on ? .trailing : .leading) {
                Circle().fill(.white).shadow(color: .black.opacity(0.2), radius: 1, y: 0.5).padding(2)
            }
            .animation(.spring(response: 0.25, dampingFraction: 0.8), value: on)
            .contentShape(Capsule())
            .onTapGesture { if isEnabled { configuration.isOn.toggle() } }
            .accessibilityAddTraits(.isButton)
            .accessibilityValue(on ? "on" : "off")
    }
}
