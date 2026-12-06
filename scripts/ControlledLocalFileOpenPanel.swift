import AppKit

/// Compile-only proof of a public AppKit test boundary, not a claim of a real
/// user file selection or any OS/renderer grant. The separate native smoke
/// fixture tests actual NSOpenPanel presentation. Never executed on the host.
@MainActor final class ControlledLocalFileOpenPanel: NSOpenPanel {
    private(set) weak var requestedWindow: NSWindow?
    private(set) var beginCount = 0
    private(set) var cancelCount = 0
    private var selectedURLs: [URL] = []
    private var finish: ((NSApplication.ModalResponse) -> Void)?
    var onBegin: (() -> Void)?

    override var urls: [URL] { selectedURLs }

    override func beginSheetModal(for window: NSWindow, completionHandler handler: @escaping (NSApplication.ModalResponse) -> Void) {
        requestedWindow = window; beginCount += 1; finish = handler
        onBegin?()
    }

    override func cancel(_ sender: Any?) {
        cancelCount += 1
        complete(.cancel, urls: [])
    }

    func complete(_ response: NSApplication.ModalResponse, urls: [URL]) {
        selectedURLs = urls
        // Deliberately allow replay and completion after cancellation: the
        // production owner, rather than this double, must reject stale work.
        finish?(response)
    }
}
