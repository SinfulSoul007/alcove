import AppKit
import SwiftUI
import BrowserCore

@MainActor protocol BrowserNativeExtensionManaging:AnyObject {
    var catalog:EngineExtensionCatalog?{get}
    var busy:Bool{get}
    var error:EngineExtensionCatalogFailure?{get}
    var isClosed:Bool{get}
    func refresh()
    func perform(_ command:EngineExtensionManagementCommand)
    func close()
}
extension EngineExtensionManagementSession:BrowserNativeExtensionManaging {}

/// An installer reply by itself says nothing about whether the extension
/// was enabled. Use the owning profile's registry after the operation.
enum NativeExtensionInstallStatus: Equatable {
    case enabled, disabled, blocked, needsAttention, unconfirmed

    init(id: String, catalog: EngineExtensionCatalog?) {
        guard let entry = catalog?.entries.first(where: { $0.id == id }) else {
            self = .unconfirmed
            return
        }
        if entry.blockedByPolicy { self = .blocked }
        else if !entry.errors.isEmpty || entry.incognito { self = .needsAttention }
        else { self = entry.enabled ? .enabled : .disabled }
    }

    var message: String {
        switch self {
        case .enabled: "Extension installed and enabled in this profile."
        case .disabled: "Extension installed. It’s turned off in this profile."
        case .blocked: "This extension is blocked by policy."
        case .needsAttention: "Extension installed. Check its permissions and details in Manage Extensions."
        case .unconfirmed: "Couldn’t confirm this installation. Refresh Manage Extensions to check."
        }
    }
}

@MainActor struct BrowserNativeExtensionInstallationActions {
    typealias Cancel=@MainActor()->Void
    typealias Completion=@MainActor(Result<String,EngineExtensionCatalogFailure>)->Void
    let isCurrent:@MainActor()->Bool
    let browse:@MainActor(EngineExtensionInstallationDestination)->Bool
    let loadUnpacked:@MainActor(NSWindow,@escaping Completion)->Cancel
    var installCRX:(@MainActor(NSWindow,@escaping Completion)->Cancel)?=nil
    var installOriginalUBlock:(@MainActor(NSWindow,@escaping Completion)->Cancel)?=nil
    var originalUBlockProfileDirectory: URL? = nil
    var reviewStore: (@MainActor (ExtensionDiscoverySelection, NSWindow, @escaping Completion) -> Cancel)?
}

