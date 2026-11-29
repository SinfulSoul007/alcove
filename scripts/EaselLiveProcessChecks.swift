import AppKit
import WebKit
import CryptoKit
import BrowserCore

private enum LiveProcessFixtureError: Error { case timeout }

/// The first failure in each private/normal case terminates this fixture's
/// exact WKWebView content process after verifying the bound PID, current
/// user and canonical system WebContent executable, then requires its observed
/// OS exit and an actual delegate-delivered recovery. Later
/// manually delivered callbacks retain the original stale-action checks.
/// PID observation uses QA-only WebKit SPI, never shipped browser sources.
/// Reference: WebKit/UIProcess/API/Cocoa/WKWebViewPrivate.h and WKWebView.mm.
@main struct EaselLiveProcessChecks {
    @MainActor static func main() {
        let app = NSApplication.shared; app.setActivationPolicy(.prohibited); setbuf(stdout, nil)
        Task { @MainActor in
            do { try await run() }
            catch { print("FAIL: Owned recovery fixture:", String(describing: error)); exit(1) }
        }
        app.run()
        print("FAIL: Native recovery event loop ended before the complete check summary"); exit(1)
    }
    @MainActor static func run() async throws {
        guard let value = ProcessInfo.processInfo.environment["ALCOVE_LIVE_MEDIA_URL"], let address = URL(string: value) else { throw CocoaError(.fileNoSuchFile) }
        let websites = try OwnedWebsiteStores(); guard await websites.cleanup() else { exit(1) }
        var checks = 0, failures = 0
        func check(_ value: Bool, _ name: String) { checks += 1; print("\(value ? "PASS" : "FAIL"): \(name)"); if !value { failures += 1 } }
        func wait(_ condition: () async -> Bool) async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(12))
            while ContinuousClock.now < deadline { if await condition() { return }; try await Task.sleep(for: .milliseconds(15)) }
            throw LiveProcessFixtureError.timeout
        }
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        func token(_ web: WKWebView) async -> String? { (try? await web.evaluateJavaScript("window.ownedDocument")) as? String }
        func button(_ card: EaselCardView) -> NSButton? {
            descendants(card).first { $0.identifier?.rawValue == "AlcoveWebsiteProcessReload" } as? NSButton
        }
        func processID(_ web: WKWebView) throws -> pid_t {
            let selector = NSSelectorFromString("_webProcessIdentifier")
            guard web.responds(to: selector), let implementation = web.method(for: selector) else { throw CocoaError(.featureUnsupported) }
            let getter = unsafeBitCast(implementation, to: (@convention(c) (AnyObject, Selector) -> pid_t).self)
            let value = getter(web, selector)
            guard value > 1 && value != ProcessInfo.processInfo.processIdentifier else { throw CocoaError(.featureUnsupported) }
            return value
        }
        func processIsAlive(_ id: pid_t) -> Bool { kill(id, 0) == 0 || errno != ESRCH }
        func terminateOwnedPage(_ web: WKWebView, expectedPID: pid_t) throws {
            // Identify the already registered fixture page, never processes by
            // name. Keep verification and signalling on this actor with no yield.
            guard try processID(web) == expectedPID else { throw CocoaError(.featureUnsupported) }
            let probe = Process(), output = Pipe()
            probe.executableURL = URL(fileURLWithPath: "/bin/ps")
            probe.arguments = ["-ww", "-p", String(expectedPID), "-o", "uid=,comm="]
            probe.standardOutput = output
            try probe.run()
            let fields = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                .split(maxSplits: 1, omittingEmptySubsequences: true, whereSeparator: { $0.isWhitespace })
            probe.waitUntilExit()
            let executable = "/System/Library/Frameworks/WebKit.framework/Versions/A/XPCServices/com.apple.WebKit.WebContent.xpc/Contents/MacOS/com.apple.WebKit.WebContent"
            guard probe.terminationStatus == 0, fields.count == 2,
                  fields[0] == String(getuid()), fields[1].trimmingCharacters(in: .whitespacesAndNewlines) == executable,
                  try processID(web) == expectedPID, processIsAlive(expectedPID) else { throw CocoaError(.featureUnsupported) }
            print("OWNED_PROCESS_TERMINATION_REQUEST", expectedPID, getuid(), executable)
            guard kill(expectedPID, SIGKILL) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        }
        func exercise(isPrivate: Bool) async throws {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("Alcove.LiveProcess." + UUID().uuidString)
            let key = SymmetricKey(size: .bits256)
            let store = BrowserStore(isPrivate: isPrivate, dataRoot: root, keyProvider: { _ in
                precondition(!isPrivate, "Private recovery requested a normal key"); return key
            })
            store.preferences.onboardingCompleted = true; store.onboardingVisible = false
            let profile: UUID
            if isPrivate { profile = BrowserProfile.defaultID }
            else { profile = try store.createProfile(name: "Owned capture recovery"); try websites.register(profile) }
            let owner = isPrivate ? nil : BrowserWindowOwner(store: store), lease = try owner?.acquirePrimaryStore().lease
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700), styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer {
                window.contentView = nil; window.close(); if let lease { owner?.release(lease) }
                store.shutdown(); try? FileManager.default.removeItem(at: root)
            }
            let scope = isPrivate ? "Private" : "Protected normal"
            print("RECOVERY_SCOPE_WINDOW_READY", scope, "saving", store.savingEnabled, "keyPending", store.awaitingInitialMetadata)
            let raster = try EaselRaster(data: Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGPQyAv4DwADjgHmDCzF+wAAAABJRU5ErkJggg==")!)
            let geometry = EaselCaptureGeometry(viewport: try EaselCaptureViewport(width: 800, height: 600, scrollX: 0, scrollY: 0, pageZoom: 1), crop: try EaselCaptureCrop(x: 0, y: 0, width: 1, height: 1))
            let tab = try store.createEasel(title: "Owned recovery")
            func add(_ x: Double) throws -> EaselItem {
                let added = try store.addEaselImage(raster, to: store.easelImageDestination(for: tab), sourceURL: address.absoluteString, sourceTitle: "Saved source", liveGeometry: geometry)
                let item = try EaselItem(id: added.id, frame: EaselFrame(x: x, y: 60, width: 420, height: 420), content: added.content)
                _ = try store.editEasel(in: tab, expectedRevision: store.easelContext(for: tab)!.easel.revision, edits: [.replace(item)])
                return item
            }
            print("RECOVERY_SCOPE_BOARD_READY", scope)
            let first = try add(40), second = try add(520)
            let canvas = EaselCanvasView(store: store, tabID: tab); canvas.frame = window.contentLayoutRect; window.contentView = canvas; window.orderFrontRegardless()
            let firstKey = EaselLivePageKey(tabID: tab, itemID: first.id), secondKey = EaselLivePageKey(tabID: tab, itemID: second.id)
            let firstWeb = try store.playEaselCapture(firstKey, in: canvas), secondWeb = try store.playEaselCapture(secondKey, in: canvas)
            try await wait { !firstWeb.isLoading && !secondWeb.isLoading && firstWeb.url == address && secondWeb.url == address }
            print("RECOVERY_SCOPE_PAGES_LOADED", scope)
            let current = address.appendingPathComponent("current")
            store.loadWebsite(firstWeb, to: current); try await wait { !firstWeb.isLoading && firstWeb.url == current }
            let firstID = store.liveCaptureID(for: firstWeb)!, secondID = store.liveCaptureID(for: secondWeb)!
            let record = store.liveCapturePage(firstID)!, card = canvas.cards[first.id]!
            let originalToken = await token(firstWeb), siblingToken = await token(secondWeb), siblingDocument = store.documentIdentity(for: secondWeb)
            let originalDocument = store.documentIdentity(for: firstWeb), board = store.easelContext(for: tab)!.easel
            check(originalToken != nil && siblingToken != nil && firstWeb.navigationDelegate === store && secondWeb.navigationDelegate === store, "\(scope) recovery begins with two real configured capture documents")
            let oldPID = try processID(firstWeb), siblingPID = try processID(secondWeb)
            let isolated = oldPID != siblingPID && processIsAlive(oldPID) && processIsAlive(siblingPID) &&
                store.views[firstID] === firstWeb && firstWeb.navigationDelegate === store
            check(isolated, "\(scope) targets its exact registered content process and a distinct live sibling process")
            guard isolated else { throw CocoaError(.featureUnsupported) }
            try terminateOwnedPage(firstWeb, expectedPID: oldPID)
            do {
                try await wait { !processIsAlive(oldPID) && store.websiteProcessRecovery(for: firstWeb) != nil }
            } catch {
                print("OWNED_PROCESS_EXIT_OBSERVATION", "oldPID", oldPID, "siblingPID", siblingPID,
                      "oldAlive", processIsAlive(oldPID), "siblingAlive", processIsAlive(siblingPID),
                      "currentPID", String(describing: try? processID(firstWeb)),
                      "recovery", store.websiteProcessRecovery(for: firstWeb) != nil,
                      "documentChanged", store.documentIdentity(for: firstWeb) !== originalDocument,
                      "delegate", firstWeb.navigationDelegate === store,
                      "registered", store.views[firstID] === firstWeb)
                let process = Process(), output = Pipe()
                process.executableURL = URL(fileURLWithPath: "/bin/ps")
                process.arguments = ["-p", String(oldPID), "-o", "pid=,ppid=,uid=,stat=,comm="]
                process.standardOutput = output; process.standardError = output
                try? process.run(); process.waitUntilExit()
                print("OWNED_PROCESS_OS_STATE", String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))
                throw error
            }
            check(!processIsAlive(oldPID) && processIsAlive(siblingPID),
                  "\(scope) observes its actual target process exit while the sibling process stays alive")
            canvas.reconcile(); canvas.layoutSubtreeIfNeeded()
            let recovery = store.websiteProcessRecovery(for: firstWeb), reload = button(card)
            check(recovery?.isCurrent == true && recovery?.address == current && reload != nil && store.liveCapturePage(firstID) === record && store.documentIdentity(for: firstWeb) !== originalDocument, "\(scope) an actual content-process exit expires old work and presents native Reload for the actual live address")
            guard let recovery, let reload else { return }
            reload.performClick(nil)
            try await wait {
                guard !firstWeb.isLoading, firstWeb.url == current, let actual = await token(firstWeb) else { return false }
                return actual != originalToken
            }
            check(store.views[firstID] === firstWeb && store.liveCapturePage(firstID) === record && store.websiteProcessRecovery(for: firstWeb) == nil, "\(scope) native Reload replaces the real document inside the same registered capture page")
            let newPID = try processID(firstWeb)
            check(newPID != oldPID && processIsAlive(newPID),
                  "\(scope) native Reload creates a live replacement content process after the observed exit")
            check(store.easelContext(for: tab)!.easel == board, "\(scope) recovery never rewrites the saved source or fallback definition")
            let reloadedDocument = store.documentIdentity(for: firstWeb), reloadedToken = await token(firstWeb)
            recovery.reload(); reload.performClick(nil); try await Task.sleep(for: .milliseconds(150))
            let retainedReloadToken = await token(firstWeb)
            check(store.documentIdentity(for: firstWeb) === reloadedDocument && retainedReloadToken == reloadedToken, "\(scope) a retained completed Reload action cannot reload a newer document")
            store.webViewWebContentProcessDidTerminate(firstWeb); canvas.reconcile(); canvas.layoutSubtreeIfNeeded()
            let superseded = store.websiteProcessRecovery(for: firstWeb)!, supersededButton = button(card)
            let next = address.appendingPathComponent("newer")
            store.loadWebsite(firstWeb, to: next); try await wait { !firstWeb.isLoading && firstWeb.url == next }
            let nextDocument = store.documentIdentity(for: firstWeb), nextToken = await token(firstWeb)
            superseded.reload(); supersededButton?.performClick(nil); try await Task.sleep(for: .milliseconds(150))
            let retainedNextToken = await token(firstWeb)
            check(supersededButton != nil && !superseded.isCurrent && store.documentIdentity(for: firstWeb) === nextDocument && retainedNextToken == nextToken, "\(scope) explicit navigation revokes the previous process recovery action")
            store.webViewWebContentProcessDidTerminate(firstWeb); canvas.reconcile(); canvas.layoutSubtreeIfNeeded()
            let closing = store.websiteProcessRecovery(for: firstWeb)!, closingButton = button(card)
            let stopped = await store.stopEaselCapture(firstKey)
            check(stopped && !closing.isCurrent && store.views[firstID] == nil && store.websiteProcessRecovery(for: firstWeb) == nil, "\(scope) Stop retires a capture with pending native process recovery")
            closing.reload(); closingButton?.performClick(nil); store.webViewWebContentProcessDidTerminate(firstWeb)
            try await Task.sleep(for: .milliseconds(150))
            check(store.liveCapturePage(firstID) == nil && store.websiteProcessRecovery(for: firstWeb) == nil && firstWeb.navigationDelegate == nil, "\(scope) late process callbacks and retained Reload controls cannot revive a stopped capture")
            let retainedSibling = await token(secondWeb)
            check(store.views[secondID] === secondWeb && store.documentIdentity(for: secondWeb) === siblingDocument && retainedSibling == siblingToken && store.websiteProcessRecovery(for: secondWeb) == nil, "\(scope) recovery and Stop preserve the sibling's actual document")
            let retainedAsset = try store.easelAssets(for: profile).read(first.content.previewAssetID!)
            let protected = isPrivate ? !FileManager.default.fileExists(atPath: root.path) : !(try Data(contentsOf: store.sessionURL)).contains(Data(address.absoluteString.utf8))
            check(protected && retainedAsset == raster.data && store.easelContext(for: tab)!.easel == board, "\(scope) recovery retains its saved offline preview and storage protection")
        }
        do {
            print("RECOVERY_SCOPE_START", "private"); try await exercise(isPrivate: true)
            print("RECOVERY_SCOPE_START", "normal"); try await exercise(isPrivate: false)
        } catch {
            print("FAIL: Owned recovery scope ended before completion:", String(describing: error), error.localizedDescription)
            exit(1)
        }
        guard await websites.cleanup() else { exit(1) }
        print("Easel live process checks: \(checks) checked, \(failures) failed")
        exit(failures == 0 ? 0 : 1)
    }
}
