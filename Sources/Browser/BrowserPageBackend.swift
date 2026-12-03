import AppKit
import BrowserCore

enum BrowserPageEngine { case webKit, chromium }

@MainActor protocol BrowserPageBackend: PageNavigationBackend {
    var engine: BrowserPageEngine { get }
    var nativeView: NSView? { get }
}

extension BrowserPageBackend {
    @discardableResult func navigate(_ command: PageNavigationCommand) -> Bool {
        PageNavigation.perform(command, on: self)
    }
}
