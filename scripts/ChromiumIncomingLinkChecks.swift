import AppKit
import ApplicationServices
import SwiftUI
import CryptoKit
import BrowserCore

/// AppDelegate/owner/store are production objects. Only native windows/pages
/// are controlled; the executable requires the normal disposable runtime guard.
@MainActor private final class IncomingPageBoundary: BrowserPageSource {
    let engine = BrowserPageEngine.chromium
    let isPrivate = false, ownerID = UUID()
    var presentationVersion: UInt64 = 0
    private var records: [UUID: (StoredPageBinding, SourceFixturePage, NSObject)] = [:]
    private var initial: Set<UUID> = []
    var loads: [(UUID, String)] = []
    private(set) var nativeCommandCount = 0
    func hasOwner(_ ownerID: UUID) -> Bool { ownerID == self.ownerID }
    func resolve(tabID: UUID, profileID: UUID, ownerID: UUID) -> BrowserBoundPage? {
        guard ownerID == self.ownerID, let record = records[tabID], record.0.context.profileID == profileID else { return nil }
        return BrowserBoundPage(binding: record.0, backend: record.1, metadata: BrowserPageMetadata(title: "", committedURL: nil, favicon: nil, progress: 0))
    }
    func isCurrent(_ binding: StoredPageBinding) -> Bool { records[binding.tabID]?.0 == binding }
    func observe(_ callback: @escaping @MainActor (StoredPageBinding, BrowserPageFields) -> Void) -> UUID { UUID() }
    func removeObserver(_ token: UUID) {}
    func refresh() { nativeCommandCount += 1 }
    func preparePage(tabID: UUID, profileID: UUID, ownerID: UUID) throws -> StoredPageBinding {
        nativeCommandCount += 1
        guard hasOwner(ownerID) else { throw StoredPageError.unavailable }
        if let record = records[tabID] {
            guard record.0.context.profileID == profileID else { throw StoredPageError.wrongScope }
            return record.0
        }
        let page = NSObject()
        let context = PageContext(ownerID: ownerID, profileID: profileID, pageID: ObjectIdentifier(page), isPrivate: false)
        let binding = StoredPageBinding(tabID: tabID, context: context)
        records[tabID] = (binding, SourceFixturePage(context), page); return binding
    }
    func loadPageURL(_ binding: StoredPageBinding, url: URL, userInitiated: Bool, onlyIfInitial: Bool, validating: @MainActor () -> Bool) -> Bool {
        nativeCommandCount += 1
        guard isCurrent(binding), validating() else { return false }
        if onlyIfInitial && initial.contains(binding.tabID) { return true }
        initial.insert(binding.tabID); loads.append((binding.context.profileID, url.absoluteString)); return true
    }
    func selectPage(_ binding: StoredPageBinding) -> Bool { nativeCommandCount += 1; return isCurrent(binding) }
}

