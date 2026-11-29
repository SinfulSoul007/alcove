import AppKit
import SwiftUI

@main struct OwnedNativeRendererControl {
    @MainActor static func main() {
        setbuf(stdout, nil)
        guard ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] == "true",
              CommandLine.arguments.count == 2,
              ["text", "canvas"].contains(CommandLine.arguments[1]) else { exit(2) }
        let mode = CommandLine.arguments[1]
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let content: AnyView
        if mode == "canvas" {
            content = AnyView(Canvas { context, size in
                let shape = Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 12)
                context.fill(shape, with: .color(.blue))
            })
        } else { content = AnyView(Text("Owned native renderer control").padding()) }
        let window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 380, height: 180),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.title = "Owned renderer control"
        window.contentView = NSHostingView(rootView: content)
        window.orderFront(nil)
        print("OWNED_RENDERER_BEGIN", mode)
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            guard window.isVisible else { exit(3) }
            print("OWNED_RENDERER_SURVIVED", mode)
            window.orderOut(nil)
            exit(0)
        }
        app.run()
        exit(4)
    }
}
