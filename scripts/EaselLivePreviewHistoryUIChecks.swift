import AppKit
import WebKit
import CryptoKit
import ScreenCaptureKit
import BrowserCore

private struct OwnedWindowCaptureError: Error, CustomStringConvertible {
    let description: String
}

@MainActor private enum NativeOwnedWindowCapture {
    static func capture(_ window: NSWindow, kind: String, directory: String) async throws {
        guard #available(macOS 14.4, *) else {
            throw OwnedWindowCaptureError(description: "The own-process compositor fixture requires macOS14.4 or later")
        }
        let broadAccessBefore = CGPreflightScreenCaptureAccess()
        guard window.isVisible, window.windowNumber > 0 else {
            throw OwnedWindowCaptureError(description: "The owned native window is not visible")
        }
        // Apple's public API supplies only content this process may capture
        // without TCC consent. Never enumerate broader desktop content.
        let pid = ProcessInfo.processInfo.processIdentifier, ownedWindowID = CGWindowID(window.windowNumber)
        var captured: CGImage?
        for attempt in 0..<3 {
            guard window.isVisible else { throw OwnedWindowCaptureError(description: "The owned capture window was closed") }
            let content = try await SCShareableContent.currentProcess
            guard let owned = content.windows.first(where: {
                $0.windowID == ownedWindowID && $0.owningApplication?.processID == pid
            }) else {
                throw OwnedWindowCaptureError(description: "The exact owned window is unavailable to the OS compositor")
            }
            let configuration = SCStreamConfiguration()
            configuration.width = Int(owned.frame.width.rounded(.up))
            configuration.height = Int(owned.frame.height.rounded(.up))
            configuration.showsCursor = false
            do {
                captured = try await SCScreenshotManager.captureImage(
                    contentFilter: SCContentFilter(desktopIndependentWindow: owned), configuration: configuration)
                break
            } catch {
                let native = error as NSError
                guard attempt < 2, native.domain == "com.apple.ScreenCaptureKit.SCStreamErrorDomain", native.code == -3812 else { throw error }
                // A newly attached sheet can precede its compositor surface.
                // Re-query only this same owned window after a bounded wait.
                print("OWNED_WINDOW_COMPOSITOR_RETRY", kind, attempt + 1)
                try await Task.sleep(for: .milliseconds(150))
            }
        }
        guard let image = captured else { throw OwnedWindowCaptureError(description: "No owned-window image was returned") }
        guard image.width >= 400, image.height >= 300,
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw OwnedWindowCaptureError(description: "The OS compositor did not return a usable owned-window image")
        }
        let root = URL(fileURLWithPath: directory, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let name = kind + "-window.png"
        try png.write(to: root.appendingPathComponent(name), options: .atomic)
        let record: [String: Any] = ["method": "SCScreenshotManager.desktopIndependentWindow",
            "case": kind, "ownedProcessID": pid, "ownedWindowID": ownedWindowID,
            "width": image.width, "height": image.height,
            "sha256": SHA256.hash(data: png).map { String(format: "%02x", $0) }.joined(),
            "contentScope": "currentProcess", "permissionsRequested": false,
            "screenRecordingAlreadyGranted": broadAccessBefore,
            "screenRecordingStateUnchanged": CGPreflightScreenCaptureAccess() == broadAccessBefore]
        try JSONSerialization.data(withJSONObject: record, options: [.prettyPrinted, .sortedKeys])
            .write(to: root.appendingPathComponent(kind + "-window.json"), options: .atomic)
        print("OWNED_WINDOW_CAPTURE_COMPLETE", kind, image.width, image.height)
    }
}

private enum PreviewHistoryUIError: Error { case timeout(String), fixture }