@main struct ChromiumIncomingLinkChecks {
    @MainActor static func main() {
        guard CaptureRuntime.qualified() else { fputs("Refusing native checks outside the qualified disposable runner\n", stderr); exit(78) }
        NSApplication.shared.setActivationPolicy(.prohibited); setbuf(stdout, nil)
        Task { @MainActor in
            do { try await run() } catch { print("FAIL: \(error)"); exit(1) }
        }
        NSApp.run()
    }
    @MainActor static func run() async throws {
        var checks = 0, failures = 0
        func check(_ value: Bool, _ name: String) { checks += 1; if !value { failures += 1 }; print((value ? "PASS: " : "FAIL: ") + name) }
        func settle() async { for _ in 0..<12 { try? await Task.sleep(for: .milliseconds(5)) } }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("alcove-incoming-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let key = SymmetricKey(size: .bits256), provider = PrimaryFixtureProvider()
        var sources: [IncomingPageBoundary] = [], attachmentErrors: [Error] = []
        provider.onCreate = { window in
            guard let store = provider.entries[window]?.store else { return }
            let source = IncomingPageBoundary(); sources.append(source)
            do { try store.attachPageSource(source, ownerID: source.ownerID) } catch { attachmentErrors.append(error) }
        }
        let host = AppDelegate(primaryWindows: provider, makeStore: { privateMode, engine in
            let store = BrowserStore(isPrivate: privateMode, pageEngine: engine, dataRoot: root, keyProvider: { _ in key })
            store.preferences.onboardingCompleted = true; store.onboardingVisible = false
            store.preferences.automaticUpdateChecks = true; store.preferences.quickBrowseArchiveHours = 0
            return store
        })
        defer { host.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification)); provider.closeAll() }
        host.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        guard let owner = host.normalOwner else { throw BrowserWindowOwnerError.closed }
        let store = owner.store
        check(!host.updates.updatesEnabled && host.updateTimer == nil,
              "Native application startup has no WebKit update controller eligibility or periodic timer")
        let initial = URL(string: "https://incoming.example/fresh")!
        host.application(NSApp, open: [initial]); await settle()
        check(store.allQuickPages.isEmpty && store.session.spaces.flatMap(\.tabs).contains(where: { $0.url == initial.absoluteString }) &&
              host.windows.keys.contains(where: host.canPresentPrimaryWindow),
              "Actual incoming-link composition opens a fresh native default in a presentable normal Space")
        check(attachmentErrors.isEmpty && sources.contains(where: { $0.loads.contains(where: { $0.1 == initial.absoluteString }) }),
              "The incoming default target reaches the controlled native page without WebKit")
        let profile = try store.createProfile(name: "Explicit route")
        let target = store.session.spaces.first(where: { $0.effectiveProfileID == profile })!.id
        try store.saveLinkRule(LinkRule(pattern: "/named", destination: .space(target)))
        let beforeNamedQuick = store.allQuickPages.count
        let named = URL(string: "https://incoming.example/named")!
        host.application(NSApp, open: [named]); await settle()
        check(store.session.spaces.first(where: { $0.id == target })?.tabs.contains(where: { $0.url == named.absoluteString }) == true &&
              store.allQuickPages.count == beforeNamedQuick, "Explicit native incoming routes retain their named Space and profile")
        func rejectsQuickRoute(_ change: () throws -> Void) throws -> Bool {
            do { try change(); return false }
            catch LinkRoutingError.nativeQuickUnavailable { return true }
        }
        let quickRule = LinkRule(pattern: "/quick", destination: .quickBrowse)
        let incomingVault = MetadataStore(url: store.sessionURL, key: key)
        let preferencesBefore = store.preferences
        let routingBytes = try Data(contentsOf: store.sessionURL)
        let refusedDefault = try rejectsQuickRoute { try store.setDefaultLinkDestination(.quickBrowse) }
        let refusedRule = try rejectsQuickRoute { try store.saveLinkRule(quickRule) }
        let bytesAfterRefusal = try Data(contentsOf: store.sessionURL)
        check(refusedDefault && refusedRule && store.effectiveDefaultLinkDestination == .mostRecentSpace &&
              store.preferences.linkDefaultDestination == preferencesBefore.linkDefaultDestination &&
              store.preferences.quickBrowseExternalLinks == preferencesBefore.quickBrowseExternalLinks &&
              store.preferences.linkRules == preferencesBefore.linkRules && bytesAfterRefusal == routingBytes,
              "Native settings reject new Quick Browse defaults and routes before changing preferences or saving")

