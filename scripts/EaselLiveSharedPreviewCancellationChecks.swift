import AppKit
import WebKit
import CryptoKit
import BrowserCore

private enum SharedPreviewCancellationError: Error { case timeout(String), fixture }

/// Lifecycle-only: fullscreen begins through WKWebView's native JavaScript API.
/// Trusted activating mouse entry is a separate, still unqualified input gate.
@main struct EaselLiveSharedPreviewCancellationChecks {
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
        guard let value = ProcessInfo.processInfo.environment["ALCOVE_LIVE_CLOSE_URL"], let address = URL(string: value) else { throw SharedPreviewCancellationError.fixture }
        let websites = try OwnedWebsiteStores(); guard await websites.cleanup() else { exit(1) }
        var checks = 0, failures = 0
        func check(_ value: Bool, _ message: String) { checks += 1; print("\(value ? "PASS" : "FAIL"): \(message)"); if !value { failures += 1 } }
        func eventually(seconds: Int = 15, _ condition: () async -> Bool) async -> Bool {
            let end = ContinuousClock.now.advanced(by: .seconds(seconds))
            while ContinuousClock.now < end { if await condition() { return true }; try? await Task.sleep(for: .milliseconds(15)) }
            return false
        }
        func require(_ label: String, _ condition: () async -> Bool) async throws {
            guard await eventually(condition) else { throw SharedPreviewCancellationError.timeout(label) }
        }
        func shortcut(_ window: NSWindow) -> Bool {
            guard NSApp.isActive, window.isKeyWindow,
                  let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, characters: "w", charactersIgnoringModifiers: "w", isARepeat: false, keyCode: 13) else { return false }
            return NSApp.mainMenu?.performKeyEquivalent(with: event) == true
        }
        func exercise(action: String) async throws {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("Alcove.SharedPreviewCancellation." + UUID().uuidString)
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
                  let store = delegate.windows[window] else { throw SharedPreviewCancellationError.fixture }
            defer {
                for owned in Array(delegate.windows.keys) { owned.contentView = nil; owned.close() }
                owner.shutdown(); writer.shutdown(); try? FileManager.default.removeItem(at: root)
            }
            window.makeKeyAndOrderFront(nil); NSApp.activate()
            try await require("first real normal window") { window.isKeyWindow && NSApp.isActive }
            delegate.newBrowserWindow()
            guard let editWindow = delegate.primaryOwners.first(where: { $0.value === owner && $0.key !== window })?.key,
                  let editing = delegate.windows[editWindow], editing !== store else { throw SharedPreviewCancellationError.fixture }
            let scope = "Shared-preview " + action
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
            guard let canvas = delegate.easelCanvas(in: window) else { throw SharedPreviewCancellationError.fixture }
            let pages = try items.map { try store.playEaselCapture(EaselLivePageKey(tabID: tab, itemID: $0.id), in: canvas) }
            print("OWNED_CANCELLATION_SETUP_BEGIN", scope, "uptime", ProcessInfo.processInfo.systemUptime)
            let loadingObservations = pages.enumerated().map { index, web in
                web.observe(\.isLoading, options: [.initial, .new]) { [weak web] _, _ in
                    Task { @MainActor in
                        guard let web else { return }
                        print("OWNED_CANCELLATION_LOADING", scope, index, "uptime", ProcessInfo.processInfo.systemUptime,
                              "loading", web.isLoading, "progress", web.estimatedProgress, "url", web.url?.absoluteString ?? "nil",
                              "window", web.window?.windowNumber ?? -1)
                    }
                }
            }
            defer { for observation in loadingObservations { observation.invalidate() } }
            do {
                try await require("actual live item documents") {
                    for web in pages { if web.isLoading { return false }; if (try? await web.evaluateJavaScript("window.ownedDocument")) as? String == nil { return false } }
                    return true
                }
            } catch {
                print("OWNED_CANCELLATION_SETUP_TIMEOUT", scope, "uptime", ProcessInfo.processInfo.systemUptime,
                      "active", NSApp.isActive, "keyWindow", window.isKeyWindow,
                      "saving", writer.savingEnabled, "message", store.message ?? "nil")
                for (index, web) in pages.enumerated() {
                    print("OWNED_CANCELLATION_SETUP_PAGE", index, "loading", web.isLoading, "progress", web.estimatedProgress,
                          "url", web.url?.absoluteString ?? "nil", "window", web.window?.windowNumber ?? -1,
                          "frame", NSStringFromRect(web.frame), "bounds", NSStringFromRect(web.bounds),
                          "registered", store.liveCaptureID(for: web) != nil, "delegateOwned", web.navigationDelegate === store,
                          "profileUnavailable", store.profileID(for: web).map { store.profileUnavailable($0) } ?? true,
                          "protectionTickets", store.websiteProtectionTickets.values.filter { $0.source.web === web }.count,
                          "extensionTickets", store.extensionNavigationTickets.values.filter { $0.source.web === web }.count)
                }
                throw error
            }
            let web = pages[0], sibling = pages[1], id = store.liveCaptureID(for: pages[0])!, siblingID = store.liveCaptureID(for: pages[1])!
            let document = store.documentIdentity(for: web), siblingDocument = store.documentIdentity(for: sibling)
            let originalOtherToken = try await web.evaluateJavaScript("window.ownedDocument") as? String
            let siblingToken = try await sibling.evaluateJavaScript("window.ownedDocument") as? String
            let original = store.easelContext(for: tab)!.easel, assets = try store.easelAssets(for: store.profileID(for: tab)!)
            let editSpace = try editing.createSpace(name: "Other window board", profileID: store.profileID(for: tab)!)
            let editTab = try editing.openEasel(original.id, in: editSpace)
            editWindow.makeKeyAndOrderFront(nil)
            try await require("independent actual editing canvas") { editWindow.isKeyWindow && delegate.easelCanvas(in: editWindow)?.tabID == editTab }
            guard let editCanvas = delegate.easelCanvas(in: editWindow) else { throw SharedPreviewCancellationError.fixture }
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
            try await require("source fullscreen document visibility") {
                guard window.isKeyWindow, web.window === window, !web.isHiddenOrHasHiddenAncestor,
                      !web.visibleRect.isEmpty else { return false }
                // AppKit key-window delivery precedes WebKit's visibility IPC.
                return (try? await web.evaluateJavaScript("document.visibilityState")) as? String == "visible"
            }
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
            let newSourceURL = newerURL.appendingPathComponent("newer-source"), newOtherURL = address.appendingPathComponent("newer-other")
            var acceptanceError: Error?, accepted = false, chosenRaster: EaselRaster?, chosenGeometry: EaselCaptureGeometry?
            var retainedAccept: ((EaselCaptureChoice?) throws -> Void)?
            weak var activeCoordinator: EaselCaptureCoordinator?
            var environment = EaselCaptureEnvironment.live
            environment.preview = { source, captured, choiceWindow, accept in
                guard choiceWindow === editWindow, let viewport = source.capturedViewport else {
                    acceptanceError = SharedPreviewCancellationError.fixture; return {}
                }
                chosenRaster = captured; let capture = EaselCaptureGeometry(viewport: viewport, crop: geometry.crop)
                chosenGeometry = capture; retainedAccept = accept
                do {
                    try accept(EaselCaptureChoice(raster: captured, destination: .existing(id: original.id, revision: original.revision), liveGeometry: capture))
                    accepted = true
                    // The accepted preview has not yielded to its queued task.
                    // Exercise public cancellation/navigation, never deliver a
                    // navigation callback or alter a document identity by hand.
                    switch action {
                    case "cancel": activeCoordinator?.cancel(in: editWindow)
                    case "source-navigation": editing.loadWebsite(editWeb, to: newSourceURL)
                    case "other-navigation": store.loadWebsite(web, to: newOtherURL)
                    default: throw SharedPreviewCancellationError.fixture
                    }
                } catch { acceptanceError = error }
                return {}
            }
            let coordinator = EaselCaptureCoordinator(environment: environment); activeCoordinator = coordinator
            coordinator.capture(liveCapture: EaselLivePageKey(tabID: editTab, itemID: items[0].id), store: editing, window: editWindow, replacingSource: true)
            check(coordinator.isBusy(in: editWindow) && store.easelContext(for: tab)?.easel == original,
                  "\(scope) starts an actual snapshot while retaining the saved shared board")
            let finished = await eventually(seconds: 8) {
                if acceptanceError != nil { return true }
                guard accepted && !coordinator.isBusy(in: editWindow) else { return false }
                if action == "source-navigation" {
                    guard !editWeb.isLoading, editWeb.url == newSourceURL else { return false }
                    let value = (try? await editWeb.evaluateJavaScript("window.ownedDocument")) as? String
                    return value != nil && value != editToken
                }
                if action == "other-navigation" {
                    guard !web.isLoading, web.url == newOtherURL else { return false }
                    let value = (try? await web.evaluateJavaScript("window.ownedDocument")) as? String
                    return value != nil && value != originalOtherToken
                }
                return true
            }
            if let acceptanceError { print("SHARED_PREVIEW_CANCELLATION_ACCEPTANCE_ERROR", scope, acceptanceError.localizedDescription); coordinator.cancel(in: editWindow) }
            check(accepted && acceptanceError == nil && chosenRaster.map { $0.pixelWidth > 1 && $0.pixelHeight > 1 } == true && chosenGeometry != nil,
                  "\(scope) accepts real snapshot pixels before the newer public operation")
            check(finished && !coordinator.isBusy(in: editWindow),
                  "\(scope) finishes cancellation or the actual newer HTTP navigation")
            let actualA = (try? await web.evaluateJavaScript("window.ownedDocument")) as? String
            let actualB = (try? await editWeb.evaluateJavaScript("window.ownedDocument")) as? String
            let aCurrent = action == "other-navigation" ? actualA != nil && actualA != originalOtherToken && store.documentIdentity(for: web) !== document : actualA == originalOtherToken && store.documentIdentity(for: web) === document
            let bCurrent = action == "source-navigation" ? actualB != nil && actualB != editToken && editing.documentIdentity(for: editWeb) !== editDocument : actualB == editToken && editing.documentIdentity(for: editWeb) === editDocument
            check(store.views[id] === web && editing.views[editID] === editWeb && aCurrent && bCurrent,
                  "\(scope) preserves each exact registered page and the document selected by the newer operation")
            let expectedFullscreen = action == "other-navigation" ?
                web.fullscreenState == .notInFullscreen && (web as? SplitDropWebView)?.websiteFullscreen?.isBorrowed != true :
                web.fullscreenState == .inFullscreen && (web as? SplitDropWebView)?.websiteFullscreen?.isBorrowed == true && web.window === presentationWindow
            check(expectedFullscreen,
                  "\(scope) only the newer operation may return the other window's borrowed view")
            check(store.easelContext(for: tab)?.easel == original && editing.easelContext(for: editTab)?.easel == original && editCanvas.undoManager?.canUndo == false,
                  "\(scope) publishes no stale saved definition or phantom Undo entry")
            let siblingCurrent = try await sibling.evaluateJavaScript("window.ownedDocument") as? String
            check(store.views[siblingID] === sibling && store.documentIdentity(for: sibling) === siblingDocument && siblingCurrent == siblingToken,
                  "\(scope) retains the independent third page and its actual document")
            check(editWindow.isVisible && window.isVisible && editWindow.isKeyWindow && store.tab(tab) != nil && editing.tab(editTab) != nil,
                  "\(scope) preserves both owning windows and the editing window's focus")
            check(try assets.read(items[0].content.previewAssetID!) == raster.data,
                  "\(scope) keeps the protected offline preview intact")
            if action == "cancel" {
                check(try Data(contentsOf: writer.sessionURL) == saved,
                      "\(scope) cancellation leaves the earlier protected metadata bytes unchanged")
            } else {
                let winningURL = action == "source-navigation" ? newSourceURL : newOtherURL
                let profile = store.profileID(for: tab)!
                let visited = await eventually { writer.library(for: profile).history.contains { $0.url == winningURL.absoluteString } }
                writer.flush()
                let bytes = try Data(contentsOf: writer.sessionURL)
                check(visited && bytes.range(of: Data(winningURL.absoluteString.utf8)) == nil,
                      "\(scope) preserves the newer normal browsing history in protected storage")
            }
            if let retainedAccept, let chosenRaster, let chosenGeometry {
                try retainedAccept(EaselCaptureChoice(raster: chosenRaster, destination: .existing(id: original.id, revision: original.revision), liveGeometry: chosenGeometry))
            }
            await Task.yield()
            check(store.easelContext(for: tab)?.easel == original && editing.views[editID] === editWeb && store.views[id] === web && editCanvas.undoManager?.canUndo == false,
                  "\(scope) a retained old acceptance callback cannot publish or restart pages later")
            coordinator.cancel(in: editWindow)
            if let fullscreen = (web as? SplitDropWebView)?.websiteFullscreen,
               fullscreen.isBorrowed || web.fullscreenState != .notInFullscreen {
                let restored = await withCheckedContinuation { continuation in fullscreen.exitForRetirement { continuation.resume(returning: $0) } }
                guard restored else { throw SharedPreviewCancellationError.timeout("owned cancellation cleanup") }
            }
            try await store.retireEaselLivePages(tabID: tab)
            try await editing.retireEaselLivePages(tabID: editTab)
            withExtendedLifetime((delegate, owner, canvas, editCanvas, coordinator)) {}
        }
        try await exercise(action: "cancel")
        try await exercise(action: "source-navigation")
        try await exercise(action: "other-navigation")
        guard await websites.cleanup() else { exit(1) }
        print("Easel live shared preview cancellation checks: \(checks) checked, \(failures) failed")
        exit(failures == 0 ? 0 : 1)
    }
}
