import AppKit

/// Root/chrome lifetimes may overlap during SwiftUI remount. Share ownership of
/// our exact toolbar object and leave a caller's existing toolbar untouched.
@MainActor enum NativeChromeToolbarLeases {
    struct Lease { let id: UUID; let toolbar: NSToolbar }
    private final class Record {
        weak var window: NSWindow?
        weak var toolbar: NSToolbar?
        let windowID: ObjectIdentifier
        var leases: Set<UUID> = []
        init(window:NSWindow,toolbar:NSToolbar) { self.window = window; self.toolbar = toolbar; windowID = ObjectIdentifier(window) }
    }
    private static var windows: [ObjectIdentifier:Record] = [:]
    private static var leases: [UUID:Record] = [:]
    static func acquire(in window:NSWindow) -> Lease? {
        guard window.styleMask.contains(.titled) else { return nil }
        let key = ObjectIdentifier(window), record: Record
        if let previous = windows[key], previous.window === window, let toolbar = previous.toolbar, window.toolbar === toolbar {
            record = previous
        } else {
            guard window.toolbar == nil else { return nil }
            let toolbar = NSToolbar(identifier:"AlcoveNativeChrome")
            toolbar.allowsUserCustomization = false; toolbar.autosavesConfiguration = false
            record = Record(window:window,toolbar:toolbar); windows[key] = record
            window.toolbar = toolbar
        }
        guard let toolbar = record.toolbar else { return nil }
        let id = UUID(); record.leases.insert(id); leases[id] = record
        return Lease(id:id,toolbar:toolbar)
    }
    static func isCurrent(_ lease:Lease,in window:NSWindow) -> Bool {
        leases[lease.id]?.window === window && leases[lease.id]?.toolbar === lease.toolbar && window.toolbar === lease.toolbar
    }
    static func release(_ lease:UUID) {
        guard let record = leases.removeValue(forKey:lease) else { return }
        record.leases.remove(lease)
        guard record.leases.isEmpty else { return }
        if windows[record.windowID] === record { windows.removeValue(forKey:record.windowID) }
        if let window = record.window, let toolbar = record.toolbar, window.toolbar === toolbar { window.toolbar = nil }
    }
}
