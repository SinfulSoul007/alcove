import AppKit
import BrowserCore
import CryptoKit
import WebKit

enum BrowserWindowHandoffTestError: Error {
    case missingWindow, pageDidNotLoad
}

/// Model the synchronous drag-pasteboard read in SplitDropWebHost. A fresh
/// provider must be able to supply the payload before the main actor yields.
@MainActor private func resolvesDragWhileTracking(_ expected: SidebarTabDrag) -> Bool {
    let provider = expected.itemProvider()
    let matched = DispatchSemaphore(value: 0)
    let transfer = provider.loadDataRepresentation(forTypeIdentifier: SidebarTabDrag.contentType.identifier) { data, error in
        if error == nil, SidebarTabDrag.decode(data) == expected { matched.signal() }
    }
    let result = withExtendedLifetime(provider) { matched.wait(timeout: .now() + .seconds(2)) }
    if result == .success { return true }
    transfer.cancel()
    return false
}

@MainActor
private final class OwnedTabDraggingInfo: NSObject, NSDraggingInfo {
    let draggingPasteboard = NSPasteboard.withUniqueName()
    let draggingSequenceNumber: Int
    let draggingDestinationWindow: NSWindow?
    var draggingLocation = NSPoint.zero
    var draggingSourceOperationMask: NSDragOperation = [.move, .copy]
    var draggedImageLocation: NSPoint { draggingLocation }
    nonisolated var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    var draggingFormation: NSDraggingFormation = .none
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }

    init(window: NSWindow, sequence: Int) {
        draggingDestinationWindow = window
        draggingSequenceNumber = sequence
    }

    func slideDraggedImage(to screenPoint: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass],
                                searchOptions: [NSPasteboard.ReadingOptionKey: Any],
                                using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
}

