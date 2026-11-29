import AppKit
import WebKit

/// Browser and native editing shortcuts take priority. Only otherwise unclaimed
/// shortcuts may reach the extension attached to this window's foreground page.
@MainActor class ExtensionCommandWindow:NSWindow {
    weak var extensionStore:BrowserStore?
    var extensionCommandSource:(()->WKWebView?)?
    // Primary windows consume this on their first foreground presentation,
    // including windows created earlier without activation.
    var needsInitialPageFocus = false
    private var changingFirstResponder = false
    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        let outer = !changingFirstResponder, previous = firstResponder
        if outer { changingFirstResponder = true }
        let accepted = super.makeFirstResponder(responder)
        if outer {
            changingFirstResponder = false
            if accepted, firstResponder !== previous {
                extensionStore?.extensionBrowserStateChanged()
                if extensionStore?.findVisible == true { extensionStore?.captureLiveFindTargetIfFocused() }
                if let store = extensionStore, !store.easelLivePages.isEmpty {
                    // AppKit can change focus during a native view update.
                    // Refresh SwiftUI chrome on the next actor turn.
                    Task { @MainActor [weak store] in
                        guard let store, !store.isShuttingDown else { return }; store.revision += 1
                    }
                }
            }
        }
        return accepted
    }
    override func performKeyEquivalent(with event:NSEvent) -> Bool {
        if super.performKeyEquivalent(with:event) {return true}
        guard attachedSheet==nil,isKeyWindow,
              !(firstResponder is NSTextView),!(firstResponder is NSTextField),
              (firstResponder as? NSTextInputClient)?.hasMarkedText() != true,
              !Self.menuClaims(event,in:NSApp.mainMenu),
              let store=extensionStore,!store.commandVisible,!store.onboardingVisible,store.presentedPanel==nil,
              let web=extensionCommandSource?(),web.window === self else {return false}
        do {return try store.performExtensionCommand(for:event,from:web,anchor:web)}
        catch {store.message=error.localizedDescription;return false}
    }
    private static func menuClaims(_ event:NSEvent,in menu:NSMenu?) -> Bool {
        guard let menu else {return false}
        let flags:NSEvent.ModifierFlags=[.command,.control,.option,.shift]
        let key=event.charactersIgnoringModifiers?.lowercased()
        for item in menu.items {
            if !item.keyEquivalent.isEmpty,item.keyEquivalent.lowercased()==key,
               item.keyEquivalentModifierMask.intersection(flags)==event.modifierFlags.intersection(flags) {return true}
            if menuClaims(event,in:item.submenu) {return true}
        }
        return false
    }
}
