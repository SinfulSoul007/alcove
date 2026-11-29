import AppKit
import WebKit
import CryptoKit
import BrowserCore

private enum LiveItemFixtureError: Error { case timeout }

/// Actual live documents must retire before a removed or replaced native card publishes.
@main struct EaselLiveItemRetirementChecks {
    @MainActor static func main() {
        let app = NSApplication.shared; app.setActivationPolicy(.prohibited); setbuf(stdout, nil)
        Task { @MainActor in
            do { try await run() }
            catch { print("FAIL: Owned live item fixture:", String(describing: error)); exit(1) }
        }
        app.run(); print("FAIL: Native item loop ended before its summary"); exit(1)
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
        func exercise(isPrivate: Bool, operation: String, failedSave: Bool) async throws {
            precondition(!failedSave || !isPrivate)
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
            defer {
                window.contentView = nil; window.close()
                if let lease { owner?.release(lease) }
                store.shutdown(); try? FileManager.default.removeItem(at: rootURL)
            }
            let scope = (isPrivate ? "Private" : "Normal") + " " + operation + (failedSave ? " failed-save" : "")
            let raster = try EaselRaster(data: Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGPQyAv4DwADjgHmDCzF+wAAAABJRU5ErkJggg==")!)
            let geometry = EaselCaptureGeometry(viewport: try EaselCaptureViewport(width: 800, height: 600, scrollX: 0, scrollY: 0, pageZoom: 1), crop: try EaselCaptureCrop(x: 0, y: 0, width: 1, height: 1))
            func board(_ title: String, count: Int) async throws -> (tab: UUID, canvas: EaselCanvasView, pages: [WKWebView], items: [EaselItem]) {
                let tab = try store.createEasel(title: title)
                var items: [EaselItem] = []
                for _ in 0..<count { items.append(try store.addEaselImage(raster, to: store.easelImageDestination(for: tab), sourceURL: address.absoluteString, sourceTitle: "Owned close source", liveGeometry: geometry)) }
                let canvas = EaselCanvasView(store: store, tabID: tab); canvas.frame = window.contentLayoutRect; window.contentView = canvas; window.orderFrontRegardless()
                let pages = try items.map { try store.playEaselCapture(EaselLivePageKey(tabID: tab, itemID: $0.id), in: canvas) }
                guard await eventually({
                    guard pages.allSatisfy({ !$0.isLoading && $0.url == address }) else { return false }
                    for web in pages { if await token(web) == nil { return false } }
                    return true
                }) else { throw LiveItemFixtureError.timeout }
                return (tab, canvas, pages, items)
            }
            let target = try await board("Edited board", count: 2)
            let first = target.items[0], removedWeb = target.pages[0], sibling = target.pages[1]
            let removedID = store.liveCaptureID(for: removedWeb)!, siblingID = store.liveCaptureID(for: sibling)!
            let document = store.documentIdentity(for: removedWeb), siblingDocument = store.documentIdentity(for: sibling)
            let oldToken = await token(removedWeb), siblingToken = await token(sibling)
            let original = store.easelContext(for: target.tab)!.easel
            let assets = try store.easelAssets(for: profile)
            let targetSpace = store.space.id
            let sharedSpace = try store.createSpace(name: "Shared board presentation", profileID: profile)
            let sharedTab = try store.openEasel(original.id, in: sharedSpace)
            let sharedCanvas = EaselCanvasView(store: store, tabID: sharedTab)
            sharedCanvas.frame = window.contentLayoutRect; window.contentView = sharedCanvas
            let sharedWeb = try store.playEaselCapture(EaselLivePageKey(tabID: sharedTab, itemID: first.id), in: sharedCanvas)
            guard await eventually({ !sharedWeb.isLoading && sharedWeb.url == address }) else { throw LiveItemFixtureError.timeout }
            let sharedID = store.liveCaptureID(for: sharedWeb)!, sharedDocument = store.documentIdentity(for: sharedWeb)
            var betaWeb: WKWebView?, betaTab: UUID?, betaID: UUID?, betaCanvas: EaselCanvasView?, betaToken: String?
            if !isPrivate {
                let beta = try store.createProfile(name: "Owned item Beta"); try websites.register(beta)
                let other = try await board("Other profile board", count: 1)
                betaWeb = other.pages[0]; betaTab = other.tab; betaID = store.liveCaptureID(for: other.pages[0]); betaCanvas = other.canvas; betaToken = await token(other.pages[0])
                try store.focusProfileSpace(profile)
            }
            store.selectSpace(targetSpace); store.select(target.tab); window.contentView = target.canvas
            _ = try await removedWeb.callAsyncJavaScript("const audio=document.getElementById('player');audio.volume=0;await audio.play();return true;", contentWorld: .page)
            let replacementURL = address.appendingPathComponent("owned-replacement").absoluteString
            guard case .liveCapture(let value) = first.content else { throw CocoaError(.fileReadCorruptFile) }
            let replacement = try EaselItem(id: first.id, frame: first.frame, content: .liveCapture(EaselLiveCapture(
                previewAssetID: value.previewAssetID, pixelWidth: value.pixelWidth, pixelHeight: value.pixelHeight,
                sourceURL: replacementURL, sourceTitle: "Replacement source", viewport: value.viewport, crop: value.crop)))
            store.flush(); let saved = isPrivate ? nil : try Data(contentsOf: store.sessionURL)
            if failedSave { store.vault = MetadataStore(url: rootURL, key: key) }
            var succeeded = false
            do {
                let edits: [EaselEdit] = operation == "remove" ? [.remove([first.id])] : [.replace(replacement)]
                succeeded = try target.canvas.commit(edits, expected: original.revision, name: "Owned item edit")
            } catch { if !failedSave { throw error } }
            check(succeeded != failedSave, "\(scope) reports the actual durable edit result")
            if failedSave {
                check(store.views[removedID] === removedWeb && store.documentIdentity(for: removedWeb) === document,
                      "\(scope) a failed save preserves the exact live document and native host")
                check(store.easelContext(for: target.tab)?.easel == original,
                      "\(scope) a failed save keeps the full original board")
            } else {
                check(store.views[removedID] == nil && store.liveCapturePage(removedID) == nil && removedWeb.navigationDelegate == nil && removedWeb.uiDelegate == nil && removedWeb.superview == nil,
                      "\(scope) releases the obsolete document before the changed card publishes")
                let changed = store.easelContext(for: target.tab)?.easel.items.first { $0.id == first.id }
                check(operation == "remove" ? changed == nil : changed == replacement,
                      "\(scope) publishes only the requested saved card edit")
            }
            check(failedSave ? store.views[sharedID] === sharedWeb && store.documentIdentity(for: sharedWeb) === sharedDocument :
                store.views[sharedID] == nil && store.liveCapturePage(sharedID) == nil && sharedWeb.superview == nil,
                "\(scope) applies the same retirement or rollback to another tab presenting this saved board")
            check(store.views[siblingID] === sibling && store.documentIdentity(for: sibling) === siblingDocument,
                  "\(scope) preserves the independent sibling document in the same board")
            let keptSiblingToken = await token(sibling)
            check(keptSiblingToken == siblingToken, "\(scope) keeps the sibling's actual webpage state")
            if let betaWeb, let betaTab, let betaID {
                let keptBetaToken = await token(betaWeb)
                check(store.tab(betaTab) != nil && store.views[betaID] === betaWeb && keptBetaToken == betaToken,
                      "\(scope) preserves the other profile's real document")
            }
            check(try assets.read(first.content.previewAssetID!) == raster.data,
                  "\(scope) retains its original protected offline preview")
            if failedSave {
                let currentToken = await token(removedWeb)
                check(currentToken == oldToken && target.canvas.undoManager?.canUndo == false,
                      "\(scope) failed edits create no phantom history or replacement webpage")
                check(try Data(contentsOf: store.sessionURL) == saved,
                      "\(scope) failed metadata writes preserve the earlier protected bytes")
            } else {
                guard await eventually({ store.views[removedID] == nil && store.liveCapturePage(removedID) == nil }) else { throw LiveItemFixtureError.timeout }
                target.canvas.undoManager?.undo()
                check(store.easelContext(for: target.tab)?.easel.items.contains(first) == true && store.liveCapturePage(for: EaselLivePageKey(tabID: target.tab, itemID: first.id)) == nil,
                      "\(scope) Undo restores the saved item without automatically reopening its webpage")
                let replay = try store.playEaselCapture(EaselLivePageKey(tabID: target.tab, itemID: first.id), in: target.canvas)
                guard await eventually({ !replay.isLoading && replay.url == address }) else { throw LiveItemFixtureError.timeout }
                check(replay !== removedWeb && store.liveCaptureID(for: replay) != removedID,
                      "\(scope) explicit Play creates a fresh page after Undo")
            }
            check(!isPrivate || !FileManager.default.fileExists(atPath: rootURL.path),
                  "\(scope) private item edits create no normal saved files")
            withExtendedLifetime((target.canvas, sharedCanvas, betaCanvas)) {}
        }
        for isPrivate in [true, false] {
            for operation in ["remove", "replace-source"] {
                try await exercise(isPrivate: isPrivate, operation: operation, failedSave: false)
                if !isPrivate { try await exercise(isPrivate: false, operation: operation, failedSave: true) }
            }
        }
        guard await websites.cleanup() else { exit(1) }
        print("Easel live item retirement checks: \(checks) checked, \(failures) failed")
        exit(failures == 0 ? 0 : 1)
    }
}
