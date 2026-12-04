#if canImport(ArdiaCore)
import AppKit
import ArdiaCore
import BrowserCore

/// One source per logical tab model; ordinary windows share it, independent
/// private models do not. Native windows/pages remain owned by the runtime.
@MainActor final class ChromiumStoredPages: BrowserPageSource {
    typealias Application = ChromiumApplicationRuntime.Application
    typealias Table = EngineStoredPages<ChromiumProfileProvider,ChromiumWindowSurface>
    let engine = BrowserPageEngine.chromium
    let isPrivate: Bool
    private(set) var presentationVersion: UInt64 = 0
    private weak var application: Application?
    private let table: Table
    private var records: [UUID: Observation] = [:]
    private var observers: [UUID:@MainActor (StoredPageBinding,BrowserPageFields) -> Void] = [:]
    private var pending: [UUID:(StoredPageBinding,BrowserPageFields)] = [:]
    private var scheduled = false
    private var invalidated = false
    private var lifetimeObservation: UUID?
    private var presentationScheduled = false

    @MainActor private final class Observation: NSObject, @preconcurrency ArdiaCoreTabDelegate {
        weak var source: ChromiumStoredPages?
        weak var page: ArdiaCoreTab?
        var binding: StoredPageBinding
        var backend: ChromiumPageBackend
        init(source:ChromiumStoredPages,page:ArdiaCoreTab,binding:StoredPageBinding,backend:ChromiumPageBackend) {
            self.source = source; self.page = page; self.binding = binding; self.backend = backend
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
        func tabDidChangeAudio(_ tab:ArdiaCoreTab) { emit(tab,.state) }
        func tabDidChangeSecurity(_ tab:ArdiaCoreTab) { emit(tab,.state) }
        func tabDidCommitDocument(_ tab:ArdiaCoreTab) { source?.presentationChanged(); emit(tab,[.title,.address,.state]) }
        func tabWillClose(_ tab:ArdiaCoreTab) { source?.presentationChanged(); emit(tab,.state) }
    }
    init(application:Application,isPrivate:Bool) {
        self.application = application; self.isPrivate = isPrivate
        table = Table(application:application,isPrivate:isPrivate)
        lifetimeObservation = application.observe { [weak self] in self?.presentationChanged() }
    }
    deinit {
        let application = application, token = lifetimeObservation
        if let token { Task { @MainActor in application?.removeObserver(token) } }
    }
    func hasOwner(_ ownerID:UUID) -> Bool {
        guard !invalidated, application?.engineIsReady == true else { return false }
        return application?.windows.contains { $0.pageBackendOwnerID == ownerID && $0.isPrivate == isPrivate && ($0.phase == .open || $0.phase == .closing) } == true
    }
    private func hasPresentationOwner(_ ownerID:UUID) -> Bool {
        guard !invalidated, application?.engineIsAlive == true else { return false }
        return application?.windows.contains { $0.pageBackendOwnerID == ownerID && $0.isPrivate == isPrivate && ($0.phase == .open || $0.phase == .closing) } == true
    }
    @discardableResult func bind(tabID:UUID,page:ArdiaCoreTab,in window:ChromiumWindowRuntime) throws -> StoredPageBinding {
        guard hasOwner(window.session.pageBackendOwnerID), let context = window.session.context(for:page),
              let profile = page.profile,
              let backend = ChromiumPageBackend(tab:page,profile:profile,owner:window.session.surface.owner,
                                                 authority:window.session,profileID:context.profileID) else { throw StoredPageError.unavailable }
        let existing = page.delegate
        let observation = existing as? Observation
        guard existing == nil || (observation?.source === self && observation?.page === page) else { throw StoredPageError.busy }
        let binding = try table.bind(tabID:tabID,page:page,in:window.session)
        if let old = records[tabID], old !== observation { retire(old) }
        let record = observation ?? Observation(source:self,page:page,binding:binding,backend:backend)
        record.binding = binding; record.backend = backend; records[tabID] = record; page.delegate = record
        presentationChanged(binding:binding)
        var fields: BrowserPageFields = [.state,.presentation]
        if !page.committedInitial { fields.formUnion([.title,.address,.favicon]) }
        changed(binding,fields:fields)
        return binding
    }
    func knownTabID(for page:ArdiaCoreTab) -> UUID? { table.knownTabID(for:page) }
    @discardableResult func unbind(_ binding:StoredPageBinding) -> Bool {
        guard table.unbind(binding) else { return false }
        presentationChanged(binding:binding)
        if let record = records.removeValue(forKey:binding.tabID) { retire(record) }
        pending.removeValue(forKey:binding.tabID); return true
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
        guard presentationVersion == version, isPresentable(resolved.binding), hasPresentationOwner(ownerID), presentationVersion == version else { return nil }
        return BrowserBoundPagePresentation(binding:resolved.binding,view:view,window:resolved.owner.surface.nativeWindow,initialParent:parent)
    }
    func resolve(tabID:UUID,profileID:UUID,ownerID:UUID) -> BrowserBoundPage? {
        guard hasOwner(ownerID), let resolved = table.resolve(tabID:tabID), let record = records[tabID],
              record.binding == resolved.binding, resolved.binding.context.profileID == profileID,
              resolved.binding.context.ownerID == ownerID, record.page === resolved.page else { return nil }
        let page = resolved.page
        // The public url property is GetVisibleURL, which can be provisional.
        // Persist only the explicitly committed navigation entry, and never let
        // a made-ahead blank erase the saved target before real navigation.
        let committed = !page.committedInitial ? page.navigationEntries.first { ($0["committed"] as? Bool) == true } : nil
        let progress = page.progress
        let metadata = BrowserPageMetadata(title:page.title,committedURL:committed?["url"] as? String,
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
        record.source = nil
        if application?.engineIsAlive == true, let page = record.page, page.delegate === record { page.delegate = nil }
    }
    func invalidate() {
        presentationVersion &+= 1
        if let lifetimeObservation { application?.removeObserver(lifetimeObservation) }; lifetimeObservation = nil
        let callbacks = Array(observers.values), binding = records.values.first?.binding
        if let binding { EngineNativeEvents.scheduleAfterDelivery { for callback in callbacks { callback(binding,.presentation) } } }
        invalidated = true; table.invalidate(); pending.removeAll(); scheduled = false
        for record in records.values { retire(record) }; records.removeAll(); observers.removeAll()
    }
}
#endif