        // A document saved by an older version can still contain both settings.
        let disableRule = LinkRule(pattern: "/legacy-disable", destination: .quickBrowse)
        var previousVersion = store.makeDocument()
        previousVersion.preferences.linkDefaultDestination = .quickBrowse
        previousVersion.preferences.quickBrowseExternalLinks = true
        previousVersion.preferences.linkRules = store.linkRuleCatalog.entries + [quickRule, disableRule]
        try store.commitProfileDocument(previousVersion)
        check(store.effectiveDefaultLinkDestination == .quickBrowse && store.linkRuleCatalog.entries.contains(quickRule),
              "Previously saved Quick Browse settings remain visible for correction")
        try store.setDefaultLinkDestination(.mostRecentSpace)
        let savedDefault = try incomingVault.load(BrowserDocument.self)?.preferences
        check(store.effectiveDefaultLinkDestination == .mostRecentSpace &&
              savedDefault?.linkDefaultDestination == .mostRecentSpace && savedDefault?.quickBrowseExternalLinks == false,
              "Changing a legacy Quick Browse default to Most Recent Space persists the repair")
        var disabled = disableRule; disabled.enabled = false
        try store.saveLinkRule(disabled)
        var repurposed = disabled; repurposed.pattern = "/other-quick-match"
        let refusedEnable = try rejectsQuickRoute { try store.saveLinkRule(disableRule) }
        let refusedRepurpose = try rejectsQuickRoute { try store.saveLinkRule(repurposed) }
        let savedRules = try incomingVault.load(BrowserDocument.self)?.preferences.linkRules
        check(refusedEnable && refusedRepurpose && store.linkRuleCatalog.entries.contains(disabled) &&
              savedRules?.contains(disabled) == true && savedRules?.contains(quickRule) == true,
              "A legacy Quick Browse rule can be disabled and saved without permitting reactivation or retargeting")
        let previousTabs = store.session.spaces.flatMap(\.tabs).map(\.id)
        let previousQuick = store.allQuickPages.count
        host.application(NSApp, open: [URL(string: "https://incoming.example/quick")!]); await settle()
        check(store.allQuickPages.count == previousQuick && store.session.spaces.flatMap(\.tabs).map(\.id) == previousTabs && store.message != nil,
              "An unsupported saved Quick route reports refusal without persisting an invisible page")
        let archiveProfile = store.activeProfileID, archiveSpace = store.space.id
        var archived = BrowserCore.Tab(title: "Archived native page", url: "https://incoming.example/quick/archive")
        archived.archivedSpaceID = archiveSpace
        let unrelated = BrowserCore.Tab(title: "Unrelated archived page", url: "https://incoming.example/other/archive")
        var seededDocument = store.makeDocument(), library = seededDocument.library(for: archiveProfile)
        library.archive.append(contentsOf: [archived, unrelated])
        seededDocument.setLibrary(library, for: archiveProfile)
        try store.commitQuickDocument(seededDocument)
        await settle()

        let documentEncoder = JSONEncoder()
        documentEncoder.outputFormatting = .sortedKeys
        let metadata = MetadataStore(url: store.sessionURL, key: key)
        guard let savedBefore = try metadata.load(BrowserDocument.self) else { throw BrowserWindowOwnerError.closed }
        let modelBefore = try ArchiveDocumentSnapshot(store.makeDocument(),encoder:documentEncoder)
        let ciphertextBefore = try Data(contentsOf: store.sessionURL)
        let archiveBefore = store.library(for: archiveProfile).archive.map(\.id)
        let quickBefore = store.allQuickPages.map(\.id)
        let commandsBefore = sources.map(\.nativeCommandCount), windowsBefore = provider.creationCount
        let previousQuickRequest = store.quickPageRequested
        var quickRequests = 0
        store.quickPageRequested = { id in
            quickRequests += 1
            previousQuickRequest?(id)
        }
        defer { store.quickPageRequested = previousQuickRequest }

