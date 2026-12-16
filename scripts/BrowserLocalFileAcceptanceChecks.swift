import AppKit
import BrowserCore
import CryptoKit

/// Only the external page boundary is controlled. The real AppDelegate,
/// BrowserStore and durable navigation transaction must route an accepted file.
@MainActor private final class LocalFileAcceptanceSource: BrowserPageSource {
    struct Load { let binding: StoredPageBinding; let url: URL; let userInitiated: Bool }
    let engine = BrowserPageEngine.chromium
    let ownerID = UUID()
    let isPrivate: Bool
    var presentationVersion: UInt64 = 0
    private var identity = NSObject()
    var binding: StoredPageBinding
    let page: SourceFixturePage
    private(set) var fileLoads: [Load] = []
    private(set) var ordinaryFileAttempts = 0
    private(set) var selections: [(binding: StoredPageBinding, fileLoadCount: Int, duringFileLoad: Bool)] = []
    private var deliveringFileLoad = false
    var onFileLoad: (() -> Void)?
    var onBeforeFileLoad: (() -> Void)?
    private var metadata = BrowserPageMetadata(title: "", committedURL: nil, favicon: nil, progress: 0)
    private var observers: [UUID: @MainActor (StoredPageBinding, BrowserPageFields) -> Void] = [:]
    private var documentEpochs: [UUID: (binding: StoredPageBinding, epoch: UInt64)] = [:]
    private var backgroundIdentities: [UUID: NSObject] = [:]
    init(tabID: UUID, isPrivate: Bool) {
        self.isPrivate = isPrivate
        let object = NSObject(); identity = object
        let context = PageContext(ownerID: ownerID, profileID: BrowserProfile.defaultID,
            pageID: ObjectIdentifier(object), isPrivate: isPrivate)
        binding = StoredPageBinding(tabID: tabID, context: context)
        page = SourceFixturePage(context)
        documentEpochs[tabID] = (binding, 0)
    }
    func hasOwner(_ ownerID: UUID) -> Bool { ownerID == self.ownerID }
    func pageLocation(tabID: UUID, profileID: UUID) -> BrowserPageLocation {
        tabID == binding.tabID && profileID == binding.context.profileID ? .prepared(binding) : .unprepared
    }
    func resolve(tabID: UUID, profileID: UUID, ownerID: UUID) -> BrowserBoundPage? {
        guard hasOwner(ownerID), tabID == binding.tabID, profileID == binding.context.profileID else { return nil }
        return BrowserBoundPage(binding: binding, backend: page, metadata: metadata)
    }
    func isCurrent(_ binding: StoredPageBinding) -> Bool { binding == self.binding && page.context == binding.context }
    func observe(_ callback: @escaping @MainActor (StoredPageBinding, BrowserPageFields) -> Void) -> UUID {
        let token = UUID(); observers[token] = callback; return token
    }
    func removeObserver(_ token: UUID) { observers.removeValue(forKey: token) }
    func refresh() {}
    // Cached exact-record API, deliberately valid before it becomes a protocol
    // requirement. No SDK or Find document getter is involved.
    func documentGeneration(for binding: StoredPageBinding) -> UInt64? {
        guard let record = documentEpochs[binding.tabID], record.binding == binding else { return nil }
        return record.epoch
    }
    func registerBackgroundDocument(tabID: UUID) -> StoredPageBinding {
        let object = NSObject(); backgroundIdentities[tabID] = object
        let context = PageContext(ownerID: ownerID, profileID: binding.context.profileID,
            pageID: ObjectIdentifier(object), isPrivate: isPrivate)
        let background = StoredPageBinding(tabID: tabID, context: context)
        documentEpochs[tabID] = (background, 0)
        return background
    }
    func commitDocument(_ committed: StoredPageBinding) {
        guard let record = documentEpochs[committed.tabID], record.binding == committed else { return }
        documentEpochs[committed.tabID] = (committed, record.epoch &+ 1)
        presentationVersion &+= 1
        for callback in Array(observers.values) { callback(committed, [.presentation, .state]) }
    }
    func emitTitle(_ title: String) {
        metadata.title = title
        for callback in Array(observers.values) { callback(binding, [.title, .state]) }
    }
    func preparePage(tabID: UUID, profileID: UUID, ownerID: UUID) throws -> StoredPageBinding {
        guard hasOwner(ownerID), tabID == binding.tabID, profileID == binding.context.profileID else { throw StoredPageError.wrongScope }
        return binding
    }
    func selectPage(_ binding: StoredPageBinding) -> Bool {
        guard isCurrent(binding) else { return false }
        selections.append((binding, fileLoads.count, deliveringFileLoad)); return true
    }
    func loadPageURL(_ binding: StoredPageBinding, url: URL, userInitiated: Bool, onlyIfInitial: Bool,
                     validating: @MainActor () -> Bool) -> Bool {
        if url.isFileURL { ordinaryFileAttempts += 1 }
        return BrowserNativeURLPolicy.permits(url) && isCurrent(binding) && validating()
    }
    // This extra method compiles before the production protocol learns it.
    // The future pending selection capability owns provenance; the source still
    // performs the exact binding and caller's final model fence before dispatch.
    func loadUserSelectedLocalFile(_ binding: StoredPageBinding, url: URL, userInitiated: Bool,
                                   validating: @MainActor () -> Bool) -> Bool {
        let before = onBeforeFileLoad; onBeforeFileLoad = nil; before?()
        guard url.isFileURL, userInitiated, isCurrent(binding), validating() else { return false }
        deliveringFileLoad = true
        defer { deliveringFileLoad = false }
        fileLoads.append(Load(binding: binding, url: url, userInitiated: userInitiated))
        onFileLoad?()
        return true
    }
    func replacePhysicalBinding() {
        identity = NSObject()
        let context = PageContext(ownerID: ownerID, profileID: binding.context.profileID,
            pageID: ObjectIdentifier(identity), isPrivate: isPrivate)
        binding = StoredPageBinding(tabID: binding.tabID, context: context)
        documentEpochs[binding.tabID] = (binding, 0)
        page.context = context; presentationVersion &+= 1
    }
}

