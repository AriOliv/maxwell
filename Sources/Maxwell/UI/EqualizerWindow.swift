import MaxwellCore
import SwiftUI
import UniformTypeIdentifiers

struct EqualizerWindow: View {
    @EnvironmentObject var model: AppModel
    @State private var selectedBand: UUID?
    @State private var importError: String?
    @State private var renaming: EQPreset?
    @State private var renameText = ""
    @AppStorage("mainTab") private var tab = "eq"

    var preset: EQPreset { model.selectedPreset }

    var body: some View {
        // Three plain columns: presets · headphone controls · EQ editor.
        HStack(alignment: .top, spacing: 0) {
            sidebar
                .frame(width: 210)
                .background(Color.primary.opacity(0.03))
            Divider()
            VStack(alignment: .leading, spacing: 10) {
                HeaderCard()
                NoiseCard()
                FeaturesCard()
                Spacer(minLength: 0)
            }
            .padding(16)
            .frame(width: 330)
            Divider()
            VStack(spacing: 0) {
                Picker("", selection: $tab) {
                    Text("Equalizer").tag("eq")
                    Text("Sound stage").tag("stage")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 280)
                .padding(.top, 14)
                if tab == "stage" { SoundStageEditor() } else { detail }
            }
        }
        .background(Color(nsColor: .windowBackgroundColor).ignoresSafeArea())
        .frame(minWidth: 1140, minHeight: 600)
        .alert("Couldn't import", isPresented: Binding(get: { importError != nil }, set: { if !$0 { importError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(importError ?? "") }
        .sheet(item: $renaming) { p in
            VStack(alignment: .leading, spacing: 12) {
                Text("Rename preset").font(.headline)
                TextField("Name", text: $renameText).frame(width: 260).onSubmit { commitRename(p) }
                HStack { Spacer(); Button("Cancel") { renaming = nil }; Button("Rename") { commitRename(p) }.keyboardShortcut(.defaultAction) }
            }
            .padding(20)
        }
        .onChange(of: model.selectedPresetID) { _, _ in
            if let id = selectedBand, !preset.bands.contains(where: { $0.id == id }) { selectedBand = nil }
        }
    }

    private func commitRename(_ p: EQPreset) {
        model.rename(p, to: renameText)
        renaming = nil
    }

    // MARK: Sidebar

    private var sidebar: some View {
        List(selection: Binding(get: { model.selectedPresetID }, set: { if let id = $0 { model.selectedPresetID = id } })) {
            Section("Built-in") {
                ForEach(EQPreset.builtIns) { row($0) }
            }
            Section("My presets") {
                ForEach(model.userPresets) { row($0) }
                if model.userPresets.isEmpty {
                    Text("Edit any preset to make it yours.").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .safeAreaInset(edge: .bottom) {
            HStack(spacing: 2) {
                Button { model.newCustomPreset() } label: { Image(systemName: "plus") }
                    .help("New 10-band preset")
                Button { importFile() } label: { Image(systemName: "square.and.arrow.down") }
                    .help("Import AutoEQ / Equalizer APO preset (ParametricEQ.txt)")
                Spacer()
            }
            .buttonStyle(.borderless)
            .padding(8)
        }
    }

    private func row(_ p: EQPreset) -> some View {
        Label(p.displayName, systemImage: p.isBuiltIn ? "slider.horizontal.3" : "person.crop.circle")
            .tag(p.id)
            .contextMenu {
                Button("Duplicate") { model.duplicate(p) }
                Button("Export…") { export(p) }
                if !p.isBuiltIn {
                    Button("Rename…") { renameText = p.name; renaming = p }
                    Divider()
                    Button("Delete", role: .destructive) { model.delete(p) }
                }
            }
    }

    // MARK: Detail

    private var detail: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(preset.displayName).font(.title2.weight(.semibold))
                    Text(preset.note.map { LocalizedStringKey($0) } ?? (preset.isBuiltIn ? "" : "Your preset. Drag the points; double-click to add a band; hold Shift to snap."))
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                CompareButton()
                Text("EQ").font(.callout.weight(.medium))
                Toggle("", isOn: $model.eqEnabled).toggleStyle(PillSwitchStyle()).labelsHidden()
            }

            CurveView(preset: preset, interactive: true, dimmed: !model.eqEnabled || model.comparing,
                      selectedBand: $selectedBand,
                      onChange: { band in model.editSelected { p in replace(band, in: &p) } },
                      onAdd: { band in model.editSelected { p in p.bands.append(band) } })
                .frame(minHeight: 240)
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.04)))

            if preset.bands.isEmpty {
                emptyState
            } else {
                bandTable
            }

            HStack(spacing: 14) {
                Text("Preamp").font(.callout)
                Slider(value: Binding(get: { preset.preamp }, set: { v in model.editSelected { $0.preamp = (v * 2).rounded() / 2 } }), in: -12...6)
                    .frame(maxWidth: 220)
                Text(String(format: "%+.1f dB", preset.preamp)).font(.callout.monospacedDigit()).frame(width: 64, alignment: .leading)
                Text(String(format: "Headroom %.1f dB", -preset.peakBoost()))
                    .font(.caption).foregroundStyle(.secondary)
                    .help("Maxwell lowers the volume by the largest boost so the EQ never clips.")
                Spacer()
                OutputMeter(processor: model.engine.processor)
                Button("Add band") {
                    let band = EQBand(frequency: 1_000, gain: 0, q: 1.0)
                    model.editSelected { $0.bands.append(band) }
                    selectedBand = band.id
                }
                .disabled(preset.bands.count >= EQPreset.maxBands)
                Button("Reset") { model.editSelected { p in for i in p.bands.indices where p.bands[i].type.hasGain { p.bands[i].gain = 0 }; p.preamp = 0 } }
                    .disabled(preset.bands.isEmpty)
            }
            EngineStatusLine()
        }
        .padding(20)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Text("Flat has no bands — it's the headphones' own sound.").foregroundStyle(.secondary)
            Button("Start a 10-band custom EQ") { model.newCustomPreset() }
                .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, minHeight: 120)
    }

    private var bandTable: some View {
        ScrollView {
            VStack(spacing: 2) {
                HStack {
                    Text("#").frame(width: 22)
                    Text("On").frame(width: 30)
                    Text("Type").frame(width: 110, alignment: .leading)
                    Text("Frequency").frame(width: 110, alignment: .leading)
                    Text("Gain").frame(maxWidth: .infinity, alignment: .leading)
                    Text("Q").frame(width: 90, alignment: .leading)
                    Spacer().frame(width: 24)
                }
                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(Array(preset.bands.enumerated()), id: \.element.id) { index, band in
                    BandRow(index: index, band: band, selected: band.id == selectedBand,
                            onChange: { b in model.editSelected { p in replace(b, in: &p) } },
                            onDelete: { model.editSelected { p in p.bands.removeAll { $0.id == band.id } } })
                        .onTapGesture { selectedBand = band.id }
                }
            }
        }
        .frame(minHeight: 120, maxHeight: 260)
    }

    private func replace(_ band: EQBand, in p: inout EQPreset) {
        if let i = p.bands.firstIndex(where: { $0.id == band.id }) { p.bands[i] = band } else { p.bands.append(band) }
    }

    // MARK: Files

    private func importFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.plainText, .text]
        panel.allowsMultipleSelection = false
        panel.message = String(localized: "Choose an AutoEQ or Equalizer APO ParametricEQ.txt file")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let text = try String(contentsOf: url, encoding: .utf8)
            let name = url.deletingPathExtension().lastPathComponent.replacingOccurrences(of: " ParametricEQ", with: "")
            try model.importPreset(text: text, name: name)
        } catch {
            importError = error.localizedDescription
        }
    }

    private func export(_ p: EQPreset) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(p.displayName) ParametricEQ.txt"
        panel.allowedContentTypes = [.plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? ParametricEQText.export(p).write(to: url, atomically: true, encoding: .utf8)
    }
}