@MainActor final class BrowserNativeExtensionManagerModel:ObservableObject {
    enum Section { case installed, discover }
    typealias Cancel=@MainActor()->Void
    typealias Confirm=@MainActor(EngineExtensionCatalogEntry,@escaping @MainActor(Bool)->Void)->Cancel
    private final class Confirmation {var cancel:Cancel?}
    private final class Installation {let id=UUID();var cancel:Cancel?}
    let profileID:UUID,profileName:String
    // A queued picker or reset action must not hide the card whose download
    // is awaiting review. The installer also rechecks visibility at consent.
    @Published private var selectedCategory: EngineExtensionSuggestion.Category?
    @Published private var searchText = ""
    var category: EngineExtensionSuggestion.Category? {
        get { selectedCategory }
        set { if !busy && !isClosed { selectedCategory = newValue } }
    }
    var storeInput: String {
        get { searchText }
        set {
            guard !busy, !isClosed, newValue != searchText else { return }
            searchText = newValue
            installationError = nil
        }
    }
    @Published var query="" {
        didSet { focusedInstalledID = nil; pendingInstallation = nil; installationStatus = nil }
    }
    private var focusedInstalledID: String?
    private var pendingInstallation: (id: String, originalUBlock: Bool)?
    @Published private(set) var installationStatus: NativeExtensionInstallStatus?
    @Published private var chosenSection: Section?
    @Published private(set) var catalog:EngineExtensionCatalog?
    @Published private(set) var busy=false
    @Published private(set) var error:EngineExtensionCatalogFailure?
    @Published private(set) var isClosed=false
    @Published private(set) var installationError:EngineExtensionCatalogFailure?
    private var session:(any BrowserNativeExtensionManaging)?
    private var confirmation:Confirmation?
    private var installation:Installation?,latestInstallationID:UUID?
    fileprivate weak var managerWindow: NSWindow?
    private let installationActions:BrowserNativeExtensionInstallationActions?
    private let optionsPageAction:(@MainActor(URL)->Bool)?
    init(profileID:UUID,profileName:String,installationActions:BrowserNativeExtensionInstallationActions?=nil,
         openOptionsPage:(@MainActor(URL)->Bool)?=nil,makeSession:(@escaping @MainActor()->Void)->any BrowserNativeExtensionManaging){
        self.profileID=profileID;self.profileName=profileName
        self.installationActions=installationActions;optionsPageAction=openOptionsPage
        session=makeSession{[weak self] in self?.synchronize()}
        synchronize()
    }
    deinit{let cancel=installation?.cancel;Task{@MainActor in cancel?()}}
    var hasInstallationActions:Bool{installationActions != nil}
    var section: Section {
        get {
            guard hasInstallationActions, !isClosed else { return .installed }
            return chosenSection ?? (catalog?.entries.isEmpty == true ? .discover : .installed)
        }
        set { pendingInstallation = nil; installationStatus = nil; chosenSection = newValue }
    }
    func installedSuggestion(_ suggestion: EngineExtensionSuggestion) -> EngineExtensionCatalogEntry? {
        catalog?.entries.first { $0.id == suggestion.id }
    }
    func openSuggestion(_ suggestion: EngineExtensionSuggestion) {
        guard section == .discover else { return }
        browseStore(suggestion.id)
    }
    func browseStore(_ input: String) {
        guard let actions = installationActions, !isClosed, !busy else { return }
        guard let destination = EngineExtensionInstallationDestination(storeInput: input) else {
            installationError = .engine("Enter an extension name, a Chrome Web Store listing link or a 32-letter extension ID.")
            return
        }
        // The Store ID identifies the user's request. Only the pinned release
        // in this profile's own installation directory identifies the local row.
        if case .listing(let listing) = destination, hasOriginalUBlockInstallationAction,
           EngineExtensionStoreListing.isOriginalUBlock(listing) {
            guard section == .discover, input == storeInput, error == nil, catalog != nil else { return }
            if let installed = installedOriginalUBlock {
                manageOriginalUBlock(installed)
            } else if let window = managerWindow, window.attachedSheet == nil {
                installOriginalUBlock(from: window)
            }
            return
        }
        // Resolve by ID again on submission. Even disabled or policy-blocked
        // extensions belong in local management, regardless of their title.
        if case .listing(let listing) = destination, let entry = catalog?.entries.first(where: { $0.id == listing.id }) {
            guard actions.isCurrent(), !isClosed, !busy, catalog?.entries.contains(entry) == true else { return }
            focusInstalled(entry)
            return
        }
        browse(destination)
    }
    // A listing can open a fresh manager before its first catalog arrives.
    // Filter by the verified ID, but only render rows from this manager's own registry.
    func focusInstalled(_ entry: EngineExtensionCatalogEntry) {
        guard !isClosed, confirmation == nil, installation == nil else { return }
        installationError = nil
        query = entry.name
        focusedInstalledID = entry.id
        section = .installed
    }
    func browse(_ destination:EngineExtensionInstallationDestination){
        guard let actions=installationActions,!isClosed,!busy else{return}
        clearConfirmation();installationError=nil
        guard actions.isCurrent(),actions.browse(destination) else{installationError = .unavailable;return}
    }
    var canOfferStoreReview: Bool {
        !isClosed && section == .discover && installationActions?.reviewStore != nil && catalog != nil && error == nil
    }
    func canReview(_ selection: ExtensionDiscoverySelection) -> Bool {
        guard !busy, canOfferStoreReview, let catalog, selection.isVisible(in: storeInput, category: category) else { return false }
        return !catalog.entries.contains { $0.id == selection.listing.id }
    }
    func reviewSelection(_ selection: ExtensionDiscoverySelection, from window: NSWindow) {
        guard canReview(selection), let review = installationActions?.reviewStore else { return }
        beginInstallation(from: window) { owner, complete in
            review(selection, owner, complete)
        }
    }
    var hasCRXInstallationAction:Bool{installationActions?.installCRX != nil}
    func installCRX(from window:NSWindow){
        guard let choose=installationActions?.installCRX else{return}
        beginInstallation(from:window,choose:choose)
    }
    var hasOriginalUBlockInstallationAction:Bool{installationActions?.installOriginalUBlock != nil}
    var isOriginalUBlockListing: Bool {
        guard hasOriginalUBlockInstallationAction,
              case let .listing(listing) = EngineExtensionInstallationDestination(storeInput: storeInput) else { return false }
        return EngineExtensionStoreListing.isOriginalUBlock(listing)
    }
    var installedOriginalUBlock: EngineExtensionCatalogEntry? {
        guard !isClosed, let catalog, let directory = installationActions?.originalUBlockProfileDirectory else { return nil }
        return EngineOriginalUBlockRelease.installedEntry(in: catalog, profileID: profileID, profileDirectory: directory)
    }
    func manageOriginalUBlock(_ entry: EngineExtensionCatalogEntry) {
        guard !isClosed, installationActions?.isCurrent() == true, !busy, error == nil,
              installedOriginalUBlock == entry else { return }
        focusInstalled(entry)
    }
    func installOriginalUBlock(from window:NSWindow){
        guard installedOriginalUBlock == nil, let choose=installationActions?.installOriginalUBlock else{return}
        beginInstallation(from:window,originalUBlock:true,choose:choose)
    }
    func loadUnpacked(from window:NSWindow){
        guard let choose=installationActions?.loadUnpacked else{return}
        beginInstallation(from:window,choose:choose)
    }
    private func beginInstallation(from window:NSWindow,originalUBlock:Bool=false,choose:@MainActor(NSWindow,@escaping BrowserNativeExtensionInstallationActions.Completion)->Cancel){
        guard let actions=installationActions,!isClosed,!busy else{return}
        clearConfirmation();installationError=nil;installationStatus=nil
        guard actions.isCurrent() else{installationError = .unavailable;return}
        let request=Installation();installation=request;latestInstallationID=request.id;busy=true
        let cancel=choose(window){[weak self,weak request] result in
            guard let self,let request,self.installation===request else{return}
            self.installation=nil;self.busy=self.session?.busy==true
            let cancel=request.cancel;request.cancel=nil;cancel?()
            guard self.latestInstallationID==request.id else{return}
            guard !self.isClosed,actions.isCurrent(),!self.isClosed,self.latestInstallationID==request.id else{
                if self.latestInstallationID==request.id{self.latestInstallationID=nil;self.installationError = .cancelled};return
            }
            self.latestInstallationID=nil
            switch result {
            case .success(let id):
                guard id.utf8.count==32,id.utf8.allSatisfy({(97...112).contains($0)}) else{self.installationError = .invalidReply;return}
                // The reply identifies the package. Only a fresh catalog can
                // supply its current name, enabled state and management actions.
                self.pendingInstallation = (id, originalUBlock)
                self.installationError=nil;self.session?.refresh()
            case .failure(let error):self.installationError=error
            }
        }
        if installation===request{request.cancel=cancel}else{cancel()}
    }
    @discardableResult func cancelInstallation()->Bool{
        guard let request=installation else{return false}
        installation=nil;latestInstallationID=nil;busy=session?.busy==true
        let cancel=request.cancel;request.cancel=nil;cancel?();return true
    }
    var filteredEntries:[EngineExtensionCatalogEntry] {
        if let focusedInstalledID { return catalog?.entries.filter { $0.id == focusedInstalledID } ?? [] }
        if case let .listing(listing) = EngineExtensionInstallationDestination(storeInput: query) {
            return catalog?.entries.filter { $0.id == listing.id } ?? []
        }
        let term=query.trimmingCharacters(in:.whitespacesAndNewlines)
        return (catalog?.entries ?? []).filter{term.isEmpty || $0.name.localizedCaseInsensitiveContains(term) || $0.description.localizedCaseInsensitiveContains(term) || $0.id.localizedCaseInsensitiveContains(term)}
            .sorted{$0.name.localizedStandardCompare($1.name) == .orderedAscending}
    }
    func canModify(_ entry:EngineExtensionCatalogEntry)->Bool {
        !isClosed && !busy && entry.mayModify && !entry.blockedByPolicy && catalog?.entries.contains(entry)==true
    }
    func canChangeUserScripts(_ entry:EngineExtensionCatalogEntry)->Bool {
        canModify(entry) && entry.userScriptsAvailable
    }
    func canRevoke(_ permission:EngineExtensionRevocablePermission,from entry:EngineExtensionCatalogEntry)->Bool {
        canModify(entry) && permission.isGranted(in:entry)
    }
    func revoke(_ permission:EngineExtensionRevocablePermission,from entry:EngineExtensionCatalogEntry){
        guard canRevoke(permission,from:entry) else{return}
        clearConfirmation();installationError=nil
        guard canRevoke(permission,from:entry) else{return}
        session?.perform(.revokePermission(entry.id,permission))
    }
    var hasOptionsPageAction:Bool{optionsPageAction != nil}
    func canOpenOptions(_ entry:EngineExtensionCatalogEntry)->Bool {
        !isClosed && !busy && entry.enabled && !entry.blockedByPolicy && hasOptionsPageAction &&
            entry.optionsPageURL != nil && catalog?.entries.contains(entry)==true
    }
    func openOptions(_ entry:EngineExtensionCatalogEntry){
        guard canOpenOptions(entry),let url=entry.optionsPageURL,let optionsPageAction else{return}
        clearConfirmation();installationError=nil
        if !optionsPageAction(url){installationError = .unavailable}
    }
    func canPin(_ entry:EngineExtensionCatalogEntry)->Bool {
        !isClosed && !busy && !entry.blockedByPolicy && catalog?.entries.contains(entry)==true
    }
    @discardableResult func cancelRemoval()->Bool{guard confirmation != nil else{return false};clearConfirmation();return true}
    func refresh(){guard installation==nil else{return};installationError=nil;session?.refresh()}
    var canRefreshAfterReturn:Bool{!isClosed && !busy && confirmation==nil && installation==nil}
    func refreshAfterReturn(){
        guard canRefreshAfterReturn else{return}
        session?.refresh()
    }
    func perform(_ command:EngineExtensionManagementCommand){
        // Destructive and permission actions use their current catalog row routes.
        switch command {
        case .uninstall,.revokePermission:return
        default:guard installation==nil else{return};session?.perform(command)
        }
    }
    func requestRemoval(_ id:String,confirm:Confirm){
        guard let entry=catalog?.entries.first(where:{$0.id==id}),canModify(entry) else{return}
        clearConfirmation()
        let request=Confirmation(),snapshot=catalog;confirmation=request
        let cancel=confirm(entry){[weak self,weak request] accepted in
            guard let self,let request,self.confirmation===request else{return}
            self.confirmation=nil;let cancel=request.cancel;request.cancel=nil;cancel?()
            guard accepted,self.canModify(entry),self.catalog==snapshot else{return}
            self.session?.perform(.uninstall(id))
        }
        if confirmation===request{request.cancel=cancel}else{cancel()}
    }
    private func clearConfirmation(){let old=confirmation;confirmation=nil;let cancel=old?.cancel;old?.cancel=nil;cancel?()}
    private func synchronize(){
        clearConfirmation()
        guard let session else{return}
        catalog=session.catalog;busy=session.busy || installation != nil;error=session.error;isClosed=session.isClosed
        installationStatus = nil
        if isClosed { pendingInstallation = nil; _ = cancelInstallation(); return }
        guard !busy else { return }
        let requested = pendingInstallation
        pendingInstallation = nil
        guard error == nil, let catalog else { return }
        if let focusedInstalledID, !catalog.entries.contains(where: { $0.id == focusedInstalledID }) {
            query = ""
        }
        guard let requested, installationActions?.isCurrent() == true, !isClosed else { return }
        guard let entry = catalog.entries.first(where: { $0.id == requested.id }),
              !requested.originalUBlock || installedOriginalUBlock == entry else {
            installationStatus = .unconfirmed
            return
        }
        focusInstalled(entry)
        installationStatus = NativeExtensionInstallStatus(id: requested.id, catalog: catalog)
    }
    func close(){clearConfirmation();latestInstallationID=nil;_ = cancelInstallation();session?.close()}
    var errorMessage:String? {
        if let error=installationError {
            switch error {
            case .engine(let message):return message
            case .cancelled:return "Extension installation was canceled."
            case .timedOut:return "Installation took too long. Refresh to check whether the extension was installed."
            case .busy:return "An extension action is already in progress."
            default:return "This extension action is unavailable. Try again when the profile is ready."
            }
        }
        guard let error else{return nil}
        switch error {
        case .engine(let message):return message
        case .timedOut:return "The request took too long. Refresh to check the extension’s current state."
        case .cancelled:return "This profile is no longer available."
        case .busy:return "Extensions are busy. Try refreshing in a moment."
        default:return "Extensions couldn’t be loaded. Try refreshing."
        }
    }
}

