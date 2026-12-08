import AppKit
import Combine
import Foundation
import MaxwellCore

@MainActor
final class AppModel: ObservableObject {
    let headphones = HeadphoneLink()
    let engine = SystemEQEngine()

    @Published var userPresets: [EQPreset] = [] { didSet { persist() } }
    @Published var selectedPresetID: UUID = EQPreset.flatID { didSet { persist(); applyAudio() } }
    @Published var eqEnabled = true { didSet { persist(); applyAudio() } }
    /// Hold-to-compare: temporarily hear the unprocessed sound.
    @Published var comparing = false { didSet { applyAudio() } }
    @Published var stage = SoundStage.default { didSet { persist(); applyAudio() } }
    @Published var showsNotchHUD = true { didSet { persist() } }
    @Published var appliesToAllDevices = false {
        didSet { persist(); if !demo { engine.appliesToAllDevices = appliesToAllDevices } }
    }

    private let defaults = UserDefaults.standard
    private var loading = true
    private var bag: Set<AnyCancellable> = []

    /// Demo mode (screenshots): no Bluetooth, no audio, nothing saved.
    let demo: Bool

    init(demo: Bool = false) {
        self.demo = demo
        if let data = defaults.data(forKey: "userPresets"),
           let presets = try? JSONDecoder().decode([EQPreset].self, from: data) {
            userPresets = presets
        }
        if let raw = defaults.string(forKey: "selectedPreset"), let id = UUID(uuidString: raw),
           (EQPreset.builtIns + userPresets).contains(where: { $0.id == id }) {
            selectedPresetID = id
        } else {
            selectedPresetID = EQPreset.builtIns[1].id   // "Clarity" is a friendlier first run than Flat
        }
        if defaults.object(forKey: "eqEnabled") != nil { eqEnabled = defaults.bool(forKey: "eqEnabled") }
        appliesToAllDevices = defaults.bool(forKey: "appliesToAllDevices")
        if let data = defaults.data(forKey: "soundStage"), let saved = try? JSONDecoder().decode(SoundStage.self, from: data) {
            stage = saved
        }
        if defaults.object(forKey: "showsNotchHUD") != nil { showsNotchHUD = defaults.bool(forKey: "showsNotchHUD") }
        if !demo { engine.appliesToAllDevices = appliesToAllDevices }
        loading = false

        // Re-publish nested objects so views observing only the model stay fresh.
        headphones.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &bag)
        engine.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &bag)

        guard !demo else { return }
        DispatchQueue.main.async { [weak self] in
            self?.headphones.start()
            self?.applyAudio()
        }
    }

    // MARK: Presets

    var allPresets: [EQPreset] { EQPreset.builtIns + userPresets }

    var selectedPreset: EQPreset {
        allPresets.first(where: { $0.id == selectedPresetID }) ?? EQPreset.builtIns[0]
    }

    func select(_ preset: EQPreset) {
        selectedPresetID = preset.id
        if !eqEnabled { eqEnabled = true }
    }

    /// Edits the selected preset. Built-ins are never modified: the first edit makes a personal copy.
    func editSelected(_ change: (inout EQPreset) -> Void) {
        var preset = selectedPreset
        if preset.isBuiltIn {
            preset = EQPreset(name: uniqueName(preset.bands.isEmpty ? String(localized: "Custom") : String(localized: "\(preset.displayName) (custom)")),
                              bands: preset.bands, preamp: preset.preamp)
            change(&preset)
            userPresets.append(preset)
            selectedPresetID = preset.id
        } else if let i = userPresets.firstIndex(where: { $0.id == preset.id }) {
            change(&userPresets[i])
            applyAudio()
        }
    }

    func newCustomPreset() {
        let preset = EQPreset.tenBand(name: uniqueName(String(localized: "Custom")))
        userPresets.append(preset)
        select(preset)
    }

    func duplicate(_ preset: EQPreset) {
        let copy = EQPreset(name: uniqueName(String(localized: "\(preset.displayName) copy")), bands: preset.bands.map { var b = $0; b.id = UUID(); return b }, preamp: preset.preamp)
        userPresets.append(copy)
        select(copy)
    }

    func delete(_ preset: EQPreset) {
        guard !preset.isBuiltIn else { return }
        userPresets.removeAll { $0.id == preset.id }
        if selectedPresetID == preset.id { selectedPresetID = EQPreset.flatID }
    }

    func rename(_ preset: EQPreset, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, let i = userPresets.firstIndex(where: { $0.id == preset.id }) else { return }
        userPresets[i].name = trimmed
    }

    func importPreset(text: String, name: String) throws {
        let preset = try ParametricEQText.parse(text, name: uniqueName(name))
        userPresets.append(preset)
        select(preset)
    }

    private func uniqueName(_ base: String) -> String {
        let names = Set(allPresets.map(\.name))
        if !names.contains(base) { return base }
        var n = 2
        while names.contains("\(base) \(n)") { n += 1 }
        return "\(base) \(n)"
    }

    // MARK: Audio

    func applyAudio() {
        guard !loading, !demo else { return }
        engine.update(eqEnabled: eqEnabled, preset: selectedPreset, bypassed: comparing, stage: stage)
    }

    // MARK: Sound stage

    func applyStagePreset(_ preset: SoundStage.Preset) {
        var s = preset.stage
        s.isEnabled = true
        stage = s
    }

    func editStage(_ change: (inout SoundStage) -> Void) {
        var s = stage
        change(&s)
        s.presetName = nil
        stage = s
    }

    func quit() {
        engine.shutdown()
        NSApp.terminate(nil)
    }

    // MARK: Persistence

    private func persist() {
        guard !loading, !demo else { return }
        if let data = try? JSONEncoder().encode(userPresets) { defaults.set(data, forKey: "userPresets") }
        defaults.set(selectedPresetID.uuidString, forKey: "selectedPreset")
        defaults.set(eqEnabled, forKey: "eqEnabled")
        defaults.set(appliesToAllDevices, forKey: "appliesToAllDevices")
        if let data = try? JSONEncoder().encode(stage) { defaults.set(data, forKey: "soundStage") }
        defaults.set(showsNotchHUD, forKey: "showsNotchHUD")
    }
}

extension EQPreset {
    /// Built-in names and notes are translated; user preset names are shown as typed.
    var displayName: String { isBuiltIn ? Bundle.main.localizedString(forKey: name, value: name, table: nil) : name }
}

// MARK: - Demo data for screenshots

extension AppModel {
    func loadDemo() {
        let preset = EQPreset(name: "My Max 5c", bands: [
            EQBand(type: .lowShelf, frequency: 105, gain: -2.5, q: 0.7),
            EQBand(frequency: 220, gain: -1.5, q: 1.2),
            EQBand(frequency: 1_800, gain: 1.5, q: 1.0),
            EQBand(frequency: 3_400, gain: 2.5, q: 1.6),
            EQBand(frequency: 6_500, gain: -2.0, q: 3.0),
            EQBand(type: .highShelf, frequency: 10_000, gain: 2.0, q: 0.7),
        ])
        userPresets = [preset]
        selectedPresetID = preset.id
        var st = SoundStage.presets[0].stage
        st.isEnabled = true
        stage = st
        headphones.loadDemo()
        engine.loadDemo()
    }
}