        var rejectedQuickDestination = false
        do { _ = try store.restoreArchivedRouted(archived.id, profileID: archiveProfile) }
        catch LinkRoutingError.nativeQuickUnavailable { rejectedQuickDestination = true }
        catch { print("Unexpected archive routing error:", error) }
        check(rejectedQuickDestination, "Routed Chromium archive restore rejects the unsupported Quick Browse destination")
        store.message = nil
        store.restoreArchived(archived.id)
        await settle()
        check(store.message == LinkRoutingError.nativeQuickUnavailable.errorDescription &&
              store.library(for: archiveProfile).archive.map(\.id) == archiveBefore &&
              store.allQuickPages.map(\.id) == quickBefore,
              "The archive action shows the routing error and keeps both original archives and Quick records")
        let modelAfter = try ArchiveDocumentSnapshot(store.makeDocument(),encoder:documentEncoder)
        let ciphertextAfter = try Data(contentsOf: store.sessionURL)
        let savedAfter = try metadata.load(BrowserDocument.self)
        let savedSnapshotBefore = try ArchiveDocumentSnapshot(savedBefore,encoder:documentEncoder)
        let savedSnapshotAfter = try savedAfter.map { try ArchiveDocumentSnapshot($0,encoder:documentEncoder) }
        logArchivePersistence(scope:"routed",model:(modelBefore.rawEncoding,modelAfter.rawEncoding),
                              saved:(savedSnapshotBefore.rawEncoding,savedSnapshotAfter?.rawEncoding ?? Data("null".utf8)),
                              ciphertext:(ciphertextBefore,ciphertextAfter),
                              equalDocuments:(modelBefore == modelAfter,savedSnapshotBefore == savedSnapshotAfter))
        check(modelAfter == modelBefore && ciphertextAfter == ciphertextBefore && savedSnapshotAfter == savedSnapshotBefore,
              "Rejected Chromium archive routing leaves the full document, saved records and ciphertext unchanged")
        check(quickRequests == 0 && sources.map(\.nativeCommandCount) == commandsBefore &&
              provider.creationCount == windowsBefore && store.views.isEmpty,
              "Rejected Chromium archive routing requests neither Quick presentation nor a native page command or WebKit view")

        try store.saveLinkRule(LinkRule(id: quickRule.id, kind: quickRule.kind, pattern: quickRule.pattern,
                                        destination: .space(archiveSpace)))
        store.restoreArchived(archived.id)
        await settle()
        check(store.library(for: archiveProfile).archive.map(\.id) == archiveBefore.filter { $0 != archived.id } &&
              store.session.spaces.first(where: { $0.id == archiveSpace })?.tabs.contains(where: { $0.url == archived.url }) == true &&
              store.allQuickPages.map(\.id) == quickBefore && quickRequests == 0,
              "Changing the saved route to a normal Space restores the same protected archive entry")

        store.awaitingInitialMetadata = true
        let queued = URL(string: "https://incoming.example/queued")!
        host.application(NSApp, open: [queued])
        check(owner.pendingExternalURLs == [queued], "Incoming links retain the existing metadata-startup queue")
        store.awaitingInitialMetadata = false; host.metadataDidLoad(owner); await settle()
        check(owner.pendingExternalURLs.isEmpty && store.allQuickPages.isEmpty && store.session.spaces.flatMap(\.tabs).contains(where: { $0.url == queued.absoluteString }),
              "Queued native incoming links drain into normal Spaces after metadata becomes ready")
        let libraryProfile = store.activeProfileID
        var compactArchive = BrowserCore.Tab(title: "Archived Quick Browse", url: "https://incoming.example/archive/compact")
        compactArchive.archiveSource = "quickBrowse"
        var compactDocument = store.makeDocument(), compactLibrary = compactDocument.library(for: libraryProfile)
        compactLibrary.archive.insert(compactArchive, at: 0)
        compactDocument.setLibrary(compactLibrary, for: libraryProfile)
        try store.commitQuickDocument(compactDocument)
        await settle()

