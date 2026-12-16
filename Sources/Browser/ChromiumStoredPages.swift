#if canImport(ArdiaCore)
import AppKit
import ArdiaCore
import BrowserCore

struct ChromiumPermissionPageTicket {
    let binding: StoredPageBinding
    let recordID: ObjectIdentifier
    let documentEpoch: UInt64
}

/// One source per logical tab model; ordinary windows share it, independent
/// private models do not. Native windows/pages remain owned by the runtime.
@MainActor final class ChromiumStoredPages: BrowserPageSource {
    typealias Application = ChromiumApplicationRuntime.Application
    typealias Table = EngineStoredPages<ChromiumProfileProvider,ChromiumWindowSurface>
    typealias Session = Application.Session
    let engine = BrowserPageEngine.chromium
    let isPrivate: Bool
    private(set) var presentationVersion: UInt64 = 0
    private weak var application: Application?
    private let table: Table
    private let records = EngineStoredPageRecords<Observation>(binding: { $0.binding })
    private var observers: [UUID:@MainActor (StoredPageBinding,BrowserPageFields) -> Void] = [:]
    private var pending: [UUID:(StoredPageBinding,BrowserPageFields)] = [:]
    private var deliveringHistoryVisit: (StoredPageBinding,BrowserPageHistoryVisit)?
    private var scheduled = false
    private var invalidated = false
    private var lifetimeObservation: UUID?
    private var presentationScheduled = false
    private struct Retirement {
        let id: UUID
        let binding: StoredPageBinding
        let page: ArdiaCoreTab
        let owner: Session
        let profile: ArdiaCoreProfile
        let transaction: PageRetirement
    }
    private let retirements = EngineStoredPageRecords<Retirement>(binding: { $0.binding })
    private var preparations: Set<UUID> = []
    private var moves: Set<UUID> = []
    @MainActor private final class PendingMove {
        let binding: StoredPageBinding
        weak var page: ArdiaCoreTab?
        weak var owner: Session?
        init(_ binding:StoredPageBinding,page:ArdiaCoreTab,owner:Session) {
            self.binding = binding; self.page = page; self.owner = owner
        }
    }
    private var pendingMoves: [UUID:PendingMove] = [:]
    private var recoveryScheduled = false