struct BandRow: View {
    let index: Int
    let band: EQBand
    let selected: Bool
    let onChange: (EQBand) -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack {
            Text("\(index + 1)").font(.caption.monospacedDigit().weight(.bold)).frame(width: 22)
            Toggle("", isOn: bind(\.isEnabled)).labelsHidden().frame(width: 30)
            Picker("", selection: bind(\.type)) {
                ForEach(FilterType.allCases, id: \.self) { Text(LocalizedStringKey($0.displayName)).tag($0) }
            }
            .labelsHidden().frame(width: 110)
            HStack(spacing: 4) {
                TextField("", value: bind(\.frequency), format: .number.precision(.fractionLength(0)).grouping(.never))
                    .textFieldStyle(.roundedBorder).frame(width: 70)
                Text("Hz").font(.caption).foregroundStyle(.secondary)
            }
            .frame(width: 110, alignment: .leading)
            HStack(spacing: 6) {
                Slider(value: bind(\.gain), in: EQBand.gainRange)
                Text(String(format: "%+.1f", band.gain)).font(.callout.monospacedDigit()).frame(width: 40, alignment: .trailing)
            }
            .disabled(!band.type.hasGain)
            .opacity(band.type.hasGain ? 1 : 0.35)
            .frame(maxWidth: .infinity)
            Stepper(value: bind(\.q), in: EQBand.qRange, step: 0.05) {
                Text(String(format: "%.2f", band.q)).font(.callout.monospacedDigit()).frame(width: 40, alignment: .trailing)
            }
            .frame(width: 90, alignment: .leading)
            Button(action: onDelete) { Image(systemName: "trash") }
                .buttonStyle(.borderless).frame(width: 24)
                .help("Remove band")
        }
        .padding(.vertical, 3).padding(.horizontal, 6)
        .background(RoundedRectangle(cornerRadius: 6).fill(selected ? Color.orange.opacity(0.12) : .clear))
        .contentShape(Rectangle())
    }

    private func bind<T>(_ key: WritableKeyPath<EQBand, T>) -> Binding<T> {
        Binding(get: { band[keyPath: key] }, set: { v in
            var b = band
            b[keyPath: key] = v
            onChange(b.clamped())
        })
    }
}

/// Slim output level meter fed by the real-time processor.
struct OutputMeter: View {
    let processor: EQProcessor
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 20)) { _ in
            let peak = Double(processor.meters[1])
            let db = peak > 0 ? 20 * log10(peak) : -90
            let t = min(max((db + 48) / 48, 0), 1)
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.08))
                Capsule().fill(db > -1 ? Color.red : (db > -6 ? Color.orange : Color.green))
                    .frame(width: 80 * t)
            }
            .frame(width: 80, height: 5)
            .help("Output level")
        }
    }
}
