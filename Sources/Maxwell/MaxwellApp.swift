import AppKit
import MaxwellCore
import SwiftUI

@main
struct MaxwellApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra {
            MenuContent().environmentObject(appDelegate.model)
        } label: {
            MenuBarIcon(model: appDelegate.model)
        }
        .menuBarExtraStyle(.window)
    }
}

/// Owns the model and the main window. The window is plain AppKit so it can always be
/// reopened — even when the menu bar icon is hidden behind the notch.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let model = AppModel(demo: Screenshots.requested)
    let hud = NotchHUD()
    private var window: NSWindow?

    /// SwiftUI wraps the app delegate, so keep our own reference instead of casting NSApp.delegate.
    private(set) static weak var shared: AppDelegate?

    override init() {
        super.init()
        AppDelegate.shared = self
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if CommandLine.arguments.contains("--spatial-check") {
            Self.runSpatialCheck()
            exit(0)
        }
        if Screenshots.requested {
            model.loadDemo()
            Screenshots.render(model: model, hud: hud)
            NSApp.terminate(nil)
            return
        }
        hud.attach(to: model)
        showMainWindow()
        if CommandLine.arguments.contains("--notch-preview") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [hud] in hud.preview() }
        }
    }

    /// Double-clicking Maxwell.app again (Finder, Launchpad, Spotlight) brings the window back.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showMainWindow()
        return true
    }

    func showMainWindow() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 700),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            w.title = "Maxwell"
            w.titlebarAppearsTransparent = true
            w.contentView = NSHostingView(rootView: EqualizerWindow().environmentObject(model))
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.setFrameAutosaveName("MaxwellMainWindow")
            if !w.setFrameUsingName("MaxwellMainWindow") { w.center() }
            window = w
        }
        // Show in the Dock and app switcher while the window is open.
        NSApp.setActivationPolicy(.regular)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        // Back to a menu bar–only app.
        NSApp.setActivationPolicy(.accessory)
    }

    /// Renders noise through the spatial mixer at a few positions and prints the ear levels.
    static func runSpatialCheck() {
        let r = SpatialRenderer()
        do { try r.prepare(sampleRate: 48_000) } catch { print("prepare failed: \(error.localizedDescription)"); return }
        print("algorithm: \(r.algorithmName)")
        for (label, az) in [("front", 0.0), ("right", 90.0), ("left", -90.0), ("behind", 180.0)] {
            let lv = r.earLevels(source: SpeakerPosition(azimuth: az, distance: 1))
            print(String(format: "%-7@ az %+4.0f  L %6.1f dB  R %6.1f dB  R-L %+5.1f dB", label as NSString, az, lv.left, lv.right, lv.right - lv.left))
        }
        let near = r.earLevels(source: SpeakerPosition(azimuth: 0, distance: 0.5))
        let far = r.earLevels(source: SpeakerPosition(azimuth: 0, distance: 4))
        print(String(format: "distance 0.5 m → 4 m: %+.1f dB", (far.left + far.right - near.left - near.right) / 2))
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) {
        model.engine.shutdown()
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
