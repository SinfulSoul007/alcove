import AppKit
import BrowserCore

extension BrowserStore {
    func requestChromiumProfileControl(_ control: ChromiumProfileControl, from panel: BrowserPanel) -> Bool {
#if canImport(ArdiaCore)
        guard !isPrivate, pageEngine == .chromium, presentedPanel == panel, NSApp.isActive,
              let host = (NSApp.delegate as? BrowserApplicationUI)?.host,
              let sheet = NSApp.keyWindow, let window = sheet.sheetParent, window.attachedSheet === sheet,
              host.windows[window] === self, let windows = host.primaryWindows as? ChromiumPrimaryWindows else { return false }
        return windows.requestProfileControl(control, from: panel, sheet: sheet, window: window, store: self, host: host)
#else
        return false
#endif
    }
}

#if canImport(ArdiaCore)
import ArdiaCore
import Combine

@MainActor final class ChromiumNativeProfileControls {
    @MainActor private final class FocusObservation {
        var revoked = false
    }

    private var pending: Set<UUID> = []

    func isPending(ownerID: UUID) -> Bool { pending.contains(ownerID) }

    func open(_ control: ChromiumProfileControl, from panel: BrowserPanel, sheet: NSWindow, window: NSWindow,
              store: BrowserStore, host: AppDelegate, runtime: ChromiumApplicationRuntime,
              native: ChromiumWindowRuntime, completed: @escaping @MainActor () -> Void,
              ownsWindow: @escaping @MainActor () -> Bool) -> Bool {
        let session = native.session
        let ownerID = session.pageBackendOwnerID
        let profileID = store.activeProfileID, writer = store.metadataWriter
        let profileKey = EngineProfileKey(storageID: profileID, isPrivate: false)
        let selection = store.tabSelectionGeneration, spaceID = store.space.id
        guard (panel == .library && control == .history) || (panel == .settings && control == .clearBrowsingData),
              !pending.contains(ownerID), !store.isPrivate, store.extensionPopupProfileID == nil,
              !EngineNativeEvents.isDelivering, let lease = writer.metadataOwnership,
              let version = runtime.application.storageAuthorityVersion(for: profileKey),
              let source = store.pageSource as? ChromiumStoredPages, let attachment = store.pageSourceAttachmentID,
              let tabID = store.focusedID, let page = source.cachedExtensionPage(tabID: tabID, ownerID: ownerID),
              let ticket = source.permissionTicket(for: page, ownerID: ownerID), ticket.binding.context.profileID == profileID else {
            return false
        }
        let identity = BrowserPagePresentationIdentity(source: ObjectIdentifier(source), attachment: attachment, binding: ticket.binding)
        guard let mount = NativePageHost.cachedPermissionLease(identity: identity, window: window),
              let directories = try? EngineProfileDirectories(root: runtime.application.root),
              let directory = try? directories.url(for: profileKey).path else { return false }

        func current() -> Bool {
            !EngineNativeEvents.isDelivering && ownsWindow() && !host.terminalCleanupComplete &&
                (NSApp.delegate as? BrowserApplicationUI)?.host === host &&
                host.windows[window] === store && window.isVisible && !window.isMiniaturized &&
                session.phase == .open && !session.isPrivate && native.window === window &&
                runtime.application.storageAuthorityVersion(for: profileKey) == version &&
                store.acceptsNewRuntimeWork && store.nativeProfileAuthorityValid && store.nativeProfileBindingReady &&
                !store.isPrivate && store.extensionPopupProfileID == nil && store.metadataWriter === writer &&
                writer.acceptsNewRuntimeWork && writer.savingEnabled && !writer.awaitingInitialMetadata &&
                writer.metadataOwnership === lease && writer.persistedProfileIDs.contains(profileID) &&
                !store.profileUnavailable(profileID) && store.activeProfileID == profileID &&
                store.pageSource === source && store.pageSourceOwnerID == ownerID && store.pageSourceAttachmentID == attachment
        }
        func originalSelection() -> Bool {
            current() && store.space.id == spaceID && store.focusedID == tabID && store.tabSelectionGeneration == selection &&
                !store.commandVisible && !store.onboardingVisible && store.primaryPeekView == nil && store.quickPeekView(tabID) == nil &&
                (store.windowGroup?.presentation(tabID: tabID, in: store) ?? .owned) == .owned
        }
        func originalDocument() -> Bool {
            originalSelection() && source.permissionTicketIsCurrent(ticket, page: page) && mount.isCurrent()
        }
        guard originalDocument(), (try? lease.validate()) != nil,
              source.permissionPage(ticket) === page, session.activePage === page,
              let profile = page.profile, !profile.destroyed, !profile.offTheRecord, profile.path == directory,
              NativePageHost.isPresentedForPermission(page.view, identity: identity, window: window),
              session.surface.activeProfile === profile, originalDocument(), NSApp.keyWindow === sheet,
              window.attachedSheet === sheet, store.presentedPanel == panel else { return false }

        pending.insert(ownerID)
        store.presentedPanel = nil
        Task { @MainActor in
            defer { pending.remove(ownerID); completed() }
            let clock = ContinuousClock()
            let dismissalDeadline = clock.now.advanced(by: .seconds(2))
            while clock.now < dismissalDeadline, originalDocument(), NSApp.isActive, store.presentedPanel == nil,
                  window.attachedSheet == nil || window.attachedSheet === sheet,
                  NSApp.keyWindow == nil || NSApp.keyWindow === sheet || NSApp.keyWindow === window {
                if window.attachedSheet == nil, window.isKeyWindow { break }
                try? await Task.sleep(for: .milliseconds(20))
            }
            guard originalDocument(), NSApp.isActive, window.isKeyWindow, NSApp.keyWindow === window,
                  window.attachedSheet == nil, store.presentedPanel == nil else {
                if originalSelection() { store.message = "Couldn’t open \(control.title) in this window." }
                return
            }

            let observation = FocusObservation()
            let lostKey = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { _ in
                MainActor.assumeIsolated { observation.revoked = true }
            }
            let modal = store.$presentedPanel.dropFirst().sink { if $0 != nil { observation.revoked = true } }
            defer { NotificationCenter.default.removeObserver(lostKey); modal.cancel() }
            @MainActor func foreground() -> Bool {
                !observation.revoked && current() && NSApp.isActive && window.isKeyWindow && NSApp.keyWindow === window &&
                    host.activeBrowserWindow === window && window.attachedSheet == nil && store.presentedPanel == nil
            }
            guard (try? lease.validate()) != nil, source.permissionPage(ticket) === page,
                  session.activePage === page, session.surface.activeProfile === profile,
                  page.profile === profile, !profile.destroyed, !profile.offTheRecord, profile.path == directory,
                  NativePageHost.isPresentedForPermission(page.view, identity: identity, window: window),
                  originalDocument(), foreground() else {
                if originalSelection(), foreground() { store.message = "Couldn’t open \(control.title) in this window." }
                return
            }
            guard session.surface.owner.executeChromeCommand(control.commandID, profile: profile) else {
                if originalSelection(), foreground() { store.message = "Couldn’t open \(control.title) in this profile." }
                return
            }

            let deadline = clock.now.advanced(by: .seconds(4))
            while clock.now < deadline, originalSelection(), foreground() {
                if let target = session.activePage, target.profile === profile, !target.closed, !target.loading,
                   let context = session.context(for: target), context.profileID == profileID,
                   context.ownerID == ownerID, !context.isPrivate {
                    let document = target.committedDocumentCount
                    @MainActor func destinationIsCurrent() -> Bool {
                        guard !target.closed, target.profile === profile, !profile.destroyed, !target.loading,
                              target.committedDocumentCount == document,
                              control.matches(origin: target.committedOrigin, entries: target.navigationEntries),
                              target.committedDocumentCount == document, session.activePage === target,
                              session.context(for: target) == context else { return false }
                        return foreground()
                    }
                    if destinationIsCurrent(), originalSelection(), (try? lease.validate()) != nil {
                        do {
                            let id: UUID
                            if let represented = source.knownTabID(for: target) {
                                guard store.profileID(for: represented) == profileID,
                                      source.permissionTicket(for: target, ownerID: ownerID)?.binding.context == context,
                                      (store.windowGroup?.presentation(tabID: represented, in: store) ?? .owned) == .owned else {
                                    throw BrowserPageSourceError.wrongScope
                                }
                                id = represented
                            } else {
                                let value = BrowserCore.Tab(title: control.title, url: control.path)
                                var staged: StoredPageBinding?
                                do {
                                    _ = try store.importNativeWindowPage(value, profileID: profileID, source: source, ownerID: ownerID,
                                        selected: false, destinationSpaceID: spaceID,
                                        validating: { originalSelection() && foreground() },
                                        bind: { tabID in
                                            guard destinationIsCurrent(), originalSelection() else { throw BrowserPageSourceError.unavailable }
                                            let binding = try source.bind(tabID: tabID, page: target, in: native)
                                            staged = binding
                                            guard destinationIsCurrent(), originalSelection() else { throw BrowserPageSourceError.unavailable }
                                            return binding
                                        })
                                } catch {
                                    if let staged, store.tab(value.id) == nil, source.isCurrent(staged) { _ = source.unbind(staged) }
                                    throw error
                                }
                                id = value.id
                            }
                            guard let destination = store.session.spaces.first(where: { $0.tabs.contains(where: { $0.id == id }) }),
                                  destination.effectiveProfileID == profileID, destinationIsCurrent(), originalSelection() else { return }
                            if store.space.id != destination.id {
                                store.selectSpace(destination.id, recordingVisit: false)
                                guard destinationIsCurrent(), store.space.id == destination.id else { return }
                            }
                            if store.focusedID != id { store.select(id) }
                            let selected = store.tabSelectionGeneration
                            while clock.now < deadline, foreground(), store.focusedID == id, store.tabSelectionGeneration == selected {
                                if let presentation = store.pagePresentation(forTabID: id),
                                   presentation.binding.context == context, let mounted = presentation.resolve(),
                                   mounted.view === target.view, mounted.window === window,
                                   NativePageHost.isPresentedForPermission(mounted.view, identity: presentation.identity, window: window),
                                   destinationIsCurrent(), store.focusedID == id, store.tabSelectionGeneration == selected { return }
                                try? await Task.sleep(for: .milliseconds(25))
                            }
                            if foreground(), store.focusedID == id, store.tabSelectionGeneration == selected {
                                store.message = "Couldn’t show \(control.title) in this window."
                            }
                            return
                        } catch {
                            break
                        }
                    }
                }
                try? await Task.sleep(for: .milliseconds(25))
            }
            if originalSelection(), foreground() { store.message = "Couldn’t open \(control.title) in this window." }
        }
        return true
    }
}
#endif
