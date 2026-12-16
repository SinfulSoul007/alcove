import AppKit
import BrowserCore
import CryptoKit

@main
struct BrowserWindowGroupChecks {
    @MainActor
    static func main() throws {
        var passed = 0
        var failed = 0
        func check(_ condition: Bool, _ description: String) {
            if condition {
                passed += 1
                print("PASS: \(description)")
            } else {
                failed += 1
                print("FAIL: \(description)")
            }
        }

        let rootURL = FileManager.default.temporaryDirectory.appendingPathComponent("alcove-window-group-\(UUID())")
        let movedURL = rootURL.appendingPathExtension("moved")
        defer {
            try? FileManager.default.removeItem(at: rootURL)
            try? FileManager.default.removeItem(at: movedURL)
        }
        let key = SymmetricKey(size: .bits256)
        var keyLookups = 0
        let root = BrowserStore(dataRoot: rootURL, keyProvider: { _ in keyLookups += 1; return key })
        let owner = BrowserWindowOwner(store: root)
        let first = try owner.acquirePrimaryStore()
        let otherSpace = try root.createSpace(name: "Second Space")
        let secondTab = root.newTab(url: URL(string: "https://example.net/"))
        let second = try owner.acquirePrimaryStore(copying: root)
        let child = second.store
        check(first.store === root && child !== root && owner.leaseCount == 2, "Normal windows lease distinct projections of one owner")
        check(keyLookups == 1 && root.vault != nil && root.metadataOwnership != nil && child.vault == nil && child.metadataOwnership == nil, "Only the root acquires a key, encrypted store and writer lease")
        check(child.space.id == otherSpace && child.selectedID == secondTab, "New window copies the source selection")
        let privateStore = BrowserStore(isPrivate: true)
        defer { privateStore.shutdown() }
        root.sidebarVisible = false
        root.findVisible = true
        child.selectSpace(child.session.spaces[0].id)
        check(root.space.id == otherSpace && child.space.id != otherSpace, "Selecting a Space in one window keeps the other window selection")
        check(child.sidebarVisible && !child.findVisible && !root.sidebarVisible && root.findVisible, "Sidebar and Find state stay local to each window")
        let childTab = child.newTab(url: URL(string: "https://example.org/"))
        check(root.tab(childTab)?.url == "https://example.org/" && root.selectedID == secondTab, "Direct tab creation appears in both windows with independent selection")
        var appearance = child.appearance
        appearance.animationsEnabled = false
        child.appearance = appearance
        check(!root.appearance.animationsEnabled && privateStore.appearance.animationsEnabled, "Preferences synchronize within the normal owner")

        var custom = SidebarTheme.ocean.palette
        custom.gradientDirection = .upLeft
        custom.grain = 0.65
        custom.intensity = 1.3
        child.setCustomTheme(custom)
        try child.saveCurrentTheme(in: child.space.id, name: "Pacific dusk")
        let savedTheme = child.savedThemes[0]
        let savedLibrary = try root.vault?.load(BrowserDocument.self)?.preferences.savedThemes
        let metadata = try Data(contentsOf: root.sessionURL)
        check(root.savedThemes == [savedTheme] && savedLibrary?.items == [savedTheme] &&
              metadata.range(of: Data(savedTheme.name.utf8)) == nil,
              "A named theme reaches other normal windows through the encrypted owner")
        try root.applyTheme(savedTheme, to: root.space.id)
        child.setTheme(.sand)
        check(root.space.customTheme == custom && child.activeTheme.palette == SidebarTheme.sand.palette &&
              child.savedThemes[0].palette == custom, "Theme copies retain grain, angle and intensity when another Space changes")
        do {
            try child.applyTheme(savedTheme, to: otherSpace)
            check(false, "A stale Space target cannot apply a theme")
        } catch SpaceManagementError.missingSpace {
            check(child.space.customTheme == nil, "A stale Space target cannot apply a theme")
        }
        try root.renameTheme(savedTheme, in: root.space.id, to: "Pacific evening")
        do {
            try child.removeTheme(savedTheme, in: child.space.id)
            check(false, "A stale menu cannot delete a renamed theme")
        } catch SavedThemes.Failure.changed {
            check(child.savedThemes.first?.name == "Pacific evening" && child.savedThemes.first?.id == savedTheme.id,
                  "A stale menu cannot delete a renamed theme")
        }
        check(privateStore.savedThemes.isEmpty, "Private windows never inherit the names of normal themes")
        try privateStore.saveCurrentTheme(in: privateStore.space.id, name: "Only here")
        try child.removeTheme(child.savedThemes[0], in: child.space.id)
        check(root.savedThemes.isEmpty && root.space.customTheme == custom && privateStore.savedThemes.first?.name == "Only here",
              "Removing a saved theme leaves applied colors and the private library untouched")

        let savedBefore = try root.vault?.load(BrowserDocument.self)
        let stale = root.makeDocument()
        let newProfile = try child.createProfile(name: "Testing Profile")
        check(root.profiles.contains { $0.id == newProfile } && child.activeProfileID == newProfile && root.activeProfileID != newProfile, "Durable profile creation updates all windows and selects only in the initiator")
        check(root.tab(childTab) != nil && privateStore.tab(childTab) == nil, "Normal tab changes stay outside private browsing")
        do {
            try root.commitProfileDocument(stale)
            check(false, "A stale prepared snapshot cannot overwrite the newer profile")
        } catch BrowserWindowGroupError.staleDocument {
            check(root.profiles.contains { $0.id == newProfile }, "A stale prepared snapshot cannot overwrite the newer profile")
        }
        let savedAfter = try root.vault?.load(BrowserDocument.self)
        check(savedBefore?.profiles?.contains { $0.id == newProfile } == false &&
              savedAfter?.profiles?.contains { $0.id == newProfile } == true,
              "A transaction from a second window commits through the original encrypted store")
        let quickURL = URL(string: "https://example.org/quick")!
        var presentedQuick: [UUID] = []
        root.quickPageRequested = { presentedQuick.append($0) }
        let quick = try child.openQuickPage(url: quickURL)
        check(root.quickPage(quick) != nil && child.quickPage(quick) != nil, "Compact pages remain shared with the root service store")
        let existing = try child.openQuickPage(url: quickURL)
        check(existing == quick && presentedQuick == [quick, quick], "Reopening a compact page from a secondary window surfaces the existing native window")
        root.quickPageRequested = nil
        let profileWebsiteStore = root.websiteDataStore(forProfile: newProfile)
        check(profileWebsiteStore === child.websiteDataStore(forProfile: newProfile) && child.namedDataStores.isEmpty,
              "The writer alone retains the shared WebKit data store for a profile")
        let quickLease = try owner.acquireQuick(quick)
        child.selectSpace(otherSpace)
        try root.renameSpace(otherSpace, name: "Renamed across windows")
        check(child.space.name == "Renamed across windows", "Space edits update the other window immediately")
        let durable = try root.vault?.load(BrowserDocument.self)
        check(durable?.workingRevision == nil, "The in-process edit revision is absent from the saved document")
        try root.deleteSpace(otherSpace)
        check(child.space.id != otherSpace && child.tab(secondTab) == nil, "Removing a Space repairs the other window and removes its tabs")

        owner.release(first.lease)
        check(!owner.isClosed && !root.isShuttingDown && root.metadataOwnership != nil &&
              owner.leaseCount == 2 && child.quickPage(quick) != nil, "Closing the root window keeps the writer and compact pages alive")
        let closed = child.makeDocument()
        owner.release(second.lease)
        check(child.isShuttingDown && !root.isShuttingDown && root.quickPage(quick) != nil, "Closing a member retires only its store while a compact window remains")
        do {
            try child.commitProfileDocument(closed)
            check(false, "A closed member cannot commit")
        } catch is CancellationError {
            check(true, "A closed member cannot commit")
        }

        let last = try owner.acquirePrimaryStore()
        let observer = try owner.acquirePrimaryStore(copying: last.store)
        let published = last.store.makeDocument()
        try FileManager.default.moveItem(at: rootURL, to: movedURL)
        do {
            var invalid = published
            invalid.preferences.archiveAfterDays = 99
            try last.store.commitProfileDocument(invalid)
            check(false, "A writer failure keeps the proposed state out of every window")
        } catch {
            check(!root.savingEnabled && !observer.store.savingEnabled && observer.store.preferences.archiveAfterDays != 99,
                  "A writer failure keeps the proposed state out of every window")
        }
        owner.release(last.lease)
        owner.release(observer.lease)
        owner.release(quickLease)
        check(owner.isClosed && root.isShuttingDown && root.metadataOwnership == nil, "The last lease releases the sole writer and completes shutdown")

        let layoutURL = rootURL.appendingPathExtension("layout")
        defer { try? FileManager.default.removeItem(at: layoutURL) }
        let savedRoot = BrowserStore(dataRoot: layoutURL, keyProvider: { _ in key })
        let savedOwner = BrowserWindowOwner(store: savedRoot)
        let savedFirst = try savedOwner.acquirePrimaryStore()
        let savedSecond = try savedOwner.acquirePrimaryStore(copying: savedRoot)
        let leftTab = savedRoot.newTab()
        let rightTab = savedSecond.store.newTab()
        let leftFrame = BrowserWindowFrame(x: 51, y: 48, width: 810, height: 620)
        let rightFrame = BrowserWindowFrame(x: 901, y: 48, width: 820, height: 630)
        let layoutGroup = savedRoot.windowGroup!
        layoutGroup.recordFrame(leftFrame, for: savedRoot)
        layoutGroup.recordFrame(rightFrame, for: savedSecond.store)
        layoutGroup.focusPrimary(savedSecond.store)
        try savedRoot.renameSpace(savedRoot.space.id, name: "Persist both windows")
        let layoutSaved = try savedRoot.vault?.load(BrowserDocument.self)?.windowRestore
        check(layoutSaved?.records.count == 2 && layoutSaved?.focusedWindowID == savedSecond.store.windowGroupID,
              "Durable shared edits include the identities of both current windows")
        savedRoot.shutdown()
        savedOwner.release(savedFirst.lease)
        savedOwner.release(savedSecond.lease)

        let newRoot = BrowserStore(dataRoot: layoutURL, keyProvider: { _ in key })
        let newOwner = BrowserWindowOwner(store: newRoot)
        let opened = try newOwner.restorePrimaryStores()
        defer {
            for entry in opened { newOwner.release(entry.lease) }
            if !newRoot.isShuttingDown { newRoot.shutdown() }
        }
        let left = opened.first { $0.store.selectedID == leftTab }
        let right = opened.first { $0.store.selectedID == rightTab }
        check(opened.count == 2 && left?.frame == leftFrame && right?.frame == rightFrame && right?.focused == true,
              "Relaunch reconstructs two independent window stores with their saved frames and focus")
        if let left, let right {
            let reopened = newRoot.windowGroup!
            check(reopened.presentation(tabID: rightTab, in: right.store) == .owned &&
                reopened.presentation(tabID: rightTab, in: left.store) == .elsewhere(windowID: right.store.windowGroupID!),
                "Relaunch restores the saved tab assignment")
            newOwner.release(left.lease)
            right.store.flush()
            let remaining = try newRoot.vault?.load(BrowserDocument.self)?.windowRestore
            check(remaining?.records.map(\.selection.id) == [right.store.windowGroupID!] && right.store.tab(leftTab) != nil,
                  "Closing a window removes its restore record and preserves the shared tabs")
        }
        print("Window group checks: \(passed) passed, \(failed) failed")
        if failed > 0 { exit(1) }
    }
}
