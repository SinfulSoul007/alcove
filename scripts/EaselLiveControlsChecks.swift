import AppKit
import WebKit
import BrowserCore

private enum LiveControlsFixtureError: Error { case timeout }

/// Actual native controls, registered pages and hit testing. Full posted text and
/// mouse input is separately checked by the active-app native input fixture.
@main struct EaselLiveControlsChecks {
    @MainActor static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited); setbuf(stdout, nil)
        guard let value = ProcessInfo.processInfo.environment["ALCOVE_LIVE_FIXTURE_URL"], let address = URL(string: value) else { throw CocoaError(.fileNoSuchFile) }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Alcove.LiveControls." + UUID().uuidString)
        let store = BrowserStore(isPrivate: true, dataRoot: root, keyProvider: { _ in fatalError("Private controls requested a normal key") }); store.onboardingVisible = false
        let window = OutputFixtureWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.contentView = nil; window.close(); store.shutdown(); try? FileManager.default.removeItem(at: root) }
        var checks = 0, failures = 0
        func check(_ value: Bool, _ name: String) { checks += 1; print("\(value ? "PASS" : "FAIL"): \(name)"); if !value { failures += 1 } }
        func wait(_ condition: () async -> Bool) async throws {
            for _ in 0..<1200 { if await condition() { return }; try await Task.sleep(for: .milliseconds(10)) }
            throw LiveControlsFixtureError.timeout
        }
        let raster = try EaselRaster(data: Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGPQyAv4DwADjgHmDCzF+wAAAABJRU5ErkJggg==")!)
        let geometry = EaselCaptureGeometry(viewport: try EaselCaptureViewport(width: 800, height: 600, scrollX: 0, scrollY: 0, pageZoom: 1), crop: try EaselCaptureCrop(x: 0, y: 0, width: 1, height: 1))
        let tab = try store.createEasel(), added = try store.addEaselImage(raster, to: store.easelImageDestination(for: tab), sourceURL: address.absoluteString, sourceTitle: "Saved source", liveGeometry: geometry)
        let original = try EaselItem(id: added.id, frame: EaselFrame(x: 60, y: 60, width: 600, height: 500), content: added.content)
        _ = try store.editEasel(in: tab, expectedRevision: store.easelContext(for: tab)!.easel.revision, edits: [.replace(original)])
        let oldWindow = OutputFixtureWindow(contentRect: window.contentLayoutRect, styleMask: [.titled], backing: .buffered, defer: false)
        oldWindow.isReleasedWhenClosed = false
        let oldCanvas = EaselCanvasView(store: store, tabID: tab); oldCanvas.frame = oldWindow.contentLayoutRect; oldWindow.contentView = oldCanvas
        defer { oldWindow.contentView = nil; oldWindow.close() }
        let canvas = EaselCanvasView(store: store, tabID: tab); canvas.frame = window.contentLayoutRect; window.contentView = canvas
        window.orderFrontRegardless()
        let card = canvas.cards[original.id]!, key = EaselLivePageKey(tabID: tab, itemID: original.id)
        guard let controls = card.liveControls else { throw EaselError.invalidContent }
        var requests: [(EaselLivePageKey, Bool)] = [], busy = false
        let coordinator = EaselCaptureCoordinator()
        store.liveCapturePreviewRequested = { capture, replace in
            requests.append((capture, replace))
            if !replace { coordinator.capture(liveCapture: capture, store: store, window: window, replacingSource: false) }
        }
        store.liveCapturePreviewIsBusy = { busy || coordinator.isBusy(in: $0) }
        controls.refresh()
        func item(_ id: String) -> NSMenuItem { controls.actionsButton.menu!.items.first { $0.identifier?.rawValue == "alcove.capture." + id }! }
        func choose(_ id: String) { let menu = controls.actionsButton.menu!; menu.performActionForItem(at: menu.index(of: item(id))) }
        func hit(_ point: NSPoint) -> NSView? { window.contentView!.hitTest(window.contentView!.superview!.convert(point, from: nil)) }
        check(store.liveCapturePage(for: key) == nil && controls.playStopButton.isEnabled && controls.playStopButton.accessibilityLabel()?.contains("Play") == true,
              "An offline capture offers accessible Play without loading a webpage")
        controls.playStopButton.performClick(nil)
        try await wait { store.liveCapturePage(for: key)?.web.map { !$0.isLoading && $0.url == address } == true }
        let record = store.liveCapturePage(for: key)!, web = record.web!, document = store.documentIdentity(for: web)
        controls.refresh()
        check(web.navigationDelegate === store && web.uiDelegate === store && store.views[record.id] === web,
              "The native Play button mounts the actual configured and registered browser webpage")
        check(controls.playStopButton.toolTip?.lowercased().contains("close") == true && controls.playStopButton.accessibilityLabel()?.lowercased().contains("close") == true,
              "Playing exposes a Stop action that explicitly says it closes the live page")
        oldCanvas.reconcile(); canvas.reconcile(); canvas.layoutSubtreeIfNeeded()
        check(canvas.cards[original.id] === card && card.liveControls === controls && store.views[record.id] === web && web.window === window && store.documentIdentity(for: web) === document,
              "Native redraw preserves the controls, capture card and real webpage")
        let bodyHit = hit(web.convert(NSPoint(x: 400, y: 300), to: nil))
        check(bodyHit === web || bodyHit?.isDescendant(of: web) == true, "The native controls let webpage hit testing pass through their empty body")
        choose("update-preview")
        check(requests.count == 1 && requests[0].0 == key && requests[0].1 == false, "Update Preview routes the exact playing card to the shared capture pipeline")
        try await wait { !coordinator.isBusy(in: window) }
        check(canvas.context!.easel.items.first!.content.previewAssetID != original.content.previewAssetID && canvas.undoManager?.canUndo == true && oldCanvas.undoManager?.canUndo == false,
              "The visible card's update saves a real snapshot and registers Undo only in its mounted canvas")
        busy = true; controls.refresh()
        check(!item("update-preview").isEnabled && !item("replace-source").isEnabled && controls.playStopButton.isEnabled,
              "A busy capture window prevents duplicate preview requests while keeping Stop available")
        busy = false; controls.refresh()
        var other = URLComponents(url: address, resolvingAgainstBaseURL: false)!; other.host = "localhost"; other.path = "/next"
        let next = other.url!; store.loadWebsite(web, to: next)
        try await wait { !web.isLoading && web.url == next }; controls.refresh()
        check(controls.currentOriginLabel.stringValue.contains("localhost") && !controls.currentOriginLabel.isHidden,
              "A playing card labels the actual current live origin after navigation")
        guard case .liveCapture(let saved) = store.easelContext(for: tab)!.easel.items.first!.content else { throw EaselError.invalidContent }
        check(saved.sourceURL == address.absoluteString, "Live origin changes never silently rewrite the saved source")
        check(!item("update-preview").isEnabled && item("replace-source").isEnabled,
              "A different live address requires explicit Replace Source")
        choose("replace-source")
        check(requests.count == 2 && requests[1].0 == key && requests[1].1, "Replace Source routes explicit replacement intent for this same card")
        choose("open-source")
        check(store.tab(store.selectedID!)?.url == address.absoluteString && store.views[record.id] === web,
              "Open Saved Source opens the saved address while preserving the independent live webpage")
        store.select(tab); canvas.reconcile()
        let latest = canvas.context!.easel.items.first!, resizedDocument = store.documentIdentity(for: web)
        let tiny = try EaselItem(id: original.id, frame: EaselFrame(x: 60, y: 60, width: 40, height: 40), content: latest.content)
        _ = try canvas.commit([.replace(tiny)], expected: canvas.context!.easel.revision, name: "Resize Card")
        canvas.layoutSubtreeIfNeeded(); controls.refresh(); controls.layoutSubtreeIfNeeded()
        check(controls.playStopButton.isHidden && !controls.actionsButton.isHidden && controls.bounds.contains(controls.actionsButton.frame),
              "A forty-point capture retains its complete compact native actions menu")
        check(item("playback").isEnabled && item("open-source").isEnabled, "Compact playback and saved-source actions remain available")
        check(hit(card.convert(NSPoint(x: 6, y: 10), to: nil))?.accessibilityLabel()?.contains("Move card") == true && hit(card.convert(NSPoint(x: 34, y: 34), to: nil))?.accessibilityLabel()?.contains("Resize card") == true,
              "Compact move and resize handles remain separately reachable beside the menu")
        check(store.views[record.id] === web && !store.isCurrentLiveCapture(web, focused: false),
              "A tiny hidden web body retains its runtime page without claiming visible-page authority")
        let large = try EaselItem(id: original.id, frame: original.frame, content: latest.content)
        _ = try canvas.commit([.replace(large)], expected: canvas.context!.easel.revision, name: "Resize Card")
        canvas.layoutSubtreeIfNeeded(); controls.refresh()
        check(store.views[record.id] === web && store.documentIdentity(for: web) === resizedDocument && web.bounds.size == NSSize(width: 800, height: 600),
              "Resizing back restores the same live page at its original native viewport")
        _ = canvas.setDrawingTool(.pen); controls.refresh()
        check(!card.allowsLiveInput && controls.playStopButton.isEnabled, "Drawing mode removes webpage input while retaining explicit Stop")
        controls.playStopButton.performClick(nil)
        try await wait { store.liveCapturePage(for: key) == nil }; controls.refresh()
        check(card.liveContent == nil && card.imageContent?.isHidden == false && !controls.playStopButton.isEnabled,
              "Native Stop closes the webpage, restores the fallback and keeps Play out of ink mode")
        _ = canvas.setDrawingTool(.select); controls.refresh()
        try await wait { controls.refresh(); return controls.playStopButton.isEnabled }
        check(controls.playStopButton.isEnabled, "Returning to Select restores deliberate Play")
        _ = try canvas.commit([.remove([original.id])], expected: canvas.context!.easel.revision, name: "Delete Card")
        controls.refresh(); controls.playStopButton.performClick(nil)
        check(store.liveCapturePage(for: key) == nil && !controls.playStopButton.isEnabled,
              "A retained obsolete native control cannot restart a removed capture")
        check(!FileManager.default.fileExists(atPath: root.path), "Private native capture controls create no normal metadata directory")
        print("Easel live controls checks: \(checks) checked, \(failures) failed")
        if failures != 0 { exit(1) }
    }
}
