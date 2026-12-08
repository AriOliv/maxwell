import OuvidoCore
import SwiftUI

@main
struct OuvidoApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        MenuBarExtra {
            MenuContent().environmentObject(model)
        } label: {
            MenuBarIcon(model: model)
        }
        .menuBarExtraStyle(.window)

        Window("Ouvido Equalizer", id: "equalizer") {
            EqualizerWindow().environmentObject(model)
        }
        .windowResizability(.contentMinSize)
        .defaultSize(width: 900, height: 640)
    }
}

struct MenuBarIcon: View {
    @ObservedObject var model: AppModel
    var body: some View {
        // Filled when the EQ is actively shaping the sound.
        if case .running = model.engine.status, !model.comparing {
            Image(systemName: "headphones.circle.fill")
        } else {
            Image(systemName: "headphones")
        }
    }
}
