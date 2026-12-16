import Foundation
import BrowserCore

@MainActor struct BrowserNativeURLNavigationRequest {
    weak var source: (any BrowserPageSource)?
    let ownerID: UUID
    let attachmentID: UUID
    let authorityEpoch: UInt64
    let profileID: UUID
    let spaceID: UUID
    let groupID: ObjectIdentifier?
    let windowID: UUID?
}
/// Ephemeral authority from a completed native file choice. Never persisted or
/// reconstructed from an address, incoming link, bookmark or restored URL.
@MainActor struct BrowserSelectedLocalFile {
    let url: URL
    let original: BrowserCore.Tab
    let binding: StoredPageBinding?
    let validating: @MainActor () -> Bool
    let didDispatch: @MainActor () -> Void
}
@MainActor struct BrowserPendingNativeURLNavigation {
    let id = UUID()
    let request: BrowserNativeURLNavigationRequest
    let generation: UUID
    let url: URL
    let selectedFile: BrowserSelectedLocalFile?
    let tab: BrowserCore.Tab
    let original: BrowserCore.Tab?
    let previousSelection: UUID?
    let previousPane: UUID?
}
enum BrowserNativeURLNavigationError: LocalizedError {
    case unavailable, invalidAddress, retainedTab(UUID)
    var errorDescription: String? {
        switch self {
        case .unavailable,.retainedTab: "This browser page is not ready. Try again when its profile is available."
        case .invalidAddress: "This address can’t be opened in the browser."
        }
    }
}