@MainActor final class BrowserNativeExtensionManagerWindow:NSWindowController,NSWindowDelegate {
    let model:BrowserNativeExtensionManagerModel
    private weak var sourceWindow: NSWindow?
    private let closed:@MainActor()->Void
    private var sourceObservation:(any NSObjectProtocol)?
    private var didClose=false
    private weak var closingSheet:NSWindow?
    private enum Foreground:Equatable {case initial,key,away,pending(UUID)}
    private var foreground:Foreground = .initial
    private final class Weak {weak var value:BrowserNativeExtensionManagerWindow?;init(_ value:BrowserNativeExtensionManagerWindow){self.value=value}}
    private static var registry:[ObjectIdentifier:Weak]=[:]
    static var active:BrowserNativeExtensionManagerWindow? {
        guard let key=NSApp.keyWindow,let value=registry[ObjectIdentifier(key.sheetParent ?? key)]?.value,!value.didClose else{return nil}
        return value
    }
    static func focusInstalled(_ entry: EngineExtensionCatalogEntry, from source: NSWindow, profileID: UUID) {
        // Key-window changes can arrive later. Use the same source and profile
        // that opened the manager, never whichever window happens to be key.
        let matches = registry.values.compactMap(\.value).filter {
            !$0.didClose && $0.sourceWindow === source && $0.model.profileID == profileID
        }
        guard matches.count == 1, let manager = matches.first, let window = manager.window,
              window.delegate === manager, window.attachedSheet == nil else { return }
        manager.model.focusInstalled(entry)
    }
    init(model:BrowserNativeExtensionManagerModel,sourceWindow:NSWindow,closed:@escaping @MainActor()->Void){
        self.model=model;self.closed=closed;self.sourceWindow=sourceWindow
        let window=NSWindow(contentRect:NSRect(x:0,y:0,width:700,height:610),styleMask:[.titled,.closable,.miniaturizable,.resizable],backing:.buffered,defer:false)
        super.init(window:window)
        window.title="Extensions · "+model.profileName+" · Alcove";window.minSize=NSSize(width:560,height:400);window.isReleasedWhenClosed=false
        window.delegate=self;Self.registry[ObjectIdentifier(window)]=Weak(self)
        model.managerWindow = window
        window.contentView = NSHostingView(rootView: NativeExtensionManagerView(
            model: model,
            remove: { [weak self] id in self?.remove(id) },
            load: { [weak window] in if let window { model.loadUnpacked(from: window) } },
            installCRX: { [weak window] in if let window { model.installCRX(from: window) } },
            installOriginalUBlock: { [weak window] in if let window { model.installOriginalUBlock(from: window) } },
            reviewStore: { [weak window] selection in
                if let window { model.reviewSelection(selection, from: window) }
            }
        ))
        sourceObservation=NotificationCenter.default.addObserver(forName:NSWindow.willCloseNotification,object:sourceWindow,queue:.main){[weak self] _ in
            MainActor.assumeIsolated{self?.close()}
        }
        window.center()
    }
    required init?(coder:NSCoder){fatalError("init(coder:) has not been implemented")}
    deinit{if let sourceObservation{NotificationCenter.default.removeObserver(sourceObservation)}}
    func surface(){guard !didClose else{return};window?.makeKeyAndOrderFront(nil)}
    func windowDidBecomeKey(_ notification:Notification){
        guard !didClose,let window,notification.object as? NSWindow === window,window.delegate === self,window.isKeyWindow else{return}
        let returning=foreground == .away
        if foreground == .initial || returning{foreground = .key}
        guard returning,window.attachedSheet==nil,model.canRefreshAfterReturn else{return}
        let ticket=UUID();foreground = .pending(ticket)
        EngineNativeEvents.scheduleAfterDelivery{[weak self,weak window] in
            guard let self,self.foreground == .pending(ticket) else{return}
            self.foreground = .key
            guard !self.didClose,let window,self.window === window,window.delegate === self,
                  window.isKeyWindow,window.attachedSheet==nil else{return}
            self.model.refreshAfterReturn()
        }
    }
    func windowDidResignKey(_ notification:Notification){
        guard !didClose,let window,notification.object as? NSWindow === window,window.delegate === self,
              foreground != .initial else{return}
        foreground = .away
    }
    func windowWillClose(_ notification:Notification){
        guard !didClose else{return};didClose=true;foreground = .initial
        if let sourceObservation{NotificationCenter.default.removeObserver(sourceObservation)};sourceObservation=nil
        if let window{Self.registry.removeValue(forKey:ObjectIdentifier(window))}
        model.close();closed()
    }
    func closeFrontmost(){
        guard let window else{return}
        if let sheet=window.attachedSheet {
            guard closingSheet !== sheet else{return};closingSheet=sheet
            if !model.cancelInstallation() && !model.cancelRemoval(){window.endSheet(sheet,returnCode:.abort)}
        }else{close()}
    }
    func escape(){closeFrontmost()}
    func windowDidEndSheet(_ notification:Notification){closingSheet=nil}
    private func remove(_ id:String){
        guard let window else{return}
        model.requestRemoval(id){[weak window,profileName=model.profileName] entry,answer in
            guard let window,window.attachedSheet==nil else{answer(false);return {}}
            let alert=NSAlert();alert.messageText="Remove “\(entry.name)”?"
            alert.informativeText="This removes the extension and its extension data from \(profileName)."
            alert.addButton(withTitle:"Remove");alert.addButton(withTitle:"Cancel");alert.alertStyle = .warning
            alert.buttons.first?.hasDestructiveAction=true
            alert.beginSheetModal(for:window){answer($0 == .alertFirstButtonReturn)}
            return{[weak window,weak alert] in guard let window,let alert,alert.window.sheetParent === window else{return};window.endSheet(alert.window,returnCode:.abort)}
        }
    }
}

