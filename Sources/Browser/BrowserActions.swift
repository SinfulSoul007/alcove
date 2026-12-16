import AppKit
import SwiftUI
import WebKit
import BrowserCore
import UniformTypeIdentifiers
import CryptoKit

extension BrowserStore {
    @discardableResult func unlockLocalData(keyProvider: (() throws -> SymmetricKey)? = nil, persist: @escaping (MetadataStore, BrowserDocument) throws -> Void = { try $0.save($1) }) -> Bool {
        guard !isPrivate, !savingEnabled, !unlocking, !isShuttingDown else { return false }
        let writer = metadataWriter
        if writer !== self { return writer.unlockLocalData(keyProvider: keyProvider, persist: persist) }
        let access: MetadataKeyAccess
        if let keyProvider {
            access = MetadataKeyAccess { _, _ in try keyProvider() }
        } else if !awaitingInitialMetadata, let unlocked = vault {
            // A write failure does not lock an already authorized in-memory key.
            // Keep the normal authenticated restore/merge path below intact.
            let key = unlocked.key
            access = MetadataKeyAccess { _, _ in key }
        } else { access = metadataKeyAccess }
        if awaitingInitialMetadata { return beginInitialMetadataLoad(access: access, allowInteraction: true) }
        do { try acquireMetadataOwnership() }
        catch { message = error.localizedDescription; return false }
        resetExtensionReviewEpochs()
        unlocking = true
        let url = sessionURL
        let previousURL = previousSessionURL
        let create = canCreateMetadataKey
        Task { [weak self] in
            let result: Result<SymmetricKey, Error>
            do { result = .success(try await access.load(createIfMissing: create, allowInteraction: true)) }
            catch { result = .failure(error) }
            guard let self, !self.isShuttingDown else { return }
            defer { self.unlocking = false }
            do {
                let key = try result.get()
                try self.metadataOwnership?.validate()
                let storage = MetadataStore(url: url, key: key, ownership:self.metadataOwnership)
                let pending = makeDocument()
                var document = try storage.load(BrowserDocument.self)
                if document == nil { document = try MetadataStore(url: previousURL, key: key, ownership:self.metadataOwnership).load(BrowserDocument.self) }
                var migratedLegacyURL: URL?
                if document == nil {
                    let legacyURL = url.deletingLastPathComponent().appendingPathComponent("session.json")
                    if FileManager.default.fileExists(atPath: legacyURL.path) {
                        let legacy = try JSONDecoder().decode(Session.self, from: Data(contentsOf: legacyURL))
                        var migratedPreferences = Preferences(); migratedPreferences.onboardingCompleted = true
                        document = BrowserDocument(session: legacy, preferences: migratedPreferences)
                        migratedLegacyURL = legacyURL
                    }
                }
                var candidate = document ?? pending
                if document != nil {
                    try candidate.repairProfiles()
                    for var space in pending.session.spaces {
                        if let index = candidate.session.spaces.firstIndex(where: { $0.id == space.id && $0.effectiveProfileID == space.effectiveProfileID }) {
                            candidate.session.spaces[index] = space
                            if pending.session.selectedSpace == space.id { candidate.session.selectedSpace = space.id }
                        } else {
                            guard space.tabs.contains(where: { !$0.url.isEmpty }) else { continue }
                            let oldID = space.id; let oldSelected = space.selected
                            if candidate.session.spaces.contains(where: { $0.id == space.id }) { space.id = UUID() }
                            space.name = "Unsaved " + space.name
                            for i in space.tabs.indices where candidate.session.spaces.flatMap(\.tabs).contains(where: { $0.id == space.tabs[i].id }) {
                                let previousID = space.tabs[i].id; space.tabs[i].id = UUID()
                                if oldSelected == previousID { space.selected = space.tabs[i].id }
                            }
                            candidate.session.spaces.append(space)
                            if pending.session.selectedSpace == oldID { candidate.session.selectedSpace = space.id }
                        }
                    }
                    candidate.profiles = (candidate.profiles ?? [.defaultProfile]) + (pending.profiles ?? []).filter { profile in !(candidate.profiles ?? [.defaultProfile]).contains(where: { $0.id == profile.id }) }
                    for entry in pending.profileLibraries ?? [ProfileLibrary(profileID: BrowserProfile.defaultID, library: pending.library)] {
                        var value = candidate.library(for: entry.profileID)
                        if hasSavedDocument && persistedProfileIDs.contains(entry.profileID) { value = entry.library }
                        else { value.mergePreservingRecords(entry.library) }
                        candidate.setLibrary(value, for: entry.profileID)
                    }
                    if hasSavedDocument { candidate.preferences = pending.preferences }
                    if windowGroup != nil { candidate.windowRestore = pending.windowRestore }
                    if candidate.preferences.onboardingCompleted == nil { candidate.preferences.onboardingCompleted = true }
                }
                try candidate.repairProfiles(); candidate.session = Self.repairedSession(candidate.session)
                // Commit disk state before publishing a restore. Failed retries leave live tabs intact.
                try persist(storage, candidate)
                persistedProfileIDs = Set((candidate.profiles ?? []).map(\.id))
                if document != nil {
                    for id in Array(views.keys) {
                        if let record = liveCapturePage(id) {
                            if !retainsLiveCapture(record, in: candidate) { discardView(id) }
                            continue
                        }
                        let owner = candidate.session.spaces.first(where: { $0.tabs.contains(where: { $0.id == id }) })
                        let quickOwner = candidate.profileLibraries?.first(where: { $0.library.quickPages?.contains(where: { $0.id == id }) == true })
                        let favoriteOwner = candidate.profileLibraries?.first(where: { $0.library.favoriteTabs?.contains(where: { $0.id == id }) == true })
                        let tab = owner?.tabs.first(where: { $0.id == id }) ?? quickOwner?.library.quickPages?.first(where: { $0.id == id })?.tab ?? favoriteOwner?.library.favoriteTabs?.first(where: { $0.id == id })
                        let profile = owner?.effectiveProfileID ?? quickOwner?.profileID ?? favoriteOwner?.profileID
                        if profile != viewProfileIDs[id] || tab?.url != self.tab(id)?.url { discardView(id) }
                    }
                    reconcilePeeks(in: candidate, recovering: true)
                }
                try applyDocument(candidate)
                hasSavedDocument = true; vault = storage; savingEnabled = true; startArchiveTimer()
                onboardingVisible = OnboardingPolicy.shouldPresent(isPrivate: isPrivate, savingEnabled: savingEnabled, completed: preferences.onboardingCompleted, hasSavedDocument: hasSavedDocument)
                if let migratedLegacyURL {
                    do { try FileManager.default.removeItem(at: migratedLegacyURL) }
                    catch { message = "Your tabs were encrypted and restored, but the original legacy JSON could not be removed. It still contains readable URLs."; return }
                }
                automaticUpdatesDidChange?()
                message = "Local data unlocked. Existing saved tabs and this session’s unsaved tabs were kept."
            } catch { message = "Local data remains locked and unchanged. \(error.localizedDescription)" }
        }
        return true
    }
    func findNext(backwards: Bool = false) {
        if pageEngine == .chromium { findNativePage(backwards: backwards); return }
        captureLiveFindTargetIfFocused()
        guard let web = easelLiveFindTarget?.currentView(in: self) ?? primaryPeekView ?? currentView,
              !findText.isEmpty else { findResult = ""; return }
        let query = findText, document = documentIdentity(for: web), presentation = presentationIdentity(for: web)
        let config = WKFindConfiguration(); config.backwards = backwards; config.wraps = true; config.caseSensitive = false
        web.find(query, configuration: config) { [weak self, weak web] result in
            guard let self, let web, self.findVisible, self.findText == query,
                  self.documentIdentity(for: web) === document, self.presentationIdentity(for: web) === presentation,
                  self.isVisibleWebsite(web),
                  (self.easelLiveFindTarget?.currentView(in: self) ?? self.primaryPeekView ?? self.currentView) === web else { return }
            self.findResult = result.matchFound ? "" : "No matches"
        }
    }
    func zoom(_ amount: Double) { if let web = currentView { web.pageZoom = min(3, max(0.5, web.pageZoom + amount)) } }
    func addBookmark() {
        if pageEngine == .chromium { nativeBookmarkRequested?(); return }
        guard let web = primaryPeekView ?? currentView else {return}
        do {try bookmarkWebsite(web)} catch {message = error.localizedDescription}
    }
    func reopenClosed() {
        guard extensionPopupProfileID == nil || space.effectiveProfileID == extensionPopupProfileID,
              var tab = library.closedTabs.first else { return }
        library.closedTabs.removeFirst(); tab.id = UUID(); tab.lastAccessed = Date()
        session.spaces[spaceIndex].tabs.append(tab); select(tab.id)
    }
    func restoreArchived(_ id: UUID) {
        do { _ = try restoreArchivedRouted(id, profileID: activeProfileID) } catch { message = error.localizedDescription }
    }
    func setFolder(_ id: UUID) {
        requestNewTabFolder(adding:id)
    }
    func importLegacySession() {
        guard !isPrivate, savingEnabled else { return }
        let profileID = activeProfileID
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.json]; panel.allowsMultipleSelection = false
        panel.message = "Choose session.json from the first Browser prototype. Imported Spaces will use the \(activeProfile.name) profile."
        panel.begin { [weak self] result in
            guard let self, result == .OK, let url = panel.url else { return }
            do {
                let imported = try JSONDecoder().decode(Session.self, from: Data(contentsOf: url))
                try self.importSession(imported, into: profileID)
            } catch { self.message = "Couldn’t import this session: \(error.localizedDescription)" }
        }
    }
    func importSession(_ imported: Session, into profileID: UUID) throws {
        guard !isPrivate else { throw ProfileError.privateMode }
        guard !isShuttingDown else { throw CancellationError() }
        guard savingEnabled else { throw ProfileError.locked }
        guard profiles.contains(where: { $0.id == profileID }) else { throw ProfileError.missing }
        guard !profileUnavailable(profileID) else { throw ProfileError.pending }
        var candidate = makeDocument()
        for source in imported.spaces {
            var tabs = source.tabs
            for i in tabs.indices { tabs[i].id = UUID() }
            var space = Space(name: "Imported \(source.name)", tabs: tabs.isEmpty ? [BrowserCore.Tab()] : tabs)
            space.folders = source.folderNames
            space.collapsedFolders = source.collapsedFolders
            space.folderParents = source.folderParents
            space.profileID = profileID; candidate.session.spaces.append(space)
        }
        try commitProfileDocument(candidate)
        message = "Imported preview tabs. The original JSON file was kept; it contains unencrypted URLs."
    }
    func clearHistory() { library.history.removeAll(); library.closedTabs.removeAll(); library.archive.removeAll(); save() }
    func clearWebsiteData() {
        let profileID = activeProfileID
        let alert = NSAlert(); alert.messageText = "Clear website data and history?"
        alert.informativeText = "This signs you out and closes tabs, pins and Favorites in \(isPrivate ? "this private window" : activeProfile.name + " profile"). Other profiles, bookmarks and downloaded files are kept."
        alert.addButton(withTitle: "Clear Data"); alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        Task { do { try await clearProfileData(profileID) } catch { message = error.localizedDescription } }
    }
    func discardView(_ id: UUID) {
        if let web = views[id] { invalidateSidebarMiniPlayer(for: web) }
        forgetEaselLivePage(id)
        guard let web = views.removeValue(forKey: id) else { return }
        let closing = viewProfileIDs[id].map{ClosingProfilePage(web,profileID:$0,extensionIdentifier:extensionPopupOwners.object(forKey:web).map{String($0)})}
        invalidateDocumentIdentity(for: web); BoostRuntime.forget(web)
        closingPages.removeAll { $0.webView == nil }
        if let closing {closingPages.append(closing)}
        web.navigationDelegate = nil; web.uiDelegate = nil; web.stopLoading()
        web.loadHTMLString("", baseURL: nil); web.removeFromSuperview()
        observations.removeValue(forKey: id); accessOrder.removeAll { $0 == id }
        viewProfileIDs.removeValue(forKey: id); siteIcons.removeValue(forKey: id)
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard views.values.contains(where: { $0 === webView }) else { return }
        restoreEaselLiveScroll(webView)
        loadSiteIcon(webView)
        if !isPrivate, let url = webView.url?.absoluteString, let owner = profileID(for: webView), clearingProfileID != owner {
            mutateLibrary(for: owner) { $0.record(title: webView.title ?? url, url: url) }; save()
        }
        revision += 1
    }
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) { BoostRuntime.navigationStarted(webView); invalidateDocumentIdentity(for: webView) }
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        invalidateDocumentIdentity(for: webView)
        // Keep the previous icon during provisional loads. Once committed,
        // a document without an icon must not inherit the previous site's.
        if let id = views.first(where: { $0.value === webView })?.key, siteIcons[id] != nil {
            siteIcons.removeValue(forKey: id)
        }
        revision += 1
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code != NSURLErrorCancelled { reportNavigationFailure(error, from: webView) }; revision += 1
    }
    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping ([URL]?) -> Void) {
        guard frame.webView === webView else { completionHandler(nil); return }
        requestWebsiteFiles(from: webView, present: { window, finish in
            let panel = NSOpenPanel(); panel.canChooseFiles = true; panel.canChooseDirectories = parameters.allowsDirectories; panel.allowsMultipleSelection = parameters.allowsMultipleSelection
            panel.beginSheetModal(for: window) { result in finish(result == .OK ? panel.urls : nil) }
            return { [weak panel] in panel?.cancel(nil) }
        }, completion: completionHandler)
    }
    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType, decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        guard frame.webView === webView, webView.url?.scheme == "https",
              origin.protocol == "https", origin.host == webView.url?.host,
              (origin.port == 0 ? 443 : origin.port) == (webView.url?.port ?? 443),
              frame.securityOrigin.host == origin.host, frame.securityOrigin.protocol == origin.protocol,
              frame.securityOrigin.port == origin.port else { decisionHandler(.deny); return }
        let resource = type == .camera ? "camera" : (type == .microphone ? "microphone" : "camera and microphone")
        let originLabel = "https://" + origin.host + (origin.port == 0 || origin.port == 443 ? "" : ":\(origin.port)")
        requestWebsiteMedia(from: webView, present: { window, finish in
            let alert = NSAlert(); alert.messageText = "Allow \(originLabel) to use your \(resource)?"
            alert.informativeText = "Only allow access if you trust this website. macOS also controls Alcove’s device access. This choice applies to this request."
            alert.addButton(withTitle: "Don’t Allow"); alert.addButton(withTitle: "Allow Once")
            alert.beginSheetModal(for: window) { finish($0 == .alertSecondButtonReturn) }
            return Self.websiteSheetCancellation(alert.window)
        }, completion: decisionHandler)
    }
    func requestWebsiteFiles(from webView: WKWebView, present: @escaping (NSWindow, @escaping ([URL]?) -> Void) -> (() -> Void)?,
                             completion: @escaping ([URL]?) -> Void) {
        requestWebsitePrompt(from: webView, denied: nil, present: present, completion: completion)
    }
    func requestWebsiteMedia(from webView: WKWebView, present: @escaping (NSWindow, @escaping (Bool) -> Void) -> (() -> Void)?,
                             completion: @escaping (WKPermissionDecision) -> Void) {
        requestWebsitePrompt(from: webView, denied: .deny, present: { window, finish in
            return present(window) { finish($0 ? .grant : .deny) }
        }, completion: completion)
    }
    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        guard frame.webView === webView else { completionHandler(); return }
        requestWebsitePrompt(from: webView, denied: (), scriptDialog: true, present: { window, finish in
            let alert = NSAlert(); alert.messageText = frame.request.url?.host ?? "Website"; alert.informativeText = message
            alert.addButton(withTitle: "OK")
            alert.beginSheetModal(for: window) { _ in finish(()) }
            return Self.websiteSheetCancellation(alert.window)
        }, completion: { _ in completionHandler() })
    }
    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        guard frame.webView === webView else { completionHandler(false); return }
        requestWebsitePrompt(from: webView, denied: false, scriptDialog: true, present: { window, finish in
            let alert = NSAlert(); alert.messageText = frame.request.url?.host ?? "Website"; alert.informativeText = message
            alert.addButton(withTitle: "OK"); alert.addButton(withTitle: "Cancel")
            alert.beginSheetModal(for: window) { finish($0 == .alertFirstButtonReturn) }
            return Self.websiteSheetCancellation(alert.window)
        }, completion: completionHandler)
    }
    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (String?) -> Void) {
        guard frame.webView === webView else { completionHandler(nil); return }
        requestWebsitePrompt(from: webView, denied: nil, scriptDialog: true, present: { window, finish in
            let alert = NSAlert(); alert.messageText = frame.request.url?.host ?? "Website"; alert.informativeText = prompt
            let field = NSTextField(string: defaultText ?? ""); field.frame = NSRect(x: 0, y: 0, width: 280, height: 24)
            alert.accessoryView = field; alert.addButton(withTitle: "OK"); alert.addButton(withTitle: "Cancel")
            alert.beginSheetModal(for: window) { finish($0 == .alertFirstButtonReturn ? field.stringValue : nil) }
            return Self.websiteSheetCancellation(alert.window)
        }, completion: completionHandler)
    }
    private static func websiteSheetCancellation(_ sheet: NSWindow) -> () -> Void {
        { [weak sheet] in
            guard let sheet else { return }
            if let parent = sheet.sheetParent { parent.endSheet(sheet, returnCode: .cancel) }
            sheet.orderOut(nil)
        }
    }
    private func requestWebsitePrompt<Value>(from web: WKWebView, denied: Value,
                                              scriptDialog: Bool = false,
                                              present: @escaping (NSWindow, @escaping (Value) -> Void) -> (() -> Void)?,
                                              completion: @escaping (Value) -> Void) {
        let fullscreen = (web as? SplitDropWebView)?.websiteFullscreen
        guard let window = fullscreen?.logicalWindow ?? web.window,
              isFocusedWebsite(web) || (fullscreen?.currentSource === web && window.isKeyWindow && isCurrentWebsite(web)),
              window.attachedSheet == nil, web.window?.attachedSheet == nil,
              let url = web.url, let profile = profileID(for: web) else { completion(denied); return }
        let document = documentIdentity(for: web)
        let presentation = presentationIdentity(for: web)
        let request = WebsitePromptRequest(web: web)
        let requestID = request.id
        websitePromptRequests[requestID] = request
        request.onCancel = { [weak self] in
            self?.websitePromptRequests.removeValue(forKey: requestID)
            completion(denied)
        }
        let cancel = { request.cancel() }
        let deliver = { [weak self, weak web, weak window] in
            guard request.isPending else { return }
            guard let self, let web, let window, web.url == url,
                  web.window === window || (scriptDialog && fullscreen?.scriptDialogWindow === window),
                  self.profileID(for: web) == profile,
                  self.isFocusedWebsite(web) || (scriptDialog && fullscreen?.scriptDialogWindow === window &&
                      window.isKeyWindow && NSApp.isActive && self.isCurrentWebsite(web)),
                  window.attachedSheet == nil,
                  self.documentIdentity(for: web) === document,
                  self.presentationIdentity(for: web) === presentation else { cancel(); return }
            let dismiss = present(window) { [weak self, weak web, weak window] result in
                guard request.finish() else { return }
                self?.websitePromptRequests.removeValue(forKey: requestID)
                // A sheet may finish before AppKit returns key status to its original window.
                guard let self, let web, let window, web.url == url,
                      (web.window === window && self.isVisibleWebsite(web)) ||
                          (scriptDialog && fullscreen?.scriptDialogWindow === window && self.isCurrentWebsite(web)),
                      self.profileID(for: web) == profile,
                      self.documentIdentity(for: web) === document,
                      self.presentationIdentity(for: web) === presentation else { completion(denied); return }
                completion(result)
            }
            request.bindCancellation(dismiss)
        }
        // Capture all ownership before exit. Recapturing here after restoration
        // could present an old file/device request for a replacement document.
        if scriptDialog && fullscreen?.scriptDialogWindow === window {
            // Answering this sheet lets WebKit finish the immediate exit. The
            // coordinator preserves the borrowed view until real state0.
            deliver()
        } else if let fullscreen, fullscreen.isBorrowed || web.fullscreenState != .notInFullscreen {
            fullscreen.exit { restored in if restored { deliver() } else { cancel() } }
        } else { deliver() }
    }
}