    @MainActor private final class Observation: NSObject, @preconcurrency ArdiaCoreTabDelegate {
        weak var source: ChromiumStoredPages?
        weak var page: ArdiaCoreTab?
        var binding: StoredPageBinding
        var documentEpoch: UInt64 = 0
        let initialNavigation: ChromiumInitialNavigation
        var backend: ChromiumPageBackend
        init(source:ChromiumStoredPages,page:ArdiaCoreTab,binding:StoredPageBinding,backend:ChromiumPageBackend,origin:ChromiumInitialNavigation.Origin) {
            self.source = source; self.page = page; self.binding = binding; self.backend = backend
            self.initialNavigation = ChromiumInitialNavigation(origin:origin)
            super.init()
        }
        private func emit(_ tab:ArdiaCoreTab,_ fields:BrowserPageFields) {
            guard tab === page else { return }
            EngineNativeEvents.perform { source?.changed(binding,fields:fields) }
        }
        func tabDidChangeTitle(_ tab:ArdiaCoreTab) { emit(tab,[.title,.state]) }
        func tabDidChangeURL(_ tab:ArdiaCoreTab) { emit(tab,[.address,.state]) }
        func tabDidChangeLoading(_ tab:ArdiaCoreTab) { emit(tab,.state) }
        func tabDidChangeProgress(_ tab:ArdiaCoreTab) { emit(tab,.state) }
        func tabDidChangeFavicon(_ tab:ArdiaCoreTab) { emit(tab,[.favicon,.state]) }
        func tabDidChangeNavigationState(_ tab:ArdiaCoreTab) { emit(tab,.state) }
        func tabDidChangeAudio(_ tab:ArdiaCoreTab) {
            guard tab === page else { return }
            let original = binding, originalBackend = backend
            EngineNativeEvents.perform {
                originalBackend.markTabAudioChanged()
                EngineNativeEvents.scheduleAfterDelivery { [weak self, weak originalBackend] in
                    guard let self, let originalBackend, self.binding == original,
                          self.backend === originalBackend else { return }
                    self.source?.changed(original,fields:.state)
                }
            }
        }
        func tabDidChangeSecurity(_ tab:ArdiaCoreTab) { emit(tab,.state) }
        func tab(_ tab: ArdiaCoreTab, didFindMatches count: Int32, active: Int32, final: Bool) {
            guard tab === page else { return }
            EngineNativeEvents.perform {
                if let delivery = backend.captureFindResult(count: Int(count), active: Int(active), final: final) {
                    EngineNativeEvents.scheduleAfterDelivery(delivery)
                }
            }
        }
        func tabDidCommitDocument(_ tab:ArdiaCoreTab) {
            guard tab === page else { return }; documentEpoch &+= 1
            EngineNativeEvents.perform {
                source?.queueHistoryVisit(self)
                backend.invalidateFindDocument(clearHighlights: true)
                source?.presentationChanged(); emit(tab,[.title,.address,.state]); source?.refreshRetirements()
            }
        }
        func tabWillClose(_ tab:ArdiaCoreTab) {
            guard tab === page else { return }; documentEpoch &+= 1
            EngineNativeEvents.perform { backend.invalidateFindDocument(); source?.presentationChanged(); emit(tab,.state); source?.refreshRetirements() }
        }
    }
    init(application:Application,isPrivate:Bool) {
        self.application = application; self.isPrivate = isPrivate
        table = Table(application:application,isPrivate:isPrivate)
        lifetimeObservation = application.observe { [weak self] in self?.presentationChanged(); self?.refreshRetirements(); self?.scheduleMoveRecovery() }
    }
    deinit {
        let application = application, token = lifetimeObservation
        if let token { Task { @MainActor in application?.removeObserver(token) } }
    }
    /// Cache-only: capture the requesting page generation on the actual callback
    /// stack before a queued commit, adoption or replacement can change it.
    func permissionTicket(for page:ArdiaCoreTab,ownerID:UUID) -> ChromiumPermissionPageTicket? {
        guard !invalidated, application?.engineIsReady == true,
              let record = records.values.first(where: { $0.page === page }),
              record.binding.context.ownerID == ownerID,
              !preparations.contains(record.binding.tabID), !moves.contains(record.binding.tabID),
              pendingMoves[record.binding.tabID] == nil, retirements[record.binding.tabID] == nil else { return nil }
        return ChromiumPermissionPageTicket(binding:record.binding,recordID:ObjectIdentifier(record),documentEpoch:record.documentEpoch)
    }
    /// Cache-only identity capture for native toolbar/programmatic actions.
    func cachedExtensionPage(tabID:UUID,ownerID:UUID)->ArdiaCoreTab? {
        guard let page=records[tabID]?.page,permissionTicket(for:page,ownerID:ownerID) != nil else{return nil}
        return page
    }
    /// Final cache fence: never query engine getters after this identity check.
    func permissionTicketIsCurrent(_ ticket:ChromiumPermissionPageTicket,page:ArdiaCoreTab) -> Bool {
        guard !invalidated, application?.engineIsReady == true,
              let record = records[ticket.binding.tabID], record.page === page, record.binding == ticket.binding,
              ObjectIdentifier(record) == ticket.recordID, record.documentEpoch == ticket.documentEpoch,
              !preparations.contains(ticket.binding.tabID), !moves.contains(ticket.binding.tabID),
              pendingMoves[ticket.binding.tabID] == nil, retirements[ticket.binding.tabID] == nil else { return false }
        return true
    }
    func permissionPage(_ ticket:ChromiumPermissionPageTicket) -> ArdiaCoreTab? {
        guard !EngineNativeEvents.isDelivering, let page = records[ticket.binding.tabID]?.page,
              permissionTicketIsCurrent(ticket,page:page),
              let resolved = table.resolve(tabID:ticket.binding.tabID), resolved.binding == ticket.binding,
              resolved.page === page, resolved.owner.phase == .open, !page.closed,
              permissionTicketIsCurrent(ticket,page:page), table.page(for:ticket.binding) === page,
              permissionTicketIsCurrent(ticket,page:page) else { return nil }
        return page
    }
    func hasOwner(_ ownerID:UUID) -> Bool {
        guard !invalidated, application?.engineIsReady == true else { return false }
        return application?.windows.contains { $0.pageBackendOwnerID == ownerID && $0.isPrivate == isPrivate && ($0.phase == .open || $0.phase == .closing) } == true
    }
    private func hasPresentationOwner(_ ownerID:UUID) -> Bool {
        guard !invalidated, application?.engineIsAlive == true else { return false }
        return application?.windows.contains { $0.pageBackendOwnerID == ownerID && $0.isPrivate == isPrivate && ($0.phase == .open || $0.phase == .closing) } == true
    }
    func pageLocation(tabID: UUID, profileID: UUID) -> BrowserPageLocation {
        guard !invalidated, application?.engineIsAlive == true,
              !moves.contains(tabID), pendingMoves[tabID] == nil,
              !preparations.contains(tabID), retirements[tabID] == nil else { return .unavailable }
        guard let record = records[tabID] else { return .unprepared }
        guard record.page != nil, record.binding.context.profileID == profileID else { return .unavailable }
        return .prepared(record.binding)
    }
    func documentGeneration(for binding: StoredPageBinding) -> UInt64? {
        guard !invalidated, let record = records[binding.tabID], record.binding == binding else { return nil }
        return record.documentEpoch
    }
    private func transferScope(_ binding:StoredPageBinding,to ownerID:UUID) -> (ArdiaCoreTab,Session)? {
        guard !invalidated,!isPrivate,!EngineNativeEvents.isDelivering,application?.engineIsReady == true,
              !moves.contains(binding.tabID),pendingMoves[binding.tabID] == nil,
              !preparations.contains(binding.tabID),retirements[binding.tabID] == nil,
              records[binding.tabID]?.binding == binding,
              let resolved = table.resolve(tabID:binding.tabID),resolved.binding == binding,
              records[binding.tabID]?.page === resolved.page,
              let destination = application?.windows.first(where: { $0.pageBackendOwnerID == ownerID && !$0.isPrivate }),
              destination.phase == .open,resolved.owner.phase == .open else { return nil }
        let view = resolved.page.view, window = resolved.owner.surface.nativeWindow
        guard BrowserPageHandoff.permits(view,binding:binding,from:window,engineParent:resolved.owner.surface.owner.hostView),
              !invalidated,application?.engineIsReady == true,records[binding.tabID]?.binding == binding,
              table.page(for:binding) === resolved.page else { return nil }
        return (resolved.page,destination)
    }
    func canTransferPage(_ binding:StoredPageBinding,to ownerID:UUID) -> Bool {
        guard let (_,destination) = transferScope(binding,to:ownerID),table.canTransfer(binding,to:destination) else { return false }
        return transferScope(binding,to:ownerID)?.1 === destination
    }
    func transferPage(_ binding:StoredPageBinding,to ownerID:UUID) throws -> StoredPageBinding {
        guard let (page,destination) = transferScope(binding,to:ownerID) else { throw StoredPageError.unavailable }
        moves.insert(binding.tabID); defer { moves.remove(binding.tabID) }
        let moved = try table.transfer(binding,to:destination)
        guard !invalidated,application?.engineIsAlive == true,destination.phase == .open else { throw StoredPageError.unavailable }
        let pendingMove = PendingMove(moved,page:page,owner:destination)
        pendingMoves[binding.tabID] = pendingMove
        // A temporary authority loss after native mutation retains identity
        // only. Preparation stays blocked until the exact page is rebound.
        recoverMove(pendingMove)
        presentationChanged(binding:moved)
        return moved
    }
    private func scheduleMoveRecovery() {
        guard !invalidated,!pendingMoves.isEmpty,!recoveryScheduled else { return }
        recoveryScheduled = true
        EngineNativeEvents.scheduleAfterDelivery { [weak self] in
            guard let self else { return }; self.recoveryScheduled = false
            for pendingMove in Array(self.pendingMoves.values) { self.recoverMove(pendingMove) }
        }
    }
    private func recoverMove(_ move:PendingMove) {
        let tabID = move.binding.tabID
        guard !invalidated,pendingMoves[tabID] === move,application?.engineIsReady == true,
              !EngineNativeEvents.isDelivering,let page = move.page,let owner = move.owner,
              owner.phase == .open,application?.windows.contains(where: { $0 === owner }) == true,
              let resolved = table.resolve(tabID:tabID),resolved.binding == move.binding,
              resolved.owner === owner,resolved.page === page else { return }
        do {
            let rebound = try bind(tabID:tabID,page:page,in:ChromiumWindowRuntime(owner))
            guard !invalidated,pendingMoves[tabID] === move,rebound == move.binding,isCurrent(rebound) else { return }
            pendingMoves.removeValue(forKey:tabID)
            presentationChanged(binding:rebound)
        } catch { /* Keep only the weak identity until the next authority change. */ }
    }
    @discardableResult func bind(tabID:UUID,page:ArdiaCoreTab,in window:ChromiumWindowRuntime,
                                origin:ChromiumInitialNavigation.Origin = .existingPage) throws -> StoredPageBinding {
        guard hasOwner(window.session.pageBackendOwnerID), let context = window.session.context(for:page),
              let profile = page.profile,
              let backend = ChromiumPageBackend(tab:page,profile:profile,owner:window.session.surface.owner,
                                                 authority:window.session,profileID:context.profileID) else { throw StoredPageError.unavailable }
        let existing = page.delegate
        let observation = existing as? Observation
        guard existing == nil || (observation?.source === self && observation?.page === page) else { throw StoredPageError.busy }
        let binding = try table.bind(tabID:tabID,page:page,in:window.session)
        if let old = records[tabID], old !== observation { retire(old) }
        // An adopted page owns its existing navigation. Only a blank created by
        // preparePage needs restoration, even when that blank already committed.
        let record = observation ?? Observation(source:self,page:page,binding:binding,backend:backend,
            origin:origin)
        if observation != nil { record.backend.invalidateFindDocument() }
        record.binding = binding; record.backend = backend; records[tabID] = record; page.delegate = record
        backend.tabAudioAuthorityVersion = { [weak self, weak record, weak backend, weak page] in
            guard let self, let record, let backend, let page, let application = self.application,
                  !self.invalidated, application.engineIsReady,
                  self.records[tabID] === record, record.binding == binding, record.backend === backend, record.page === page,
                  !self.preparations.contains(tabID), !self.moves.contains(tabID), self.pendingMoves[tabID] == nil,
                  self.retirements[tabID] == nil,
                  application.windows.contains(where: { $0.pageBackendOwnerID == binding.context.ownerID && $0.phase == .open }) else { return nil }
            // App/session notifications, close/commit, moves and rebinding all
            // advance this source stamp before a native command can continue.
            return self.presentationVersion
        }
        presentationChanged(binding:binding)
        var fields: BrowserPageFields = [.state,.presentation]
        if !page.committedInitial { fields.formUnion([.title,.address,.favicon]) }
        changed(binding,fields:fields)
        return binding
    }
    func knownTabID(for page:ArdiaCoreTab) -> UUID? { table.knownTabID(for:page) }
    /// Keep identity available after native removal without querying membership.
    func cachedNativeTabBinding(for page: ArdiaCoreTab, ownerID: UUID) -> StoredPageBinding? {
        guard !invalidated, let id = table.knownTabID(for: page), let record = records[id],
              record.page === page, record.binding.context.ownerID == ownerID,
              !preparations.contains(id), !moves.contains(id), pendingMoves[id] == nil,
              retirements[id] == nil else { return nil }
        return record.binding
    }
    func hasCachedNativeTab(_ tabID: UUID) -> Bool { records[tabID] != nil }
    func preparePage(tabID:UUID,profileID:UUID,ownerID:UUID) throws -> StoredPageBinding {
        try preparePage(tabID: tabID, profileID: profileID, ownerID: ownerID, origin: .hostPlaceholder)
    }
    func prepareBlankPage(tabID: UUID, profileID: UUID, ownerID: UUID) throws -> StoredPageBinding {
        // A restored blank already has its intended page. Its next native
        // navigation must never be replayed as placeholder restoration.
        try preparePage(tabID: tabID, profileID: profileID, ownerID: ownerID, origin: .existingPage)
    }
    private func preparePage(tabID: UUID, profileID: UUID, ownerID: UUID,
                             origin: ChromiumInitialNavigation.Origin) throws -> StoredPageBinding {
        guard !invalidated,!EngineNativeEvents.isDelivering,application?.engineIsReady == true,
              let owner = application?.windows.first(where: { $0.pageBackendOwnerID == ownerID && $0.isPrivate == isPrivate }),
              owner.phase == .open,owner.surface.isAvailable,retirements[tabID] == nil,
              !preparations.contains(tabID),!moves.contains(tabID),pendingMoves[tabID] == nil else { throw StoredPageError.unavailable }
        if let record = records[tabID] {
            guard let current = table.resolve(tabID:tabID),current.owner === owner,current.binding == record.binding,
                  current.page === record.page,current.binding.context.profileID == profileID else { throw StoredPageError.busy }
            return current.binding
        }
        // The session already owns the exact profile/storage binding, including
        // a private window's parent. Never derive that storage key here.
        preparations.insert(tabID); defer { preparations.remove(tabID) }
        guard let page = owner.createBlank(profileID:profileID,foreground:false) else { throw StoredPageError.unavailable }
        do { return try bind(tabID:tabID,page:page,in:ChromiumWindowRuntime(owner),origin:origin) }
        catch {
            if !invalidated,application?.engineIsReady == true,owner.phase == .open,
               table.knownTabID(for:page) == nil,owner.context(for:page)?.profileID == profileID {
                owner.surface.close(page)
            }
            throw error
        }
    }
    func selectPage(_ binding:StoredPageBinding) -> Bool {
        guard !invalidated,application?.engineIsReady == true,retirements[binding.tabID] == nil,
              !moves.contains(binding.tabID),pendingMoves[binding.tabID] == nil,
              let page = table.page(for:binding),let owner = table.owner(for:binding),owner.phase == .open,
              records[binding.tabID]?.binding == binding,records[binding.tabID]?.page === page else { return false }
        if owner.activePage === page { return isCurrent(binding) }
        return owner.select(page) && !invalidated && table.binding(for:binding.tabID) == binding
    }
    func loadPageURL(_ binding:StoredPageBinding,url:URL,userInitiated:Bool,onlyIfInitial:Bool,
                     validating:@MainActor () -> Bool) -> Bool {
        guard BrowserNativeURLPolicy.permits(url) else { return false }
        return loadBoundPageURL(binding,url:url,userInitiated:userInitiated,onlyIfInitial:onlyIfInitial,validating:validating)
    }
    func restoreChromiumProfileControl(_ binding: StoredPageBinding, destination: ChromiumProfileControlRestore,
                                       validating: @MainActor () -> Bool) -> Bool {
        guard !isPrivate, !binding.context.isPrivate else { return false }
        return loadBoundPageURL(binding, url: destination.url, userInitiated: false, onlyIfInitial: true, validating: validating)
    }
    func loadUserSelectedLocalFile(_ binding:StoredPageBinding,url:URL,userInitiated:Bool,
                                  validating:@MainActor () -> Bool) -> Bool {
        guard userInitiated,BrowserLocalFileURLPolicy.permits(url) else { return false }
        return loadBoundPageURL(binding,url:url,userInitiated:true,onlyIfInitial:false,validating:validating)
    }
    private func loadBoundPageURL(_ binding:StoredPageBinding,url:URL,userInitiated:Bool,onlyIfInitial:Bool,
                                  validating:@MainActor () -> Bool) -> Bool {
        guard !EngineNativeEvents.isDelivering,let application,
              !invalidated,application.engineIsReady,let record = records[binding.tabID],record.binding == binding,
              !preparations.contains(binding.tabID),!moves.contains(binding.tabID),pendingMoves[binding.tabID] == nil,
              retirements[binding.tabID] == nil else { return false }
        let authority = application.authorityVersion
        guard let resolved = table.resolve(tabID:binding.tabID),resolved.binding == binding,resolved.page === record.page,
              resolved.owner.phase == .open,!resolved.page.closed,
              table.page(for:binding) === resolved.page,
              !invalidated,application.engineIsReady,application.authorityVersion == authority,
              records[binding.tabID] === record,record.binding == binding,
              !preparations.contains(binding.tabID),!moves.contains(binding.tabID),pendingMoves[binding.tabID] == nil,
              retirements[binding.tabID] == nil else { return false }
        // No native ownership getter follows the caller's final model fence.
        // Mark before entering the SDK so callbacks cannot reload a restored URL.
        return record.initialNavigation.load(onlyIfInitial:onlyIfInitial,validating:validating) {
            resolved.page.loadURL(url.absoluteString,userInitiated:userInitiated)
        }
    }
    private func retirementAuthority(_ id:UUID,binding:StoredPageBinding,epoch:UInt64) -> Bool {
        !invalidated && application?.engineIsReady == true && application?.authorityVersion == epoch &&
        retirements[binding.tabID]?.id == id && records[binding.tabID]?.binding == binding &&
        records[binding.tabID]?.page === retirements[binding.tabID]?.page
    }
    func retirePage(tabID:UUID,profileID:UUID,ownerID:UUID,
                    completion:@escaping @MainActor (PageRetirementResult) -> Void) -> Bool {
        guard !invalidated,let application,application.engineIsReady,retirements[tabID] == nil,!preparations.contains(tabID),
              !moves.contains(tabID),pendingMoves[tabID] == nil,
              let owner = application.windows.first(where: { $0.pageBackendOwnerID == ownerID && $0.isPrivate == isPrivate }),
              owner.phase == .open,owner.surface.isAvailable else { return false }
        guard let record = records[tabID] else { completion(.closed); return true }
        let binding = record.binding
        guard binding.context.ownerID == ownerID,binding.context.profileID == profileID,
              let page = record.page,table.page(for:binding) === page,let profile = page.profile else { return false }
        let epoch = application.authorityVersion, document = page.committedDocumentCount, id = UUID()
        guard !invalidated,application.engineIsReady,table.binding(for:tabID) == binding,owner.phase == .open else { return false }
        let transaction = PageRetirement(authority: { [weak self] in
            self?.retirementAuthority(id,binding:binding,epoch:epoch) == true
        }, current: { [weak self,weak page,weak owner,weak profile] in
            guard let self,let page,let owner,let profile,self.retirementAuthority(id,binding:binding,epoch:epoch),
                  owner.phase == .open,!profile.destroyed,
                  self.retirementAuthority(id,binding:binding,epoch:epoch),page.profile === profile,
                  self.retirementAuthority(id,binding:binding,epoch:epoch),
                  owner.surface.pages(for:profile).contains(where: { $0 === page }),
                  self.retirementAuthority(id,binding:binding,epoch:epoch),page.committedDocumentCount == document else { return false }
            // A closing-after-unload page loses ordinary table authority before
            // it leaves the native tab strip. Its exact membership is checked.
            return self.retirementAuthority(id,binding:binding,epoch:epoch) && owner.phase == .open
        }, removed: { [weak self,weak page,weak owner,weak profile] in
            guard let self,let page,let owner,let profile,self.retirementAuthority(id,binding:binding,epoch:epoch) else { return false }
            if owner.phase == .closed { return true }
            guard owner.surface.isAvailable,!profile.destroyed,self.retirementAuthority(id,binding:binding,epoch:epoch),
                  page.closed,self.retirementAuthority(id,binding:binding,epoch:epoch) else { return false }
            if owner.phase == .closed { return true }
            guard owner.surface.isAvailable else { return false }
            let absent = !owner.surface.pages(for:profile).contains(where: { $0 === page })
            return self.retirementAuthority(id,binding:binding,epoch:epoch) &&
                (owner.phase == .closed || (owner.surface.isAvailable && absent))
        }, ask: { [weak self,weak page] answer in
            guard let self,let page,self.retirementAuthority(id,binding:binding,epoch:epoch) else { answer(false); return }
            page.ask(beforeLeaving: { leave in MainActor.assumeIsolated { EngineNativeEvents.perform { answer(leave) } } })
        }, close: { [weak self,weak page] in
            guard let self,let page,self.retirementAuthority(id,binding:binding,epoch:epoch) else { return }
            page.closeNow()
        }, completion: { [weak self] result in
            // Invalidation revokes and drops requests immediately; publication
            // may be deferred until the engine notification stack has returned.
            guard let self,self.retirements[tabID]?.id == id else { completion(.unavailable); return }
            self.retirements.removeValue(forKey:tabID)
            if result == .closed { _ = self.unbind(binding) }
            completion(result)
        })
        retirements[tabID] = Retirement(id:id,binding:binding,page:page,owner:owner,profile:profile,transaction:transaction)
        transaction.start(); return true
    }
    private func refreshRetirements() {
        for request in Array(retirements.values) { request.transaction.refresh() }
    }
    @discardableResult func unbind(_ binding:StoredPageBinding) -> Bool {
        guard table.unbind(binding) else { return false }
        presentationChanged(binding:binding)
        if let record = records.removeValue(forKey:binding.tabID) { retire(record) }
        pending.removeValue(forKey:binding.tabID); pendingMoves.removeValue(forKey:binding.tabID); return true
    }
    func isCurrent(_ binding:StoredPageBinding) -> Bool {
        !invalidated && table.binding(for:binding.tabID) == binding && records[binding.tabID]?.binding == binding
    }
    func isPresentable(_ binding:StoredPageBinding) -> Bool {
        !invalidated && table.presentationBinding(for:binding.tabID) == binding && records[binding.tabID]?.binding == binding
    }
    func presentation(tabID:UUID,profileID:UUID,ownerID:UUID) -> BrowserBoundPagePresentation? {
        let version = presentationVersion
        guard hasPresentationOwner(ownerID), let resolved = table.resolvePresentation(tabID:tabID), let record = records[tabID],
              record.binding == resolved.binding, resolved.binding.context.profileID == profileID,
              resolved.binding.context.ownerID == ownerID, record.page === resolved.page,
              let view = record.backend.nativeView, presentationVersion == version, hasPresentationOwner(ownerID) else { return nil }
        let parent = resolved.owner.surface.owner.hostView
        let tools=developerToolsPresentation(record:record,page:resolved.page,parent:parent)
        guard presentationVersion == version, isPresentable(resolved.binding), hasPresentationOwner(ownerID), presentationVersion == version else { return nil }
        return BrowserBoundPagePresentation(binding:resolved.binding,view:view,window:resolved.owner.surface.nativeWindow,initialParent:parent,developerTools:tools)
    }
    /// Called on the native notification stack; reads only host-owned records.
    func developerToolsChanged(for page:ArdiaCoreTab) {
        guard !invalidated,let record=records.values.first(where:{$0.page === page}) else{return}
        presentationChanged(binding:record.binding)
    }
    private func developerToolsPresentation(record:Observation,page:ArdiaCoreTab,parent:NSView)->BrowserNativeDeveloperToolsPresentation? {
        let binding=record.binding
        func model()->Bool {
            !invalidated && records[binding.tabID] === record && record.binding==binding && record.page === page &&
            pageLocation(tabID:binding.tabID,profileID:binding.context.profileID) == .prepared(binding)
        }
        guard !EngineNativeEvents.isDelivering,model(),let tools=page.devToolsView,model() else{return nil}
        return BrowserNativeDeveloperToolsPresentation(view:tools,initialParent:parent,layout:{[weak self,weak record,weak page,weak tools] size in
            guard let self,let record,let page,let tools,!EngineNativeEvents.isDelivering,
                  !self.invalidated,self.records[binding.tabID] === record,record.binding==binding,record.page === page,
                  self.isPresentable(binding),page.devToolsView === tools,
                  !self.invalidated,self.records[binding.tabID] === record,record.binding==binding else{return nil}
            var pageFrame=NSRect.zero,toolsFrame=NSRect.zero
            page.devToolsLayout(for:size,devTools:&toolsFrame,page:&pageFrame)
            guard page.devToolsView === tools,self.isPresentable(binding),
                  !self.invalidated,self.records[binding.tabID] === record,record.binding==binding,record.page === page,
                  self.pageLocation(tabID:binding.tabID,profileID:binding.context.profileID) == .prepared(binding) else{return nil}
            return (pageFrame,toolsFrame)
        })
    }
    func resolve(tabID:UUID,profileID:UUID,ownerID:UUID) -> BrowserBoundPage? {
        guard hasOwner(ownerID), let resolved = table.resolve(tabID:tabID), let record = records[tabID],
              record.binding == resolved.binding, resolved.binding.context.profileID == profileID,
              resolved.binding.context.ownerID == ownerID, record.page === resolved.page else { return nil }
        let page = resolved.page
        // The public url property is GetVisibleURL, which can be provisional.
        // Persist only the explicitly committed navigation entry, and never let
        // a made-ahead blank erase the saved target before real navigation.
        let committed = record.initialNavigation.metadata(title:page.title,committedInitial:page.committedInitial,
                                                         navigationEntries:page.navigationEntries)
        let progress = page.progress
        let metadata = BrowserPageMetadata(title:committed.title,committedURL:committed.committedURL,
                                           favicon:page.favicon,progress:progress.isFinite ? min(1,max(0,progress)) : 0)
        guard isCurrent(resolved.binding), hasOwner(ownerID) else { return nil }
        return BrowserBoundPage(binding:resolved.binding,backend:record.backend,metadata:metadata)
    }
    func observe(_ callback:@escaping @MainActor (StoredPageBinding,BrowserPageFields) -> Void) -> UUID {
        let id = UUID(); observers[id] = callback; return id
    }
    func removeObserver(_ token:UUID) { observers.removeValue(forKey:token) }
    func refresh() {
        presentationChanged()
        for record in Array(records.values) where isCurrent(record.binding) {
            var fields: BrowserPageFields = .state
            if record.page?.committedInitial == false { fields.formUnion([.title,.address,.favicon]) }
            changed(record.binding,fields:fields)
        }
    }
    func takeHistoryVisit(for binding: StoredPageBinding) -> BrowserPageHistoryVisit? {
        guard let (target,visit) = deliveringHistoryVisit,target == binding,
              documentGeneration(for:binding) == visit.documentGeneration else { return nil }
        deliveringHistoryVisit = nil
        return visit
    }
    private func queueHistoryVisit(_ record:Observation) {
        guard !invalidated,!isPrivate,let epoch = application?.authorityVersion else { return }
        let binding = record.binding,generation = record.documentEpoch
        EngineNativeEvents.scheduleAfterDelivery { [weak self,weak record] in
            guard let self,let record else { return }
            self.deliverHistoryVisit(record,binding:binding,generation:generation,epoch:epoch)
        }
    }
    private func deliverHistoryVisit(_ record:Observation,binding:StoredPageBinding,generation:UInt64,epoch:UInt64) {
        func current() -> Bool {
            !invalidated && application?.engineIsReady == true && application?.authorityVersion == epoch &&
                records[binding.tabID] === record && documentGeneration(for:binding) == generation
        }
        guard !EngineNativeEvents.isDelivering,current(),deliveringHistoryVisit == nil,
              let resolved = table.resolve(tabID:binding.tabID),resolved.binding == binding,
              resolved.page === record.page,resolved.owner.phase == .open,current(),!resolved.page.closed,
              !resolved.page.committedInitial,(200...599).contains(resolved.page.committedHTTPStatus),
              current(),
              let entry = resolved.page.navigationEntries.first(where:{ $0["committed"] as? Bool == true }),
              let url = entry["url"] as? String,current(),isCurrent(binding),current() else { return }
        let title = (entry["title"] as? String ?? "").trimmingCharacters(in:.whitespacesAndNewlines)
        let visit = BrowserPageHistoryVisit(url:url,title:title.isEmpty ? url : title,
                                           documentGeneration:generation)
        deliveringHistoryVisit = (binding,visit)
        defer { deliveringHistoryVisit = nil }
        for observer in Array(observers.values) {
            guard deliveringHistoryVisit != nil,current() else { break }
            observer(binding,.historyVisit)
        }
    }
    private func changed(_ binding:StoredPageBinding,fields:BrowserPageFields) {
        guard isCurrent(binding) else { return }
        if let previous = pending[binding.tabID], previous.0 == binding { pending[binding.tabID] = (binding,previous.1.union(fields)) }
        else { pending[binding.tabID] = (binding,fields) }
        guard !scheduled else { return }; scheduled = true
        EngineNativeEvents.scheduleAfterDelivery { [weak self] in self?.flush() }
    }
    private func flush() {
        scheduled = false
        let updates = Array(pending.values); pending.removeAll()
        for (binding,fields) in updates {
            if let record = records[binding.tabID], record.binding == binding, record.backend.tabAudioNeedsRefresh {
                record.backend.refreshTabAudioState()
            }
            for observer in Array(observers.values) {
                guard isCurrent(binding) else { break }; observer(binding,fields)
            }
        }
    }
    private func presentationChanged(binding:StoredPageBinding? = nil) {
        presentationVersion &+= 1
        guard !presentationScheduled, let binding = binding ?? records.values.first?.binding else { return }
        presentationScheduled = true
        EngineNativeEvents.scheduleAfterDelivery { [weak self] in
            guard let self else { return }; self.presentationScheduled = false
            for observer in Array(self.observers.values) { observer(binding,.presentation) }
        }
    }
    private func retire(_ record:Observation) {
        record.backend.invalidateFindDocument()
        record.backend.tabAudioAuthorityVersion = nil
        record.source = nil
        if application?.engineIsAlive == true, let page = record.page, page.delegate === record { page.delegate = nil }
    }
    func retireOwner(_ ownerID: UUID) {
        guard !invalidated else { return }
        let old = records.retireOwner(ownerID)
        let requests = retirements.retireOwner(ownerID)
        table.retireOwner(ownerID)
        pending = pending.filter { $0.value.0.context.ownerID != ownerID }
        pendingMoves = pendingMoves.filter { $0.value.binding.context.ownerID != ownerID }
        // All cache revocation precedes callbacks/delegate queries; a surviving
        // owner may now bind the same saved tab under a new physical generation.
        for request in requests { request.transaction.invalidate() }
        for record in old { retire(record) }
        presentationChanged(binding: old.first?.binding)
    }
    func invalidate() {
        invalidated = true
        preparations.removeAll(); moves.removeAll(); pendingMoves.removeAll(); recoveryScheduled = false
        for request in Array(retirements.values) { request.transaction.invalidate() }
        retirements.removeAll()
        presentationVersion &+= 1
        if let lifetimeObservation { application?.removeObserver(lifetimeObservation) }; lifetimeObservation = nil
        let callbacks = Array(observers.values), binding = records.values.first?.binding
        if let binding { EngineNativeEvents.scheduleAfterDelivery { for callback in callbacks { callback(binding,.presentation) } } }
        invalidated = true; table.invalidate(); pending.removeAll(); scheduled = false
        for record in records.values { retire(record) }; records.removeAll(); observers.removeAll()
    }
}
#endif