@main
struct BrowserWindowHandoffChecks {
    @MainActor
    static func main() async throws {
        _ = NSApplication.shared
        let owned = try OwnedWebsiteStores()
        guard await owned.cleanup() else { exit(1) }
        let dataRoot = FileManager.default.temporaryDirectory.appendingPathComponent("alcove-window-handoff-\(UUID())")
        defer { try? FileManager.default.removeItem(at: dataRoot) }
        let key = SymmetricKey(size: .bits256)
        let root = BrowserStore(dataRoot: dataRoot, keyProvider: { _ in key })
        let privateWindow = BrowserStore(isPrivate: true)
        let owner = BrowserWindowOwner(store: root)
        let first = try owner.acquirePrimaryStore()
        let second = try owner.acquirePrimaryStore(copying: root)
        let child = second.store
        defer {
            owner.release(first.lease)
            owner.release(second.lease)
            privateWindow.shutdown()
        }
        guard let group = root.windowGroup, let rootID = root.windowGroupID, let childID = child.windowGroupID else {
            throw BrowserWindowHandoffTestError.missingWindow
        }
        var passed = 0
        var failed = 0
        func check(_ condition: Bool, _ description: String) {
            print("\(condition ? "PASS" : "FAIL"): \(description)")
            if condition { passed += 1 } else { failed += 1 }
        }

        do {
            let anchor = root.newTab(url: URL(string: "about:blank#unmounted-anchor"))
            let neighbor = root.newTab(url: URL(string: "about:blank#unmounted-neighbor"))
            root.select(anchor); root.openInSplit(neighbor); root.select(anchor)
            let wasUnloaded = root.views[anchor] == nil
            let additional = try owner.acquirePrimaryStore(copying: root)
            check(wasUnloaded && root.selectedID == neighbor && root.splitLayout == nil && additional.store.selectedID == anchor,
                  "Opening another window with an unloaded split anchor keeps the other pane in the source")
            owner.release(additional.lease)
            root.close(anchor); root.close(neighbor)
        }
        do {
            let target = Space(name: "Other split Space")
            root.session.spaces.append(target)
            let ids = (0..<3).map { root.newTab(url: URL(string: "about:blank#shared-space-\($0)")) }
            root.select(ids[0]); root.openInSplit(ids[1]); root.openInSplit(ids[2])
            let moved = child.requestMoveTab(ids[0], to: target.id)
            check(moved && root.selectedID == ids[1] && root.visiblePaneIDs == Array(ids.dropFirst()),
                  "A Space move from another window promotes the neighbor in the source split")
            root.clearSplit()
            for id in ids { root.close(id) }
        }
        do {
            let original = root.space.id
            let target = Space(name: "Background split Space")
            root.session.spaces.append(target)
            let ids = (0..<4).map { root.newTab(url: URL(string: "about:blank#background-split-\($0)")) }
            root.select(ids[0]); for id in ids.dropFirst() { root.openInSplit(id) }
            root.selectSpace(target.id)
            let claimed = group.claimPresentation(tabID: ids[0], in: child)
            check(claimed && root.space.id == target.id && root.session.spaces.first(where: { $0.id == original })?.selected == ids[1],
                  "Transferring a dormant split anchor selects its neighbor without switching Spaces")
            let moved = child.requestMoveTab(ids[1], to: target.id)
            root.selectSpace(original)
            check(moved && root.selectedID == ids[2] && root.visiblePaneIDs == Array(ids.suffix(2)),
                  "Moving the replacement anchor from a dormant split keeps its other panes together")
            root.clearSplit()
            for id in ids { root.close(id) }
        }

        let movingTab = root.newTab()
        let independentTab = child.newTab()
        let source = root.view(for: movingTab)
        let independent = child.view(for: independentTab)
        try await loadFixture(source, token: "moving")
        try await loadFixture(independent, token: "independent")
        let identity = root.documentIdentity(for: source)
        let independentIdentity = child.documentIdentity(for: independent)
        let paneFrame = NSRect(x: 0, y: 0, width: 800, height: 600)
        let originalHost = EdgeToEdgeWebHost(frame: paneFrame)
        let destinationHost = EdgeToEdgeWebHost(frame: paneFrame)
        let obsoletePane = WebPane(webView: source, store: root)
        obsoletePane.mount(in: originalHost)
        check(source.superview === originalHost, "The initial pane mounts the live WebKit view")

        check(group.presentation(tabID: movingTab, in: child) == .elsewhere(windowID: rootID),
              "Normal rendering can identify the existing presenter without claiming a tab")
        check(child.primaryPageView(for: movingTab) == nil && child.views[movingTab] == nil,
              "Rendering the same tab from another window creates no second WebKit view")
        root.update(movingTab) { $0.url = "about:blank" }
        child.update(independentTab) { $0.url = "about:blank" }
        let payload = root.sidebarTabDrag(movingTab)!
        check(resolvesDragWhileTracking(payload),
              "A fresh provider delivers the exact owned tab during a synchronous main-thread drag read")
        let provider = payload.itemProvider()
        let data: Data? = await withCheckedContinuation { continuation in
            provider.loadDataRepresentation(forTypeIdentifier: SidebarTabDrag.contentType.identifier) { data, _ in
                continuation.resume(returning: data)
            }
        }
        check(SidebarTabDrag.decode(data) == payload && provider.registeredTypeIdentifiers == [SidebarTabDrag.contentType.identifier],
              "A sidebar tab advertises only its typed payload and decodes to the exact source")
        guard let data else { throw CocoaError(.coderInvalidValue) }
        let nativeHost = SplitDropWebHost(frame: paneFrame)
        let dragWindow = NSWindow(contentRect: paneFrame, styleMask: [.borderless], backing: .buffered, defer: false)
        dragWindow.isReleasedWhenClosed = false
        dragWindow.contentView = nativeHost
        defer { dragWindow.contentView = nil; dragWindow.close() }
        WebPane(webView: independent, store: child, splitDestination: child.splitDropTarget(independentTab)).mount(in: nativeHost)
        let regular = OwnedTabDraggingInfo(window: dragWindow, sequence: 1)
        regular.draggingPasteboard.setString("normal page text", forType: .string)
        regular.draggingLocation = nativeHost.convert(NSPoint(x: 798, y: 300), to: nil)
        check(nativeHost.registeredDraggedTypes == [SidebarTabDrag.pasteboardType] && nativeHost.draggingEntered(regular).isEmpty,
              "A mounted native WebKit host registers its internal drop type and leaves ordinary text drags alone")
        nativeHost.draggingExited(regular)
        guard let splitSurface = independent as? SplitDropWebView else { throw CocoaError(.coderInvalidValue) }
        check(splitSurface.registeredDraggedTypes.contains(SidebarTabDrag.pasteboardType),
              "The live WKWebView receives Alcove’s owned drag type directly")
        let sender = OwnedTabDraggingInfo(window: dragWindow, sequence: 2)
        sender.draggingPasteboard.setData(data, forType: SidebarTabDrag.pasteboardType)
        let subviews = nativeHost.subviews.count
        sender.draggingLocation = nativeHost.convert(NSPoint(x: 400, y: 300), to: nil)
        check(splitSurface.draggingEntered(sender).isEmpty && nativeHost.subviews.count == subviews,
              "The center of a native page does not create a split target or highlight")
        sender.draggingLocation = nativeHost.convert(NSPoint(x: 798, y: 300), to: nil)
        check(splitSurface.draggingUpdated(sender) == .move && nativeHost.subviews.count == subviews + 1,
              "A typed drag at the native page edge adds a directional highlight")
        sender.draggingPasteboard.clearContents()
        splitSurface.draggingEnded(sender)
        check(nativeHost.subviews.count == subviews && child.splitLayout == nil,
              "Ending a typed drag clears its indicator even after the original pasteboard is cleared")
        sender.draggingPasteboard.setData(data, forType: SidebarTabDrag.pasteboardType)
        check(splitSurface.draggingEntered(sender) == .move, "A fresh native drag can preview the same page after cancellation")
        let accepted = splitSurface.prepareForDragOperation(sender) && splitSurface.performDragOperation(sender)
        check(accepted && nativeHost.subviews.count == subviews && !child.validatesSidebarDrag(payload),
              "Dropping on the right edge clears the highlight and invalidates the old window's payload")
        check(child.splitLayout?.tabIDs == [independentTab, movingTab] && child.selectedID == independentTab && child.primaryPageView(for: movingTab) === source &&
                root.views[movingTab] == nil && child.documentIdentity(for: source) === identity,
              "A page edge split brings over the exact live tab and keeps the existing primary pane")
        _ = splitSurface.draggingEntered(regular)
        splitSurface.draggingExited(regular)
        check(nativeHost.subviews.count == subviews && child.splitLayout?.tabIDs == [independentTab, movingTab],
              "A normal WebKit drag after a split leaves the split topology and highlight alone")
        child.clearSplit()
        let leftOver = child.newTab(url: URL(string: "about:blank#left-over"))
        let attached = child.newTab(url: URL(string: "about:blank#attached"))
        child.select(independentTab)
        for id in [leftOver, movingTab, attached] { child.openInSplit(id) }
        child.select(independentTab)
        let claimedAnchor = group.claimPresentation(tabID: independentTab, in: root)
        check(claimedAnchor && child.visiblePaneIDs == [leftOver, movingTab, attached] && child.focusedID == leftOver &&
                root.views[independentTab] === independent && root.documentIdentity(for: independent) === independentIdentity,
              "Transferring a focused anchor promotes its neighbor and leaves the other split panes mounted")
        _ = group.claimPresentation(tabID: independentTab, in: child)
        child.focusPane(movingTab)
        let claimed = group.claimPresentation(tabID: movingTab, in: root)
        check(claimed && child.visiblePaneIDs == [leftOver, attached] && child.focusedID == leftOver &&
                root.views[movingTab] === source && root.documentIdentity(for: source) === identity,
              "Moving a focused split pane to another window preserves its live page and the panes it leaves behind")
        child.clearSplit()
        WebPane(webView: source, store: root).mount(in: originalHost)
        child.select(movingTab)
        check(child.selectedID == movingTab && group.presentation(tabID: movingTab, in: child) == .owned,
              "The ordinary tab selection action claims the page")
        root.openInSplit(independentTab)
        check(root.selectedID == movingTab && root.splitLayout == nil && child.views[independentTab] === independent,
              "A placeholder in another window cannot be used as a split anchor")
        check(root.views[movingTab] == nil && child.views[movingTab] === source &&
              source.navigationDelegate === child && source.uiDelegate === child,
              "The original view and delegates move to the destination with one live instance")
        check(child.documentIdentity(for: source) === identity,
              "The destination retains the exact document identity across handoff")
        WebPane(webView: source, store: child).mount(in: destinationHost)
        obsoletePane.mount(in: originalHost)
        check(source.superview === destinationHost && originalHost.subviews.isEmpty,
              "An obsolete AppKit update cannot remount a transferred view in its old host")
        let preserved = try await hasFixture(source, token: "moving")
        check(preserved, "The live page retains its unsaved form, JavaScript token and scroll position")
        check(group.presentation(tabID: movingTab, in: root) == .elsewhere(windowID: childID) && root.views[movingTab] == nil,
              "An obsolete render in the original window cannot take the page back")
        let individual = try await hasFixture(independent, token: "independent")
        check(child.views[independentTab] === independent && child.documentIdentity(for: independent) === independentIdentity && individual,
              "Claiming another tab leaves the independent live page intact")
        check(!group.claimPresentation(tabID: movingTab, in: privateWindow) && privateWindow.views.isEmpty,
              "A private window cannot claim a normal browsing document")

        let inactive = root.newTab(url: URL(string: "https://archive.example.invalid/"))
        _ = root.newTab()
        root.preferences.archiveAfterDays = 1
        root.update(inactive) { $0.lastAccessed = .distantPast }
        child.update(movingTab) {
            if $0.url.isEmpty { $0.url = "about:blank" }
            $0.lastAccessed = .distantPast
        }
        root.archiveOldTabs()
        check(child.views[movingTab] === source && child.tab(movingTab) != nil,
              "Auto-archive protects the tab selected in the other window")
        check(root.tab(inactive) == nil && root.library.archive.contains { $0.id == inactive },
              "The same archive pass removes an equally old unselected tab")

        root.close(independentTab)
        check(child.views[independentTab] == nil && root.tab(independentTab) == nil && child.tab(independentTab) == nil,
              "Closing a tab from a different window also discards its live view")

        check(group.claimPresentation(tabID: movingTab, in: root), "An explicit claim can move the tab back")
        let returned = try await hasFixture(source, token: "moving")
        check(root.views[movingTab] === source && root.documentIdentity(for: source) === identity && returned,
              "Returning the page preserves the same document and in-memory state")

        let leftTab = BrowserCore.Tab(title: "Writer choice", url: "about:blank#writer")
        let rightTab = BrowserCore.Tab(title: "Secondary choice", url: "about:blank#secondary")
        let separateSpace = Space(name: "Separate selection", tabs: [leftTab, rightTab])
        let primarySpace = root.space.id
        root.session.spaces.append(separateSpace)
        root.selectSpace(separateSpace.id); root.select(leftTab.id); root.selectSpace(primarySpace)
        child.selectSpace(separateSpace.id); child.select(rightTab.id); child.selectSpace(primarySpace)
        _ = group.focusPrimary(child)
        let selectionProbe = try root.openQuickPage(url: URL(string: "http://127.0.0.1:9/quick-selection"))
        _ = try root.promoteQuickPage(selectionProbe, to: primarySpace)
        check(child.selectedID == selectionProbe && child.session.spaces.first { $0.id == separateSpace.id }?.selected == rightTab.id &&
                root.session.spaces.first { $0.id == separateSpace.id }?.selected == leftTab.id,
              "A Quick Browse expansion preserves each window's selection in an unrelated Space")
        child.close(selectionProbe)
        let closedOrigin = root.sidebarTabDrag(attached)
        check(closedOrigin.map(child.validatesSidebarDrag) == true, "A shared sidebar tab can start a drag from an open window")
        owner.release(first.lease)
        check(closedOrigin.map(child.validatesSidebarDrag) == false, "Closing a source window invalidates its sidebar drag even while its writer stays alive")
        let survived = try await hasFixture(source, token: "moving")
        check(child.views[movingTab] === source && child.documentIdentity(for: source) === identity && survived,
              "Closing its presenter hands the still-open tab to the surviving window without reloading")

        let compact = try root.openQuickPage(url: URL(string: "https://handoff.example.invalid/"),
                                             configuration: WKWebViewConfiguration())
        let compactWeb = root.views[compact]!
        try await loadFixture(compactWeb, token: "compact")
        root.openPeek(URL(string: "about:blank")!, from: compactWeb)
        let compactPeek = root.quickPeekView(compact)!
        try await loadFixture(compactPeek, token: "compact-preview")
        let compactIdentity = root.documentIdentity(for: compactWeb)
        let peekIdentity = root.documentIdentity(for: compactPeek)
        _ = try root.promoteQuickPage(compact, to: child.space.id)
        let promoted = child.primaryPageView(for: compact)
        let draftSurvived = try await hasFixture(compactWeb, token: "compact")
        check(promoted === compactWeb && root.views[compact] == nil && child.selectedID == compact &&
            child.documentIdentity(for: compactWeb) === compactIdentity && draftSurvived,
              "Expanding Quick Browse into the surviving normal window moves the original page and selects it")
        let previewSurvived = try await hasFixture(compactPeek, token: "compact-preview")
        check(child.primaryPeekView === compactPeek && root.primaryPeekView == nil &&
            compactPeek.navigationDelegate === child && child.documentIdentity(for: compactPeek) === peekIdentity && previewSurvived,
              "Expanding Quick Browse moves its exact Peek and retains its separate draft")

        let secondaryPeekURL = URL(string: "http://127.0.0.1:9/secondary-peek-compact")!
        child.openPeek(secondaryPeekURL, from: compactWeb)
        guard let secondaryPeek = child.primaryPeekView else { throw BrowserWindowHandoffTestError.missingWindow }
        try await loadFixture(secondaryPeek, token: "source-window-preview", baseURL: secondaryPeekURL)
        let secondaryDocument = child.documentIdentity(for: secondaryPeek)
        try child.saveLinkRule(LinkRule(pattern: "/secondary-peek-compact", destination: .quickBrowse))
        let routedCompact = try child.promotePeek(in: .primary)
        let secondaryDraft = try await hasFixture(secondaryPeek, token: "source-window-preview")
        check(root.quickPage(routedCompact) != nil && root.views[routedCompact] === secondaryPeek && child.views[routedCompact] == nil &&
                root.documentIdentity(for: secondaryPeek) === secondaryDocument && secondaryDraft,
              "A secondary window's Peek becomes the actual Quick Browse document with its draft intact")

        let parent = try root.openQuickPage(url: URL(string: "http://127.0.0.1:9/quick-peek-parent"))
        let parentWeb = root.view(for: parent)
        let compactPromotionURL = URL(string: "http://127.0.0.1:9/quick-peek-expansion")!
        root.openPeek(compactPromotionURL, from: parentWeb)
        guard let routedPeek = root.quickPeekView(parent) else { throw BrowserWindowHandoffTestError.missingWindow }
        try await loadFixture(routedPeek, token: "compact-to-primary", baseURL: compactPromotionURL)
        let routedDocument = root.documentIdentity(for: routedPeek)
        let otherPreviewURL = URL(string: "http://127.0.0.1:9/keep-secondary-preview")!
        child.openPeek(otherPreviewURL, from: compactWeb)
        guard let unrelatedPeek = child.primaryPeekView else { throw BrowserWindowHandoffTestError.missingWindow }
        try await loadFixture(unrelatedPeek, token: "separate-preview", baseURL: otherPreviewURL)
        let routedMain = try root.promotePeek(in: .quick(parent), to: child.space.id)
        let mainDraft = try await hasFixture(routedPeek, token: "compact-to-primary")
        check(child.selectedID == routedMain && child.views[routedMain] === routedPeek && root.views[routedMain] == nil &&
                child.documentIdentity(for: routedPeek) === routedDocument && mainDraft,
              "A Quick Browse Peek opens as the original document in the surviving normal window")
        let otherDraft = try await hasFixture(unrelatedPeek, token: "separate-preview")
        check(child.primaryPeekView == nil && child.views.values.contains { $0 === unrelatedPeek } && otherDraft,
              "Expanding a Quick Browse Peek also preserves the destination window's existing preview as a tab")

        let operations = try await checkProfileOperations(owned: owned)
        for operation in operations { check(operation.0, operation.1) }
        if !(await owned.cleanup()) { failed += 1 }
        print("Window handoff checks: \(passed) passed, \(failed) failed")
        if failed > 0 { exit(1) }
    }