extension BrowserStore {
    func cancelNativePageWork() {
        nativeInitialClaimTask?.cancel(); nativeInitialClaimTask = nil
        pendingNativeInitialClaim = nil; pendingNativeInitialSelection = nil
        pendingNativeURLNavigation = nil
        suspendNativePagePreparation()
        nativeTabCloseRequests.removeAll()
    }
    func suspendNativePagePreparation() {
        nativePageWorkGeneration = UUID()
        nativePagePreparationTask?.cancel(); nativePagePreparationTask = nil
        nativePreparingTabIDs.removeAll()
    }
    /// Model-only final check after potentially reentrant source/native calls.
    private func matchesNativeSource(_ source:any BrowserPageSource,ownerID:UUID,attachmentID:UUID) -> Bool {
        pageEngine == .chromium && acceptsNewRuntimeWork && nativeProfileAuthorityValid && !awaitingInitialMetadata &&
        !profileInUse && (isPrivate || savingEnabled) && pageSource === source &&
        pageSourceOwnerID == ownerID && pageSourceAttachmentID == attachmentID &&
        (BrowserNativeWindowHost.currentOwner(for:self).map { $0 == ownerID } ?? true)
    }
    private func matchesNativeNavigationSource(_ source:any BrowserPageSource,ownerID:UUID,attachmentID:UUID) -> Bool {
        nativeProfileBindingReady && matchesNativeSource(source,ownerID:ownerID,attachmentID:attachmentID)
    }
    func nativeURLNavigationRequest() throws -> BrowserNativeURLNavigationRequest {
        guard !EngineNativeEvents.isDelivering,let source = pageSource,let ownerID = pageSourceOwnerID,
              let attachmentID = pageSourceAttachmentID,
              matchesNativeNavigationSource(source,ownerID:ownerID,attachmentID:attachmentID),
              !profileUnavailable(activeProfileID) else { throw BrowserNativeURLNavigationError.unavailable }
        let request = BrowserNativeURLNavigationRequest(source:source,ownerID:ownerID,attachmentID:attachmentID,
            authorityEpoch:nativeURLAuthorityEpoch,profileID:activeProfileID,spaceID:space.id,
            groupID:windowGroup.map(ObjectIdentifier.init),windowID:windowGroupID)
        guard source.hasOwner(ownerID),matchesNativeURLRequest(request) else { throw BrowserNativeURLNavigationError.unavailable }
        return request
    }
    private func matchesNativeURLRequest(_ request:BrowserNativeURLNavigationRequest,requiresReady:Bool = true) -> Bool {
        guard let source = request.source else { return false }
        return request.authorityEpoch == nativeURLAuthorityEpoch && (!requiresReady || nativeProfileBindingReady) &&
            matchesNativeSource(source,ownerID:request.ownerID,attachmentID:request.attachmentID) &&
            activeProfileID == request.profileID && space.id == request.spaceID &&
            windowGroup.map(ObjectIdentifier.init) == request.groupID && windowGroupID == request.windowID
    }
    private func matchesNativeURLIntent(_ pending:BrowserPendingNativeURLNavigation,requiresReady:Bool = true) -> Bool {
        matchesNativeURLRequest(pending.request,requiresReady:requiresReady) && tabSelectionGeneration == pending.generation &&
            focusedID == pending.tab.id && ownsNativeTab(pending.tab.id,profileID:pending.request.profileID) &&
            nativeTabCloseRequests[pending.tab.id] == nil && (pending.selectedFile?.validating() ?? true)
    }
    private func matchesPendingNativeURL(_ pending:BrowserPendingNativeURLNavigation,requiresReady:Bool = true) -> Bool {
        pendingNativeURLNavigation?.id == pending.id && matchesNativeURLIntent(pending,requiresReady:requiresReady) &&
            tab(pending.tab.id) == pending.tab
    }
    private func setNativeURLTab(_ value:BrowserCore.Tab,in candidate:inout BrowserDocument,profileID:UUID) throws {
        guard let space = candidate.session.spaces.firstIndex(where: { $0.tabs.contains(where: { $0.id == value.id }) }),
              let index = candidate.session.spaces[space].tabs.firstIndex(where: { $0.id == value.id }) else {
            throw BrowserNativeURLNavigationError.unavailable
        }
        candidate.session.spaces[space].tabs[index] = value
        if value.favorite == true {
            var library = candidate.library(for:profileID),favorites = library.favoriteTabs ?? []
            if let index = favorites.firstIndex(where: { $0.id == value.id }) { favorites[index] = value }
            else { favorites.append(value) }
            library.favoriteTabs = favorites; candidate.setLibrary(library,for:profileID)
        }
    }
    /// Public URL-bearing tab creation shares the existing durable document
    /// transaction, including inactive Spaces. A failed attempt returns its
    /// unpublished UUID and reports the error without selecting another page.
    func createNativeURLTab(_ url:URL,in spaceID:UUID?,activate:Bool) -> UUID {
        let value = BrowserCore.Tab(title:url.host ?? "New Tab",url:url.absoluteString)
        do {
            guard acceptsNewRuntimeWork,nativeProfileAuthorityValid,!awaitingInitialMetadata,!profileInUse,
                  isPrivate || savingEnabled else { throw BrowserNativeURLNavigationError.unavailable }
            guard EaselRoute.isNative(value.url) || BrowserNativeURLPolicy.permits(url) else {
                throw BrowserNativeURLNavigationError.invalidAddress
            }
            let index = spaceID.flatMap { id in session.spaces.firstIndex(where: { $0.id == id }) } ?? spaceIndex
            let destination = session.spaces[index],profile = isPrivate ? BrowserProfile.defaultID : destination.effectiveProfileID
            guard !profileUnavailable(profile),extensionPopupProfileID.map({ $0 == profile }) ?? true else {
                throw BrowserNativeURLNavigationError.unavailable
            }
            var candidate = makeDocument()
            guard let target = candidate.session.spaces.firstIndex(where: { $0.id == destination.id }) else {
                throw BrowserNativeURLNavigationError.unavailable
            }
            candidate.session.spaces[target].tabs.append(value); candidate.session.spaces[target].selected = value.id
            if activate { candidate.session.activateSpace(destination.id) }
            try commitQuickDocument(candidate)
            if activate { select(value.id) }
        } catch { message = error.localizedDescription }
        return value.id
    }
    func navigateNativePage(_ existingID:UUID?,to url:URL,request:BrowserNativeURLNavigationRequest,generation:UUID) throws {
        guard BrowserNativeURLPolicy.permits(url) else { throw BrowserNativeURLNavigationError.invalidAddress }
        try navigateNativePage(existingID,to:url,request:request,generation:generation,selectedFile:nil)
    }
    func navigateNativePage(userSelectedFile file:BrowserSelectedLocalFile,request:BrowserNativeURLNavigationRequest,generation:UUID) throws {
        guard BrowserLocalFileURLPolicy.permits(file.url),file.validating(),
              matchesNativeURLRequest(request),tabSelectionGeneration == generation,
              focusedID == file.original.id,tab(file.original.id) == file.original else {
            throw BrowserNativeURLNavigationError.unavailable
        }
        if let windowGroup,!windowGroup.claimPresentation(tabID:file.original.id,in:self) {
            throw BrowserNativeURLNavigationError.unavailable
        }
        try existingEaselDrafts?.flush(tabID:file.original.id)
        guard file.validating(),tab(file.original.id) == file.original else { throw BrowserNativeURLNavigationError.unavailable }
        try navigateNativePage(file.original.id,to:file.url,request:request,generation:generation,selectedFile:file)
    }
    private func navigateNativePage(_ existingID:UUID?,to url:URL,request:BrowserNativeURLNavigationRequest,
                                   generation:UUID,selectedFile:BrowserSelectedLocalFile?) throws {
        guard matchesNativeURLRequest(request),tabSelectionGeneration == generation else { throw BrowserNativeURLNavigationError.unavailable }
        let original = existingID.flatMap { tab($0) }
        if let existingID {
            guard focusedID == existingID,ownsNativeTab(existingID,profileID:request.profileID),
                  nativeTabCloseRequests[existingID] == nil,original != nil else { throw BrowserNativeURLNavigationError.unavailable }
        }
        var target = original ?? BrowserCore.Tab()
        target.url = url.absoluteString; target.title = selectedFile == nil ? (url.host ?? "Page") : url.lastPathComponent
        let pending = BrowserPendingNativeURLNavigation(request:request,generation:generation,url:url,selectedFile:selectedFile,tab:target,
            original:original,previousSelection:selectedID,previousPane:activePaneID)
        var candidate = makeDocument()
        if original == nil {
            guard let index = candidate.session.spaces.firstIndex(where: { $0.id == request.spaceID }) else {
                throw BrowserNativeURLNavigationError.unavailable
            }
            candidate.session.spaces[index].tabs.append(target); candidate.session.spaces[index].selected = target.id
        }
        try setNativeURLTab(target,in:&candidate,profileID:request.profileID)
        // The existing encrypted transaction publishes target, favorite shelf
        // and new-tab selection together, before allocating a native page.
        try commitQuickDocument(candidate)
        guard matchesNativeURLIntent(pending,requiresReady:false),tab(target.id) == target else {
            rollbackNativeURLNavigation(pending); throw BrowserNativeURLNavigationError.unavailable
        }
        pendingNativeURLNavigation = pending
        // Publishing the first visible URL starts the existing lazy profile
        // binder. Its readiness pause keeps this exact weak-source intent.
        if nativeProfileBindingReady { try performPendingNativeURLNavigation(pending) }
    }
    private func rollbackNativeURLNavigation(_ pending:BrowserPendingNativeURLNavigation,retainingNewTab:Bool = false) {
        // After entering the page factory, an unconfirmed physical page may
        // exist. Keep its model available for retry/ordinary native retirement.
        if retainingNewTab,pending.original == nil { return }
        let request = pending.request,id = pending.tab.id
        let sameSource = request.source.map { pageSource === $0 && pageSourceAttachmentID == request.attachmentID } ?? false
        guard acceptsNewRuntimeWork,(sameSource || pageSource == nil),space.id == request.spaceID,
              activeProfileID == request.profileID,windowGroup.map(ObjectIdentifier.init) == request.groupID,
              windowGroupID == request.windowID,tabSelectionGeneration == pending.generation,focusedID == id,
              nativeTabCloseRequests[id] == nil,tab(id) == pending.tab else { return }
        var candidate = makeDocument()
        do {
            if let original = pending.original { try setNativeURLTab(original,in:&candidate,profileID:request.profileID) }
            else {
                guard let index = candidate.session.spaces.firstIndex(where: { $0.id == request.spaceID }),
                      pending.previousSelection.map({ selected in candidate.session.spaces[index].tabs.contains(where: { $0.id == selected }) }) ?? false else { return }
                candidate.session.spaces[index].tabs.removeAll { $0.id == id }
                candidate.session.spaces[index].selected = pending.previousSelection
            }
            // Only the untouched requested tab is reverted; unrelated model
            // changes remain in the current candidate document.
            try commitQuickDocument(candidate)
            if activePaneID == id { activePaneID = pending.previousPane }
        } catch { message = error.localizedDescription }
    }
    private func performPendingNativeURLNavigation(_ pending:BrowserPendingNativeURLNavigation) throws {
        let request = pending.request,id = pending.tab.id
        guard let source = request.source,matchesPendingNativeURL(pending) else { throw BrowserNativeURLNavigationError.unavailable }
        var dispatched = false
        do {
            nativePreparingTabIDs.insert(id)
            defer { nativePreparingTabIDs.remove(id) }
            let binding = try source.preparePage(tabID:id,profileID:request.profileID,ownerID:request.ownerID)
            guard binding.tabID == id,binding.context.ownerID == request.ownerID,binding.context.profileID == request.profileID,
                  binding.context.isPrivate == isPrivate,source.isCurrent(binding),matchesPendingNativeURL(pending) else {
                throw BrowserNativeURLNavigationError.unavailable
            }
            let loaded:Bool
            if let file = pending.selectedFile {
                guard file.binding.map({ $0 == binding }) ?? true else { throw BrowserNativeURLNavigationError.unavailable }
                loaded = source.loadUserSelectedLocalFile(binding,url:file.url,userInitiated:true,
                    validating:{ self.matchesPendingNativeURL(pending) })
            } else {
                loaded = source.loadPageURL(binding,url:pending.url,userInitiated:true,onlyIfInitial:false,
                    validating:{ self.matchesPendingNativeURL(pending) })
            }
            dispatched = loaded
            if loaded { pending.selectedFile?.didDispatch() }
            if loaded,pendingNativeURLNavigation?.id == pending.id { pendingNativeURLNavigation = nil }
            guard loaded,matchesNativeURLIntent(pending),source.isCurrent(binding),matchesNativeURLIntent(pending) else {
                throw BrowserNativeURLNavigationError.unavailable
            }
            let selected = source.selectPage(binding)
            guard selected,matchesNativeURLIntent(pending),source.isCurrent(binding),matchesNativeURLIntent(pending) else {
                throw BrowserNativeURLNavigationError.unavailable
            }
        } catch {
            if pendingNativeURLNavigation?.id == pending.id { pendingNativeURLNavigation = nil }
            if !dispatched { rollbackNativeURLNavigation(pending,retainingNewTab:true) }
            if pending.original == nil,tabSelectionGeneration == pending.generation,
               focusedID == id,tab(id) != nil { throw BrowserNativeURLNavigationError.retainedTab(id) }
            throw error
        }
    }
    private func ownsNativeTab(_ id:UUID,profileID:UUID,removingFromSidebar:Bool = false) -> Bool {
        guard tab(id) != nil,self.profileID(for:id) == profileID,!profileUnavailable(profileID) else { return false }
        guard let windowGroup else { return true }
        if windowGroup.presentation(tabID:id,in:self) == .owned { return true }
        // A shelf-only Favorite has no workspace assignment. The native source
        // still validates any physical page's exact owner before retirement.
        return removingFromSidebar && windowGroup.containsPrimary(self) && activeProfileID == profileID &&
            favorites(for:profileID).contains(where: { $0.id == id }) &&
            !session.spaces.contains(where: { $0.tabs.contains(where: { $0.id == id }) })
    }
    /// Shared controller composition for validated manager and extension resource links.
    /// Kept outside the SDK adapter so its real profile-binding flow is testable.
    func browseNativeExtensionURL(_ url:URL,profileID:UUID,source:any BrowserPageSource,attachmentID:UUID,
                                  ownerID:UUID,isCurrent:@MainActor () -> Bool) -> Bool {
        guard BrowserNativeURLPolicy.permits(url),isCurrent(),pageEngine == .chromium,!isPrivate,
              activeProfileID == profileID,nativeProfileBindingReady,nativeProfileAuthorityValid,pageSource === source,
              pageSourceAttachmentID == attachmentID,pageSourceOwnerID == ownerID else { return false }
        // A typed, validated resource URL must bypass the address bar's web-only
        // search parser. Keep the same durable original-profile transaction.
        showCommand(new:true)
        guard commandVisible else { return false }
        let generation = tabSelectionGeneration
        do {
            let request = try nativeURLNavigationRequest()
            let existingID = selectedTab?.url.isEmpty == true ? focusedID : nil
            if let existingID {
                if let windowGroup,!windowGroup.claimPresentation(tabID:existingID,in:self) {
                    throw BrowserNativeURLNavigationError.unavailable
                }
                try existingEaselDrafts?.flush(tabID:existingID)
            }
            guard isCurrent() else { throw BrowserNativeURLNavigationError.unavailable }
            try navigateNativePage(existingID,to:url,request:request,generation:generation)
            commandVisible = false
        } catch {
            if tabSelectionGeneration == generation { commandError = error.localizedDescription }
            return false
        }
        return isCurrent() && nativeProfileAuthorityValid && activeProfileID == profileID &&
            pageSource === source && pageSourceAttachmentID == attachmentID && pageSourceOwnerID == ownerID &&
            !commandVisible && commandError == nil && selectedTab?.url == url.absoluteString &&
            focusedID.flatMap({ self.profileID(for:$0) }) == profileID
    }
    func scheduleNativePages() {
        if let pending = pendingNativeURLNavigation,!matchesPendingNativeURL(pending,requiresReady:false) {
            pendingNativeURLNavigation = nil
        }
        guard nativeProfileBindingReady, pageEngine == .chromium, let source = pageSource, let ownerID = pageSourceOwnerID,
              let attachmentID = pageSourceAttachmentID,
              matchesNativeSource(source,ownerID:ownerID,attachmentID:attachmentID) else { return }
        let generation = UUID(); nativePageWorkGeneration = generation
        nativePagePreparationTask?.cancel()
        nativePagePreparationTask = Task { @MainActor [weak self,weak source] in
            guard let self,let source,!Task.isCancelled,self.nativePageWorkGeneration == generation else { return }
            defer { if self.nativePageWorkGeneration == generation { self.nativePagePreparationTask = nil } }
            if EngineNativeEvents.isDelivering {
                EngineNativeEvents.scheduleAfterDelivery { [weak self,weak source] in
                    guard let self,let source,self.nativePageWorkGeneration == generation,
                          self.matchesNativeSource(source,ownerID:ownerID,attachmentID:attachmentID) else { return }
                    self.scheduleNativePages()
                }
                return
            }
            self.prepareNativePages(source,ownerID:ownerID,attachmentID:attachmentID,generation:generation)
        }
    }
    private func prepareNativePages(_ source:any BrowserPageSource,ownerID:UUID,attachmentID:UUID,generation:UUID) {
        guard matchesNativeNavigationSource(source,ownerID:ownerID,attachmentID:attachmentID),source.hasOwner(ownerID),
              matchesNativeNavigationSource(source,ownerID:ownerID,attachmentID:attachmentID),nativePageWorkGeneration == generation else { return }
        if let pending = pendingNativeURLNavigation {
            if matchesPendingNativeURL(pending) {
                do { try performPendingNativeURLNavigation(pending) }
                catch { message = error.localizedDescription }
            } else { pendingNativeURLNavigation = nil }
        }
        guard matchesNativeNavigationSource(source,ownerID:ownerID,attachmentID:attachmentID),
              nativePageWorkGeneration == generation else { return }
        let ids = visiblePaneIDs, focused = focusedID
        var prepared = false
        for id in ids {
            guard nativePageWorkGeneration == generation,matchesNativeNavigationSource(source,ownerID:ownerID,attachmentID:attachmentID) else { return }
            guard nativeTabCloseRequests[id] == nil, let value = tab(id), !value.url.isEmpty,
                  !EaselRoute.isNative(value.url), let profile = profileID(for:id),ownsNativeTab(id,profileID:profile) else { continue }
            func mayRestoreProfileControl() -> Bool {
                !isPrivate && !source.isPrivate && extensionPopupProfileID == nil && profile == activeProfileID &&
                    windowGroup?.containsPrimary(self) == true && BrowserNativeWindowHost.currentOwner(for: self) == ownerID &&
                    metadataWriter.persistedProfileIDs.contains(profile)
            }
            let profileControl: ChromiumProfileControlRestore? = ChromiumProfileControlRestore(value.url).flatMap {
                mayRestoreProfileControl() ? $0 : nil
            }
            let restoresBlank = value.url == "about:blank"
            // A native-created document already owns its navigation, including
            // script-written about:blank and internal engine pages. Selecting
            // an exact prepared page does not load its address through this UI.
            if profileControl == nil, case .prepared(let existing) = source.pageLocation(tabID: id, profileID: profile),
               existing.context.ownerID == ownerID, existing.context.profileID == profile,
               existing.context.isPrivate == isPrivate, source.isCurrent(existing),
               matchesNativeNavigationSource(source,ownerID:ownerID,attachmentID:attachmentID),
               nativePageWorkGeneration == generation,
               URL(string: value.url).map(BrowserNativeURLPolicy.permits) != true {
                if id == focused { _ = source.selectPage(existing) }
                guard matchesNativeNavigationSource(source,ownerID:ownerID,attachmentID:attachmentID),
                      nativePageWorkGeneration == generation else { return }
                prepared = true; continue
            }
            guard let url = URL(string:value.url), BrowserNativeURLPolicy.permits(url) || profileControl != nil || restoresBlank else {
                message = BrowserNativeURLNavigationError.invalidAddress.localizedDescription; continue
            }
            do {
                nativePreparingTabIDs.insert(id)
                defer { nativePreparingTabIDs.remove(id) }
                let binding = try restoresBlank
                    ? source.prepareBlankPage(tabID: id, profileID: profile, ownerID: ownerID)
                    : source.preparePage(tabID: id, profileID: profile, ownerID: ownerID)
                guard binding.tabID == id,binding.context.ownerID == ownerID,binding.context.profileID == profile,
                      binding.context.isPrivate == isPrivate,source.isCurrent(binding),nativePageWorkGeneration == generation,
                      matchesNativeNavigationSource(source,ownerID:ownerID,attachmentID:attachmentID),ownsNativeTab(id,profileID:profile),
                      nativeTabCloseRequests[id] == nil,tab(id)?.url == value.url else { return }
                func current() -> Bool {
                    self.nativePageWorkGeneration == generation &&
                    self.matchesNativeNavigationSource(source,ownerID:ownerID,attachmentID:attachmentID) &&
                    self.ownsNativeTab(id,profileID:profile) && self.nativeTabCloseRequests[id] == nil && self.tab(id)?.url == value.url
                }
                let loaded: Bool
                if restoresBlank {
                    // The old native script document only survives with its
                    // original page. A newly prepared owner already has a blank.
                    loaded = true
                } else if let profileControl {
                    loaded = source.restoreChromiumProfileControl(binding, destination: profileControl) {
                        current() && mayRestoreProfileControl()
                    }
                } else {
                    loaded = source.loadPageURL(binding,url:url,userInitiated:false,onlyIfInitial:true,validating:current)
                }
                guard current(),source.isCurrent(binding),current() else { return }
                if !loaded { message = "Couldn’t open this address." }
                if id == focused {
                    let selected = source.selectPage(binding)
                    guard nativePageWorkGeneration == generation,matchesNativeNavigationSource(source,ownerID:ownerID,attachmentID:attachmentID),
                          ownsNativeTab(id,profileID:profile),nativeTabCloseRequests[id] == nil else { return }
                    if !selected { message = "Couldn’t select this tab." }
                }
                prepared = true
            } catch {
                if nativePageWorkGeneration == generation,matchesNativeNavigationSource(source,ownerID:ownerID,attachmentID:attachmentID),
                   ownsNativeTab(id,profileID:profile) { message = "Couldn’t open this tab." }
            }
        }
        if prepared,nativePageWorkGeneration == generation,matchesNativeNavigationSource(source,ownerID:ownerID,attachmentID:attachmentID) { revision += 1 }
    }
    func closeNativeTab(_ id:UUID,removingFromSidebar:Bool = false,afterClosing:(() -> Void)? = nil) {
        guard nativeTabCloseRequests[id] == nil else { return }
        guard let source = pageSource,let ownerID = pageSourceOwnerID,let attachmentID = pageSourceAttachmentID,
              let profile = profileID(for:id),quickPage(id) == nil,
              matchesNativeSource(source,ownerID:ownerID,attachmentID:attachmentID),ownsNativeTab(id,profileID:profile,removingFromSidebar:removingFromSidebar),
              source.hasOwner(ownerID),matchesNativeSource(source,ownerID:ownerID,attachmentID:attachmentID),
              ownsNativeTab(id,profileID:profile,removingFromSidebar:removingFromSidebar) else { message = "Couldn’t close this tab."; return }
        let requestID = UUID(); nativeTabCloseRequests[id] = requestID
        if nativePreparingTabIDs.contains(id) {
            // A missing source binding during its factory call does not mean
            // the tab is sleeping. Let creation return before requesting close.
            EngineNativeEvents.scheduleAfterDelivery { [weak self,weak source] in
                guard let self,let source else { return }
                self.performNativeRetirement(id,profile:profile,source:source,ownerID:ownerID,
                    attachmentID:attachmentID,requestID:requestID,removingFromSidebar:removingFromSidebar,afterClosing:afterClosing)
            }
        } else {
            performNativeRetirement(id,profile:profile,source:source,ownerID:ownerID,
                attachmentID:attachmentID,requestID:requestID,removingFromSidebar:removingFromSidebar,afterClosing:afterClosing)
        }
    }
    private func performNativeRetirement(_ id:UUID,profile:UUID,source:any BrowserPageSource,ownerID:UUID,
                                          attachmentID:UUID,requestID:UUID,removingFromSidebar:Bool,afterClosing:(() -> Void)?) {
        guard nativeTabCloseRequests[id] == requestID else { return }
        guard matchesNativeSource(source,ownerID:ownerID,attachmentID:attachmentID),ownsNativeTab(id,profileID:profile,removingFromSidebar:removingFromSidebar) else {
            nativeTabCloseRequests.removeValue(forKey:id); scheduleNativePages(); return
        }
        let accepted = source.retirePage(tabID:id,profileID:profile,ownerID:ownerID) { [weak self,weak source] result in
            guard let self,let source,self.nativeTabCloseRequests[id] == requestID else { return }
            self.nativeTabCloseRequests.removeValue(forKey:id)
            guard self.matchesNativeSource(source,ownerID:ownerID,attachmentID:attachmentID),
                  self.ownsNativeTab(id,profileID:profile,removingFromSidebar:removingFromSidebar) else { return }
            switch result {
            case .closed: self.commitClosedTab(id,removingFromSidebar:removingFromSidebar,afterClosing:afterClosing)
            case .cancelled: self.scheduleNativePages()
            case .unavailable: self.message = "Couldn’t close this tab."; self.scheduleNativePages()
            }
        }
        if !accepted,nativeTabCloseRequests[id] == requestID {
            nativeTabCloseRequests.removeValue(forKey:id)
            if matchesNativeSource(source,ownerID:ownerID,attachmentID:attachmentID) { message = "Couldn’t close this tab." }
        }
    }
}