private enum LocalFileAcceptanceError: Error { case missingWindow, focusTimeout }

@main struct BrowserLocalFileAcceptanceChecks {
    @MainActor static func main() {
        guard CaptureRuntime.qualified() else {
            fputs("Refusing native checks outside the qualified disposable runner\n", stderr); exit(78)
        }
        setbuf(stdout, nil)
        print("LOCAL_FILE_ACCEPTANCE_STAGE watchdog-armed runtime-limit=90s"); fflush(stdout)
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 90) {
            fputs("FAIL: Local file acceptance fixture timeout after 90 seconds\n", stderr)
            fflush(stderr); _exit(124)
        }
        NSApplication.shared.setActivationPolicy(.regular)
        Task { @MainActor in
            do { exit(try await run()) } catch { print("FAIL: \(error)"); exit(1) }
        }
        NSApp.run()
    }
    @MainActor static func run() async throws -> Int32 {
        var checks = 0, failures = 0
        func check(_ value: Bool, _ name: String) {
            checks += 1; if !value { failures += 1 }
            print((value ? "PASS: " : "FAIL: ") + name)
        }
        func settle() async { for _ in 0..<20 { try? await Task.sleep(for: .milliseconds(10)) } }
        func focus(_ window: NSWindow) async throws {
            window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
            for _ in 0..<300 {
                if NSApp.isRunning, NSApp.isActive, window.isVisible, NSApp.keyWindow === window { return }
                try await Task.sleep(for: .milliseconds(10))
            }
            throw LocalFileAcceptanceError.focusTimeout
        }
        func openCommand(_ window: NSWindow) -> Bool {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: "o", charactersIgnoringModifiers: "o", isARepeat: false, keyCode: 31) else { return false }
            return NSApp.mainMenu?.performKeyEquivalent(with: event) == true
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("alcove-local-file-acceptance-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let fixtures: [(String, Data)] = [
            ("chosen.html", Data("<!doctype html><title>Chosen HTML</title><p>Chosen local page</p>".utf8)),
            ("chosen.pdf", Data("%PDF-1.1\n1 0 obj<</Type/Catalog/Pages 2 0 R>>endobj\n2 0 obj<</Type/Pages/Count 0/Kids[]>>endobj\ntrailer<</Root 1 0 R>>\n%%EOF\n".utf8)),
            ("chosen.txt", Data("Chosen local text\n".utf8))
        ]
        for (name, data) in fixtures { try data.write(to: root.appendingPathComponent(name)) }
        let key = SymmetricKey(size: .bits256), provider = PrimaryFixtureProvider()
        var nextPanel = ControlledLocalFileOpenPanel()
        let formerMenu = NSApp.mainMenu, formerWindowsMenu = NSApp.windowsMenu
        let app = AppDelegate(primaryWindows: provider, makeOpenFilePanel: { nextPanel }, makeStore: { isPrivate, engine in
            let store = BrowserStore(isPrivate: isPrivate, pageEngine: engine,
                dataRoot: root.appendingPathComponent(isPrivate ? "private" : "normal"), keyProvider: { _ in key })
            store.preferences.onboardingCompleted = true; store.onboardingVisible = false
            store.preferences.automaticUpdateChecks = false; store.preferences.quickBrowseArchiveHours = 0
            return store
        })
        defer {
            app.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification)); provider.closeAll()
            NSApp.mainMenu = formerMenu; NSApp.windowsMenu = formerWindowsMenu
        }
        app.openWindow(isPrivate: false); app.openWindow(isPrivate: true); app.buildMenu()
        guard let normal = provider.history.first(where: { !$0.store.isPrivate }),
              let privateEntry = provider.history.first(where: { $0.store.isPrivate }) else { throw LocalFileAcceptanceError.missingWindow }

        for entry in [normal, privateEntry] {
            let store = entry.store, window = entry.window, id = entry.store.focusedID!
            // This alternate is model-only: selecting it must not depend on
            // native tab-creation capabilities at the controlled page boundary.
            let alternate = BrowserCore.Tab(title: "Alternate local file target", url: "")
            store.session.spaces[store.spaceIndex].tabs.append(alternate)
            let source = LocalFileAcceptanceSource(tabID: id, isPrivate: store.isPrivate)
            let backgroundBinding = source.registerBackgroundDocument(tabID: alternate.id)
            entry.content.addSubview(source.page.view)
            try store.attachPageSource(source, ownerID: source.ownerID)
            try await focus(window)
            let mode = store.isPrivate ? "private" : "normal"
            for (name, _) in fixtures {
                store.update(id) { $0.url = "https://prior.example/"; $0.title = "Prior document" }
                store.flush(); await settle()
                let file = root.appendingPathComponent(name), originalBinding = source.binding
                let originalProfile = store.activeProfileID, originalCount = store.space.tabs.count
                let beforeLoads = source.fileLoads.count
                var persistedAtLoad: String?
                source.onFileLoad = {
                    if !store.isPrivate {
                        let saved = try? MetadataStore(url: store.sessionURL, key: key).load(BrowserDocument.self)
                        persistedAtLoad = saved?.session.spaces.flatMap(\.tabs).first(where: { $0.id == id })?.url
                    }
                }
                nextPanel = ControlledLocalFileOpenPanel()
                let panel = nextPanel
                _ = openCommand(window)
                panel.complete(.OK, urls: [file]); await settle()
                let issued = source.fileLoads.last
                check(panel.beginCount == 1 && panel.requestedWindow === window && source.fileLoads.count == beforeLoads + 1 &&
                      issued?.url == file && issued?.binding == originalBinding && issued?.userInitiated == true &&
                      store.tab(id)?.url == file.absoluteString && store.focusedID == id &&
                      store.activeProfileID == originalProfile && store.space.tabs.count == originalCount && store.views.isEmpty &&
                      source.ordinaryFileAttempts == 0,
                      "Accepted \(mode) \(name) reaches the original native binding through the dedicated file path exactly once")
                check(source.fileLoads.count == beforeLoads + 1 && (store.isPrivate ? !FileManager.default.fileExists(atPath: store.sessionURL.path) : persistedAtLoad == file.absoluteString),
                      "Accepted \(mode) file honors private storage or durable commit before native load")
                panel.complete(.OK, urls: [file]); await settle()
                check(source.fileLoads.count == beforeLoads + 1,
                      "A replayed \(mode) file completion cannot issue a second native load")
            }

            store.update(id) { $0.url = "https://prior.example/"; $0.title = "Still loading" }
            store.flush(); await settle()
            nextPanel = ControlledLocalFileOpenPanel(); let titlePanel = nextPanel
            let titleBinding = source.binding, titleVersion = source.presentationVersion
            let titleGeneration = store.tabSelectionGeneration, titleLoads = source.fileLoads.count
            let titleFile = root.appendingPathComponent("chosen.html")
            _ = openCommand(window)
            source.emitTitle("Page finished loading while choosing")
            let titleUpdateArrived = store.tab(id)?.title == "Page finished loading while choosing" &&
                store.tab(id)?.url == "https://prior.example/" && store.focusedID == id &&
                store.tabSelectionGeneration == titleGeneration && source.presentationVersion == titleVersion
            titlePanel.complete(.OK, urls: [titleFile]); await settle()
            check(titleUpdateArrived && titlePanel.beginCount == 1 && source.fileLoads.count == titleLoads + 1 &&
                  source.fileLoads.last?.binding == titleBinding && source.fileLoads.last?.url == titleFile &&
                  store.tab(id)?.url == titleFile.absoluteString && store.focusedID == id && source.ordinaryFileAttempts == 0,
                  "A benign \(mode) page-title update while choosing preserves accepted file navigation in the original binding")

            for commitsTarget in [false, true] {
                store.update(id) { $0.url = "https://prior.example/"; $0.title = "Target document" }
                store.flush(); await settle()
                nextPanel = ControlledLocalFileOpenPanel(); let documentPanel = nextPanel
                let targetBinding = source.binding
                let targetEpoch = source.documentGeneration(for: targetBinding)
                let backgroundEpoch = source.documentGeneration(for: backgroundBinding)
                let beforeVersion = source.presentationVersion, beforeGeneration = store.tabSelectionGeneration
                let beforeLoads = source.fileLoads.count
                let originalURL = store.tab(id)?.url
                let file = root.appendingPathComponent("chosen.html")
                _ = openCommand(window)
                source.commitDocument(commitsTarget ? targetBinding : backgroundBinding)
                let targetUnchanged = source.binding == targetBinding && store.focusedID == id &&
                    store.tabSelectionGeneration == beforeGeneration && store.tab(id)?.url == originalURL &&
                    source.page.view.window === window
                let causalMutation = source.presentationVersion != beforeVersion && targetEpoch != nil && backgroundEpoch != nil &&
                    targetBinding != backgroundBinding && targetUnchanged &&
                    source.documentGeneration(for: targetBinding) == (commitsTarget ? targetEpoch.map { $0 &+ 1 } : targetEpoch) &&
                    source.documentGeneration(for: backgroundBinding) == (commitsTarget ? backgroundEpoch : backgroundEpoch.map { $0 &+ 1 })
                print("LOCAL_FILE_DOCUMENT_SETUP \(mode) commitsTarget=\(commitsTarget) causalMutation=\(causalMutation) sourceVersion=\(beforeVersion)->\(source.presentationVersion) targetEpoch=\(String(describing: targetEpoch))->\(String(describing: source.documentGeneration(for: targetBinding))) backgroundEpoch=\(String(describing: backgroundEpoch))->\(String(describing: source.documentGeneration(for: backgroundBinding))) targetUnchanged=\(targetUnchanged)")
                let spaces = store.session.spaces
                documentPanel.complete(.OK, urls: [file]); await settle()
                if commitsTarget {
                    check(causalMutation && documentPanel.beginCount == 1 && source.fileLoads.count == beforeLoads &&
                          store.session.spaces == spaces && store.focusedID == id && source.ordinaryFileAttempts == 0,
                          "A new \(mode) target document with the same binding and URL rejects the old file choice")
                } else {
                    check(causalMutation && documentPanel.beginCount == 1 && source.fileLoads.count == beforeLoads + 1 &&
                          source.fileLoads.last?.binding == targetBinding && source.fileLoads.last?.url == file &&
                          store.tab(id)?.url == file.absoluteString && store.focusedID == id && source.ordinaryFileAttempts == 0,
                          "An unrelated \(mode) background document commit preserves the target file choice")
                }
            }

            store.update(id) { $0.url = "https://prior.example/"; $0.title = "Before accepted file commit" }
            store.flush(); await settle()
            store.message = nil; store.commandError = nil
            nextPanel = ControlledLocalFileOpenPanel(); let dispatchPanel = nextPanel
            let dispatchBinding = source.binding, dispatchEpoch = source.documentGeneration(for: source.binding)
            let dispatchLoads = source.fileLoads.count, dispatchSelections = source.selections.count
            let dispatchFile = root.appendingPathComponent("chosen.html")
            let previousOnLoad = source.onFileLoad
            var effectIssuedBeforeCommit = false
            var modelAtDispatch: BrowserCore.Tab?
            source.onFileLoad = {
                effectIssuedBeforeCommit = source.fileLoads.count == dispatchLoads + 1 &&
                    source.fileLoads.last?.binding == dispatchBinding && source.fileLoads.last?.url == dispatchFile
                modelAtDispatch = store.tab(id)
                source.commitDocument(dispatchBinding)
            }
            _ = openCommand(window)
            dispatchPanel.complete(.OK, urls: [dispatchFile])
            // Capture before yielding: a later scheduled selection cannot hide a
            // missing post-dispatch selection in the actual native transaction.
            let selectedBeforeYield = source.selections.dropFirst(dispatchSelections).contains {
                $0.binding == dispatchBinding && $0.fileLoadCount == dispatchLoads + 1 && !$0.duringFileLoad
            }
            let noErrorBeforeYield = store.message == nil && store.commandError == nil && !store.commandVisible
            await settle()
            source.onFileLoad = previousOnLoad
            let commitAfterIssue = effectIssuedBeforeCommit && dispatchEpoch != nil &&
                source.documentGeneration(for: dispatchBinding) == dispatchEpoch.map { $0 &+ 1 } && source.binding == dispatchBinding
            print("LOCAL_FILE_POST_DISPATCH_SETUP \(mode) effectIssuedBeforeCommit=\(effectIssuedBeforeCommit) ownCommitAdvanced=\(commitAfterIssue) selectedBeforeYield=\(selectedBeforeYield) noErrorBeforeYield=\(noErrorBeforeYield)")
            check(commitAfterIssue && dispatchPanel.beginCount == 1 && source.fileLoads.count == dispatchLoads + 1 &&
                  modelAtDispatch?.url == dispatchFile.absoluteString && modelAtDispatch?.title == dispatchFile.lastPathComponent &&
                  store.tab(id)?.url == dispatchFile.absoluteString && store.focusedID == id &&
                  selectedBeforeYield && noErrorBeforeYield && store.message == nil && store.commandError == nil &&
                  !store.commandVisible && source.ordinaryFileAttempts == 0,
                  "A \(mode) document commit during accepted file loading completes selection without an error or retry")
            store.message = nil; store.commandError = nil; await settle()

            // Full tab value and physical page identity are distinct fences:
            // changing either while the chooser is outstanding must cancel it.
            let originalSpace = store.space.id
            var changes = ["tab-content", "tab-selection", "physical-binding", "source-attachment-ABA", "command-overlay", "sheet-generation"]
            if !store.isPrivate { changes.append("space-profile") }
            for change in changes {
                store.commandVisible = false; store.selectSpace(originalSpace); store.select(id)
                store.update(id) { $0.url = "https://prior.example/" }
                nextPanel = ControlledLocalFileOpenPanel(); let panel = nextPanel
                let loads = source.fileLoads.count
                let priorTab = store.tab(id), priorSelection = store.focusedID
                let priorBinding = source.binding, priorPresentation = source.presentationVersion
                let priorAttachment = store.pageSourceAttachmentID
                let priorProfile = store.activeProfileID, priorSpace = store.space.id
                let priorCommand = store.commandVisible, priorGeneration = store.tabSelectionGeneration
                var mutationHappened = false
                print("LOCAL_FILE_ACCEPTANCE_STAGE \(mode) mutation=\(change)")
                _ = openCommand(window)
                switch change {
                case "tab-content":
                    store.update(id) { $0.url = "https://new-intent.example/" }
                    mutationHappened = priorTab?.url != "https://new-intent.example/" && store.tab(id)?.url == "https://new-intent.example/"
                case "tab-selection":
                    store.session.spaces[store.spaceIndex].selected = alternate.id
                    store.activePaneID = alternate.id
                    mutationHappened = priorSelection == id && alternate.id != id &&
                        store.selectedID == alternate.id && store.focusedID == alternate.id &&
                        store.space.tabs.contains(where: { $0.id == alternate.id }) && store.views.isEmpty
                case "physical-binding":
                    source.replacePhysicalBinding()
                    mutationHappened = source.binding != priorBinding && !source.isCurrent(priorBinding) &&
                        source.isCurrent(source.binding) && source.presentationVersion != priorPresentation
                case "source-attachment-ABA":
                    store.detachPageSource(); try store.attachPageSource(source, ownerID: source.ownerID)
                    mutationHappened = priorAttachment != nil && store.pageSourceAttachmentID != nil &&
                        store.pageSourceAttachmentID != priorAttachment && store.pageSource === source &&
                        store.pageSourceOwnerID == source.ownerID
                case "space-profile":
                    let changedProfile = try store.createProfile(name: "Different file choice profile")
                    mutationHappened = changedProfile != priorProfile && store.activeProfileID == changedProfile &&
                        store.space.id != priorSpace && store.space.effectiveProfileID == changedProfile
                case "sheet-generation":
                    var begins = 0, ends = 0
                    let beginToken = NotificationCenter.default.addObserver(forName: NSWindow.willBeginSheetNotification, object: window, queue: .main) { _ in
                        MainActor.assumeIsolated { begins += 1 }
                    }
                    let endToken = NotificationCenter.default.addObserver(forName: NSWindow.didEndSheetNotification, object: window, queue: .main) { _ in
                        MainActor.assumeIsolated { ends += 1 }
                    }
                    defer {
                        NotificationCenter.default.removeObserver(beginToken)
                        NotificationCenter.default.removeObserver(endToken)
                    }
                    let foreign = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 80),
                        styleMask: [], backing: .buffered, defer: false)
                    foreign.isReleasedWhenClosed = false
                    window.beginSheet(foreign, completionHandler: { _ in }); await settle()
                    let attached = window.attachedSheet === foreign && foreign.sheetParent === window
                    window.endSheet(foreign); await settle(); foreign.close()
                    mutationHappened = attached && window.attachedSheet == nil && foreign.sheetParent == nil && begins == 1 && ends == 1
                default:
                    store.showCommand()
                    mutationHappened = !priorCommand && store.commandVisible && store.tabSelectionGeneration != priorGeneration
                }
                check(mutationHappened, "Fixture precondition: \(mode) \(change) changed the captured native file intent")
                let spaces = store.session.spaces, selected = store.focusedID
                panel.complete(.OK, urls: [root.appendingPathComponent("chosen.html")]); await settle()
                check(mutationHappened && source.fileLoads.count == loads && store.session.spaces == spaces && store.focusedID == selected && source.ordinaryFileAttempts == 0,
                      "Changing \(mode) \(change) while choosing cancels the old file intent without retargeting")
            }
            store.commandVisible = false; store.selectSpace(originalSpace); store.select(id)
            nextPanel = ControlledLocalFileOpenPanel(); let cancelled = nextPanel
            let loads = source.fileLoads.count, tabs = store.space.tabs
            _ = openCommand(window); cancelled.complete(.cancel, urls: [])
            cancelled.complete(.OK, urls: [root.appendingPathComponent("chosen.html")]); await settle()
            check(source.fileLoads.count == loads && store.space.tabs == tabs,
                  "A late \(mode) acceptance after cancellation cannot navigate")

            store.commandVisible = false
            nextPanel = ControlledLocalFileOpenPanel(); let finalFence = nextPanel
            let beforeFinalFence = source.fileLoads.count
            source.onBeforeFileLoad = { store.showCommand() }
            _ = openCommand(window); finalFence.complete(.OK, urls: [root.appendingPathComponent("chosen.html")]); await settle()
            check(source.fileLoads.count == beforeFinalFence && source.ordinaryFileAttempts == 0,
                  "A reentrant \(mode) authority change at the final file-load fence prevents dispatch")
            source.onBeforeFileLoad = nil

            store.commandVisible = false
            nextPanel = ControlledLocalFileOpenPanel(); let closing = nextPanel
            let beforeClose = source.fileLoads.count
            _ = openCommand(window); window.close()
            closing.complete(.OK, urls: [root.appendingPathComponent("chosen.html")]); await settle()
            check(closing.cancelCount == 1 && source.fileLoads.count == beforeClose && app.windows[window] == nil,
                  "Closing the original \(mode) native window cancels its panel and rejects late file acceptance")
        }
        print("\(checks) checks; \(failures) failures")
        return failures == 0 ? 0 : 1
    }
}
