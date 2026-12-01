import AppKit
import WebKit
import CryptoKit
import BrowserCore

private enum SharedPreviewError: Error { case timeout(String), fixture }

/// Lifecycle-only: fullscreen begins through WKWebView's native JavaScript API.
/// Trusted activating mouse entry is a separate, still unqualified input gate.
@main struct EaselLiveSharedPreviewChecks {
    @MainActor static func main() {
        setbuf(stdout, nil)
        NSApplication.shared.setActivationPolicy(.regular)
        Task { @MainActor in
            do { try await run() }
            catch { print("FAIL: Owned item fullscreen fixture:", error); exit(1) }
        }
        NSApplication.shared.run()
        print("FAIL: Fullscreen close event loop ended before its summary"); exit(1)
    }

    @MainActor static func run() async throws {
        guard let value = ProcessInfo.processInfo.environment["ALCOVE_LIVE_CLOSE_URL"], let address = URL(string: value) else { throw SharedPreviewError.fixture }
        let websites = try OwnedWebsiteStores(); guard await websites.cleanup() else { exit(1) }
        var checks = 0, failures = 0
        func check(_ value: Bool, _ message: String) { checks += 1; print("\(value ? "PASS" : "FAIL"): \(message)"); if !value { failures += 1 } }
        func eventually(seconds: Int = 15, _ condition: () async -> Bool) async -> Bool {
            let end = ContinuousClock.now.advanced(by: .seconds(seconds))
            while ContinuousClock.now < end { if await condition() { return true }; try? await Task.sleep(for: .milliseconds(15)) }
            return false
        }
        func require(_ label: String, _ condition: () async -> Bool) async throws {
            guard await eventually(condition) else { throw SharedPreviewError.timeout(label) }
        }
        func shortcut(_ window: NSWindow) -> Bool {
            guard NSApp.isActive, window.isKeyWindow,
                  let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, characters: "w", charactersIgnoringModifiers: "w", isARepeat: false, keyCode: 13) else { return false }
            return NSApp.mainMenu?.performKeyEquivalent(with: event) == true
        }
        func exercise(failedSave: Bool = false) async throws {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("Alcove.SharedPreview." + UUID().uuidString)
            let key = SymmetricKey(size: .bits256)
            let writer = BrowserStore(isPrivate: false, dataRoot: root, keyProvider: { _ in
                return key
            })
            writer.preferences.onboardingCompleted = true; writer.onboardingVisible = false
            writer.preferences.archiveAfterDays = 0; writer.preferences.suspendTabs = false; writer.preferences.automaticUpdateChecks = false
            try websites.register(try writer.createProfile(name: "Owned fullscreen item"))
            let delegate = AppDelegate(), owner = delegate.makeOwner(writer)
            delegate.normalOwner = owner; delegate.buildMenu(); delegate.openPrimary(owner)
            guard let window = delegate.primaryOwners.first(where: { $0.value === owner })?.key,
                  let store = delegate.windows[window] else { throw SharedPreviewError.fixture }
            defer {
                for owned in Array(delegate.windows.keys) { owned.contentView = nil; owned.close() }
                owner.shutdown(); writer.shutdown(); try? FileManager.default.removeItem(at: root)
            }
            window.makeKeyAndOrderFront(nil); NSApp.activate()
            try await require("first real normal window") { window.isKeyWindow && NSApp.isActive }
            delegate.newBrowserWindow()
            guard let editWindow = delegate.primaryOwners.first(where: { $0.value === owner && $0.key !== window })?.key,
                  let editing = delegate.windows[editWindow], editing !== store else { throw SharedPreviewError.fixture }
            let scope = "Shared-preview" + (failedSave ? " failed-save" : " delete")
            let raster = try EaselRaster(data: Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGPQyAv4DwADjgHmDCzF+wAAAABJRU5ErkJggg==")!)
            let geometry = EaselCaptureGeometry(viewport: try EaselCaptureViewport(width: 800, height: 600, scrollX: 0, scrollY: 0, pageZoom: 1), crop: try EaselCaptureCrop(x: 0, y: 0, width: 1, height: 1))
            let tab = try store.createEasel(title: "Owned fullscreen item board")
            var items: [EaselItem] = []
            for offset in 0..<2 {
                let added = try store.addEaselImage(raster, to: store.easelImageDestination(for: tab), sourceURL: address.absoluteString, sourceTitle: "Owned fullscreen item", liveGeometry: geometry)
                let item = try EaselItem(id: added.id, frame: EaselFrame(x: 45 + Double(offset) * 650, y: 40, width: 620, height: 490), content: added.content)
                _ = try store.editEasel(in: tab, expectedRevision: store.easelContext(for: tab)!.easel.revision, edits: [.replace(item)])
                items.append(item)
            }
            window.makeKeyAndOrderFront(nil); NSApp.activate()
            try await require("actual active item canvas") { NSApp.isActive && window.isKeyWindow && delegate.easelCanvas(in: window) != nil }
            guard let canvas = delegate.easelCanvas(in: window) else { throw SharedPreviewError.fixture }
            let pages = try items.map { try store.playEaselCapture(EaselLivePageKey(tabID: tab, itemID: $0.id), in: canvas) }
            try await require("actual live item documents") {
                for web in pages { if web.isLoading { return false }; if (try? await web.evaluateJavaScript("window.ownedDocument")) as? String == nil { return false } }
                return true
            }
            let web = pages[0], sibling = pages[1], id = store.liveCaptureID(for: pages[0])!, siblingID = store.liveCaptureID(for: pages[1])!
            let document = store.documentIdentity(for: web), siblingDocument = store.documentIdentity(for: sibling)
            let siblingToken = try await sibling.evaluateJavaScript("window.ownedDocument") as? String
            let original = store.easelContext(for: tab)!.easel, assets = try store.easelAssets(for: store.profileID(for: tab)!)
            let editSpace = try editing.createSpace(name: "Other window board", profileID: store.profileID(for: tab)!)
            let editTab = try editing.openEasel(original.id, in: editSpace)
            editWindow.makeKeyAndOrderFront(nil)
            try await require("independent actual editing canvas") { editWindow.isKeyWindow && delegate.easelCanvas(in: editWindow)?.tabID == editTab }
            guard let editCanvas = delegate.easelCanvas(in: editWindow) else { throw SharedPreviewError.fixture }
            let editWeb = try editing.playEaselCapture(EaselLivePageKey(tabID: editTab, itemID: items[0].id), in: editCanvas)
            try await require("independent same-card document") {
                guard !editWeb.isLoading else { return false }
                return (try? await editWeb.evaluateJavaScript("window.ownedDocument")) as? String != nil
            }
            let oldEditingToken = try await editWeb.evaluateJavaScript("window.ownedDocument") as? String
            let newerURL = address.appendingPathComponent("owned-preview-replacement")
            editing.loadWebsite(editWeb, to: newerURL)
            try await require("newer real editing document") {
                guard !editWeb.isLoading, editWeb.url == newerURL else { return false }
                let token = (try? await editWeb.evaluateJavaScript("window.ownedDocument")) as? String
                return token != nil && token != oldEditingToken
            }
            let editID = editing.liveCaptureID(for: editWeb)!, editDocument = editing.documentIdentity(for: editWeb)
            let editToken = try await editWeb.evaluateJavaScript("window.ownedDocument") as? String
            check(editWeb !== web && editID != id && editing.windowGroup === store.windowGroup,
                  "\(scope) uses independent registered pages in two real windows of one normal group")
            window.makeKeyAndOrderFront(nil)
            try await require("source fullscreen window") { window.isKeyWindow }
            _ = try await web.callAsyncJavaScript("await document.getElementById('element').requestFullscreen();return true;", contentWorld: .page)
            try await require("actual borrowed item fullscreen") { web.fullscreenState == .inFullscreen && (web as? SplitDropWebView)?.websiteFullscreen?.isBorrowed == true }
            let presentationWindow = web.window
            check(presentationWindow !== window && web.navigationDelegate === store,
                  "\(scope) begins with a real registered item borrowed into native fullscreen")
            editWindow.makeKeyAndOrderFront(nil)
            try await require("other window while source is genuinely borrowed") {
                editWindow.isKeyWindow && web.fullscreenState == .inFullscreen && (web as? SplitDropWebView)?.websiteFullscreen?.isBorrowed == true
            }
            writer.flush(); let saved = try Data(contentsOf: writer.sessionURL)
            if failedSave { writer.vault = MetadataStore(url: root, key: key) }
            var chooserFailure: Error?, chosenRaster: EaselRaster?, chosenGeometry: EaselCaptureGeometry?
            var choiceSeen = false
            var environment = EaselCaptureEnvironment.live
            environment.preview = { source, captured, choiceWindow, accept in
                guard choiceWindow === editWindow, let viewport = source.capturedViewport else {
                    chooserFailure = SharedPreviewError.fixture; return {}
                }
                choiceSeen = true; chosenRaster = captured
                let capture = EaselCaptureGeometry(viewport: viewport, crop: geometry.crop)
                chosenGeometry = capture
                do { try accept(EaselCaptureChoice(raster: captured, destination: .existing(id: original.id, revision: original.revision), liveGeometry: capture)) }
                catch { chooserFailure = error }
                return {}
            }
            let coordinator = EaselCaptureCoordinator(environment: environment)
            coordinator.capture(liveCapture: EaselLivePageKey(tabID: editTab, itemID: items[0].id), store: editing, window: editWindow, replacingSource: true)
            check(coordinator.isBusy(in: editWindow) && store.easelContext(for: tab)?.easel == original,
                  "\(scope) starts the actual native snapshot without prematurely changing the shared saved card")
            let finished = await eventually(seconds: 8) {
                if chooserFailure != nil { return true }
                guard !coordinator.isBusy(in: editWindow) else { return false }
                if failedSave { return !writer.savingEnabled }
                guard case .liveCapture(let value) = editing.easelContext(for: editTab)?.easel.items.first(where: { $0.id == items[0].id })?.content else { return false }
                return value.sourceURL == newerURL.absoluteString
            }
            if let chooserFailure {
                print("SHARED_PREVIEW_ACCEPTANCE_ERROR", scope, chooserFailure.localizedDescription)
                coordinator.cancel(in: editWindow)
            }
            check(choiceSeen && chosenRaster.map { $0.pixelWidth > 1 && $0.pixelHeight > 1 && $0.data != raster.data } == true && chosenGeometry != nil,
                  "\(scope) accepts actual WebKit snapshot pixels and the captured viewport through the real preview callback")
            check(finished && chooserFailure == nil && !coordinator.isBusy(in: editWindow) && (failedSave ? !writer.savingEnabled : writer.savingEnabled),
                  "\(scope) completes the accepted deferred publication or its real durable-save failure")
            let returnBegan = ProcessInfo.processInfo.systemUptime
            print("OWNED_RETURN_BEGIN", scope, "fullscreen", web.fullscreenState.rawValue,
                  "borrowed", (web as? SplitDropWebView)?.websiteFullscreen?.isBorrowed == true,
                  "presentationVisible", presentationWindow?.isVisible == true,
                  "physicalWindow", web.window?.windowNumber ?? -1,
                  "writerSaving", writer.savingEnabled, "sourceMessage", store.message ?? "nil", "editorMessage", editing.message ?? "nil")
            let physicallyReturned = await eventually(seconds: 2) {
                web.fullscreenState == .notInFullscreen && (web as? SplitDropWebView)?.websiteFullscreen?.isBorrowed != true
            }
            print("OWNED_RETURN_END", scope, "ready", physicallyReturned,
                  "elapsedMs", (ProcessInfo.processInfo.systemUptime - returnBegan) * 1000,
                  "fullscreen", web.fullscreenState.rawValue,
                  "borrowed", (web as? SplitDropWebView)?.websiteFullscreen?.isBorrowed == true,
                  "presentationVisible", presentationWindow?.isVisible == true,
                  "physicalWindow", web.window?.windowNumber ?? -1)
            check(physicallyReturned && presentationWindow?.isVisible == false,
                  "\(scope) returns the other window's genuinely borrowed page before publication")
            let updatedItem = editing.easelContext(for: editTab)?.easel.items.first { $0.id == items[0].id }
            let updated: EaselLiveCapture? = { if case .liveCapture(let value) = updatedItem?.content { return value }; return nil }()
            let published = updated?.sourceURL == newerURL.absoluteString && updated?.viewport == chosenGeometry?.viewport && updated?.crop == chosenGeometry?.crop && updatedItem?.frame == items[0].frame
            check(failedSave ? store.easelContext(for: tab)?.easel == original : published,
                  "\(scope) publishes only the successfully saved explicit source, viewport and crop")
            check(failedSave ? store.views[id] === web && store.documentIdentity(for: web) === document :
                store.views[id] == nil && store.liveCapturePage(id) == nil && web.navigationDelegate == nil && web.superview == nil,
                  "\(scope) preserves the other document on failure and retires it only after successful source replacement")
            let retainedEditingToken = (try? await editWeb.evaluateJavaScript("window.ownedDocument")) as? String
            let expectedDefinition = failedSave ? { if case .liveCapture(let value) = items[0].content { return value }; return nil }() : updated
            check(editing.views[editID] === editWeb && editing.documentIdentity(for: editWeb) === editDocument && retainedEditingToken == editToken && editing.liveCapturePage(editID)?.definition == expectedDefinition,
                  "\(scope) keeps and adopts the editing window's exact current document without reloading it")
            let keptToken = try await sibling.evaluateJavaScript("window.ownedDocument") as? String
            check(store.views[siblingID] === sibling && store.documentIdentity(for: sibling) === siblingDocument && keptToken == siblingToken,
                  "\(scope) preserves the source window's independent sibling document")
            check(editWindow.isKeyWindow && editWindow.isVisible && window.isVisible && NSApp.isRunning,
                  "\(scope) preserves both windows and the editor's actual focus")
            let newFallbackMatches = try updated.map { value in
                let bytes = try assets.read(value.previewAssetID)
                return value.previewAssetID != items[0].content.previewAssetID && bytes == chosenRaster?.data
            } ?? false
            check(try assets.read(items[0].content.previewAssetID!) == raster.data && (failedSave || newFallbackMatches),
                  "\(scope) retains its original fallback and publishes only its actual captured replacement pixels")
            if failedSave {
                check(try Data(contentsOf: writer.sessionURL) == saved && editCanvas.undoManager?.canUndo == false,
                      "\(scope) a failed save preserves protected bytes and creates no native Undo entry")
            } else {
                let undoWasAvailable = editCanvas.undoManager?.canUndo == true
                editCanvas.undoManager?.undo()
                check(undoWasAvailable && store.easelContext(for: tab)?.easel.items.contains(items[0]) == true &&
                    editing.easelContext(for: editTab)?.easel.items.contains(items[0]) == true &&
                    store.liveCapturePage(for: EaselLivePageKey(tabID: tab, itemID: items[0].id)) == nil && editing.views[editID] === editWeb,
                      "\(scope) Undo restores the shared offline definition without reviving the other window's retired page")
            }
            check(try Data(contentsOf: writer.sessionURL).range(of: Data(newerURL.absoluteString.utf8)) == nil,
                  "\(scope) keeps normal saved source data protected")
            coordinator.cancel(in: editWindow)
            if let fullscreen = (web as? SplitDropWebView)?.websiteFullscreen,
               fullscreen.isBorrowed || web.fullscreenState != .notInFullscreen {
                let restored = await withCheckedContinuation { continuation in fullscreen.exitForRetirement { continuation.resume(returning: $0) } }
                guard restored else { throw SharedPreviewError.timeout("owned preview cleanup") }
            }
            try await store.retireEaselLivePages(tabID: tab)
            try await editing.retireEaselLivePages(tabID: editTab)
            withExtendedLifetime((delegate, owner, canvas, editCanvas, coordinator)) {}
        }
        try await exercise()
        try await exercise(failedSave: true)
        guard await websites.cleanup() else { exit(1) }
        print("Easel live shared preview checks: \(checks) checked, \(failures) failed")
        exit(failures == 0 ? 0 : 1)
    }
}