/// Lifecycle-only: fullscreen begins through WKWebView's native JavaScript API.
/// Trusted activating mouse entry is a separate, still unqualified input gate.
@main struct EaselLivePreviewHistoryUIChecks {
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
        guard let value = ProcessInfo.processInfo.environment["ALCOVE_LIVE_CLOSE_URL"], let address = URL(string: value) else { throw PreviewHistoryUIError.fixture }
        let websites = try OwnedWebsiteStores(); guard await websites.cleanup() else { exit(1) }
        guard let screenshots = ProcessInfo.processInfo.environment["ALCOVE_PREVIEW_HISTORY_SCREENSHOT_DIR"] else { throw PreviewHistoryUIError.fixture }
        let historyMode = CommandLine.arguments.dropFirst().first == "history"
        let coldTabMode = CommandLine.arguments.dropFirst().first == "cold-tab"
        var checks = 0, failures = 0
        func check(_ value: Bool, _ message: String) { checks += 1; print("\(value ? "PASS" : "FAIL"): \(message)"); if !value { failures += 1 } }
        func eventually(seconds: Int = 15, _ condition: () async -> Bool) async -> Bool {
            let end = ContinuousClock.now.advanced(by: .seconds(seconds))
            while ContinuousClock.now < end { if await condition() { return true }; try? await Task.sleep(for: .milliseconds(15)) }
            return false
        }
        func require(_ label: String, _ condition: () async -> Bool) async throws {
            guard await eventually(condition) else { throw PreviewHistoryUIError.timeout(label) }
        }
        func enterFullscreen(_ web: WKWebView, store: BrowserStore, window: NSWindow, phase: String,
                             ordinaryTab: (id: UUID, profile: UUID)? = nil) async throws {
            guard let pageID = ordinaryTab?.id ?? store.liveCaptureID(for: web),
                  let url = web.url else {
                print("EASEL_FULLSCREEN_ENTRY", phase, "original page identity unavailable")
                throw PreviewHistoryUIError.fixture
            }
            let record = store.liveCapturePage(pageID)
            guard ordinaryTab != nil || record != nil else { throw PreviewHistoryUIError.fixture }
            let document = store.documentIdentity(for: web)
            let requestID = UUID().uuidString
            func ownsDocument() -> Bool {
                if let ordinaryTab {
                    return store.views[pageID] === web && web.navigationDelegate === store &&
                        store.focusedID == pageID && store.profileID(for: pageID) == ordinaryTab.profile &&
                        store.profileID(for: web) == ordinaryTab.profile &&
                        store.documentIdentity(for: web) === document && web.url == url
                }
                guard let record else { return false }
                return store.liveCapturePage(pageID) === record && record.web === web && store.liveCaptureID(for: web) == pageID &&
                    store.documentIdentity(for: web) === document && web.url == url
            }
            func isMounted() -> Bool {
                if ordinaryTab != nil {
                    return web.superview is SplitDropWebHost && store.isVisibleWebsite(web)
                }
                return store.isCurrentLiveCapture(web, focused: false)
            }
            func readyWindow() -> Bool {
                ownsDocument() && isMounted() && web.window === window &&
                    NSApp.isActive && window.isKeyWindow && window.isVisible && window.isOnActiveSpace &&
                    !web.isHiddenOrHasHiddenAncestor && !web.bounds.isEmpty && !web.isLoading &&
                    web.fullscreenState == .notInFullscreen && web.configuration.preferences.isElementFullscreenEnabled
            }
            func ownsFirstResponder() -> Bool {
                guard web.window === window, let responder = window.firstResponder as? NSView else { return false }
                return responder === web || responder.isDescendant(of: web)
            }
            func nativeState() -> [String: Any] {
                [
                    "pageID": pageID.uuidString, "documentID": document.uuidString, "ownsDocument": ownsDocument(),
                    "appActive": NSApp.isActive, "ownerWindow": window.windowNumber,
                    "viewWindow": web.window?.windowNumber ?? -1, "key": window.isKeyWindow,
                    "visible": window.isVisible, "activeSpace": window.isOnActiveSpace,
                    "ownsFirstResponder": ownsFirstResponder(),
                    "mounted": isMounted(), "viewHidden": web.isHiddenOrHasHiddenAncestor,
                    "frame": NSStringFromRect(web.frame), "bounds": NSStringFromRect(web.bounds), "pageZoom": web.pageZoom,
                    "loading": web.isLoading, "elementFullscreenEnabled": web.configuration.preferences.isElementFullscreenEnabled,
                    "state": Int(web.fullscreenState.rawValue), "borrowed": (web as? SplitDropWebView)?.websiteFullscreen?.isBorrowed ?? false
                ]
            }
            func report(_ stage: String, native: [String: Any], dom: [String: Any]?, focusAccepted: Bool? = nil) {
                var values: [String: Any] = ["phase": phase, "stage": stage, "native": native, "dom": dom as Any? ?? NSNull()]
                if let focusAccepted { values["focusAccepted"] = focusAccepted }
                let json = (try? JSONSerialization.data(withJSONObject: values, options: [.sortedKeys]))
                    .flatMap { String(data: $0, encoding: .utf8) }
                print("EASEL_FULLSCREEN_ENTRY", json ?? "observation unavailable")
            }
            let observeDOM = """
                (() => {
                    const element = document.getElementById('element');
                    const bounds = element?.getBoundingClientRect();
                    return {token: window.ownedDocument ?? null, visibility: document.visibilityState,
                        focused: document.hasFocus(), fullscreenEnabled: document.fullscreenEnabled,
                        connected: element?.isConnected ?? false,
                        fullscreenElement: document.fullscreenElement?.id ?? null,
                        bounds: bounds ? [bounds.x, bounds.y, bounds.width, bounds.height] : null};
                })()
                """
            var visibleDocument: [String: Any]?
            var focusAttempt: (token: String, accepted: Bool)?
            let ready = await eventually(seconds: 12) {
                guard ownsDocument(), !web.isLoading, focusAttempt?.accepted != false else { return false }
                visibleDocument = (try? await web.evaluateJavaScript(observeDOM)) as? [String: Any]
                guard readyWindow(), visibleDocument?["visibility"] as? String == "visible",
                      visibleDocument?["connected"] as? Bool == true, visibleDocument?["fullscreenEnabled"] as? Bool == true,
                      let token = visibleDocument?["token"] as? String else { return false }
                if let focusAttempt {
                    return focusAttempt.token == token && ownsFirstResponder() && visibleDocument?["focused"] as? Bool == true
                }
                report("before-focus", native: nativeState(), dom: visibleDocument)
                let accepted = window.makeFirstResponder(web)
                focusAttempt = (token, accepted)
                report("focus-operation", native: nativeState(), dom: nil, focusAccepted: accepted)
                return false
            }
            guard ready, readyWindow(), ownsFirstResponder(), let focusAttempt, focusAttempt.accepted else {
                report("readiness-failed", native: nativeState(), dom: visibleDocument)
                throw PreviewHistoryUIError.timeout("visible focused owned fullscreen document: " + phase)
            }
            let token = focusAttempt.token
            report("before-request", native: nativeState(), dom: visibleDocument)
            func requestObservation(_ probe: [String: Any]?) -> [String: Any]? {
                let before = probe?["before"] as? [String: Any]
                let after = probe?["after"] as? [String: Any]
                guard ownsDocument(), probe?["requestID"] as? String == requestID,
                      before?["token"] as? String == token, after?["token"] as? String == token else { return nil }
                return probe
            }
            let result: [String: Any]?
            do {
                result = try await web.callAsyncJavaScript("""
                    const snapshot = () => ({...\(observeDOM),
                        userActivation: navigator.userActivation?.isActive ?? null});
                    const probe = {requestID, before: snapshot(), requested: false};
                    if (probe.before.token !== expectedToken) throw new Error('Owned fullscreen document changed');
                    window.ownedEaselFullscreenRequest = probe;
                    try {
                        if (!probe.before.focused) throw new Error('Owned fullscreen document lost focus before the request');
                        probe.requested = true;
                        await document.getElementById('element').requestFullscreen();
                        return probe;
                    } catch (error) {
                        probe.rejection = {name: error.name, message: error.message};
                        throw error;
                    } finally {
                        probe.after = snapshot();
                    }
                    """, arguments: ["expectedToken": token, "requestID": requestID], in: nil, contentWorld: .page) as? [String: Any]
            } catch {
                let native = nativeState()
                let probe = ownsDocument() ?
                    (try? await web.evaluateJavaScript("window.ownedEaselFullscreenRequest ?? null")) as? [String: Any] : nil
                let observed = requestObservation(probe)
                let stage = observed?["requested"] as? Bool == false ? "focus-lost-before-request" : "request-rejected"
                report(stage, native: native, dom: observed)
                throw error
            }
            let observed = requestObservation(result)
            report("request-returned", native: nativeState(), dom: observed)
            guard observed != nil else { throw PreviewHistoryUIError.fixture }
        }
        func exerciseColdTab(store: BrowserStore, window: NSWindow, profile: UUID) async throws {
            guard !store.isPrivate, store.activeProfileID == profile else { throw PreviewHistoryUIError.fixture }
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
            let id = store.newTab(url: address)
            try await require("cold ordinary tab mounted in the original browser window") {
                guard let web = store.views[id] else { return false }
                return web.window === window && web.superview is SplitDropWebHost &&
                    store.profileID(for: web) == profile && web.url == address && !web.isLoading
            }
            guard let web = store.views[id] as? SplitDropWebView, let fullscreen = web.websiteFullscreen else {
                throw PreviewHistoryUIError.fixture
            }
            let document = store.documentIdentity(for: web)
            let observation = web.observe(\.fullscreenState, options: [.initial, .new]) { view, _ in
                print("EASEL_COLD_TAB_FULLSCREEN_STATE", view.fullscreenState.rawValue)
            }
            defer { observation.invalidate() }
            print("EASEL_COLD_TAB_PROCESS", ProcessInfo.processInfo.processIdentifier)
            print("EASEL_COLD_TAB_OWNER", window.windowNumber, profile.uuidString)
            try await enterFullscreen(web, store: store, window: window, phase: "cold ordinary tab",
                                      ordinaryTab: (id, profile))
            try await require("cold ordinary tab physically borrowed into fullscreen") {
                web.fullscreenState == .inFullscreen && fullscreen.isBorrowed &&
                    web.window != nil && web.window !== window &&
                    store.views[id] === web && store.documentIdentity(for: web) === document
            }
            print("EASEL_COLD_TAB_BORROWED", web.window?.windowNumber ?? -1)
            let restored = await withCheckedContinuation { continuation in
                fullscreen.exitForRetirement { continuation.resume(returning: $0) }
            }
            guard restored, web.fullscreenState == .notInFullscreen, !fullscreen.isBorrowed,
                  web.window === window, web.superview is SplitDropWebHost, store.views[id] === web,
                  store.documentIdentity(for: web) === document, web.url == address,
                  store.profileID(for: web) == profile else { throw PreviewHistoryUIError.fixture }
            print("EASEL_COLD_TAB_RESTORED", window.windowNumber)
        }
        func nativeHistoryAction(_ window: NSWindow, redo: Bool = false) -> Bool {
            let edit = NSApp.mainMenu?.items.first { $0.title == "Edit" }?.submenu
            let redoItem = edit?.items.first { $0.action == #selector(EaselCanvasDocumentView.redo(_:)) }
            let enabledBeforeUpdate = redoItem?.isEnabled == true
            // A direct performKeyEquivalent call skips the normal user-event
            // menu update. Use AppKit validation before routing the shortcut.
            // https://developer.apple.com/library/archive/documentation/Cocoa/Conceptual/MenuList/Articles/EnablingMenuItems.html
            edit?.update()
            let target = NSApp.target(forAction: #selector(EaselCanvasDocumentView.redo(_:)))
            print("NATIVE_MENU_ROUTE", redo ? "Redo" : "Undo", "active", NSApp.isActive, "key", window.isKeyWindow,
                  "firstResponder", String(describing: window.firstResponder), "redoEnabledBeforeUpdate", enabledBeforeUpdate, "redoEnabled", redoItem?.isEnabled == true,
                  "target", String(describing: target), "valid", redoItem.map { (target as? NSUserInterfaceValidations)?.validateUserInterfaceItem($0) == true } == true)
            guard NSApp.isActive, window.isKeyWindow else { return false }
            if redo {
                guard let edit, let redoItem, redoItem.isEnabled,
                      redoItem.keyEquivalent == "Z", redoItem.keyEquivalentModifierMask == .command,
                      let index = edit.items.firstIndex(where: { $0 === redoItem }) else { return false }
                // The stock NSMenu control demonstrates ambiguous synthetic
                // Shift matching. Exercise the actual Redo menu item instead;
                // physical Cmd-Shift-Z remains a separate qualification gate.
                edit.performActionForItem(at: index)
                return true
            }
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, characters: "z", charactersIgnoringModifiers: "z", isARepeat: false, keyCode: 6) else { return false }
            return NSApp.mainMenu?.performKeyEquivalent(with: event) == true
        }
        func exercise(failedSave: Bool = false) async throws {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("Alcove.PreviewHistoryUI." + UUID().uuidString)
            let key = SymmetricKey(size: .bits256)
            let writer = BrowserStore(isPrivate: false, dataRoot: root, keyProvider: { _ in
                return key
            })
            writer.preferences.onboardingCompleted = true; writer.onboardingVisible = false
            writer.preferences.archiveAfterDays = 0; writer.preferences.suspendTabs = false; writer.preferences.automaticUpdateChecks = false
            let profile = try writer.createProfile(name: "Owned fullscreen item")
            try websites.register(profile)
            let delegate = AppDelegate(), owner = delegate.makeOwner(writer)
            delegate.normalOwner = owner; delegate.buildMenu(); delegate.openPrimary(owner)
            guard let window = delegate.primaryOwners.first(where: { $0.value === owner })?.key,
                  let store = delegate.windows[window] else { throw PreviewHistoryUIError.fixture }
            defer {
                for owned in Array(delegate.windows.keys) { owned.contentView = nil; owned.close() }
                owner.shutdown(); writer.shutdown(); try? FileManager.default.removeItem(at: root)
            }
            window.makeKeyAndOrderFront(nil); NSApp.activate()
            try await require("first real normal window") { window.isKeyWindow && NSApp.isActive }
            delegate.newBrowserWindow()
            guard let editWindow = delegate.primaryOwners.first(where: { $0.value === owner && $0.key !== window })?.key,
                  let editing = delegate.windows[editWindow], editing !== store else { throw PreviewHistoryUIError.fixture }
            if coldTabMode {
                try await exerciseColdTab(store: store, window: window, profile: profile)
                return
            }
            let scope = "Native-preview" + (failedSave ? " failed-save" : " save")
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
            guard let canvas = delegate.easelCanvas(in: window) else { throw PreviewHistoryUIError.fixture }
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
            guard let editCanvas = delegate.easelCanvas(in: editWindow) else { throw PreviewHistoryUIError.fixture }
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
            try await enterFullscreen(web, store: store, window: window, phase: "initial")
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
            let nativePreview = environment.preview
            environment.preview = { source, captured, choiceWindow, accept in
                nativePreview(source, captured, choiceWindow) { choice in
                    if let choice {
                        choiceSeen = true; chosenRaster = choice.raster; chosenGeometry = choice.liveGeometry
                    }
                    do { try accept(choice) }
                    catch { chooserFailure = error; throw error }
                }
            }
            let coordinator = EaselCaptureCoordinator(environment: environment)
            coordinator.capture(liveCapture: EaselLivePageKey(tabID: editTab, itemID: items[0].id), store: editing, window: editWindow, replacingSource: true)
            check(coordinator.isBusy(in: editWindow) && store.easelContext(for: tab)?.easel == original,
                  "\(scope) starts the actual native snapshot without prematurely changing the shared saved card")
            try await require("real native source replacement sheet") {
                editWindow.attachedSheet?.isVisible == true && editWindow.attachedSheet?.isKeyWindow == true
            }
            guard let panel = editWindow.attachedSheet else { throw PreviewHistoryUIError.fixture }
            check(panel is NSPanel && panel.title == "Replace Capture Source" && panel.sheetParent === editWindow,
                  "\(scope) presents the real native source replacement sheet in its exact owning window")
            let captureName = failedSave ? "native-failed-save" : "native-save"
            try await NativeOwnedWindowCapture.capture(panel, kind: captureName + "-sheet", directory: screenshots)
            for down in [true, false] {
                guard let event = NSEvent.keyEvent(with: down ? .keyDown : .keyUp, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: panel.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36) else { throw PreviewHistoryUIError.fixture }
                NSApp.postEvent(event, atStart: false)
            }
            let finished = await eventually(seconds: 8) {
                if chooserFailure != nil { return true }
                guard !coordinator.isBusy(in: editWindow), editWindow.attachedSheet == nil, editWindow.isKeyWindow else { return false }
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
            let physicallyReturned = await eventually(seconds: 2) {
                web.fullscreenState == .notInFullscreen && (web as? SplitDropWebView)?.websiteFullscreen?.isBorrowed != true
            }
            check(physicallyReturned && presentationWindow?.isVisible == false,
                  "\(scope) returns the other window's genuinely borrowed page before publication")
            try await NativeOwnedWindowCapture.capture(editWindow, kind: captureName + "-window", directory: screenshots)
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
            } else if !historyMode {
                let undoWasAvailable = editCanvas.undoManager?.canUndo == true
                editCanvas.undoManager?.undo()
                check(undoWasAvailable && store.easelContext(for: tab)?.easel.items.contains(items[0]) == true &&
                    editing.easelContext(for: editTab)?.easel.items.contains(items[0]) == true &&
                    store.liveCapturePage(for: EaselLivePageKey(tabID: tab, itemID: items[0].id)) == nil && editing.views[editID] === editWeb,
                      "\(scope) Undo restores the shared offline definition without reviving the other window's retired page")
            } else {
                guard let publishedBoard = editing.easelContext(for: editTab)?.easel else { throw PreviewHistoryUIError.fixture }
                for redo in [false, true] {
                    let operation = redo ? "Redo" : "Undo", desired = redo ? publishedBoard : original
                    window.makeKeyAndOrderFront(nil)
                    try await require("live source canvas before history") { window.isKeyWindow && delegate.easelCanvas(in: window) === canvas }
                    let replay = try store.playEaselCapture(EaselLivePageKey(tabID: tab, itemID: items[0].id), in: canvas)
                    try await require("real replayed history document") {
                        guard !replay.isLoading else { return false }
                        return (try? await replay.evaluateJavaScript("window.ownedDocument")) as? String != nil
                    }
                    let replayID = store.liveCaptureID(for: replay)!
                    try await enterFullscreen(replay, store: store, window: window, phase: operation + " replay")
                    try await require("real replayed history fullscreen") { replay.fullscreenState == .inFullscreen && (replay as? SplitDropWebView)?.websiteFullscreen?.isBorrowed == true }
                    let replayWindow = replay.window
                    editWindow.makeKeyAndOrderFront(nil)
                    try await require("key canvas owning the history command") { editWindow.isKeyWindow && replay.fullscreenState == .inFullscreen }
                    guard editWindow.makeFirstResponder(editCanvas.canvas) else { throw PreviewHistoryUIError.fixture }
                    let before = editing.easelContext(for: editTab)!.easel
                    let available = redo ? editCanvas.undoManager?.canRedo == true : editCanvas.undoManager?.canUndo == true
                    check(available && store.views[replayID] === replay && replayWindow !== window,
                          "\(operation) begins with the genuine native history entry and another window's borrowed replay")
                    let handled = nativeHistoryAction(editWindow, redo: redo)
                    print("NATIVE_HISTORY_MENU", operation, "handled", handled, "pending", editCanvas.hasPendingSelectionEdit, "undo", editCanvas.undoManager?.canUndo == true, "redo", editCanvas.undoManager?.canRedo == true)
                    let stillAvailable = redo ? editCanvas.undoManager?.canRedo == true : editCanvas.undoManager?.canUndo == true
                    check(handled && stillAvailable && editCanvas.hasPendingSelectionEdit && editing.easelContext(for: editTab)?.easel == before,
                          "\(operation) defers its native menu action without consuming history or publishing before return")
                    let completed = await eventually(seconds: 6) {
                        guard !editCanvas.hasPendingSelectionEdit, let value = editing.easelContext(for: editTab)?.easel else { return false }
                        return value.items == desired.items && value.title == desired.title
                    }
                    check(completed && editing.easelContext(for: editTab)?.easel.revision != before.revision,
                          "\(operation) commits the requested history snapshot after the real native return")
                    check(replay.fullscreenState == .notInFullscreen && (replay as? SplitDropWebView)?.websiteFullscreen?.isBorrowed != true && replayWindow?.isVisible == false,
                          "\(operation) restores the genuinely borrowed native view before publishing history")
                    let token = (try? await editWeb.evaluateJavaScript("window.ownedDocument")) as? String
                    check(store.views[replayID] == nil && replay.navigationDelegate == nil && replay.superview == nil && editing.views[editID] === editWeb && token == editToken && editing.documentIdentity(for: editWeb) === editDocument,
                          "\(operation) retires the obsolete replay and preserves the editing window's exact actual document")
                    let siblingNow = try await sibling.evaluateJavaScript("window.ownedDocument") as? String
                    check(store.views[siblingID] === sibling && store.documentIdentity(for: sibling) === siblingDocument && siblingNow == siblingToken,
                          "\(operation) preserves the independent third live document")
                    check(editWindow.isKeyWindow && window.isVisible && editWindow.isVisible,
                          "\(operation) keeps both native browser windows open and retains the editor's focus")
                    let wanted = desired.items.first { $0.id == items[0].id }!
                    let wantedData = redo ? chosenRaster?.data : raster.data
                    check(try assets.read(wanted.content.previewAssetID!) == wantedData,
                          "\(operation) retains the correct protected offline preview")
                    let inverse = redo ? editCanvas.undoManager?.canUndo == true : editCanvas.undoManager?.canRedo == true
                    check(inverse && store.liveCapturePage(for: EaselLivePageKey(tabID: tab, itemID: items[0].id)) == nil,
                          "\(operation) registers the native inverse action without automatically restarting the retired page")
                    try await NativeOwnedWindowCapture.capture(editWindow, kind: redo ? "redo" : "undo", directory: screenshots)
                    guard await store.stopEaselCapture(EaselLivePageKey(tabID: tab, itemID: items[0].id)) else { throw PreviewHistoryUIError.fixture }
                }
            }
            check(try Data(contentsOf: writer.sessionURL).range(of: Data(newerURL.absoluteString.utf8)) == nil,
                  "\(scope) keeps normal saved source data protected")
            coordinator.cancel(in: editWindow)
            if let fullscreen = (web as? SplitDropWebView)?.websiteFullscreen,
               fullscreen.isBorrowed || web.fullscreenState != .notInFullscreen {
                let restored = await withCheckedContinuation { continuation in fullscreen.exitForRetirement { continuation.resume(returning: $0) } }
                guard restored else { throw PreviewHistoryUIError.timeout("owned preview cleanup") }
            }
            try await store.retireEaselLivePages(tabID: tab)
            try await editing.retireEaselLivePages(tabID: editTab)
            withExtendedLifetime((delegate, owner, canvas, editCanvas, coordinator)) {}
        }
        let failedSheetMode = CommandLine.arguments.dropFirst().first == "failed-sheet"
        try await exercise(failedSave: failedSheetMode)
        guard await websites.cleanup() else { exit(1) }
        if coldTabMode {
            print("EASEL_COLD_TAB_PROBE_COMPLETE")
            exit(0)
        }
        print("Easel live preview \(historyMode ? "history UI" : failedSheetMode ? "failed sheet UI" : "sheet UI") checks: \(checks) checked, \(failures) failed")
        exit(failures == 0 ? 0 : 1)
    }
}
