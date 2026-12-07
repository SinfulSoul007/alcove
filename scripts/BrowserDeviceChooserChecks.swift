import AppKit
import BrowserCore

/// Real production sheet and request coordinator, controlled SDK boundary. No
/// engine, Bluetooth/USB/HID/serial enumeration, settings launch, or credentials.
/// Run only in the existing qualified disposable macOS ARM/Xcode 26.5 job.
@main struct BrowserDeviceChooserChecks {
    @MainActor static func main() {
        guard CaptureRuntime.qualified() else { fputs("Refusing native chooser checks outside qualified disposable runner\n", stderr); exit(78) }
        setbuf(stdout, nil)
        DispatchQueue.global().asyncAfter(deadline: .now() + 45) { fputs("FAIL: native device chooser fixture timeout\n", stderr); _exit(124) }
        NSApplication.shared.setActivationPolicy(.regular)
        Task { @MainActor in
            do { exit(try await run()) } catch { print("FAIL: device chooser precondition", error); exit(2) }
        }
        NSApp.run()
    }
    @MainActor static func run() async throws -> Int32 {
        var count = 0, failures = 0
        func check(_ condition: Bool, _ name: String) { count += 1; if !condition { failures += 1 }; print("\(condition ? "PASS" : "FAIL"): \(name)") }
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 720, height: 600), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        var current = true, calls: [(Int32, EngineDeviceChooserAction)] = []
        let page = NSObject()
        let target = EnginePermissionTarget(surface: window, isPrivate: true, isCurrent: { current && window.isVisible }, canPresent: { window.attachedSheet == nil }, observe: { _ in {} })
        let requests = EngineDeviceChooserRequests<NSWindow>(isReady: { true }, isAlive: { true }, schedule: { work in DispatchQueue.main.async { work() } }, present: BrowserDeviceChooserPrompt.present, perform: { calls.append(($0, $1)) })
        defer { requests.stop() }
        func payload(_ id: Int32, unauthorized: Bool = false) -> [String: Any] {
            ["id": id, "open": true, "title": "frame.example wants to pair", "okLabel": "Pair", "cancelLabel": "Cancel",
             "noOptionsText": "No devices found", "scanningText": "Scanning…", "refreshing": false, "canRefresh": true,
             "adapterOff": false, "unauthorized": unauthorized, "bothButtonsEnabled": false, "showSignal": true,
             "options": [["name": "Ardia Test Device", "connected": false, "paired": false, "signal": 3]]]
        }
        func receive(_ state: [String: Any]) { requests.receive(state, source: page, locate: { target }) }
        func views(_ root: NSView?) -> [NSView] { guard let root else { return [] }; return [root] + root.subviews.flatMap { views($0) } }
        func control<T: NSView>(_ type: T.Type, _ identifier: String) -> T? {
            views(window.attachedSheet?.contentView).first { $0 is T && $0.accessibilityIdentifier() == identifier } as? T
        }
        func wait(_ name: String, _ condition: () -> Bool) async throws {
            print("WAIT:", name)
            for _ in 0..<300 { if condition() { print("READY:", name); return }; try await Task.sleep(for: .milliseconds(10)) }
            print("DIAGNOSTIC:", name, "windowVisible", window.isVisible, "sheet", window.attachedSheet?.title ?? "nil", "pending", requests.pendingCount, "calls", calls)
            throw CocoaError(.coderInvalidValue)
        }
        receive(payload(1))
        try await wait("initial native device sheet") { window.attachedSheet != nil }
        guard let table = control(NSTableView.self, "device-chooser-options"),
              let confirm = control(NSButton.self, "device-chooser-confirm"),
              let refresh = control(NSButton.self, "device-chooser-refresh"),
              let title = control(NSTextField.self, "device-chooser-request") else { throw CocoaError(.coderInvalidValue) }
        check(table.selectedRow == -1 && !confirm.isEnabled && calls.isEmpty, "Opening native controls never selects or grants a device")
        check(title.stringValue == "frame.example wants to pair", "Visible title remains the engine's requesting controller title")
        print("DIAGNOSTIC: chooser accessibility", "tableRole", String(describing:table.accessibilityRole()), "confirmRole", String(describing:confirm.accessibilityRole()), "tableLabel", String(describing:table.accessibilityLabel()))
        check(table.accessibilityRole() == .table && confirm.accessibilityRole() == .button && table.accessibilityLabel() == "Available devices", "Chooser uses semantic native table and button accessibility")
        table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        check(confirm.isEnabled, "Explicit native row selection enables confirmation")
        receive(payload(1)); confirm.performClick(nil)
        try await wait("live snapshot clears selection") { table.selectedRow == -1 && !confirm.isEnabled }
        check(calls.isEmpty, "A click from the old visible revision cannot select a changed native index")
        refresh.performClick(nil)
        try await wait("explicit rescan action") { calls.count == 1 }
        check(calls[0].0 == 1 && calls[0].1 == .refresh && window.attachedSheet != nil, "Native rescan stays bound to the original token")
        table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false); confirm.performClick(nil)
        try await wait("one confirmed selection and sheet dismissal") { calls.count == 2 && window.attachedSheet == nil }
        check(calls[1].0 == 1 && calls[1].1 == .select(0), "Native confirmation emits the explicit current row once")
        receive(payload(2, unauthorized: true))
        try await wait("unauthorized adapter sheet") { window.attachedSheet != nil }
        guard let settings = control(NSButton.self, "device-chooser-settings"), let cancel = control(NSButton.self, "device-chooser-cancel") else { throw CocoaError(.coderInvalidValue) }
        check([confirm,refresh,settings,cancel].allSatisfy { $0.accessibilityRole() == .button }, "All chooser actions expose native push-button accessibility")
        check(!settings.isHidden && settings.isEnabled && control(NSButton.self, "device-chooser-confirm")?.isEnabled == false, "Unauthorized adapter permits settings and prevents selection")
        settings.performClick(nil)
        try await wait("explicit settings boundary action") { calls.count == 3 }
        check(calls[2].0 == 2 && calls[2].1 == .settings && window.attachedSheet != nil, "System settings require an explicit native button action")
        cancel.performClick(nil)
        try await wait("native cancellation dismissal") { calls.count == 4 && window.attachedSheet == nil }
        check(calls[3].0 == 2 && calls[3].1 == .cancel && cancel.keyEquivalent == "\u{1b}", "Cancel and Escape use the same original chooser action")
        receive(payload(3))
        try await wait("engine-close fixture sheet") { window.attachedSheet != nil }
        guard let closingTable = control(NSTableView.self, "device-chooser-options"), let closingConfirm = control(NSButton.self, "device-chooser-confirm") else { throw CocoaError(.coderInvalidValue) }
        closingTable.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false); closingConfirm.performClick(nil)
        receive(["id": 3, "open": false, "options": []])
        try await wait("engine close dismisses owned sheet") { window.attachedSheet == nil }
        check(calls.count == 4, "Engine closure revokes queued native confirmation without duplicate cancellation")
        receive(payload(4))
        try await wait("page authority fixture sheet") { window.attachedSheet != nil }
        guard let staleTable = control(NSTableView.self, "device-chooser-options"), let staleConfirm = control(NSButton.self, "device-chooser-confirm") else { throw CocoaError(.coderInvalidValue) }
        staleTable.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false); staleConfirm.performClick(nil)
        current = false; requests.reconcile()
        try await wait("revoked page cancels native chooser") { window.attachedSheet == nil && calls.count == 5 }
        check(calls[4].0 == 4 && calls[4].1 == .cancel, "Mount, profile, document or window revocation cannot grant through an old control")
        current = true; receive(payload(5))
        try await wait("external sheet dismissal fixture") { window.attachedSheet != nil }
        if let sheet = window.attachedSheet {
            let close = sheet.standardWindowButton(.closeButton)
            print("DIAGNOSTIC: sheet close", "style", sheet.styleMask.rawValue, "button", close != nil, "enabled", close?.isEnabled ?? false, "hidden", close?.isHidden ?? true, "delegate", String(describing:sheet.delegate))
        }
        // AppKit removes the close button from an attached sheet (observed in
        // qualified macOS 26). Exercise real external sheet dismissal rather
        // than simulating a click on a nonexistent window control.
        guard let sheet = window.attachedSheet else { throw CocoaError(.coderInvalidValue) }
        window.endSheet(sheet, returnCode: .cancel)
        try await wait("external sheet dismissal resolves cancellation") { window.attachedSheet == nil && calls.count == 6 }
        check(calls[5].0 == 5 && calls[5].1 == .cancel, "External native sheet dismissal cancels its original request once")
        print("\(count) native device chooser checks, \(failures) failures")
        return failures == 0 ? 0 : 1
    }
}