private struct NativeExtensionManagerView:View {
    @ObservedObject var model:BrowserNativeExtensionManagerModel
    let remove:(String)->Void
    let load:()->Void
    let installCRX:()->Void
    let installOriginalUBlock:()->Void
    let reviewStore: (ExtensionDiscoverySelection) -> Void
    private var showOriginalResult: Bool {
        model.section == .discover && model.hasOriginalUBlockInstallationAction &&
            EngineExtensionSuggestion.matchesOriginalUBlock(model.storeInput, category: model.category)
    }
    var body:some View {
        VStack(alignment:.leading,spacing:12){
            HStack{
                VStack(alignment:.leading,spacing:4){Text("Extensions").font(.title2.weight(.semibold));Text(model.profileName).foregroundStyle(.secondary).lineLimit(1)}
                Spacer()
                if model.hasInstallationActions, !model.isClosed {
                    Picker("Extension manager", selection: $model.section) {
                        Text("Installed").tag(BrowserNativeExtensionManagerModel.Section.installed)
                        Text("Discover").tag(BrowserNativeExtensionManagerModel.Section.discover)
                    }
                    .labelsHidden().pickerStyle(.segmented).fixedSize().disabled(model.busy)
                }
                if model.busy{ProgressView().controlSize(.small)}
                Button("Refresh",systemImage:"arrow.clockwise"){model.refresh()}.disabled(model.busy || model.isClosed).keyboardShortcut("r",modifiers:.command)
            }
            if let message=model.errorMessage{Label(message,systemImage:"exclamationmark.triangle").font(.callout).foregroundStyle(.secondary).textSelection(.enabled)}
            else if let status = model.installationStatus {
                Label(status.message, systemImage: status == .enabled ? "checkmark.circle" : "info.circle")
                    .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            }
            if model.isClosed{Label("This profile is no longer available.",systemImage:"person.crop.circle.badge.exclamationmark").frame(maxWidth:.infinity,maxHeight:.infinity)}
            else if model.section == .discover {
                discovery
            } else {
                HStack {
                    TextField("Search installed extensions", text: $model.query).textFieldStyle(.roundedBorder)
                    if !model.query.isEmpty {
                        Button("Show All") { model.query = "" }
                    }
                }
                installed
            }
            if model.hasInstallationActions, !model.isClosed {
                Divider()
                HStack {
                    if model.hasOriginalUBlockInstallationAction && !showOriginalResult {
                        if let installed = model.installedOriginalUBlock {
                            Button("Manage uBlock Origin", systemImage: "slider.horizontal.3") { model.manageOriginalUBlock(installed) }
                                .disabled(model.error != nil)
                        } else {
                            Button("Install uBlock Origin…",systemImage:"shield.lefthalf.filled",action:installOriginalUBlock)
                        }
                    }
                    Button("Releases",systemImage:"arrow.up.right.square"){model.browse(.originalUBlockReleases)}
                        .accessibilityLabel("Original uBlock Origin releases").help("Open original uBlock Origin releases")
                    Spacer(minLength:0)
                    Menu("Add Local", systemImage: "folder.badge.plus") {
                        if model.hasCRXInstallationAction{Button("Install CRX File…",systemImage:"shippingbox",action:installCRX)}
                        Button("Load Unpacked Extension…",systemImage:"folder.badge.plus",action:load)
                    }.fixedSize()
                }.disabled(model.busy)
            }
        }.padding(20).frame(minWidth:520,minHeight:350)
    }

