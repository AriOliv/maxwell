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

    static func render(model: AppModel) {
        try? FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        for (appearance, suffix) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
            capture(EqualizerWindow().environmentObject(model), size: NSSize(width: 1240, height: 760),
                    appearance: appearance, titled: true, name: "window-\(suffix).png")
            capture(MenuContent().environmentObject(model)
                        .background(Color(nsColor: .windowBackgroundColor)),
                    size: nil, appearance: appearance, titled: false, name: "menu-\(suffix).png")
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
