import AppKit
import SwiftUI

/// `Maxwell.app/Contents/MacOS/Maxwell --screenshots <dir>` renders README images offscreen
/// with demo data. No screen-recording permission needed.
@MainActor
enum Screenshots {
    static var requested: Bool { CommandLine.arguments.contains("--screenshots") }

    static var outputDirectory: URL {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--screenshots"), i + 1 < args.count {
            return URL(fileURLWithPath: args[i + 1])
        }
        return URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    }

    static func render(model: AppModel, hud: NotchHUD) {
        try? FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        let savedTab = UserDefaults.standard.string(forKey: "mainTab")
        defer { UserDefaults.standard.set(savedTab ?? "eq", forKey: "mainTab") }
        for (appearance, suffix) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
            capture(EqualizerWindow().environmentObject(model), size: NSSize(width: 1240, height: 760),
                    appearance: appearance, titled: true, name: "window-\(suffix).png")
            UserDefaults.standard.set("stage", forKey: "mainTab")
            capture(EqualizerWindow().environmentObject(model), size: NSSize(width: 1240, height: 760),
                    appearance: appearance, titled: true, name: "stage-\(suffix).png")
            UserDefaults.standard.set("eq", forKey: "mainTab")
            capture(MenuContent().environmentObject(model)
                        .background(Color(nsColor: .windowBackgroundColor)),
                    size: nil, appearance: appearance, titled: false, name: "menu-\(suffix).png")
        }
        renderNotch(model: model, hud: hud)
    }

    static func renderNotch(model: AppModel, hud: NotchHUD) {
        for (hover, name) in [(false, "notch.png"), (true, "notch-hover.png")] {
            hud.loadDemo(hovering: hover)
            let view = ZStack(alignment: .top) {
                LinearGradient(colors: [Color(red: 0.32, green: 0.42, blue: 0.68), Color(red: 0.62, green: 0.48, blue: 0.70)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                Rectangle().fill(.black.opacity(0.25)).frame(height: 32)   // menu bar
                NotchHUDView(hud: hud).environmentObject(model)
            }
            .frame(width: 620, height: NotchHUD.panelSize.height)
            capture(view, size: NSSize(width: 620, height: NotchHUD.panelSize.height), appearance: .darkAqua, titled: false, name: name)
        }
    }

    private static func capture<V: View>(_ view: V, size: NSSize?, appearance: NSAppearance.Name, titled: Bool, name: String) {
        let hosting = NSHostingView(rootView: view)
        let fitting = size ?? hosting.fittingSize
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -10_000, y: -10_000), size: fitting),
                              styleMask: titled ? [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView] : [.borderless],
                              backing: .buffered, defer: false)
        window.title = "Maxwell"
        window.titlebarAppearsTransparent = true
        window.appearance = NSAppearance(named: appearance)
        window.contentView = hosting
        window.orderFrontRegardless()
        // Let SwiftUI lay out and draw.
        for _ in 0..<6 {
            hosting.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.15))
        }
        let target: NSView = titled ? (hosting.superview ?? hosting) : hosting
        target.appearance = NSAppearance(named: appearance)
        guard let rep = target.bitmapImageRepForCachingDisplay(in: target.bounds) else { return }
        target.cacheDisplay(in: target.bounds, to: rep)
        if let data = rep.representation(using: .png, properties: [:]) {
            try? data.write(to: outputDirectory.appendingPathComponent(name))
        }
        window.orderOut(nil)
    }
}
