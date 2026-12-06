import Foundation
#if !ALCOVE_LIVE_MEDIA_DEADLINE_CHECKS
import AppKit
import WebKit
import CryptoKit
import BrowserCore
#endif

private enum LiveMediaFixtureError: Error { case timeout(String) }

// This bridge must return at its deadline even when an awaited native callback
// ignores cancellation. Its Foundation-only checks run without loading AppKit.
@MainActor private final class LiveMediaDeadlineReply<Value> {
    var continuation: CheckedContinuation<Value, Error>?
    var operation: Task<Void, Never>?
    var deadline: Task<Void, Never>?
    init(_ continuation: CheckedContinuation<Value, Error>) { self.continuation = continuation }
    func finish(_ result: Result<Value, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        operation?.cancel(); operation = nil
        deadline?.cancel(); deadline = nil
        continuation.resume(with: result)
    }
}

@MainActor private func withLiveMediaDeadline<Value>(
    _ stage: String, timeout: Duration = .seconds(12),
    operation: @escaping @MainActor () async throws -> Value
) async throws -> Value {
    try await withCheckedThrowingContinuation { continuation in
        let reply = LiveMediaDeadlineReply(continuation)
        reply.operation = Task { @MainActor in
            do { reply.finish(.success(try await operation())) }
            catch { reply.finish(.failure(error)) }
        }
        // Deliberately unstructured: a task group would wait for a native
        // callback that ignores cancellation before propagating its timeout.
        reply.deadline = Task { @MainActor in
            do { try await Task.sleep(for: timeout) } catch { return }
            reply.finish(.failure(LiveMediaFixtureError.timeout(stage)))
        }
    }
}

#if ALCOVE_LIVE_MEDIA_DEADLINE_CHECKS
@main struct EaselLiveMediaDeadlineChecks {
    private enum ProbeError: Error { case expected }
    @MainActor private final class Reply {
        var continuation: CheckedContinuation<Int, Never>?
    }
    @MainActor static func main() async throws {
        setbuf(stdout, nil)
        var checks = 0, failures = 0
        func check(_ value: Bool, _ label: String) {
            checks += 1
            print("\(value ? "PASS" : "FAIL"): \(label)")
            if !value { failures += 1 }
        }
        let immediate = try await withLiveMediaDeadline("immediate", timeout: .milliseconds(20)) { 42 }
        check(immediate == 42, "An immediate successful reply preserves its value")
        let delayed = try await withLiveMediaDeadline("delayed", timeout: .seconds(1)) {
            try await Task.sleep(for: .milliseconds(5)); return 7
        }
        check(delayed == 7, "An asynchronous reply before the deadline preserves its value")
        do {
            let _: Int = try await withLiveMediaDeadline("error", timeout: .milliseconds(20)) { throw ProbeError.expected }
            check(false, "A callback error is propagated")
        } catch ProbeError.expected { check(true, "A callback error is propagated") }
        let reply = Reply()
        var expired = false, lateSuccess = false
        let request = Task { @MainActor in
            do {
                let _: Int = try await withLiveMediaDeadline("missing native callback", timeout: .milliseconds(20)) {
                    await withCheckedContinuation { reply.continuation = $0 }
                }
                lateSuccess = true
            } catch LiveMediaFixtureError.timeout(let stage) {
                expired = stage == "missing native callback"
            } catch {}
        }
        try await Task.sleep(for: .milliseconds(200))
        check(expired && !lateSuccess, "A missing callback fails at its own deadline without awaiting cancellation")
        // Complete the original request after timeout. The fixture must retain
        // its failure and never resume the caller twice or crash.
        reply.continuation?.resume(returning: 99); reply.continuation = nil
        await request.value
        try await Task.sleep(for: .milliseconds(30))
        check(expired && !lateSuccess, "A late callback cannot replace the timeout result")
        try await Task.sleep(for: .milliseconds(30))
        let next = try await withLiveMediaDeadline("next", timeout: .milliseconds(20)) { 11 }
        check(next == 11, "Completed requests leave no deadline that affects a later request")
        print("Live media deadline checks: \(checks) checked, \(failures) failed")
        exit(failures == 0 ? 0 : 1)
    }
}
#else

