import AppKit
import CryptoKit
import BrowserCore

@main struct EaselCanvasHistoryWriteChecks {
    @MainActor static func main() {
        let app = NSApplication.shared; app.setActivationPolicy(.prohibited); setbuf(stdout, nil)
        Task { @MainActor in
            do { try await run() }
            catch { print("FAIL: Owned canvas history write fixture:", error); exit(1) }
        }
        app.run()
        print("FAIL: Native history event loop ended before its summary"); exit(1)
    }
    @MainActor static func run() async throws {
        var checks = 0, failures = 0
        func check(_ value: Bool, _ message: String) {
            checks += 1; print("\(value ? "PASS" : "FAIL"): \(message)")
            if !value { failures += 1 }
        }
        func exercise(redo: Bool) async throws {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("Alcove.HistoryWrite." + UUID().uuidString)
            let key = SymmetricKey(size: .bits256)
            let writer = BrowserStore(dataRoot: root, keyProvider: { _ in key })
            writer.onboardingVisible = false; writer.preferences.onboardingCompleted = true
            writer.preferences.automaticUpdateChecks = false; writer.preferences.archiveAfterDays = 0; writer.preferences.suspendTabs = false
            let owner = BrowserWindowOwner(store: writer), member = try owner.acquirePrimaryStore(), store = member.store
            let tab = try store.createEasel(title: "Owned history write failure")
            let canvas = EaselCanvasView(store: store, tabID: tab)
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 650), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; window.contentView = canvas
            defer { window.contentView = nil; window.close(); owner.shutdown(); writer.shutdown(); try? FileManager.default.removeItem(at: root) }
            let address = "https://example.com/owned-history-write"
            guard let link = canvas.addLink(title: "Owned history link", url: address), let history = canvas.undoManager else { throw CocoaError(.featureUnsupported) }
            if redo { history.undo() }
            let operation = redo ? "Redo" : "Undo", before = store.easelContext(for: tab)!.easel
            check(redo ? history.canRedo : history.canUndo, "\(operation) starts with a real native canvas history entry")
            writer.flush(); let bytes = try Data(contentsOf: writer.sessionURL)
            writer.vault = MetadataStore(url: root, key: key)
            if redo { history.redo() } else { history.undo() }
            check(!writer.savingEnabled && store.easelContext(for: tab)?.easel == before,
                  "\(operation) a failed durable write preserves the complete current canvas")
            check(try Data(contentsOf: writer.sessionURL) == bytes,
                  "\(operation) a failed durable write preserves the earlier protected bytes")
            check(redo ? history.canRedo : history.canUndo,
                  "\(operation) retains its native history entry after the actual write failure")
            check(redo ? !history.canUndo : !history.canRedo,
                  "\(operation) creates no phantom native inverse action on failure")
            let recovered = writer.unlockLocalData(keyProvider: { key })
            let deadline = ContinuousClock.now.advanced(by: .seconds(10))
            while writer.unlocking && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
            check(recovered && writer.savingEnabled && (redo ? history.canRedo : history.canUndo),
                  "\(operation) saved-data recovery keeps the original action available for retry")
            if redo { history.redo() } else { history.undo() }
            let after = store.easelContext(for: tab)!.easel
            check(redo ? after.items.count == 1 && after.items.first?.id == link : after.items.isEmpty,
                  "\(operation) retry performs the originally requested history action exactly once")
            check(redo ? history.canUndo && !history.canRedo : history.canRedo && !history.canUndo,
                  "\(operation) a successful retry installs only its actual native inverse")
            writer.flush()
            check(try Data(contentsOf: writer.sessionURL).range(of: Data(address.utf8)) == nil,
                  "\(operation) history failure and recovery retain protected normal storage")
            withExtendedLifetime((owner, canvas, history)) {}
        }
        try await exercise(redo: false)
        try await exercise(redo: true)
        print("Easel canvas history write checks: \(checks) checked, \(failures) failed")
        exit(failures == 0 ? 0 : 1)
    }
}