    @ViewBuilder private var discovery: some View {
        let suggestions = EngineExtensionSuggestion.matching(model.storeInput, category: model.category)
        ExtensionDiscoveryControls(storeInput: $model.storeInput, category: $model.category, busy: model.busy,
                                   browse: model.browseStore, originalListing: model.isOriginalUBlockListing)
        if let listing = EngineExtensionSuggestion.directListing(model.storeInput) {
            let installed = model.catalog?.entries.first { $0.id == listing.id }
            ScrollView {
                ExtensionListingCard(listing: listing, installedName: installed?.name, browse: model.browseStore,
                                     review: model.canOfferStoreReview ? { reviewStore(.pasted($0)) } : nil)
                    .disabled(model.busy).padding(3)
                if installed == nil && !model.busy && !model.canOfferStoreReview { storeInstructions }
            }
        } else if suggestions.isEmpty && !showOriginalResult {
            VStack(spacing: 8) {
                Text("No matching suggestions").font(.headline)
                Button("Show All Suggestions") { model.storeInput = ""; model.category = nil }
                    .disabled(model.busy)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            if !model.isOriginalUBlockListing { storeInstructions }
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: 12)], spacing: 12) {
                    if showOriginalResult { originalResult }
                    ForEach(suggestions) { item in
                        ExtensionSuggestionCard(item: item, installed: model.installedSuggestion(item) != nil, busy: model.busy,
                                                review: model.canOfferStoreReview ? { reviewStore(.suggestion(item.listing)) } : nil) {
                            model.openSuggestion(item)
                        }
                    }
                }.padding(3)
            }
        }
    }

    private var storeInstructions: some View {
        Text(model.canOfferStoreReview
             ? "Add to Alcove downloads the extension for permission review. Compatibility varies by extension."
             : "Choose View in Alcove on a store listing to review permissions or manage an installed extension. Compatibility varies by extension.")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    // The original is a reviewed release from the project's own repository.
    // Keep the installer separate from both store navigation and CRX import.
    private var originalResult: some View {
        let installed = model.installedOriginalUBlock
        return Button {
            if let installed { model.manageOriginalUBlock(installed) }
            else { installOriginalUBlock() }
        } label: {
            ExtensionDiscoveryLabel(name: "uBlock Origin", symbol: "shield.lefthalf.filled", tint: .teal,
                        summary: "Original release by gorhill. Updates are manual.",
                        detail: installed == nil ? EngineOriginalUBlockRelease.version : "Installed",
                        action: installed == nil ? "Download & Review…" : "Manage",
                        icon: installed == nil ? "arrow.down.circle" : "slider.horizontal.3")
                .background(.teal.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain).disabled(model.busy || (installed != nil && model.error != nil))
        .accessibilityIdentifier("AlcoveOriginalUBlockResult")
        .help(installed == nil ? "Download the original release from GitHub and review its permissions before installing" :
              "Show original uBlock Origin in Installed")
    }

    @ViewBuilder private var installed: some View {
            if model.filteredEntries.isEmpty {
                VStack(spacing:10){Image(systemName:"puzzlepiece.extension").font(.system(size:32)).foregroundStyle(.secondary);Text(model.busy ? "Loading extensions…" : (model.catalog == nil ? "Extensions unavailable" : (model.catalog?.entries.isEmpty==true ? "No extensions installed" : "No matching extensions"))).font(.headline)}.frame(maxWidth:.infinity,maxHeight:.infinity)
            } else {
                ScrollView{
                    LazyVStack(spacing:12){ForEach(model.filteredEntries,id:\.id){entry in
                        VStack(alignment:.leading,spacing:12){
                            HStack(alignment:.top){
                                Image(systemName:"puzzlepiece.extension.fill").font(.title2).foregroundStyle(.secondary).frame(width:30)
                                VStack(alignment:.leading,spacing:4){Text(entry.name).font(.headline);Text(entry.version).font(.caption).foregroundStyle(.secondary);if !entry.description.isEmpty{Text(entry.description).font(.callout).foregroundStyle(.secondary).lineLimit(3)} }
                                Spacer(minLength:12)
                                Toggle("Enabled",isOn:Binding(get:{entry.enabled},set:{model.perform(.setEnabled(entry.id,$0))})).toggleStyle(.switch).disabled(!model.canModify(entry))
                            }
                            HStack{
                                Toggle("Pinned",isOn:Binding(get:{entry.pinned},set:{model.perform(.setPinned(entry.id,$0))})).toggleStyle(.checkbox).disabled(!model.canPin(entry))
                                Spacer()
                                if model.hasOptionsPageAction,entry.optionsPageURL != nil {
                                    NativeExtensionActionButton(title:"Options…",label:"Extension options",identifier:"AlcoveExtensionOptions-"+entry.id,
                                        enabled:model.canOpenOptions(entry),request:{model.openOptions(entry)}).fixedSize()
                                }
                                Button("Reload"){model.perform(.reload(entry.id))}.disabled(!model.canModify(entry))
                                Button("Remove…",role:.destructive){remove(entry.id)}.disabled(!model.canModify(entry))
                            }
                            if entry.userScriptsAvailable {
                                VStack(alignment:.leading,spacing:4){
                                    NativeExtensionUserScriptsCheckbox(extensionID:entry.id,allowed:entry.userScripts,
                                        enabled:model.canChangeUserScripts(entry),request:{model.perform(.setUserScripts(entry.id,$0))})
                                        .fixedSize(horizontal:false,vertical:true)
                                    Text("Let this extension run scripts you add to it.").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            if entry.fileAccess {permissionControl(.fileAccess,entry:entry,title:"Remove file URL access")}
                            if entry.incognito {permissionControl(.privateAccess,entry:entry,title:"Remove private access")}
                            if !entry.mayModify || entry.blockedByPolicy{Label("Managed by policy",systemImage:"building.2").font(.caption).foregroundStyle(.secondary)}
                            DisclosureGroup("Details"){
                                VStack(alignment:.leading,spacing:6){
                                    Text(entry.id).font(.system(.caption,design:.monospaced)).textSelection(.enabled)
                                    Text(entry.fileAccess ? "File URL access is on." : "File URL access is off.")
                                    Text(entry.incognito ? "Private access is on for this profile." : "Private access is off for this profile.")
                                    if !entry.userScriptsAvailable{Text("User scripts are unavailable for this extension.").foregroundStyle(.secondary)}
                                    if !entry.permissions.isEmpty{Text("Permissions: "+entry.permissions.joined(separator:", ")).textSelection(.enabled)}
                                    if !entry.sites.isEmpty{Text("Sites: "+entry.sites.joined(separator:", ")).textSelection(.enabled)}
                                    ForEach(Array(entry.errors.enumerated()),id:\.offset){_,error in Label(error,systemImage:"exclamationmark.triangle").textSelection(.enabled)}
                                }.font(.caption).frame(maxWidth:.infinity,alignment:.leading).padding(.top,6)
                            }
                        }.padding(16).background(.quaternary.opacity(0.35),in:RoundedRectangle(cornerRadius:12))
                    }}
                }
            }
    }

    private func permissionControl(_ permission:EngineExtensionRevocablePermission,entry:EngineExtensionCatalogEntry,title:String)->some View {
        let enabled=model.canRevoke(permission,from:entry)
        return NativeExtensionActionButton(title:title,label:title,identifier:"AlcoveExtensionRevoke-"+permission.rawValue+"-"+entry.id,
            enabled:enabled,request:{model.revoke(permission,from:entry)}).disabled(!enabled).fixedSize()
    }
}

/// A native action bound to the current catalog row and original profile route.
private struct NativeExtensionActionButton:NSViewRepresentable {
    let title:String,label:String,identifier:String,enabled:Bool
    let request:()->Void

    final class Button:NSButton {
        override func accessibilityPerformPress()->Bool {
            guard isEnabled,window != nil,let action,let target else{return false}
            return sendAction(action,to:target)
        }
    }
    @MainActor final class Coordinator:NSObject {
        var enabled=false
        var request:()->Void
        init(request:@escaping ()->Void){self.request=request}
        @objc func open(_ button:NSButton){guard enabled,button.isEnabled else{return};request()}
    }
    func makeCoordinator()->Coordinator{Coordinator(request:request)}
    func makeNSView(context:Context)->Button {
        let button=Button(frame:.zero)
        button.title=title;button.setButtonType(.momentaryPushIn)
        button.target=context.coordinator;button.action=#selector(Coordinator.open(_:))
        button.bezelStyle = .rounded;button.controlSize = .small
        button.isEnabled=false;button.setAccessibilityEnabled(false)
        button.setAccessibilityElement(true);button.setAccessibilityRole(.button)
        return button
    }
    func updateNSView(_ button:Button,context:Context){
        let enabled=enabled && context.environment.isEnabled
        button.title=title;button.setAccessibilityLabel(label)
        button.identifier=NSUserInterfaceItemIdentifier(identifier);button.setAccessibilityIdentifier(identifier)
        button.isEnabled=enabled;button.setAccessibilityEnabled(enabled)
        context.coordinator.enabled=enabled;context.coordinator.request=request
    }
}

/// Keep this permission control's native identity, label and action explicit.
/// The registry remains authoritative while its asynchronous mutation runs.
private struct NativeExtensionUserScriptsCheckbox:NSViewRepresentable {
    let extensionID:String,allowed:Bool,enabled:Bool
    let request:(Bool)->Void
    @MainActor final class Coordinator:NSObject {
        var allowed=false,enabled=false
        var request:(Bool)->Void
        init(request:@escaping (Bool)->Void){self.request=request}
        @objc func changed(_ button:NSButton){
            let requested=button.state == .on
            button.state=allowed ? .on:.off
            guard enabled else{return}
            request(requested)
        }
    }
    func makeCoordinator()->Coordinator{Coordinator(request:request)}
    func makeNSView(context:Context)->NSButton {
        let button=NSButton(checkboxWithTitle:"Allow user scripts",target:context.coordinator,action:#selector(Coordinator.changed(_:)))
        button.setAccessibilityElement(true)
        button.setAccessibilityRole(.checkBox)
        button.setAccessibilityLabel("Allow user scripts")
        return button
    }
    func updateNSView(_ button:NSButton,context:Context){
        let identifier="AlcoveExtensionUserScripts-"+extensionID
        button.identifier=NSUserInterfaceItemIdentifier(identifier)
        button.setAccessibilityIdentifier(identifier)
        button.state=allowed ? .on:.off
        button.isEnabled=enabled
        context.coordinator.allowed=allowed;context.coordinator.enabled=enabled
        context.coordinator.request=request
    }
}
