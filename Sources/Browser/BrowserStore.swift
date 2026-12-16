import AppKit
import SwiftUI
import WebKit
import BrowserCore
import CryptoKit
import Combine

enum BrowserPanel: String, Identifiable { case library, settings, appearance, updates, profiles, siteSearch, links, boosts, spaces; var id: String { rawValue } }

@MainActor
final class BrowserStore: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    let sidebarDragID = UUID()
    let pageBackendOwnerID = UUID()
    private var miniPlayerController: SidebarMiniPlayerController?
    let localTitleGenerator: any LocalTitleGenerating
    let localTitleScheduler: LocalTitleTidyScheduler
    private var retainedLocalTitleTidy: LocalTitleTidyController?
    var localTitleTidyController: LocalTitleTidyController {
        if let retainedLocalTitleTidy { return retainedLocalTitleTidy }
        let controller = LocalTitleTidyController(store: self)
        retainedLocalTitleTidy = controller; return controller
    }
    func reconcileLocalTitleTidy() {
        retainedLocalTitleTidy?.reconcile()
        let writer = metadataWriter
        if writer !== self { writer.retainedLocalTitleTidy?.reconcile() }
    }
    var sidebarMiniPlayer: SidebarMiniPlayerController {
        if let miniPlayerController { return miniPlayerController }
        let controller = SidebarMiniPlayerController(store: self)
        miniPlayerController = controller
        return controller
    }
    func invalidateSidebarMiniPlayer(for web: WKWebView) { miniPlayerController?.invalidate(for: web) }
    let websiteProtection:WebsiteProtectionService
    var websiteProtectionTickets:[UUID:WebsiteProtectionTicket]=[:]
    weak var windowGroup: BrowserWindowGroup? { didSet { profileStateDidChange() } }
    let profileStateNotifications = BrowserProfileStateNotifications()
    var windowGroupID: UUID? { didSet { profileStateDidChange() } }
    var extensionPopupProfileID: UUID? { didSet { profileStateDidChange() } }
    var savedWindowRestore: BrowserWindowRestoreState?
    var metadataWriter: BrowserStore { windowGroup?.root ?? self }
    private var cachedSidebarLists: SidebarSpaceLists?
    @Published var session = Session() {
        didSet {
            cachedSidebarLists = nil
            reconcileSplitGroups(from: oldValue)
            windowGroup?.sessionDidChange(from: self)
            if boostPicker != nil { reconcileBoostPicker() }
            extensionBrowserStateChanged()
            scheduleNativePages()
            profileStateDidChange()
        }
    }
    @Published var commandVisible = false {
        didSet {
            if commandVisible { cancelRecentTabSwitcher() }
            else {
                if commandSiteSearch != nil { commandSiteSearch = nil }
                commandContext = nil
                if commandError != nil { commandError = nil }
                if !command.isEmpty { command = "" }
                commandOpensNewTab = false
            }
        }
    }
    @Published var command = ""
    @Published var commandSiteSearch: SiteSearch?
    var commandContext: SearchInputContext?
    @Published var commandError: String?
    var commandOpensNewTab = false
    private(set) var commandFocusRequest = 0
    @Published var sidebarVisible = true {
        didSet { if oldValue != sidebarVisible { windowGroup?.sidebarLayoutDidChange(in: self) } }
    }
    @Published var windowSidebarWidth: Double? {
        didSet { if oldValue != windowSidebarWidth { windowGroup?.sidebarLayoutDidChange(in: self) } }
    }
    @Published var presentedPanel: BrowserPanel? {
        didSet { if presentedPanel != nil { cancelRecentTabSwitcher() } }
    }
    @Published var boostPicker: BoostPickerSession?
    @Published var boostEditor: BoostEditor?
    var boostApprovalJobs: [ObjectIdentifier: BoostApprovalJob] = [:]
    var appearanceVisible: Bool { get { presentedPanel == .appearance } set { if newValue { presentedPanel = .appearance } else if appearanceVisible { presentedPanel = nil } } }
    var updatesVisible: Bool { get { presentedPanel == .updates } set { if newValue { presentedPanel = .updates } else if updatesVisible { presentedPanel = nil } } }
    var profilesVisible: Bool { get { presentedPanel == .profiles } set { if newValue { presentedPanel = .profiles } else if profilesVisible { presentedPanel = nil } } }
    @Published var onboardingVisible = false
    @Published var recentTabSwitcher: RecentTabSwitcher?
    var hasSavedDocument = false
    @Published var lastSpaceDeletion: DeletedSpaceReference?
    @Published var spacesShowingDeleted = false
    var onboardingDidFinish: (() -> Void)?
    var quickPagesDidChange: (() -> Void)?
    var quickPageRequested: ((UUID) -> Void)?
    var capturePageRequested: ((WKWebView) -> Void)?
    var nativePageCaptureAvailable: (() -> Bool)?
    var nativePageCaptureRequested: (() -> Void)?
    var nativeReaderAvailable: (() -> Bool)?
    var nativeReaderRequested: (() -> Void)?
    @Published var nativeReaderVisible = false
    var nativeBookmarkRequested: (() -> Void)?
    var primaryAddressForCopy: (() -> URL?)?
    var liveCapturePreviewRequested: ((EaselLivePageKey, Bool) -> Void)?
    var liveCapturePreviewIsBusy: ((NSWindow) -> Bool)?
    var easelExportRequested: ((EaselExportFormat) -> Void)?
    var focusedQuickPageID: UUID?
    var quickActivityTimes: [UUID: Date] = [:]
    var quickArchiveProbeID: UUID?
    var linkReloadRequests: [ObjectIdentifier: LinkReloadRequest] = [:]
    var automaticUpdatesDidChange: (() -> Void)?
    func setAutomaticUpdateChecks(_ enabled: Bool) { preferences.automaticUpdateChecks = enabled; save(); automaticUpdatesDidChange?() }
    private var privateUpdates: UpdateController?
    func updateController(using shared: UpdateController) -> UpdateController {
        guard isPrivate else { return shared }
        if let privateUpdates { return privateUpdates }
        let controller = shared.makePrivateController()
        privateUpdates = controller
        return controller
    }
    func showUpdates(using shared: UpdateController) {
        guard acceptsNewRuntimeWork, shared.updatesEnabled else { return }
        let controller = updateController(using: shared)
        updatesVisible = true
        Task { [weak self] in
            guard let self, self.acceptsNewRuntimeWork else { return }
            let channel = UpdateChannel(rawValue: self.preferences.updateChannel ?? "preview") ?? .preview
            await controller.checkIfIdle(channel: channel)
        }
    }
    var appearance: AppearanceSettings {
        get { (preferences.appearance ?? AppearanceSettings()).normalized }
        set { preferences.appearance = newValue.normalized; save() }
    }
    private var cachedTheme: AppearanceTheme?
    var activeTheme: AppearanceTheme {
        let palette = space.customTheme ?? (SidebarTheme(rawValue: space.theme ?? "midnight") ?? .midnight).palette
        if let cachedTheme, cachedTheme.palette == palette { return cachedTheme }
        let theme = AppearanceTheme(palette: palette); cachedTheme = theme; return theme
    }
    func setTheme(_ preset: SidebarTheme) { session.spaces[spaceIndex].theme = preset.rawValue; session.spaces[spaceIndex].customTheme = nil; save() }
    func setCustomTheme(_ theme: CustomTheme) { session.spaces[spaceIndex].customTheme = theme; save() }
    func finishOnboarding() { preferences.onboardingCompleted = true; onboardingVisible = false; flush(); onboardingDidFinish?() }

    @Published var splitGroups: [BrowserSplitLayout] = [] {
        didSet {
            if boostPicker != nil { reconcileBoostPicker() }
            extensionBrowserStateChanged()
            if windowGroupID != nil && extensionPopupProfileID == nil { save() }
            scheduleNativePages()
            profileStateDidChange()
        }
    }
    @Published var message: String? { didSet { boostFailureNotice = nil; navigationFailureNotice = nil } }
    var boostFailureNotice: BoostFailureNotice?
    var navigationFailureNotice: WebsiteNavigationNotice?
    @Published var revision = 0 {didSet {reconcileNativePageFind(); extensionBrowserStateChanged()}}
    @Published var profiles: [BrowserProfile] = [.defaultProfile] {
        didSet { windowGroup?.sharedFieldDidChange(.profiles, from: self); profileStateDidChange() }
    }
    @Published var profileLibraries: [ProfileLibrary] = [ProfileLibrary(profileID: BrowserProfile.defaultID)] {
        didSet { windowGroup?.sharedFieldDidChange(.libraries, from: self); reconcileLocalTitleTidy() }
    }
    var library: BrowserLibrary {
        get { library(for: activeProfileID) }
        set { setLibrary(newValue, for: activeProfileID) }
    }
    @Published var preferences = Preferences() {
        didSet {
            siteSearchCatalogCache = nil
            linkRuleCatalogCache = nil
            windowGroup?.sharedFieldDidChange(.preferences, from: self)
            reconcileLocalTitleTidy()
        }
    }
    var siteSearchCatalogCache: SiteSearchCatalog?
    var linkRuleCatalogCache: LinkRuleCatalog?
    var libraryVisible: Bool { get { presentedPanel == .library } set { if newValue { presentedPanel = .library } else if libraryVisible { presentedPanel = nil } } }
    var settingsVisible: Bool { get { presentedPanel == .settings } set { if newValue { presentedPanel = .settings } else if settingsVisible { presentedPanel = nil } } }
    @Published var findVisible = false {
        didSet { if !findVisible { easelLiveFindTarget = nil; if pageEngine == .chromium { stopNativePageFind() } } }
    }
    var nativeTabAudio: [UUID: BrowserTabAudioSnapshot] = [:]
    var nativeFindTarget: BrowserNativeFindTarget?
    var nativeFindRequest = UUID()
    var easelLiveFindTarget: EaselLiveFindTarget?
    @Published var findText = "" {
        didSet { if findText != oldValue, pageEngine == .chromium, findVisible { findNativePage() } }
    }
    @Published var findResult = ""
    @Published var downloads: [DownloadItem] = []
    #if canImport(ArdiaCore)
    @Published var chromiumDownloads: ChromiumDownloads?
    #endif
    @Published var librarySection: LibrarySection = .bookmarks
    @Published var clearingData = false { didSet { profileStateDidChange() } }
    @Published var clearingProfileID: UUID? { didSet { profileStateDidChange() } }
    @Published var deletingProfileID: UUID? { didSet { profileStateDidChange() } }
    var isShuttingDown = false { didSet { profileStateDidChange() } }
    private(set) var shutdownStarted = false { didSet { profileStateDidChange() } }
    var acceptsNewRuntimeWork: Bool { !shutdownStarted && !isShuttingDown }
    @Published var peekPages: [PeekContext: PeekState] = [:] { didSet { reconcileSearchInputContext(); if boostPicker != nil { reconcileBoostPicker() };extensionBrowserStateChanged() } }
    @Published var siteIcons: [UUID: NSImage] = [:]
    let isPrivate: Bool
    let pageEngine: BrowserPageEngine
    let privateDataStore: WKWebsiteDataStore?
    var privateUserContentController:WKUserContentController?
    var privateExtensionReopenJob:PrivateExtensionReopenJob?
    var privateExtensionReopenTimeout:Duration = .seconds(60)
    let extensionOriginPopups = NSHashTable<WKWebView>.weakObjects()
    let extensionPopupOwners = NSMapTable<WKWebView,NSString>(keyOptions:.weakMemory,valueOptions:.strongMemory)
    var extensionReviewEpochs:[UUID:UUID] = [:]
    @Published var extensionInstallationInProgress = false
    var extensionPublication:Task<InstalledExtensionPackage,Error>?
    var extensionMaintenance:Task<Int,Error>?
    private var ownedExtensionHosting: (any BrowserExtensionHosting)? {
        didSet { if oldValue !== ownedExtensionHosting { oldValue?.shutdown() } }
    }
    weak var nativeExtensionControls:(any BrowserNativeExtensionControlling)?
    var extensionHosting: (any BrowserExtensionHosting)? {
        get {
            guard pageEngine == .webKit else { return nil }
            if let writer = windowGroup?.root, writer !== self, !isShuttingDown { return writer.ownedExtensionHosting }
            return ownedExtensionHosting
        }
        set {
            guard pageEngine == .webKit else { return }
            ownedExtensionHosting = newValue
        }
    }
    @Published var extensionStates: [UUID: ExtensionProfileState] = [:] {
        didSet { windowGroup?.extensionStatusDidChange(from: self) }
    }
    @Published var extensionDiagnostics: [UUID: [UUID: [String]]] = [:] {
        didSet { windowGroup?.extensionStatusDidChange(from: self) }
    }
    var extensionNavigationTickets:[UUID:ExtensionNavigationTicket] = [:]
    @Published var extensionNavigationProblem:ExtensionNavigationProblem?
    let extensionStoreID = UUID()
    var extensionPrivateAttachments:[UUID:PrivateExtensionAttachment] = [:]
    var extensionWindows:[ExtensionWindowKind:ExtensionBrowserWindow] = [:]
    var extensionManagers:[UUID:ExtensionManagerWindowController] = [:]
    var extensionPrimaryWindowRequested:(()->Void)?
    var vault: MetadataStore? { didSet { profileStateDidChange() } }
    var retainedEaselDrafts: EaselDraftCoordinator?
    var easelAssetStores: [UUID: EaselAssetStore] = [:]
    var easelImageGenerations: [UUID: UUID] = [:]
    let easelCanvasViews = NSHashTable<EaselCanvasView>.weakObjects()
    var easelLivePages: [UUID: EaselLivePageRecord] = [:]
    var easelLiveFocusRequestID: UUID?
    var easelTabCloseRequests: [UUID: EaselTabCloseRequest] = [:]
    var retainedEaselImagePreviews: EaselImagePreviewCache?
    @Published var savingEnabled = true { didSet { windowGroup?.writerStateDidChange(from: self); profileStateDidChange() } }
    @Published var unlocking = false { didSet { windowGroup?.writerStateDidChange(from: self) } }
    @Published var awaitingInitialMetadata = false { didSet { windowGroup?.writerStateDidChange(from: self); profileStateDidChange() } }
    var preparingFirstLaunch = false
    @Published var metadataLoadError: String? { didSet { windowGroup?.writerStateDidChange(from: self) } }
    @Published var profileInUse = false { didSet { windowGroup?.writerStateDidChange(from: self); profileStateDidChange() } }
    var metadataOwnership: MetadataOwnershipLease? { didSet { profileStateDidChange() } }
    let metadataKeyAccess: MetadataKeyAccess
    var metadataDidLoad: (() -> Void)?
    var privateWindowRequested: (() -> Void)?
    let pendingDownloadProfiles = NSMapTable<WKDownload, NSUUID>.weakToStrongObjects()
    let downloadProtectionSources = NSMapTable<WKDownload, WebsiteProtectionSource>.weakToStrongObjects()
    let downloadProtectionTickets = NSMapTable<WKDownload, WebsiteProtectionTicket>.weakToWeakObjects()
    var archiveTimer: Timer?
    var archivingOldTabs = false
    @Published var clearingToday = false
    var views: [UUID: WKWebView] = [:]
    var pageSource: (any BrowserPageSource)?
    var pageSourceOwnerID: UUID?
    var pageSourceAttachmentID: UUID?
    var pageSourceObservation: UUID?
    var nativeProfileBindingReady = true {
        didSet { if !nativeProfileBindingReady { suspendNativePagePreparation() } }
    }
    var nativeProfileAuthorityValid = true {
        didSet {
            if !nativeProfileAuthorityValid {
                if oldValue { nativeURLAuthorityEpoch &+= 1 }
                pendingNativeURLNavigation = nil; suspendNativePagePreparation()
            }
        }
    }
    private(set) var nativeURLAuthorityEpoch: UInt64 = 0
    var pendingNativeURLNavigation: BrowserPendingNativeURLNavigation?
    var nativePagePreparationTask: Task<Void,Never>?
    var nativePageWorkGeneration = UUID()
    var nativeTabCloseRequests: [UUID:UUID] = [:]
    var nativePreparingTabIDs: Set<UUID> = []
    var pendingNativeInitialClaim: UUID?
    var pendingNativeInitialSelection: UUID?
    var nativeInitialClaimTask: Task<Void,Never>?
    @Published var websiteProcessRecoveries: [ObjectIdentifier: WebsiteProcessRecovery] = [:]
    var readerSessions: [ObjectIdentifier: ReaderSession] = [:]
    var websitePromptRequests: [UUID: WebsitePromptRequest] = [:]
    private(set) var tabSelectionGeneration = UUID() { didSet { reconcileNativePageFind() } }
    private var fullscreenSelectionRequests: [ObjectIdentifier: UUID] = [:]
    func cancelPendingFullscreenSelection(for web: WKWebView) {
        fullscreenSelectionRequests.removeValue(forKey: ObjectIdentifier(web))
    }
    private let documentIDs = NSMapTable<WKWebView, NSUUID>(keyOptions: .weakMemory, valueOptions: .strongMemory)
    private let presentationIDs = NSMapTable<WKWebView, NSUUID>(keyOptions: .weakMemory, valueOptions: .strongMemory)
    func documentIdentity(for web: WKWebView) -> NSUUID {
        if let identity = documentIDs.object(forKey: web) { return identity }
        let identity = NSUUID(); documentIDs.setObject(identity, forKey: web); return identity
    }
    func presentationIdentity(for web: WKWebView) -> NSUUID {
        if let identity = presentationIDs.object(forKey: web) { return identity }
        let identity = NSUUID()
        presentationIDs.setObject(identity, forKey: web)
        return identity
    }
    func invalidateDocumentIdentity(for web: WKWebView, refreshBoosts: Bool = true) {
        invalidateSidebarMiniPlayer(for: web)
        BoostRuntime.dismissFailure(for: web, store: self)
        dismissNavigationFailure(for: web)
        clearWebsiteProcessRecovery(for: web)
        fullscreenSelectionRequests.removeValue(forKey: ObjectIdentifier(web))
        cancelReader(for: web)
        cancelWebsiteProtectionTickets(for:web)
        documentIDs.setObject(NSUUID(), forKey: web)
        cancelWebsitePrompts(for: web)
        reconcilePrivateExtensionReopen()
        cancelInvalidExtensionNavigations()
        extensionHosting?.sourceDocumentChanged(web)
        if boostPicker?.source.web === web { cancelBoostPicker() }
        BoostRuntime.invalidate(web, refresh: refreshBoosts)
    }
    func canMoveView(_ id: UUID, profile: UUID, to destination: BrowserStore) -> Bool {
        guard let web = views[id], viewProfileIDs[id] == profile,
              let group = windowGroup, group === destination.windowGroup,
              !isPrivate, !isShuttingDown, !destination.isShuttingDown,
              !destination.profileUnavailable(profile), destination.profileID(for: id) == profile,
              destination.metadataWriter.matchesBoostWebsiteDataStore(web, profileID: profile),
              destination.views[id] == nil else { return false }
        return true
    }
    func moveView(_ id: UUID, profile: UUID, to destination: BrowserStore) -> Bool {
        guard canMoveView(id, profile: profile, to: destination),
              let retained = takeRegisteredView(id, transferringTo: destination) else { return false }
        if let icon = retained.icon { destination.siteIcons[id] = icon }
        destination.registerView(retained.web, for: id, profile: profile)
        extensionHosting?.sourceDocumentChanged(retained.web)
        revision += 1
        destination.revision += 1
        return true
    }
    func takeRegisteredView(_ id: UUID, transferringTo destination: BrowserStore) -> (web: WKWebView, icon: NSImage?)? {
        guard let web = views[id] else { return nil }
        // A canceled warning restores the original address through this registration.
        cancelWebsiteProtectionTickets(for:web)
        guard views[id] === web else { return nil }
        invalidateSidebarMiniPlayer(for: web)
        views.removeValue(forKey:id)
        let icon = siteIcons.removeValue(forKey: id)
        observations.removeValue(forKey: id)
        viewProfileIDs.removeValue(forKey: id)
        accessOrder.removeAll { $0 == id }
        transferDocumentBindings(for: web, to: destination)
        return (web, icon)
    }
    func transferDocumentBindings(for web: WKWebView, to destination: BrowserStore) {
        invalidateSidebarMiniPlayer(for: web)
        BoostRuntime.dismissFailure(for: web, store: self)
        dismissNavigationFailure(for: web)
        fullscreenSelectionRequests.removeValue(forKey: ObjectIdentifier(web))
        cancelReader(for: web)
        cancelWebsiteProtectionTickets(for:web)
        cancelWebsitePrompts(for: web)
        let identity = documentIdentity(for: web)
        let recovery = websiteProcessRecoveries[ObjectIdentifier(web)]
        let transferRecovery = recovery.map {
            $0.web === web && web.navigationDelegate === self && $0.document === identity &&
                $0.presentation === presentationIdentity(for: web) && !profileUnavailable($0.profileID)
        } ?? false
        clearWebsiteProcessRecovery(for: web)
        let extensionOrigin = extensionOriginPopups.contains(web)
        let popupOwner = extensionPopupOwners.object(forKey: web)
        documentIDs.removeObject(forKey: web)
        presentationIDs.removeObject(forKey: web)
        extensionOriginPopups.remove(web)
        extensionPopupOwners.removeObject(forKey: web)
        cancelExtensionNavigations(for: web)
        cancelInvalidExtensionNavigations()
        reconcilePrivateExtensionReopen()
        if boostPicker?.source.web === web { cancelBoostPicker() }
        for job in Array(boostApprovalJobs.values) where job.request.source.web === web {
            finishBoostApproval(job, cancelled: true)
        }
        if let host = web.superview as? EdgeToEdgeWebHost { host.removeContent(web) }
        else { web.removeFromSuperview() }
        destination.documentIDs.setObject(identity, forKey: web)
        if transferRecovery, let recovery {
            destination.websiteProcessRecoveries[ObjectIdentifier(web)] = WebsiteProcessRecovery(
                store: destination, web: web, profileID: recovery.profileID, address: recovery.address)
        }
        if extensionOrigin { destination.extensionOriginPopups.add(web) }
        if let popupOwner { destination.extensionPopupOwners.setObject(popupOwner, forKey: web) }
    }
    var viewProfileIDs: [UUID: UUID] = [:]
    var namedDataStores: [UUID: WKWebsiteDataStore] = [:]
    var persistedProfileIDs: Set<UUID> = [BrowserProfile.defaultID] {
        didSet { windowGroup?.writerStateDidChange(from: self); profileStateDidChange() }
    }
    var closingPages: [ClosingProfilePage] = []
    var accessOrder: [UUID] = []
    var pendingTabSuspensionExclusions: Set<UUID>?
    var observations: [UUID: [NSKeyValueObservation]] = [:]
    private var saveTask: Task<Void, Never>?
    private var profileOperationSubscription: AnyCancellable?
    let sessionURL: URL
    let previousSessionURL: URL
    var spaceIndex: Int { session.spaces.firstIndex { $0.id == session.selectedSpace } ?? 0 }
    var space: Space { session.spaces[spaceIndex] }
    var sidebarLists: SidebarSpaceLists {
        if let cachedSidebarLists { return cachedSidebarLists }
        let lists = SidebarSpaceLists(space: space)
        cachedSidebarLists = lists
        return lists
    }
    var selectedID: UUID? { space.selected }
    var focusedID: UUID? {
        if let activePaneID, visiblePaneIDs.contains(activePaneID) { return activePaneID }
        return selectedID
    }
    var selectedTab: BrowserCore.Tab? { space.tabs.first { $0.id == focusedID } }
    var currentView: WKWebView? { focusedID.flatMap { views[$0] } }
    func focusPane(_ id: UUID) {
        guard visiblePaneIDs.contains(id), (windowGroup?.presentation(tabID: id, in: self) ?? .owned) == .owned else { return }
        defer { scheduleNativePages() }
        let previous = focusedID
        if previous != id { tabSelectionGeneration = UUID() }
        activePaneID = id
        if focusedID != previous {
            dismissCommand()
            cancelRecentTabSwitcher()
            recordTabVisit(id)
        }
    }

    init(isPrivate: Bool = false, pageEngine: BrowserPageEngine? = nil, dataRoot: URL? = nil, keyProvider: ((Bool) throws -> SymmetricKey)? = nil,
         metadataKeyAccess: MetadataKeyAccess? = nil, windowGroup: BrowserWindowGroup? = nil,
         websiteProtection:WebsiteProtectionService? = nil, localTitleGenerator: (any LocalTitleGenerating)? = nil,
         localTitleScheduler: LocalTitleTidyScheduler? = nil) {
        self.isPrivate = isPrivate
        let inheritedEngine = windowGroup?.root?.pageEngine
        precondition(inheritedEngine == nil || pageEngine == nil || inheritedEngine == pageEngine,"A window group cannot mix browser engines")
        self.pageEngine = inheritedEngine ?? pageEngine ?? .webKit
        self.windowGroup = windowGroup
        self.websiteProtection = websiteProtection ?? windowGroup?.root?.websiteProtection ?? .shared
        self.localTitleGenerator = localTitleGenerator ?? windowGroup?.root?.localTitleGenerator ?? OnDeviceTitleModel()
        self.localTitleScheduler = localTitleScheduler ?? windowGroup?.root?.localTitleScheduler ?? .shared
        self.metadataKeyAccess = metadataKeyAccess ?? .shared
        privateDataStore = isPrivate && self.pageEngine == .webKit ? .nonPersistent() : nil
        privateUserContentController = isPrivate && self.pageEngine == .webKit ? WKUserContentController() : nil
        let requestedRoot = dataRoot ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("OpenBrowser", isDirectory: true)
        let root = isPrivate ? requestedRoot : requestedRoot.standardizedFileURL.resolvingSymlinksInPath()
        sessionURL = root.appendingPathComponent("session-v2.sealed")
        previousSessionURL = root.appendingPathComponent("session.sealed")
        super.init()
        let protection=self.websiteProtection
        Task{_ = await protection.load()}
        guard !isPrivate else { return }
        profileOperationSubscription = ProfileDataOperations.shared.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        if windowGroup != nil { return }
        if let keyProvider {
            do { try acquireMetadataOwnership() }
            catch { metadataOwnershipFailed(error); return }
            do { try restoreInitialMetadata(using: keyProvider(canCreateMetadataKey)) }
            catch { savingEnabled = false; message = "Local data is locked or unreadable. Saving is disabled to preserve it. \(error.localizedDescription)" }
        } else {
            awaitingInitialMetadata = true; savingEnabled = false; persistedProfileIDs = []
            beginInitialMetadataLoad()
        }
    }
    func startArchiveTimer() {
        // Native lifecycle coordination must retire its actual pages before it
        // owns an archive schedule; the WK scheduler cannot do that work.
        guard pageEngine == .webKit else { return }
        let writer = metadataWriter
        if writer !== self { writer.startArchiveTimer(); return }
        guard !isShuttingDown, archiveTimer?.isValid != true, !isPrivate || !allQuickPages.isEmpty else { return }
        archiveTimer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.archiveOldTabs(); self?.archiveInactiveQuickPages() }
        }
    }
    func repairSession() {
        session = Self.repairedSession(session)
    }
    static func repairedSession(_ input: Session) -> Session {
        var value = input
        if value.spaces.isEmpty { value = Session() }
        if !value.spaces.contains(where: { $0.id == value.selectedSpace }) { value.selectedSpace = value.spaces[0].id }
        for i in value.spaces.indices {
            let folders = value.spaces[i].folderNames
            if !folders.isEmpty { value.spaces[i].folders = folders }
            if value.spaces[i].folderParents != nil {
                let parents = SidebarFolderTree(space: value.spaces[i]).parents
                value.spaces[i].folderParents = parents.isEmpty ? nil : parents
            }
            if value.spaces[i].tabs.isEmpty { value.spaces[i].tabs = [BrowserCore.Tab()] }
            if !value.spaces[i].tabs.contains(where: { $0.id == value.spaces[i].selected }) { value.spaces[i].selected = value.spaces[i].tabs.first?.id }
        }
        return value
    }
    func save() {
        guard !isPrivate, savingEnabled, !isShuttingDown else { return }
        let writer = metadataWriter
        if writer !== self { writer.save(); return }
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }
    func flush() {
        guard !isPrivate, savingEnabled, !isShuttingDown else { return }
        let writer = metadataWriter
        if writer !== self { writer.flush(); return }
        do { if let vault { try vault.save(windowGroup?.persistenceDocument() ?? makeDocument()); hasSavedDocument = true } }
        catch { savingEnabled = false; message = "Couldn’t save your data. Existing data is preserved. \(error.localizedDescription)" }
    }
    func shutdown() {
        guard acceptsNewRuntimeWork else { return }
        shutdownStarted = true
        privateUpdates?.cancelDownload()
        privateUpdates = nil
        objectWillChange.send()
        detachPageSource()
        miniPlayerController?.invalidate()
        retainedLocalTitleTidy?.invalidate()
        retainedEaselDrafts?.invalidate(); retainedEaselDrafts = nil
        closeEaselAssets()
        tabSelectionGeneration = UUID(); fullscreenSelectionRequests.removeAll()
        cancelAllWebsitePrompts()
        closeExtensionManagers()
        cancelRecentTabSwitcher()
        cancelAllReaders(); cancelAllWebsiteProtectionTickets(); flush(); isShuttingDown = true; privateExtensionReopenJob?.finish(.failure(ExtensionHostError.closed)); cancelAllExtensionNavigations(); extensionHosting = nil; extensionPublication?.cancel(); extensionMaintenance?.cancel(); cancelBoostApprovals(); cancelBoostPicker(); cancelLinkReloads(); quickArchiveProbeID = nil; saveTask?.cancel(); saveTask = nil; archiveTimer?.invalidate()
        profileOperationSubscription?.cancel(); profileOperationSubscription = nil
        closeAllPeeks(); for id in Array(views.keys) { discardView(id) }; namedDataStores.removeAll()
        metadataOwnership?.release(); metadataOwnership = nil
    }
    func closePrimaryWindowPages() {
        closePrimaryPeek()
        for id in Array(views.keys) where quickProfileID(id) == nil { discardView(id) }
        splitGroups.removeAll(); presentedPanel = nil; commandVisible = false; findVisible = false
    }
    func select(_ id: UUID) {
        guard session.spaces[spaceIndex].tabs.contains(where: { $0.id == id }) else { return }
        tabSelectionGeneration = UUID()
        let selection = tabSelectionGeneration
        if deferFullscreenSelection(id) { return }
        if focusedID != id { dismissCommand(); cancelRecentTabSwitcher() }
        if let windowGroup, !windowGroup.claimPresentation(tabID: id, in: self) { return }
        guard tabSelectionGeneration == selection else { return }
        if splitLayout?.tabIDs.contains(id) == true {
            focusPane(id)
            return
        }
        session.spaces[spaceIndex].selected = id
        activePaneID = id
        recordTabVisit(id)
        save()
    }
    private func deferFullscreenSelection(_ id: UUID) -> Bool {
        guard let group = windowGroup, let destinationID = windowGroupID, group.containsPrimary(self),
              let source = group.stores.first(where: { $0 !== self && $0.views[id] != nil }), let web = source.views[id],
              let fullscreen = (web as? SplitDropWebView)?.websiteFullscreen,
              fullscreen.isBorrowed || web.fullscreenState != .notInFullscreen,
              let profile = source.profileID(for: web), source.canMoveView(id, profile: profile, to: self) else { return false }
        let generation = tabSelectionGeneration, spaceID = space.id, key = ObjectIdentifier(web)
        let document = source.documentIdentity(for: web), presentation = source.presentationIdentity(for: web)
        source.cancelWebsitePrompts(for: web)
        guard source.views[id] === web, source.documentIdentity(for: web) === document,
              source.presentationIdentity(for: web) === presentation else { return true }
        // The newest destination wins; the source stays registered until
        // WebKit has physically returned its borrowed view.
        source.fullscreenSelectionRequests[key] = generation
        fullscreen.exitForRetirement { [weak self, weak source, weak web, weak group] restored in
            guard let source else { return }
            defer {
                if source.fullscreenSelectionRequests[key] == generation { source.fullscreenSelectionRequests.removeValue(forKey: key) }
            }
            guard let self, let web, let group, !self.isShuttingDown,
                  self.tabSelectionGeneration == generation, source.fullscreenSelectionRequests[key] == generation,
                  self.windowGroup === group, source.windowGroup === group, self.windowGroupID == destinationID,
                  group.containsPrimary(self), self.space.id == spaceID,
                  source.views[id] === web, source.profileID(for: web) == profile,
                  source.documentIdentity(for: web) === document, source.presentationIdentity(for: web) === presentation,
                  self.profileID(for: id) == profile, !self.profileUnavailable(profile) else { return }
            guard restored else {
                self.message = "Couldn’t leave fullscreen to move this tab. Exit fullscreen and try again."
                return
            }
            source.fullscreenSelectionRequests.removeValue(forKey: key)
            self.select(id)
        }
        return true
    }
    private func recordTabVisit(_ id: UUID) {
        guard (windowGroup?.presentation(tabID: id, in: self) ?? .owned) == .owned else { return }
        accessOrder.removeAll { $0 == id }; accessOrder.append(id)
        update(id) { $0.lastAccessed = Date() }
    }

    func selectSpace(_ id: UUID, recordingVisit: Bool = true) {
        guard session.spaces.contains(where: { $0.id == id && (extensionPopupProfileID == nil || $0.effectiveProfileID == extensionPopupProfileID) }) else { return }
        tabSelectionGeneration = UUID()
        let switching = session.selectedSpace != id
        if switching { dismissCommand(); cancelRecentTabSwitcher() }
        closePrimaryPeek()
        session.activateSpace(id)
        if switching, recordingVisit, let focusedID { recordTabVisit(focusedID) }
        save()
    }
    func addSpace() {
        let alert = NSAlert(); alert.messageText = "Create a Space"; alert.informativeText = "Give this collection of tabs a name."
        let field = NSTextField(string: ""); field.placeholderString = "Work, Personal, Research…"; field.frame = NSRect(x: 0, y: 0, width: 280, height: 24)
        alert.accessoryView = field; alert.addButton(withTitle: "Create"); alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        if alert.runModal() == .alertFirstButtonReturn {
            let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return }
            var newSpace = Space(name: name); newSpace.profileID = activeProfileID; session.spaces.append(newSpace); selectSpace(newSpace.id)
        }
    }
    @discardableResult func newTab(url: URL? = nil, in ownerID: UUID? = nil, activate: Bool = true) -> UUID {
        if pageEngine == .chromium,let url { return createNativeURLTab(url,in:ownerID,activate:activate) }
        let tab = BrowserCore.Tab(title: url?.host ?? "New Tab", url: url?.absoluteString ?? "")
        let index = ownerID.flatMap { id in session.spaces.firstIndex(where: { $0.id == id }) } ?? spaceIndex
        session.spaces[index].tabs.append(tab); session.spaces[index].selected = tab.id
        if activate { if session.selectedSpace != session.spaces[index].id { selectSpace(session.spaces[index].id) }; select(tab.id) }
        else { save() }
        return tab.id
    }
    func close(_ id: UUID, afterClosing: (() -> Void)? = nil) {
        guard flushEaselDrafts(tabID: id) else { return }
        if beginEaselTabClose(id, afterClosing: afterClosing) { return }
        if pageEngine == .chromium { closeNativeTab(id,afterClosing:afterClosing); return }
        for owner in pageStores {
            if let web = owner.views[id] { owner.fullscreenSelectionRequests.removeValue(forKey: ObjectIdentifier(web)) }
        }
        if let presenter = pageStores.first(where: { $0.views[id] != nil }), let web = presenter.views[id],
           let fullscreen = (web as? SplitDropWebView)?.websiteFullscreen,
           fullscreen.isBorrowed || web.fullscreenState != .notInFullscreen {
            let profile = presenter.profileID(for: web), presentation = presenter.presentationIdentity(for: web)
            presenter.cancelWebsitePrompts(for: web)
            guard presenter.views[id] === web, presenter.profileID(for: web) == profile,
                  presenter.presentationIdentity(for: web) === presentation else { return }
            fullscreen.exitForRetirement { [weak self, weak presenter, weak web] restored in
                guard let self, let presenter, let web, !self.isShuttingDown,
                      presenter.views[id] === web, presenter.profileID(for: web) == profile,
                      presenter.presentationIdentity(for: web) === presentation else { return }
                guard restored else {
                    if fullscreen.isBorrowed || web.fullscreenState != .notInFullscreen {
                        self.message = "Couldn’t leave fullscreen to close this tab. Exit fullscreen and try again."
                    }
                    return
                }
                self.close(id, afterClosing: afterClosing)
            }
            return
        }
        if quickPage(id) != nil { do { try closeQuickPage(id); afterClosing?() } catch { message = error.localizedDescription }; return }
        commitClosedTab(id,afterClosing:afterClosing)
    }
    /// The native source calls this only after actual removal. WebKit reaches
    /// it after its existing fullscreen/retirement gates above.
    func commitClosedTab(_ id:UUID,removingFromSidebar:Bool = false,afterClosing:(() -> Void)? = nil) {
        if removingFromSidebar {
            if !session.spaces.contains(where: { $0.tabs.contains(where: { $0.id == id }) }) {
                guard let profile = profileID(for:id),var closed = favorites(for:profile).first(where: { $0.id == id }) else { return }
                closed.pinned = false; closed.favorite = nil; closed.originalPinnedTitle = nil
                mutateLibrary(for:profile) { value in
                    value.favoriteTabs?.removeAll(where: { $0.id == id })
                    if !closed.url.isEmpty { value.closedTabs.insert(closed,at:0); value.closedTabs = Array(value.closedTabs.prefix(30)) }
                }
                save(); afterClosing?(); return
            }
            update(id) { $0.pinned = false; $0.favorite = nil; $0.originalPinnedTitle = nil }
        }
        if !session.spaces.contains(where: { $0.tabs.contains(where: { $0.id == id }) }), let favorite = tab(id), favorite.favorite == true {
            update(id) { $0.url = $0.homeURL ?? $0.url; $0.title = $0.pinnedTitle ?? $0.title }; discardSharedView(id); afterClosing?(); return
        }
        guard let owner = session.spaces.first(where: { $0.tabs.contains(where: { $0.id == id }) })?.id else { return }
        if let tab = tab(id), tab.pinned {
            update(id) { $0.url = $0.homeURL ?? $0.url; $0.title = $0.pinnedTitle ?? $0.title }
            discardSharedView(id)
            if let s = session.spaces.firstIndex(where: { $0.id == owner }), session.spaces[s].selected == id {
                if let next = session.spaces[s].tabs.first(where: { $0.id != id && !$0.pinned }) { session.spaces[s].selected = next.id }
                else { let empty = BrowserCore.Tab(); session.spaces[s].tabs.append(empty); session.spaces[s].selected = empty.id }
            }
            save(); afterClosing?(); return
        }
        if var closed = tab(id) {
            let presenter=pageStores.first(where:{$0.views[id] != nil}) ?? self
            if let web=presenter.views[id],let ticket=presenter.websiteProtectionTicket(for:web) {closed=ticket.source.restoredTab(closed)}
            if !closed.url.isEmpty {
                let profile = session.spaces.first(where: { $0.id == owner })?.effectiveProfileID ?? BrowserProfile.defaultID
                mutateLibrary(for: profile) { value in value.closedTabs.insert(closed, at: 0); value.closedTabs = Array(value.closedTabs.prefix(30)) }
            }
        }
        discardSharedView(id)
        session.close(id, in: owner)
        save()
        afterClosing?()
    }
    func togglePin(_ id: UUID) {
        if favorites.contains(where: { $0.id == id }) { _ = materializeFavorite(id) }
        update(id) {
            $0.pinned.toggle()
            if $0.pinned { $0.homeURL = $0.url; $0.pinnedTitle = $0.title }
            else { $0.favorite = nil; $0.folder = nil; $0.homeURL = nil; $0.pinnedTitle = nil; $0.originalPinnedTitle = nil }
        }
        if tab(id)?.pinned == true { requestLocalTitleTidy(id) }
    }
    func favorites(for profile: UUID) -> [BrowserCore.Tab] {
        library(for: profile).favoriteTabs ?? session.spaces.filter { isPrivate || $0.effectiveProfileID == profile }.flatMap(\.tabs).filter { $0.favorite == true }
    }
    var profileTabs: [BrowserCore.Tab] {
        if extensionPopupProfileID != nil { return extensionPopupTabs }
        let local = session.spaces.filter { isPrivate || $0.effectiveProfileID == activeProfileID }.flatMap(\.tabs)
        let ids = Set(local.map(\.id))
        return local + favorites.filter { !ids.contains($0.id) } + quickPages(for: activeProfileID).map(\.tab)
    }
    var favorites: [BrowserCore.Tab] { favorites(for: activeProfileID) }
    /// Mount a shared Favorite in this Space without changing its profile or native page.
    @discardableResult func materializeFavorite(_ id: UUID) -> Bool {
        guard let favorite = favorites.first(where: { $0.id == id }) else { return false }
        if let source = session.spaces.first(where: { $0.tabs.contains(where: { $0.id == id }) }) {
            guard isPrivate || source.effectiveProfileID == activeProfileID else { return false }
            if source.id == space.id { return true }
            session.close(id, in: source.id)
        }
        session.spaces[spaceIndex].tabs.append(favorite)
        return true
    }
    func selectAny(_ id: UUID) {
        if extensionPopupProfileID != nil { selectExtensionPopupTab(id); return }
        if let profile = quickProfileID(id) {
            guard profile == activeProfileID, !profileUnavailable(profile) else { return }
            touchQuickPage(id); quickPageRequested?(id); return
        }
        if favorites.contains(where: { $0.id == id }) { if materializeFavorite(id) { select(id) }; return }
        if let owner = session.spaces.first(where: { $0.tabs.contains(where: { $0.id == id }) }) {
            if owner.id != space.id { selectSpace(owner.id, recordingVisit: false) }; select(id)
        }
    }
    func toggleFavorite(_ id: UUID) {
        let wasPinned = tab(id)?.pinned == true
        if favorites.contains(where: { $0.id == id }) { _ = materializeFavorite(id) }
        update(id) {
            $0.favorite = !($0.favorite ?? false)
            if $0.favorite == true { $0.pinned = true; $0.homeURL = $0.homeURL ?? $0.url; $0.pinnedTitle = $0.pinnedTitle ?? $0.title }
        }
        if !wasPinned, tab(id)?.pinned == true { requestLocalTitleTidy(id) }
    }
    func removeFromSidebar(_ id: UUID) {
        if pageEngine == .chromium {
            guard flushEaselDrafts(tabID:id) else { return }
            let profile = profileID(for:id)
            if beginEaselTabClose(id,afterClosing: { [weak self] in
                guard let self,self.acceptsNewRuntimeWork,self.profileID(for:id) == profile else { return }
                self.commitClosedTab(id,removingFromSidebar:true)
            }) { return }
            closeNativeTab(id,removingFromSidebar:true); return
        }
        if favorites.contains(where: { $0.id == id }) { _ = materializeFavorite(id) }
        update(id) { $0.pinned = false; $0.favorite = nil; $0.originalPinnedTitle = nil }; close(id)
    }
    @discardableResult func move(_ id: UUID, to destination: UUID, allowProfileChange: Bool = false) -> Bool {
        guard let source = tab(id) else { return false }
        return placeTab(id, in: destination, section: source.favorite == true ? .favorites : (source.pinned ? .pinned : .today), folder: source.folder, allowProfileChange: allowProfileChange)
    }
    func showCommand(new: Bool = false) {
        guard !awaitingInitialMetadata, !isShuttingDown,
              extensionPopupProfileID == nil || space.effectiveProfileID == extensionPopupProfileID else { return }
        tabSelectionGeneration = UUID()
        commandFocusRequest += 1
        commandOpensNewTab = new
        commandSiteSearch = nil; commandError = nil; commandContext = searchInputContext()
        command = new ? "" : (primaryPeekView?.url?.absoluteString ?? currentView?.url?.absoluteString ?? selectedTab?.url ?? ""); commandVisible = true
    }
    func navigate(_ input: String) {
        let editing = commandVisible, new = commandOpensNewTab
        let siteSearch = editing ? commandSiteSearch : nil
        var nativeGeneration: UUID?
        do {
            if editing { guard let context = commandContext, matchesSearchInputContext(context) else { throw SearchInputError.contextChanged } }
            guard !profileUnavailable(activeProfileID), !isShuttingDown,
                  extensionPopupProfileID == nil || space.effectiveProfileID == extensionPopupProfileID else { throw ProfileError.pending }
            let url = try resolveSearchInput(input, selection: siteSearch)
            if pageEngine == .chromium {
                let generation = UUID(); tabSelectionGeneration = generation
                nativeGeneration = generation
                let request = try nativeURLNavigationRequest()
                let reusableBlank = selectedTab?.url.isEmpty == true
                let existingID = new && !reusableBlank ? nil : focusedID
                if let existingID {
                    if let windowGroup,!windowGroup.claimPresentation(tabID:existingID,in:self) { throw SearchInputError.contextChanged }
                    try existingEaselDrafts?.flush(tabID:existingID)
                }
                try navigateNativePage(existingID,to:url,request:request,generation:generation)
                commandVisible = false
                return
            }
            let peek = editing && !new ? primaryPeekView : nil
            if let peek {
                guard !extensionOriginPopups.contains(peek) else { throw ExtensionHostError.unsupportedWebsitePopup }
                commandVisible = false
                loadWebsite(peek, to: url)
                return
            }
            if editing && new { closePrimaryPeek() }
            let reusableBlank = selectedTab?.url.isEmpty == true && (currentView.map{!extensionOriginPopups.contains($0)} ?? true)
            let id = new && !reusableBlank ? newTab() : (focusedID ?? newTab())
            if let windowGroup, !windowGroup.claimPresentation(tabID: id, in: self) { throw SearchInputError.contextChanged }
            if !new, let web = views[id], extensionOriginPopups.contains(web) { throw ExtensionHostError.unsupportedWebsitePopup }
            try existingEaselDrafts?.flush(tabID: id)
            commandVisible = false
            update(id) { $0.url = url.absoluteString; $0.title = url.host ?? "Page" }
            // This command owns the navigation. Restoring the URL just assigned
            // above would issue it twice and dismiss the first policy decision.
            loadWebsite(view(for: id, deferringInitialNavigation: true), to: url)
        } catch {
            if let nativeGeneration,tabSelectionGeneration != nativeGeneration { return }
            if editing {
                if pageEngine == .chromium,!commandVisible {
                    commandVisible = true; command = input; commandContext = searchInputContext()
                    commandOpensNewTab = new; commandSiteSearch = siteSearch
                    if let failure = error as? BrowserNativeURLNavigationError,
                       case .retainedTab(let id) = failure,focusedID == id { commandOpensNewTab = false }
                }
                commandError = error.localizedDescription
            }
            else { message = error.localizedDescription }
        }
    }
    func loadWebsite(_ web: WKWebView, to url: URL) {
        fullscreenSelectionRequests.removeValue(forKey: ObjectIdentifier(web))
        let fullscreen = (web as? SplitDropWebView)?.websiteFullscreen
        let needsExit = fullscreen?.isBorrowed == true || web.fullscreenState != .notInFullscreen
        // Acceptance precedes both native return and WebKit's navigation
        // callbacks. Revoke older document-bound work before either can yield;
        // a queued edit must not delete the page this request will navigate.
        if needsExit { invalidateDocumentIdentity(for: web) }
        let profile = profileID(for: web), document = documentIdentity(for: web), presentation = presentationIdentity(for: web)
        cancelWebsitePrompts(for: web)
        guard needsExit, let fullscreen else { web.load(URLRequest(url: url)); return }
        // The accepted URL belongs to this exact source, even if another tab
        // or window becomes active while WebKit returns its borrowed view.
        fullscreen.exitForRetirement { [weak self, weak web] restored in
            guard let self, let web, let profile, !self.isShuttingDown,
                  web.navigationDelegate === self, self.profileID(for: web) == profile, !self.profileUnavailable(profile),
                  self.documentIdentity(for: web) === document,
                  self.presentationIdentity(for: web) === presentation else { return }
            guard restored else {
                self.message = "Couldn’t leave fullscreen to navigate. Exit fullscreen and try again."
                return
            }
            web.load(URLRequest(url: url))
        }
    }
    func update(_ id: UUID, change: (inout BrowserCore.Tab) -> Void) {
        if let record = liveCapturePage(id) {
            var value = record.tab; change(&value)
            guard liveCapturePage(id) === record else { return }
            value.id = record.id; record.tab = value
            revision += 1; extensionBrowserStateChanged(); return
        }
        guard let profile = profileID(for: id), var value = tab(id) else { return }
        change(&value)
        if let page = quickPage(id) {
            mutateLibrary(for: profile) { records in
                guard let index = records.quickPages?.firstIndex(where: { $0.id == id }) else { return }
                records.quickPages?[index].tab = value
                if page.requestedURL == nil, let url = URL(string: value.url), QuickBrowseRouting.host(for: url) != nil { records.quickPages?[index].requestedURL = value.url }
            }
            save(); return
        }
        for s in session.spaces.indices {
            if let t = session.spaces[s].tabs.firstIndex(where: { $0.id == id }) { session.spaces[s].tabs[t] = value; break }
        }
        var shelf = favorites(for: profile)
        if value.favorite == true {
            if let index = shelf.firstIndex(where: { $0.id == id }) { shelf[index] = value } else { shelf.append(value) }
        } else { shelf.removeAll { $0.id == id } }
        mutateLibrary(for: profile) { $0.favoriteTabs = shelf }; save()
    }
    func tab(_ id: UUID) -> BrowserCore.Tab? {
        if let record = liveCapturePage(id) { return record.tab }
        return session.spaces.flatMap(\.tabs).first { $0.id == id } ?? profileLibraries.compactMap { $0.library.favoriteTabs?.first(where: { $0.id == id }) }.first ?? quickPage(id)?.tab
    }
    func view(for id: UUID, configuration: WKWebViewConfiguration? = nil,
              restoringInteractionState interactionState: Any? = nil, retaining sourceID: UUID? = nil,
              deferringInitialNavigation: Bool = false) -> WKWebView {
        precondition(pageEngine == .webKit,"WebKit page creation requires a WebKit store")
        if EaselRoute.isNative(tab(id)?.url ?? "") {
            let isolated = WKWebViewConfiguration()
            isolated.websiteDataStore = .nonPersistent()
            isolated.preferences.javaScriptCanOpenWindowsAutomatically = false
            return WKWebView(frame: .zero, configuration: isolated)
        }
        if let existing = views[id] { return existing }
        let config = configuration ?? WKWebViewConfiguration()
        guard let profile = profileID(for: id) else {
            config.websiteDataStore = .nonPersistent()
            configureExtensions(config,profileID:nil)
            let unknown = WKWebView(frame: .zero, configuration: config); unknown.navigationDelegate = self
            return unknown
        }
        config.websiteDataStore = websiteDataStore(forProfile: profile)
        configureExtensions(config,profileID:profile)
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        let web = SplitDropWebView(frame: .zero, configuration: config)
        registerView(web, for: id, profile: profile)
        if !deferringInitialNavigation, !profileUnavailable(profile), let value = tab(id)?.url, !value.isEmpty, let url = URL(string: value) {
            if let interactionState { web.interactionState = interactionState }
            else if configuration == nil,url.scheme?.lowercased() == "webkit-extension" {restoreSavedExtensionTab(id,url:url,placeholder:web,profileID:profile)}
            else {web.load(URLRequest(url:url))}
        }
        scheduleTabSuspension(afterOpening: id, retaining: sourceID)
        return web
    }
    func registerView(_ web: WKWebView, for id: UUID, profile: UUID) {
        guard pageEngine == .webKit else { return }
        guard !EaselRoute.isNative(tab(id)?.url ?? "") else { return }
        if let previous = views[id], previous !== web { discardView(id) }
        accessOrder.removeAll { $0 == id }; accessOrder.append(id)
        web.allowsBackForwardNavigationGestures = true
        web.isInspectable = false
        web.navigationDelegate = self; web.uiDelegate = self
        views[id] = web
        viewProfileIDs[id] = profile
        BoostRuntime.install(on: web)
        observations[id] = [
            web.observe(\.title, options: [.new]) { [weak self] web, _ in
                Task { @MainActor in guard let self, self.views[id] === web else { return }; self.update(id) {
                        let title = web.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        $0.title = title.isEmpty ? (web.url?.host ?? URL(string: $0.url)?.host ?? "Page") : title
                        if $0.pinned && ($0.pinnedTitle == nil || $0.pinnedTitle == web.url?.host) { $0.pinnedTitle = $0.title }
                    } }
            },
            web.observe(\.url, options: [.new]) { [weak self] web, _ in
                Task { @MainActor in guard let self, self.views[id] === web else { return }; if let url = web.url { self.update(id) { $0.url = url.absoluteString } } }
            },
            web.observe(\.cameraCaptureState, options: [.new]) { [weak self] web, _ in
                Task { @MainActor in guard let self, self.views[id] === web else { return }; self.revision += 1 }
            },
            web.observe(\.microphoneCaptureState, options: [.new]) { [weak self] web, _ in
                Task { @MainActor in guard let self, self.views[id] === web else { return }; self.revision += 1 }
            },
            web.observe(\.estimatedProgress, options: [.new]) { [weak self] _, _ in Task { @MainActor in self?.revision += 1 } },
            web.observe(\.underPageBackgroundColor, options: [.new]) { [weak self] web, _ in
                Task { @MainActor in
                    guard let self, !self.isShuttingDown, self.views[id] === web else { return }
                    web.needsDisplay = true
                }
            },
            web.observe(\.isLoading, options: [.new]) { [weak self] _, _ in Task { @MainActor in self?.revision += 1 } }
        ]
        extensionBrowserStateChanged()
    }
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if action.targetFrame?.isMainFrame != false {cancelWebsiteProtectionTickets(for:webView)}
        continueBrowserNavigation(webView,action:action,decisionHandler:decisionHandler)
    }
    private func continueBrowserNavigation(_ webView:WKWebView,action:WKNavigationAction,decisionHandler:@escaping(WKNavigationActionPolicy)->Void) {
        guard !isShuttingDown,let owner = profileID(for: webView), !profileUnavailable(owner), let url = action.request.url else { decisionHandler(.cancel); return }
        let protectionSource:WebsiteProtectionSource?
        if ["http","https"].contains(url.scheme?.lowercased() ?? "") {
            let source=WebsiteProtectionSource(store:self,web:webView,profileID:owner)
            guard source.currentWeb != nil else {decisionHandler(.cancel);return}
            protectionSource=source
        } else {protectionSource=nil}
        if action.targetFrame?.isMainFrame != false {beginExtensionMainNavigation(webView)}
        guard ["https", "http", "about", "blob", "data"].contains(url.scheme?.lowercased() ?? "") || extensionHosting?.allowsExtensionURL(url,profileID:owner) == true else {
            decisionHandler(.cancel); message = "This prototype only opens web links (http and https)."; return
        }
        if action.navigationType == .linkActivated && action.modifierFlags.contains(.shift) && !action.shouldPerformDownload,
           (action.request.httpMethod ?? "GET").uppercased()=="GET",ExtensionNavigationProblem.canReplay(action.request),["http", "https"].contains(url.scheme?.lowercased() ?? "") {
            decisionHandler(.cancel); openPeek(url, from: webView); return
        }
        if action.targetFrame?.isMainFrame != false,extensionOriginPopups.contains(webView),["http","https"].contains(url.scheme?.lowercased() ?? "") {
            decisionHandler(.cancel);message = ExtensionHostError.unsupportedWebsitePopup.localizedDescription;return
        }
        if action.targetFrame?.isMainFrame == true,!action.shouldPerformDownload,!extensionOriginPopups.contains(webView),
           webView.url?.scheme?.lowercased() == "webkit-extension",url.scheme?.lowercased() != "webkit-extension",
           views.values.contains(where:{$0 === webView}) || peekContext(for:webView) != nil {
            // Keep the extension document mounted until the same preparation/lifetime gate
            // authorizes its destination. The scoped source view itself cannot leave its origin.
            let document = documentIdentity(for:webView)
            decideExtensionNavigation(webView,request:action.request,isMainFrame:true,allow:.allow) { [weak self,weak webView] policy in
                decisionHandler(.cancel)
                guard policy == .allow,let self,let webView,self.profileID(for:webView) == owner,self.documentIdentity(for:webView) === document else {return}
                guard ExtensionNavigationProblem.canReplay(action.request) else {
                    if let host=self.extensionHosting {
                        let source=ExtensionNavigationSource(store:self,web:webView,host:host,profileID:owner)
                        let problem=ExtensionNavigationProblem(source:source,request:action.request,isMainFrame:true,policy:.allow,error:ExtensionHostError.native("This request cannot move between an extension page and a website."))
                        problem.recoveryNotice="This request was kept in its original page. Open the website in an ordinary tab before submitting a form there."
                        self.extensionNavigationProblem=problem
                    }
                    return
                }
                do {try self.navigateExtensionSurface(webView,to:url,profileID:owner,request:action.request)} catch {self.message = error.localizedDescription}
            }
            return
        }
        // A rerouted request is checked in its actual destination view, once.
        if let protectionSource {
            decideWebsiteProtection(protectionSource,url:url,kind:action.shouldPerformDownload ? .download:.navigation(isMainFrame:action.targetFrame?.isMainFrame != false)) { [weak self,weak webView] approved in
                guard approved,let self,let webView else {decisionHandler(.cancel);return}
                self.decideExtensionNavigation(webView,request:action.request,isMainFrame:action.targetFrame?.isMainFrame != false,allow:action.shouldPerformDownload ? .download:.allow,decision:decisionHandler)
            }
        } else {
            decideExtensionNavigation(webView,request:action.request,isMainFrame:action.targetFrame?.isMainFrame != false,allow:action.shouldPerformDownload ? .download : .allow,decision:decisionHandler)
        }
    }
    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        guard let owner = profileID(for: webView), !profileUnavailable(owner) else { decisionHandler(.cancel); return }
        decisionHandler(response.canShowMIMEType ? .allow : .download)
    }
    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        trackDownload(download, from: webView)
    }
    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        trackDownload(download, from: webView)
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if extensionNavigationProblem?.source.web === webView { return }
        let failure = error as NSError
        if failure.domain == NSURLErrorDomain && failure.code == NSURLErrorCancelled { return }
        // WebKit interrupts the provisional frame when its policy turns navigation into a download.
        if failure.domain == "WebKitErrorDomain" && failure.code == 102 { return }
        reportNavigationFailure(failure, from: webView)
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard !isShuttingDown, webView.navigationDelegate === self,
              let profile = profileID(for: webView), !profileUnavailable(profile) else { return }
        let address = websiteAddress(for: webView)
        // Expire pending document work without querying its terminated runtime.
        // The next explicit navigation installs a fresh document as usual.
        invalidateDocumentIdentity(for: webView, refreshBoosts: false)
        guard webView.navigationDelegate === self, profileID(for: webView) == profile,
              !isShuttingDown, !profileUnavailable(profile) else { return }
        websiteProcessRecoveries[ObjectIdentifier(webView)] = WebsiteProcessRecovery(
            store: self, web: webView, profileID: profile, address: address)
    }
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        createPopup(from: webView, configuration: configuration,requestedURL:action.request.url)
    }
    func webViewDidClose(_ webView: WKWebView) { if let context = peekContext(for: webView) { closePeek(in: context); return }; if let id = views.first(where: { $0.value === webView })?.key { close(id) } }
}
