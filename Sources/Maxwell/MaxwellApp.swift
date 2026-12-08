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
    private var window: NSWindow?

    /// SwiftUI wraps the app delegate, so keep our own reference instead of casting NSApp.delegate.
    private(set) static weak var shared: AppDelegate?

    override init() {
        super.init()
        AppDelegate.shared = self
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if Screenshots.requested {
            model.loadDemo()
            Screenshots.render(model: model)
            NSApp.terminate(nil)
            return
        }
        showMainWindow()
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
