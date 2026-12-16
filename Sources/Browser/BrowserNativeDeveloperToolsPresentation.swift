import AppKit

/// A display capability for one exact native page. The provider validates the
/// physical tab, current binding and SDK view before returning native geometry.
@MainActor final class BrowserNativeDeveloperToolsPresentation {
    let view:NSView
    weak var initialParent:NSView?
    let layout:@MainActor(NSSize)->(page:NSRect,tools:NSRect)?
    init(view:NSView,initialParent:NSView?,layout:@escaping @MainActor(NSSize)->(page:NSRect,tools:NSRect)?) {
        self.view=view;self.initialParent=initialParent;self.layout=layout
    }
}

enum BrowserDeveloperToolsCommand {case show,console,close}