        let libraryWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 550),
                                     styleMask: [.titled, .closable], backing: .buffered, defer: false)
        libraryWindow.isReleasedWhenClosed = false
        libraryWindow.title = "Alcove Archive Fixture"
        let panel = NSHostingView(rootView: LibraryPanel(store: store))
        panel.safeAreaRegions = []; panel.sizingOptions = []
        store.librarySection = .archive; store.libraryVisible = true
        libraryWindow.contentView = panel
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        libraryWindow.makeKeyAndOrderFront(nil)
        panel.layoutSubtreeIfNeeded()
        defer { libraryWindow.contentView = nil; libraryWindow.close() }

        // SwiftUI realizes its owned compatibility children when an AX client
        // queries the application. Read only this process and request no access.
        let ownWindowStatus = await Task.detached {
            let ownApplication = AXUIElementCreateApplication(getpid())
            var windows: CFTypeRef?
            let status = AXUIElementCopyAttributeValue(ownApplication, kAXWindowsAttribute as CFString, &windows)
            return (status.rawValue, (windows as? [AXUIElement])?.count ?? 0)
        }.value
        print("Archive AX window status \(ownWindowStatus.0), windows \(ownWindowStatus.1), visible \(libraryWindow.isVisible)")
        let actionID = "AlcoveRestoreQuickArchive-\(compactArchive.id.uuidString)"
        func settleArchive(_ predicate: () -> Bool) async {
            let deadline = ContinuousClock.now.advanced(by:.seconds(2))
            while !predicate(), ContinuousClock.now < deadline { try? await Task.sleep(for:.milliseconds(20)) }
        }
        func archiveErrorReachedPanel() -> Bool {
            guard let error = archiveElement("AlcoveArchiveRestoreError", in: panel) else { return false }
            let labels = [archiveAttribute(error,.value), archiveAttribute(error,.title), error.accessibilityLabel?()]
            return labels.compactMap { $0 as? String }.contains(LinkRoutingError.nativeQuickUnavailable.errorDescription ?? "")
        }
        // Let any earlier main-window autosave finish before comparing exact ciphertext.
        try await Task.sleep(for:.milliseconds(450))
        await settleArchive { archiveElement(actionID,in:panel) != nil }
        let action = archiveElement(actionID,in:panel)
        let role = action.flatMap { archiveAttribute($0,.role) as? String ?? $0.accessibilityRole?()?.rawValue }
        check(ownWindowStatus.0 == AXError.success.rawValue && ownWindowStatus.1 > 0 &&
              libraryWindow.isVisible && role == NSAccessibility.Role.button.rawValue,
              "The actual Library archive row exposes its Quick Browse button")

        let compactBefore = try ArchiveDocumentSnapshot(store.makeDocument(),encoder:documentEncoder)
        let compactDiskBefore = try Data(contentsOf:store.sessionURL)
        let savedCompactBefore = try metadata.load(BrowserDocument.self).map { try ArchiveDocumentSnapshot($0,encoder:documentEncoder) }
        let archiveIDsBefore = store.library(for:libraryProfile).archive.map(\.id)
        let compactQuickIDsBefore = store.allQuickPages.map(\.id)
        let compactRequestsBefore = quickRequests, compactWindowsBefore = provider.creationCount
        let compactCommandsBefore = sources.map(\.nativeCommandCount)
        let pressed = action.map(pressArchiveElement) ?? false
        await settleArchive { archiveErrorReachedPanel() || !store.libraryVisible }
        check(pressed && archiveErrorReachedPanel() && store.libraryVisible,
              "Pressing Quick Browse in the Library displays the Chromium refusal and keeps the panel open")
        check(store.library(for:libraryProfile).archive.map(\.id) == archiveIDsBefore &&
              store.allQuickPages.map(\.id) == compactQuickIDsBefore,
              "The Library route preserves the complete Quick Browse archive and live Quick records")
        let compactAfter = try ArchiveDocumentSnapshot(store.makeDocument(),encoder:documentEncoder)
        let compactDiskAfter = try Data(contentsOf:store.sessionURL)
        let savedCompactAfter = try metadata.load(BrowserDocument.self).map { try ArchiveDocumentSnapshot($0,encoder:documentEncoder) }
        logArchivePersistence(scope:"library",model:(compactBefore.rawEncoding,compactAfter.rawEncoding),
                              saved:(savedCompactBefore?.rawEncoding ?? Data("null".utf8),
                                     savedCompactAfter?.rawEncoding ?? Data("null".utf8)),
                              ciphertext:(compactDiskBefore,compactDiskAfter),
                              equalDocuments:(compactBefore == compactAfter,savedCompactBefore == savedCompactAfter))
        check(compactAfter == compactBefore && compactDiskAfter == compactDiskBefore && savedCompactAfter == savedCompactBefore,
              "The Library refusal leaves the full document, saved records and ciphertext unchanged")
        check(quickRequests == compactRequestsBefore && provider.creationCount == compactWindowsBefore &&
              sources.map(\.nativeCommandCount) == compactCommandsBefore && store.views.isEmpty,
              "The Library refusal makes no Quick presentation request, engine command or WebKit view")
        print("\(checks) incoming Chromium checks, \(failures) failures")
        exit(failures == 0 ? 0 : 1)
    }
}

