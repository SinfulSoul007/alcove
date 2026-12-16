import AppKit
import WebKit
import CryptoKit
import BrowserCore

private enum LiveCloseFixtureError: Error {
    case pageSetupTimeout(scope: String, board: String, phase: String)
}

/// Actual registered pages and durable close behavior. Fullscreen and physical
/// CmdW require separate active-app lifecycle qualification.
@main struct EaselLiveCloseChecks {
    @MainActor static func main() {
        let app = NSApplication.shared; app.setActivationPolicy(.prohibited); setbuf(stdout, nil)
        Task { @MainActor in
            do { try await run() }
            catch { print("FAIL: Owned live close fixture:", String(describing: error)); exit(1) }
        }
        app.run(); print("FAIL: Native close loop ended before its summary"); exit(1)
    }
    @MainActor static func run() async throws {
        guard let value = ProcessInfo.processInfo.environment["ALCOVE_LIVE_MEDIA_URL"], let address = URL(string: value) else { throw CocoaError(.fileNoSuchFile) }
        let websites = try OwnedWebsiteStores(); guard await websites.cleanup() else { exit(1) }
        var checks = 0, failures = 0
        func check(_ value: Bool, _ name: String) { checks += 1; print("\(value ? "PASS" : "FAIL"): \(name)"); if !value { failures += 1 } }
        func eventually(seconds: Int = 12, _ condition: () async -> Bool) async -> Bool {
            let deadline = ContinuousClock.now.advanced(by: .seconds(seconds))
            while ContinuousClock.now < deadline { if await condition() { return true }; try? await Task.sleep(for: .milliseconds(15)) }
            return false
        }
        func token(_ web: WKWebView) async -> String? { (try? await web.evaluateJavaScript("window.ownedDocument")) as? String }
        func exercise(isPrivate: Bool, pinned: Bool, remote: Bool = false, failedSave: Bool = false, cancelling: String? = nil) async throws {
            let rootURL = FileManager.default.temporaryDirectory.appendingPathComponent("Alcove.LiveClose." + UUID().uuidString)
            let key = SymmetricKey(size: .bits256)
            let store = BrowserStore(isPrivate: isPrivate, dataRoot: rootURL, keyProvider: { _ in
                precondition(!isPrivate, "Private close requested a normal key"); return key
            })
            store.preferences.onboardingCompleted = true; store.onboardingVisible = false
            store.preferences.archiveAfterDays = 0; store.preferences.suspendTabs = false
            let profile: UUID
            if isPrivate { profile = BrowserProfile.defaultID }
            else { profile = try store.createProfile(name: "Owned close Alpha"); try websites.register(profile) }
            let owner = isPrivate ? nil : BrowserWindowOwner(store: store), lease = try owner?.acquirePrimaryStore().lease
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700), styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            var otherLease: UUID?, otherWindow: NSWindow?
            defer {
                window.contentView = nil; window.close(); otherWindow?.contentView = nil; otherWindow?.close()
                if let otherLease { owner?.release(otherLease) }; if let lease { owner?.release(lease) }
                store.shutdown(); try? FileManager.default.removeItem(at: rootURL)
            }
            let scope = (isPrivate ? "Private" : "Normal") + (pinned ? " pinned" : " unpinned") + (remote ? " remote" : "") + (failedSave ? " failed-save" : "") + (cancelling.map { " cancelled-" + $0 } ?? "")
            let raster = try EaselRaster(data: Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGPQyAv4DwADjgHmDCzF+wAAAABJRU5ErkJggg==")!)
            let geometry = EaselCaptureGeometry(viewport: try EaselCaptureViewport(width: 800, height: 600, scrollX: 0, scrollY: 0, pageZoom: 1), crop: try EaselCaptureCrop(x: 0, y: 0, width: 1, height: 1))
            func board(_ title: String, count: Int) async throws -> (tab: UUID, canvas: EaselCanvasView, pages: [WKWebView], items: [EaselItem]) {
                let tab = try store.createEasel(title: title)
                var items: [EaselItem] = []
                for _ in 0..<count { items.append(try store.addEaselImage(raster, to: store.easelImageDestination(for: tab), sourceURL: address.absoluteString, sourceTitle: "Owned close source", liveGeometry: geometry)) }
                let canvas = EaselCanvasView(store: store, tabID: tab); canvas.frame = window.contentLayoutRect; window.contentView = canvas; window.orderFrontRegardless()
                let pages = try items.map { try store.playEaselCapture(EaselLivePageKey(tabID: tab, itemID: $0.id), in: canvas) }
                let started = ContinuousClock.now
                var phase = "waiting for navigation"
                guard await eventually({
                    for (index, web) in pages.enumerated() {
                        let page = "page \(index + 1) of \(pages.count)"
                        guard !web.isLoading else { phase = "\(page) loading"; return false }
                        guard web.url == address else { phase = "\(page) missing expected URL"; return false }
                    }
                    for (index, web) in pages.enumerated() {
                        let page = "page \(index + 1) of \(pages.count)"
                        guard await token(web) != nil else { phase = "\(page) missing document token"; return false }
                    }
                    return true
                }) else { throw LiveCloseFixtureError.pageSetupTimeout(scope: scope, board: title, phase: phase) }
                print("LIVE_CLOSE_READY", scope, title, started.duration(to: .now))
                return (tab, canvas, pages, items)
            }
            let target = try await board("Closing board", count: 2)
            if !pinned { store.togglePin(target.tab) }
            let definition = store.easelContext(for: target.tab)!.easel
            let pageIDs = target.pages.map { store.liveCaptureID(for: $0)! }
            let documents = target.pages.map { store.documentIdentity(for: $0) }
            for web in target.pages { _ = try await web.callAsyncJavaScript("const a=document.getElementById('player');a.volume=0;await a.play();return true;", contentWorld: .page) }
            let sibling = try await board("Surviving board", count: 1), siblingID = store.liveCaptureID(for: sibling.pages[0])!
            let siblingToken = await token(sibling.pages[0]), siblingDocument = store.documentIdentity(for: sibling.pages[0])
            var betaTab: UUID?, betaID: UUID?, betaWeb: WKWebView?, betaCanvas: EaselCanvasView?, betaToken: String?
            if !isPrivate {
                let beta = try store.createProfile(name: "Owned close Beta"); try websites.register(beta)
                let other = try await board("Other profile board", count: 1)
                betaTab = other.tab; betaWeb = other.pages[0]; betaID = store.liveCaptureID(for: other.pages[0]); betaCanvas = other.canvas; betaToken = await token(other.pages[0])
                try store.focusProfileSpace(profile)
            }
            store.select(target.tab); window.contentView = target.canvas
            var requester = store
            if remote, let owner {
                let acquired = try owner.acquirePrimaryStore(copying: store, focus: false, claimSelection: false)
                otherLease = acquired.lease; requester = acquired.store; requester.onboardingVisible = false
                let second = NSWindow(contentRect: window.contentLayoutRect, styleMask: [.titled, .closable], backing: .buffered, defer: false)
                second.isReleasedWhenClosed = false; second.contentView = NSView(frame: second.contentLayoutRect); second.orderFrontRegardless(); otherWindow = second
            }
            store.flush()
            let assets = try store.easelAssets(for: profile)
            let savedBytes = isPrivate ? nil : try Data(contentsOf: store.sessionURL)
            let beforeSession = store.makeDocument().session
            if failedSave { store.vault = MetadataStore(url: rootURL, key: key) }
            var callbacks = 0
            requester.close(target.tab, afterClosing: { callbacks += 1 })
            requester.close(target.tab, afterClosing: { callbacks += 1 })
            check(store.tab(target.tab) != nil && callbacks == 0 && zip(pageIDs, target.pages).allSatisfy { store.views[$0.0] === $0.1 }, "\(scope) the window completion waits while the original parent and children remain intact")
            do {
                _ = try store.playEaselCapture(EaselLivePageKey(tabID: target.tab, itemID: target.items[0].id), in: target.canvas)
                check(false, "\(scope) pending closure rejects new Play requests")
            } catch { check(true, "\(scope) pending closure rejects new Play requests") }
            if cancelling == "parent" { store.update(target.tab) { $0.customTitle = "Newer parent action" } }
            if cancelling == "document" { store.invalidateDocumentIdentity(for: target.pages[0]) }
            let retainedDocuments = target.pages.map { store.documentIdentity(for: $0) }
            let completed = await eventually(seconds: 2) {
                if failedSave { return !store.savingEnabled }
                if cancelling != nil { return store.metadataWriter.easelTabCloseRequests[target.tab] == nil }
                return pageIDs.allSatisfy { id in store.pageStores.allSatisfy { $0.views[id] == nil && $0.liveCapturePage(id) == nil } }
            }
            if let cancelling {
                check(completed && store.tab(target.tab) != nil && (cancelling != "parent" || store.tab(target.tab)?.customTitle == "Newer parent action"), "\(scope) a delayed close preserves the newer parent action")
                check(zip(pageIDs, target.pages).allSatisfy { store.views[$0.0] === $0.1 } && zip(target.pages, retainedDocuments).allSatisfy { store.documentIdentity(for: $0.0) === $0.1 }, "\(scope) a cancelled close preserves all current live documents")
            } else if failedSave {
                check(completed && store.makeDocument().session == beforeSession && store.tab(target.tab) != nil, "\(scope) a failed durable close keeps the original parent and selection")
                check(zip(pageIDs, target.pages).allSatisfy { store.views[$0.0] === $0.1 } && zip(target.pages, documents).allSatisfy { store.documentIdentity(for: $0.0) === $0.1 }, "\(scope) a failed close preserves every real live document")
                check(try Data(contentsOf: store.sessionURL) == savedBytes, "\(scope) a failed close leaves its earlier protected metadata unchanged")
            } else {
                check(completed && pageIDs.allSatisfy { id in store.pageStores.allSatisfy { $0.views[id] == nil && $0.liveCapturePage(id) == nil } }, "\(scope) explicit close retires every exact live child")
                check(target.pages.allSatisfy { $0.navigationDelegate == nil && $0.uiDelegate == nil && $0.superview == nil }, "\(scope) closed children retain no browser callbacks or native hosts")
                if pinned {
                    check(store.tab(target.tab)?.pinned == true && store.tab(target.tab)?.url == EaselRoute(id: definition.id).url.absoluteString && store.selectedID != target.tab, "\(scope) close keeps its saved pin and moves selection away from playback")
                } else { check(store.tab(target.tab) == nil, "\(scope) close removes only its unpinned parent tab") }
                let closed = store.library(for: profile).closedTabs.filter { $0.id == target.tab }
                check(closed.count == (pinned ? 0 : 1), "\(scope) repeated close records its existing history exactly once")
                for (id, web) in zip(pageIDs, target.pages) {
                    store.update(id) { $0.title = "Late close callback" }; store.webViewWebContentProcessDidTerminate(web)
                }
                check(pageIDs.allSatisfy { store.liveCapturePage($0) == nil && store.views[$0] == nil }, "\(scope) late callbacks cannot revive retired children")
            }
            check(callbacks == (failedSave || cancelling != nil ? 0 : 2), "\(scope) close completions run exactly once per request after a successful close")
            let retainedSibling = await token(sibling.pages[0])
            check(store.views[siblingID] === sibling.pages[0] && store.documentIdentity(for: sibling.pages[0]) === siblingDocument && retainedSibling == siblingToken, "\(scope) close preserves the independent sibling board's document")
            if let betaTab, let betaID, let betaWeb {
                let retainedBeta = await token(betaWeb)
                check(store.tab(betaTab) != nil && store.views[betaID] === betaWeb && retainedBeta == betaToken, "\(scope) close preserves the other profile's real page")
            }
            let saved = store.library(for: profile).easels?.first { $0.id == definition.id }
            let asset = try assets.read(target.items[0].content.previewAssetID!)
            check(saved == definition && asset == raster.data, "\(scope) close preserves the complete saved board and offline preview")
            check(!isPrivate || !FileManager.default.fileExists(atPath: rootURL.path), "\(scope) close never creates normal files for private pages")
            withExtendedLifetime((target.canvas, sibling.canvas, betaCanvas)) {}
        }
        do {
            try await exercise(isPrivate: true, pinned: false)
            try await exercise(isPrivate: true, pinned: true)
            try await exercise(isPrivate: false, pinned: false)
            try await exercise(isPrivate: false, pinned: true)
            try await exercise(isPrivate: false, pinned: false, remote: true)
            try await exercise(isPrivate: false, pinned: true, remote: true)
            try await exercise(isPrivate: false, pinned: false, failedSave: true)
            try await exercise(isPrivate: true, pinned: false, cancelling: "parent")
            try await exercise(isPrivate: true, pinned: false, cancelling: "document")
        } catch {
            // Each exercise has released its windows and shut down its stores.
            // Retain the original error even if WebKit is still releasing a store.
            print("LIVE_CLOSE_ERROR_CLEANUP", await websites.cleanup())
            throw error
        }
        guard await websites.cleanup() else { exit(1) }
        print("Easel live close checks: \(checks) checked, \(failures) failed")
        exit(failures == 0 ? 0 : 1)
    }
}