    @MainActor
    private static func checkProfileOperations(owned: OwnedWebsiteStores) async throws -> [(Bool, String)] {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("alcove-window-profile-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = SymmetricKey(size: .bits256)
        let root = BrowserStore(dataRoot: directory, keyProvider: { _ in key })
        let owner = BrowserWindowOwner(store: root)
        let first = try owner.acquirePrimaryStore()
        defer { owner.release(first.lease) }
        let defaultTab = root.newTab()
        let profile = try root.createProfile(name: "Window Handoff Fixture")
        try owned.register(profile)
        let targetSpace = root.space.id
        let originalTab = root.newTab()
        _ = root.view(for: originalTab)
        let other = try owner.acquirePrimaryStore(copying: root)
        defer { owner.release(other.lease) }
        let child = other.store
        let otherTab = child.newTab()
        _ = child.view(for: otherTab)
        let quick = try child.openQuickPage(url: URL(string: "https://profile.example.invalid/"))
        var clearReachedWebKit = false
        do {
            try await child.clearProfileData(profile) { dataStore in
                clearReachedWebKit = dataStore.identifier == profile && root.profileUnavailable(profile) &&
                    root.views[originalTab] == nil && child.views[otherTab] == nil && root.quickPage(quick) == nil
                owner.release(other.lease)
            }
        } catch ProfileError.locked {
            return [(false, "A secondary window can clear its profile through the writer")]
        }
        let clearPersisted = !root.profileUnavailable(profile) && root.tab(defaultTab) != nil &&
            root.tab(originalTab) == nil && root.tab(otherTab) == nil && child.isShuttingDown
        try root.deleteSpace(targetSpace)
        let deletion = try owner.acquirePrimaryStore(copying: root)
        defer { owner.release(deletion.lease) }
        var deleted: UUID?
        try await deletion.store.deleteProfile(profile) { deleted = $0 }
        return [
            (clearReachedWebKit, "A secondary window can clear its profile through the writer"),
            (clearPersisted, "Closing the initiating window does not interrupt the profile clear"),
            (deleted == profile && !root.profiles.contains { $0.id == profile } && root.tab(defaultTab) != nil,
             "Deletion requested from another window preserves other profiles and tabs"),
        ]
    }

    @MainActor
    private static func loadFixture(_ web: WKWebView, token: String, baseURL: URL? = nil) async throws {
        web.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        web.loadHTMLString("<input id='draft'><main style='height:5000px'></main>", baseURL: baseURL)
        for _ in 0..<500 {
            let ready = try? await web.evaluateJavaScript("document.getElementById('draft') !== null")
            if ready as? Bool == true {
                _ = try await web.evaluateJavaScript("window.handoffToken = '\(token)'; document.getElementById('draft').value = '\(token)'; window.scrollTo(0, 900); true")
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw BrowserWindowHandoffTestError.pageDidNotLoad
    }

    @MainActor
    private static func hasFixture(_ web: WKWebView, token: String) async throws -> Bool {
        try await web.evaluateJavaScript("window.handoffToken === '\(token)' && document.getElementById('draft')?.value === '\(token)' && Math.round(window.scrollY) === 900") as? Bool == true
    }
}