@MainActor private func archiveAttribute(_ node: AnyObject, _ name: NSAccessibility.Attribute) -> Any? {
    let selector = NSSelectorFromString("accessibilityAttributeValue:")
    guard let object = node as? NSObject, object.responds(to:selector) else { return nil }
    return object.perform(selector,with:name.rawValue)?.takeUnretainedValue()
}

@MainActor private func archiveElement(_ id: String, in view: NSView) -> AnyObject? {
    var visited: Set<ObjectIdentifier> = []
    func find(_ node: AnyObject) -> AnyObject? {
        guard visited.count < 1500, visited.insert(ObjectIdentifier(node)).inserted else { return nil }
        let identifier = archiveAttribute(node,.identifier) as? String ?? node.accessibilityIdentifier?()
        if identifier == id { return node }
        let children = (archiveAttribute(node,.children) as? [Any] ?? []) + (node.accessibilityChildren?() ?? [])
        for child in children {
            if let found = find(child as AnyObject) { return found }
        }
        return nil
    }
    return find(view)
}

@MainActor private func pressArchiveElement(_ node: AnyObject) -> Bool {
    let names = NSSelectorFromString("accessibilityActionNames")
    let perform = NSSelectorFromString("accessibilityPerformAction:")
    if let object = node as? NSObject, object.responds(to:names), object.responds(to:perform),
       let actions = object.perform(names)?.takeUnretainedValue() as? [String],
       actions.contains(NSAccessibility.Action.press.rawValue) {
        _ = object.perform(perform,with:NSAccessibility.Action.press.rawValue)
        return true
    }
    return node.accessibilityPerformPress?() == true
}

private struct ArchiveDocumentSnapshot: Equatable {
    let rawEncoding: Data
    private let lastUsedSpaces: [UUID: UUID]?
    private let remainingEncoding: Data

    init(_ document:BrowserDocument,encoder:JSONEncoder) throws {
        rawEncoding = try encoder.encode(document)
        lastUsedSpaces = document.session.lastUsedSpaces
        // UUID dictionaries encode as alternating key/value arrays. Compare
        // this one map structurally and continue checking every other field.
        var remaining = document
        remaining.session.lastUsedSpaces = nil
        remainingEncoding = try encoder.encode(remaining)
    }

    static func == (lhs:Self,rhs:Self) -> Bool {
        lhs.lastUsedSpaces == rhs.lastUsedSpaces && lhs.remainingEncoding == rhs.remainingEncoding
    }
}