/// Actual WebKit audio and browser playback actions in owned windows. Starting
/// the player uses a webpage API; this does not qualify physical user input.
@main struct EaselLiveMediaChecks {
    @MainActor static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited); setbuf(stdout, nil)
        guard let value = ProcessInfo.processInfo.environment["ALCOVE_LIVE_MEDIA_URL"], let address = URL(string: value) else { throw CocoaError(.fileNoSuchFile) }
        let websites = try OwnedWebsiteStores()
        guard await websites.cleanup() else { exit(1) }
        var checks = 0, failures = 0
        func check(_ value: Bool, _ name: String) { checks += 1; print("\(value ? "PASS" : "FAIL"): \(name)"); if !value { failures += 1 } }
        func trace(_ stage: String) {
            if ProcessInfo.processInfo.environment["ALCOVE_LIVE_MEDIA_TRACE"] == "1" { print("TRACE live media: \(stage)") }
        }
        func wait(_ condition: @escaping @MainActor () async throws -> Bool) async throws {
            try await withLiveMediaDeadline("polling condition") {
                while true {
                    if try await condition() { return }
                    try await Task.sleep(for: .milliseconds(15))
                }
            }
        }
        func state(_ web: WKWebView) async throws -> WKMediaPlaybackState {
            let identity = ObjectIdentifier(web)
            trace("native state request \(identity)")
            return try await withLiveMediaDeadline("native media state \(identity)") {
                await withCheckedContinuation { reply in
                    web.requestMediaPlaybackState { state in
                        trace("native state reply \(identity): \(state.rawValue)")
                        reply.resume(returning: state)
                    }
                }
            }
        }
        func play(_ web: WKWebView) async throws {
            trace("JavaScript play begin \(ObjectIdentifier(web))")
            try await withLiveMediaDeadline("JavaScript play \(ObjectIdentifier(web))") {
                _ = try await web.callAsyncJavaScript("const a=document.getElementById('player'); a.volume=0; await a.play(); return true;", contentWorld: .page)
            }
            trace("JavaScript play replied \(ObjectIdentifier(web))")
            try await wait { try await state(web) == .playing }
            trace("native playing observed \(ObjectIdentifier(web))")
        }
        func exercise(isPrivate: Bool) async throws {
            let scope = isPrivate ? "Private" : "Protected normal"
            trace("\(scope) setup begin")
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("Alcove.LiveMedia." + UUID().uuidString)
            let key = SymmetricKey(size: .bits256)
            let store = BrowserStore(isPrivate: isPrivate, dataRoot: root, keyProvider: { _ in
                precondition(!isPrivate, "Private media requested a normal saved-data key"); return key
            })
            trace("\(scope) store initialized")
            store.preferences.onboardingCompleted = true; store.onboardingVisible = false
            let profile: UUID
            if isPrivate { profile = BrowserProfile.defaultID }
            else { profile = try store.createProfile(name: "Owned live media"); try websites.register(profile) }
            trace("\(scope) profile registered")
            let owner = isPrivate ? nil : BrowserWindowOwner(store: store)
            let lease = try owner?.acquirePrimaryStore().lease
            trace("\(scope) owner lease acquired")
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700), styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            var extraWindow: NSWindow?, extraLease: UUID?
            defer {
                trace("\(scope) teardown begin")
                window.contentView = nil
                trace("\(scope) window content detached")
                window.close(); extraWindow?.contentView = nil; extraWindow?.close()
                trace("\(scope) windows closed")
                if let extraLease { owner?.release(extraLease) }; if let lease { owner?.release(lease) }
                trace("\(scope) owner leases released")
                store.shutdown()
                trace("\(scope) store shutdown returned")
                try? FileManager.default.removeItem(at: root)
                trace("\(scope) teardown complete")
            }
            let raster = try EaselRaster(data: Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGPQyAv4DwADjgHmDCzF+wAAAABJRU5ErkJggg==")!)
            let geometry = EaselCaptureGeometry(viewport: try EaselCaptureViewport(width: 800, height: 600, scrollX: 0, scrollY: 0, pageZoom: 1), crop: try EaselCaptureCrop(x: 0, y: 0, width: 1, height: 1))
            let tab = try store.createEasel(title: "Owned players")
            func add(_ x: Double) throws -> EaselItem {
                let added = try store.addEaselImage(raster, to: store.easelImageDestination(for: tab), sourceURL: address.absoluteString, sourceTitle: "Saved player", liveGeometry: geometry)
                let positioned = try EaselItem(id: added.id, frame: EaselFrame(x: x, y: 60, width: 400, height: 340), content: added.content)
                _ = try store.editEasel(in: tab, expectedRevision: store.easelContext(for: tab)!.easel.revision, edits: [.replace(positioned)])
                return positioned
            }
            let first = try add(40), second = try add(500)
            let canvas = EaselCanvasView(store: store, tabID: tab); canvas.frame = window.contentLayoutRect; window.contentView = canvas; window.orderFrontRegardless()
            let firstKey = EaselLivePageKey(tabID: tab, itemID: first.id), secondKey = EaselLivePageKey(tabID: tab, itemID: second.id)
            let board = store.easelContext(for: tab)!.easel, session = store.makeDocument().session
            trace("\(scope) canvas mounted; capture creation begin")
            let firstWeb = try store.playEaselCapture(firstKey, in: canvas), secondWeb = try store.playEaselCapture(secondKey, in: canvas)
            trace("\(scope) captures created \(ObjectIdentifier(firstWeb)) \(ObjectIdentifier(secondWeb)); load wait begin")
            try await wait { !firstWeb.isLoading && !secondWeb.isLoading && firstWeb.url == address && secondWeb.url == address }
            trace("\(scope) both pages loaded; first play begin")
            try await play(firstWeb)
            trace("\(scope) first play complete; second play begin")
            try await play(secondWeb)
            trace("\(scope) second play complete; initial states begin")
            let firstPlayback = try await state(firstWeb), secondPlayback = try await state(secondWeb)
            check(firstPlayback == .playing && secondPlayback == .playing, "\(scope) two independently registered live captures play actual decoded audio")
            let firstID = store.liveCaptureID(for: firstWeb)!, secondID = store.liveCaptureID(for: secondWeb)!
            let entries = await store.playingSidebarTabs()
            check(Set(entries.map(\.id)) == Set([firstID, secondID]) && entries.allSatisfy { $0.profileID == profile }, "\(scope) Playing Tabs lists each actual live capture under its own runtime identity")
            guard let firstEntry = entries.first(where: { $0.id == firstID }), let secondEntry = entries.first(where: { $0.id == secondID }) else { return }
            check(store.makeDocument().session == session && store.easelContext(for: tab)!.easel == board, "\(scope) media inventory never inserts capture children into saved sidebar tabs")
            let paused = store.pausePlaybackTab(firstEntry)
            try await wait { try await state(firstWeb) != .playing }
            let actualPaused = try await firstWeb.evaluateJavaScript("document.getElementById('player').paused") as? Bool
            let retainedPlayback = try await state(secondWeb)
            check(paused && actualPaused == true && retainedPlayback == .playing, "\(scope) Pause affects only the selected capture's actual player")
            check(await store.playingSidebarTabs().map(\.id) == [secondID], "\(scope) refreshed Playing Tabs excludes the paused capture")
            let document = store.documentIdentity(for: secondWeb)
            _ = try store.createEasel(title: "Other board")
            check(store.showPlaybackTab(secondEntry) && store.focusedID == tab && store.views[secondID] === secondWeb && store.documentIdentity(for: secondWeb) === document, "\(scope) Show Tab selects the playing capture's owning Easel without reloading it")
            let next = address.appendingPathComponent("next")
            store.loadWebsite(secondWeb, to: next)
            try await wait { !secondWeb.isLoading && secondWeb.url == next }; try await play(secondWeb)
            let stalePaused = store.pausePlaybackTab(secondEntry), staleShown = store.showPlaybackTab(secondEntry), newPlayback = try await state(secondWeb)
            check(!stalePaused && !staleShown && newPlayback == .playing, "\(scope) a retained media row cannot pause or select a newer capture document")
            let refreshed = await store.playingSidebarTabs()
            guard let latest = refreshed.first(where: { $0.id == secondID }) else { check(false, "\(scope) a newly navigated live player remains discoverable"); return }
            check(refreshed.map(\.id) == [secondID] && store.easelContext(for: tab)!.easel == board, "\(scope) navigation refreshes the media row while preserving the saved capture source")
            if isPrivate {
                let isolatedRoot = root.appendingPathComponent("other-private")
                let isolated = BrowserStore(isPrivate: true, dataRoot: isolatedRoot, keyProvider: { _ in fatalError("Private isolation requested a key") })
                check(await isolated.playingSidebarTabs().isEmpty && !isolated.pausePlaybackTab(latest) && !isolated.showPlaybackTab(latest), "\(scope) another private session cannot list or control the capture player")
                isolated.shutdown()
            } else {
                let beta = try store.createProfile(name: "Other media profile"); try websites.register(beta)
                check(await store.playingSidebarTabs().isEmpty && !store.pausePlaybackTab(latest) && !store.showPlaybackTab(latest), "\(scope) another active profile cannot list or control the capture player")
                try store.focusProfileSpace(profile)
            }
            var finalStore = store, finalEntry = latest
            if let owner {
                let acquired = try owner.acquirePrimaryStore(copying: store, focus: false, claimSelection: false)
                extraLease = acquired.lease
                let destination = acquired.store; destination.onboardingVisible = false
                check(await destination.playingSidebarTabs().isEmpty && !destination.pausePlaybackTab(latest) && !destination.showPlaybackTab(latest), "Protected normal another window cannot control a capture before its parent lease moves")
                let firstDocument = store.documentIdentity(for: firstWeb), secondDocument = store.documentIdentity(for: secondWeb)
                destination.select(tab)
                let movedWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 650), styleMask: [.titled, .closable], backing: .buffered, defer: false)
                movedWindow.isReleasedWhenClosed = false; extraWindow = movedWindow
                let movedCanvas = EaselCanvasView(store: destination, tabID: tab); movedCanvas.frame = movedWindow.contentLayoutRect; movedWindow.contentView = movedCanvas; movedWindow.orderFrontRegardless()
                let movedPlayback = try await state(secondWeb)
                check(destination.views[secondID] === secondWeb && destination.documentIdentity(for: secondWeb) === secondDocument && secondWeb.window === movedWindow && movedPlayback == .playing, "Protected normal handoff preserves the same actual playing capture and document")
                // The native media reply can precede the presentation-change
                // acknowledgement. Observe the settled result without pausing
                // or otherwise changing either page after the actual handoff.
                try await wait { try await state(firstWeb) != .playing }
                let firstState = try await state(firstWeb)
                check(destination.views[firstID] === firstWeb && destination.documentIdentity(for: firstWeb) === firstDocument && firstState != .playing, "Protected normal handoff also preserves the independently paused sibling capture")
                let destinationRows = await destination.playingSidebarTabs(), formerRows = await store.playingSidebarTabs()
                check(destinationRows.map(\.id) == [secondID] && formerRows.isEmpty && !store.pausePlaybackTab(latest) && !store.showPlaybackTab(latest), "Protected normal media ownership follows the moved parent and revokes former-window rows")
                guard let movedEntry = destinationRows.first else { return }
                let movedPaused = destination.pausePlaybackTab(movedEntry)
                try await wait { try await state(secondWeb) != .playing }
                let isPaused = try await secondWeb.evaluateJavaScript("document.getElementById('player').paused") as? Bool
                check(movedPaused && isPaused == true && destination.showPlaybackTab(movedEntry) && destination.focusedID == tab, "Protected normal fresh media actions pause and show the moved capture in its new owner")
                try await play(secondWeb)
                finalStore = destination; finalEntry = movedEntry
            }
            let stopped = await finalStore.stopEaselCapture(secondKey)
            check(stopped && !finalStore.pausePlaybackTab(finalEntry) && !finalStore.showPlaybackTab(finalEntry) && finalStore.views[secondID] == nil, "\(scope) Stop revokes retained media actions for exactly the closed capture")
            check(await finalStore.playingSidebarTabs().isEmpty && finalStore.views[firstID] === firstWeb && finalStore.easelContext(for: tab)!.easel == board, "\(scope) stopping one player keeps the other page and both saved fallback definitions")
            if isPrivate {
                check(!FileManager.default.fileExists(atPath: root.path), "\(scope) actual audio and media actions create no normal metadata directory")
            } else {
                let metadata = try Data(contentsOf: store.sessionURL)
                let retainedAsset = try store.easelAssets(for: profile).read(first.content.previewAssetID!)
                check(!metadata.contains(Data(address.absoluteString.utf8)) && retainedAsset == raster.data, "\(scope) media actions retain protected metadata and readable saved fallback assets")
            }
        }
        try await exercise(isPrivate: true); try await exercise(isPrivate: false)
        guard await websites.cleanup() else { exit(1) }
        print("Easel live media checks: \(checks) checked, \(failures) failed")
        exit(failures == 0 ? 0 : 1)
    }
}

#endif
