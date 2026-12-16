import AppKit
import BrowserCore

/// Real native alert sheets/buttons and the production consent broker. The
/// response transport is synthetic; no engine, profile files or credentials.
@main struct BrowserAutofillPromptChecks {
    @MainActor private final class Fixture {
        struct Reply: Equatable { let id: Int; let choice: EngineAutofillChoice }
        let window: NSWindow
        var valid = true
        var jobs: [@MainActor () -> Void] = []
        var replies: [Reply] = []
        var observers: [UUID: @MainActor () -> Void] = [:]
        lazy var service = EngineAutofillPrompts<NSWindow>(isReady: { true }, isAlive: { true },
            schedule: { [weak self] in self?.jobs.append($0) }, present: BrowserAutofillPrompt.present)
        init(window: NSWindow) { self.window = window }
        func receive(_ payload: [String: Any]) {
            guard let id = EngineAutofillPrompt.requestID(in: payload) else { return }
            service.receive(payload, locate: { [weak self] in
                guard let self else { return nil }
                return EnginePermissionTarget(surface: self.window, isPrivate: false, profileName: "Synthetic Work",
                    isCurrent: { [weak self] in self?.valid == true },
                    canPresent: { [weak self] in self?.window.attachedSheet == nil },
                    observe: { [weak self] changed in
                        guard let self else { return {} }
                        let id = UUID(); self.observers[id] = changed
                        return { [weak self] in self?.observers.removeValue(forKey: id) }
                    })
            }, resolve: { [weak self] in self?.replies.append(Reply(id: id, choice: $0)) })
        }
        func flush() {
            var count = 0
            while !jobs.isEmpty && count < 100 { count += 1; jobs.removeFirst()() }
            precondition(jobs.isEmpty, "Unbounded native autofill fixture scheduling")
        }
        func revoke() { valid = false; for callback in Array(observers.values) { callback() } }
    }
    private enum Failure: Error { case waitTimedOut(String), missingButton(String) }
    @MainActor static func main() {
        setbuf(stdout, nil)
        print("AUTOFILL_STAGE watchdog-armed runtime-limit=75s"); fflush(stdout)
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 75) {
            fputs("FAIL: Native autofill fixture watchdog after 75 seconds; inspect last AUTOFILL_WAIT/AUTOFILL_STAGE marker\n", stderr)
            fflush(stderr); _exit(124)
        }
        // This Foundation-only guard precedes every AppKit call, including
        // NSApplication.shared and any NSWindow/NSAlert construction.
        guard CaptureRuntime.qualified() else {
            fputs("Refusing native autofill checks outside qualified disposable macOS 26 ARM / Xcode 26.5 CI\n", stderr); exit(78)
        }
        print("AUTOFILL_STAGE before-app-setup"); fflush(stdout)
        NSApplication.shared.setActivationPolicy(.regular)
        Task { @MainActor in
            do { exit(try await run()) }
            catch { print("FAIL: Native autofill fixture precondition:", error); fflush(stdout); exit(2) }
        }
        print("AUTOFILL_STAGE before-app-run"); fflush(stdout)
        NSApp.run()
        print("AUTOFILL_STAGE after-app-run"); fflush(stdout)
    }
    @MainActor private static func run() async throws -> Int32 {
        print("AUTOFILL_STAGE run-entered"); fflush(stdout)
        var count = 0, failures = 0
        func check(_ value: Bool, _ description: String) {
            count += 1; if !value { failures += 1 }
            print("\(value ? "PASS" : "FAIL"): \(description)"); fflush(stdout)
        }
        let payload: [String: Any] = ["id": 21, "origin": "https://synthetic.example.invalid", "kind": "updateAddress",
            "title": "Update address?", "message": "Review the changes", "accept": "Update", "decline": "No thanks", "footer": "Saved in this browser profile",
            "lines": [String](), "newLabel": "New address", "oldLabel": "Old address",
            "changes": [["field": "address", "from": "1 Old Example Way", "to": "2 New Example Way"]]]
        let request = EngineAutofillPrompt(payload)!
        let alert = BrowserAutofillPrompt.makeAlert(request, profileName: "Synthetic Work")
        check(alert.messageText == "Update address?" && alert.informativeText == "Review the changes", "Use the engine's complete localized prompt text")
        check(alert.buttons.map(\.title) == ["Not Now", "Update", "No thanks"], "Separate dismissal, explicit acceptance and explicit decline")
        check(alert.window.defaultButtonCell == nil && alert.buttons[1].keyEquivalent.isEmpty && alert.buttons[2].keyEquivalent.isEmpty,
              "Return never implicitly saves autofill information")
        check(alert.buttons[0].keyEquivalent == "\u{1b}", "Escape dismisses rather than accepting")
        let text = (alert.accessoryView as? NSScrollView)?.documentView as? NSTextView
        check(text?.isEditable == false && text?.isRichText == false, "Engine summaries are plain, read-only native text")
        for value in ["https://synthetic.example.invalid", "Synthetic Work", "New address", "Old address", "1 Old Example Way", "2 New Example Way", "Saved in this browser profile"] {
            check(text?.string.contains(value) == true, "Show the initiating origin/profile and complete before/after summary")
        }
        let original = NSWindow(contentRect: NSRect(x: 60, y: 60, width: 700, height: 440),
            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        let other = NSWindow(contentRect: NSRect(x: 800, y: 60, width: 500, height: 340),
            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        original.title = "Synthetic original autofill window"; other.title = "Synthetic other window"
        for window in [original, other] { window.isReleasedWhenClosed = false; window.makeKeyAndOrderFront(nil) }
        defer { original.close(); other.close() }
        func diagnostics(_ fixture: Fixture? = nil) -> String {
            "active=\(NSApp.isActive) original=\(original.windowNumber) visible=\(original.isVisible) originalSheet=\(original.attachedSheet?.windowNumber ?? -1) other=\(other.windowNumber) otherSheet=\(other.attachedSheet?.windowNumber ?? -1) key=\(NSApp.keyWindow?.windowNumber ?? -1) jobs=\(fixture?.jobs.count ?? -1) replies=\(fixture?.replies.count ?? -1)"
        }
        func wait(_ name: String, fixture: Fixture? = nil, _ condition: @MainActor () -> Bool) async throws {
            print("AUTOFILL_WAIT begin \(name) \(diagnostics(fixture))"); fflush(stdout)
            let deadline = ContinuousClock.now.advanced(by: .seconds(6))
            while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
            guard condition() else {
                print("AUTOFILL_WAIT timeout \(name) \(diagnostics(fixture))"); fflush(stdout)
                throw Failure.waitTimedOut(name)
            }
            print("AUTOFILL_WAIT complete \(name) \(diagnostics(fixture))"); fflush(stdout)
        }
        func button(_ title: String, in window: NSWindow?) -> NSButton? {
            func find(_ view: NSView) -> NSButton? {
                if let button = view as? NSButton, button.title == title { return button }
                return view.subviews.lazy.compactMap(find).first
            }
            return window?.contentView.flatMap(find)
        }
        func focusOther(_ name: String) async throws {
            other.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
            try await wait(name + " other-window-key") { NSApp.isRunning && NSApp.isActive && NSApp.keyWindow === other && original.isVisible }
        }
        let actions: [(Int, String, EngineAutofillChoice)] = [(101, "Update", .accept), (102, "No thanks", .decline), (103, "Not Now", .dismiss)]
        for (id, title, expected) in actions {
            let name = expected.rawValue
            try await focusOther(name)
            let fixture = Fixture(window: original)
            var currentPayload = payload; currentPayload["id"] = id
            fixture.receive(currentPayload)
            check(original.attachedSheet == nil && fixture.replies.isEmpty, "\(name): broker defers real native sheet creation")
            fixture.flush()
            try await wait(name + " original-sheet-visible", fixture: fixture) {
                original.attachedSheet?.isVisible == true && button(title, in: original.attachedSheet) != nil
            }
            check(original.attachedSheet?.sheetParent === original && other.attachedSheet == nil,
                  "\(name): real NSAlert attaches only to the initiating window while another window was key")
            guard let clicked = button(title, in: original.attachedSheet) else { throw Failure.missingButton(title) }
            print("AUTOFILL_STAGE click \(name) actual-NSAlert-button"); fflush(stdout)
            clicked.performClick(nil)
            try await wait(name + " completion-queued", fixture: fixture) { !fixture.jobs.isEmpty }
            check(fixture.replies.isEmpty, "\(name): real button completion queues the engine handoff")
            fixture.flush()
            try await wait(name + " original-sheet-ended", fixture: fixture) { original.attachedSheet == nil }
            check(fixture.replies == [Fixture.Reply(id: id, choice: expected)] && fixture.observers.isEmpty && fixture.service.pendingCount == 0,
                  "\(name): actual button resolves the original synthetic request exactly once and releases its observer")
            fixture.service.stop(); fixture.flush()
        }
        do {
            try await focusOther("revoked-accept")
            let fixture = Fixture(window: original)
            var currentPayload = payload; currentPayload["id"] = 104
            fixture.receive(currentPayload); fixture.flush()
            try await wait("revoked-accept original-sheet-visible", fixture: fixture) {
                original.attachedSheet?.isVisible == true && button("Update", in: original.attachedSheet) != nil
            }
            check(original.attachedSheet?.sheetParent === original && other.attachedSheet == nil,
                  "Revocation case begins with a real alert on the original window")
            guard let clicked = button("Update", in: original.attachedSheet) else { throw Failure.missingButton("Update") }
            clicked.performClick(nil)
            try await wait("revoked-accept completion-queued", fixture: fixture) { !fixture.jobs.isEmpty }
            check(fixture.replies.isEmpty, "Real acceptance has not crossed the deferred original-scope handoff")
            fixture.revoke()
            fixture.flush()
            try await wait("revoked-accept original-sheet-ended", fixture: fixture) { original.attachedSheet == nil }
            check(fixture.replies == [Fixture.Reply(id: 104, choice: .dismiss)] && fixture.observers.isEmpty && fixture.service.pendingCount == 0,
                  "Revoking the original scope before the broker handoff converts real acceptance to dismissal")
            fixture.service.stop(); fixture.flush()
        }
        print("\(count - failures)/\(count) native autofill alert checks passed"); fflush(stdout)
        return failures == 0 ? 0 : 1
    }
}