private func logArchivePersistence(scope:String,model:(before:Data,after:Data),
                                   saved:(before:Data,after:Data),ciphertext:(before:Data,after:Data),
                                   equalDocuments:(model:Bool,saved:Bool)) {
    print("ARCHIVE_PERSISTENCE_DOCUMENTS \(scope) modelEqual=\(equalDocuments.model) savedEqual=\(equalDocuments.saved)")
    let operands = [("model",model),("saved",saved),("ciphertext",ciphertext)]
    func digest(_ data:Data) -> String { SHA256.hash(data:data).map { String(format:"%02x",$0) }.joined() }
    for (name, pair) in operands {
        print("ARCHIVE_PERSISTENCE \(scope) \(name) equal=\(pair.before == pair.after) " +
              "beforeBytes=\(pair.before.count) afterBytes=\(pair.after.count) " +
              "beforeSHA256=\(digest(pair.before)) afterSHA256=\(digest(pair.after))")
    }
    for (name, pair) in operands.prefix(2) where pair.before != pair.after {
        let maximumJSONBytes = 256 * 1024
        guard pair.before.count <= maximumJSONBytes, pair.after.count <= maximumJSONBytes,
              let before = try? JSONSerialization.jsonObject(with:pair.before),
              let after = try? JSONSerialization.jsonObject(with:pair.after) else {
            print("ARCHIVE_PERSISTENCE_DELTA \(scope) \(name) unavailable")
            continue
        }
        let beforeSpaces = archiveLastUsedSpaces(before), afterSpaces = archiveLastUsedSpaces(after)
        if let beforeSpaces,let afterSpaces {
            print("ARCHIVE_PERSISTENCE_MAP \(scope) \(name) session.lastUsedSpaces equal=\(beforeSpaces == afterSpaces) " +
                  "beforeEntries=\(beforeSpaces.count) afterEntries=\(afterSpaces.count)")
        }
        logArchiveJSONDifferences(scope:scope,operand:name,before:before,after:after)
    }
}

private func archiveLastUsedSpaces(_ root:Any) -> [String:String]? {
    guard let document = root as? [String:Any],let session = document["session"] as? [String:Any],
          let pairs = session["lastUsedSpaces"] as? [String], pairs.count.isMultiple(of:2) else { return nil }
    var map: [String:String] = [:]
    for index in stride(from:0,to:pairs.count,by:2) {
        guard map.updateValue(pairs[index+1],forKey:pairs[index]) == nil else { return nil }
    }
    return map
}

private func logArchiveJSONDifferences(scope:String,operand:String,before:Any,after:Any) {
    // These are synthetic fixture documents. Report only a bounded set of
    // paths and small scalar values, with no encoded document or ciphertext.
    let maximumReports = 12
    var reports = 0
    func summary(_ node:Any?) -> String {
        if let text = node as? String { return String(reflecting:String(text.prefix(96))) }
        if let number = node as? NSNumber { return number.stringValue }
        if let items = node as? [Any] { return "<array \(items.count)>" }
        if let object = node as? [String:Any] { return "<object \(object.count)>" }
        return node == nil ? "<missing>" : "<null>"
    }
    func walk(_ left:Any?,_ right:Any?,path:String,depth:Int) {
        guard reports < maximumReports else { return }
        if let left = left as? NSObject,let right = right as? NSObject,left.isEqual(right) { return }
        if depth < 12 {
            if let left = left as? [String:Any],let right = right as? [String:Any] {
                for key in Set(left.keys).union(right.keys).sorted() {
                    walk(left[key],right[key],path:path+"."+key,depth:depth+1)
                    if reports == maximumReports { break }
                }
                return
            }
            if let left = left as? [Any],let right = right as? [Any] {
                for index in 0..<max(left.count,right.count) {
                    walk(index < left.count ? left[index] : nil,index < right.count ? right[index] : nil,
                         path:path+"[\(index)]",depth:depth+1)
                    if reports == maximumReports { break }
                }
                return
            }
        }
        reports += 1
        print("ARCHIVE_PERSISTENCE_DELTA \(scope) \(operand) \(path.prefix(160)) " +
              "before=\(summary(left)) after=\(summary(right))")
    }
    walk(before,after,path:"$",depth:0)
    if reports == maximumReports { print("ARCHIVE_PERSISTENCE_DELTA \(scope) \(operand) capped=\(maximumReports)") }
}
