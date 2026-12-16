import AppKit
import BrowserCore
import WebKit

extension AppDelegate {
    var activeAddressForCopy: URL? {
        guard !EngineNativeEvents.isDelivering, let window = activeBrowserWindow,
              let store = browserStore(in: window) else { return nil }
        let quick = activeQuick
        let profile = quick.flatMap { store.quickProfileID($0.pageID) } ?? store.activeProfileID
        func current() -> Bool {
            !terminalCleanupComplete && activeBrowserWindow === window && browserStore(in: window) === store &&
                window.isVisible && window.attachedSheet == nil && NSApp.keyWindow?.sheetParent == nil &&
                store.acceptsNewRuntimeWork && !store.awaitingInitialMetadata && !store.profileInUse &&
                !store.profileDataOperationInProgress && !store.profileUnavailable(profile) &&
                !store.onboardingVisible && store.presentedPanel == nil
        }
        guard current() else { return nil }
        let address = store.pageEngine == .chromium ? store.focusedCommittedAddress(in: window) : activeWebView?.url
        guard let address, address.user == nil, address.password == nil,
              address.isFileURL || QuickBrowseRouting.host(for: address) != nil, current() else { return nil }
        return address
    }

    @discardableResult func copyActiveAddress(to pasteboard: NSPasteboard) -> Bool {
        pasteboard.writePageAddress(activeAddressForCopy)
    }
}

private extension NSPasteboard {
    func writePageAddress(_ address: URL?) -> Bool {
        guard let address else { return false }
        clearContents()
        return setString(address.absoluteString, forType: .string)
    }
}

extension BrowserStore {
    @discardableResult func copyPrimaryAddress(to pasteboard: NSPasteboard) -> Bool {
        pasteboard.writePageAddress(primaryAddressForCopy?())
    }
    private var canChangeTabMetadata: Bool {
        canModifyLocalMetadata && !isShuttingDown && !profileDataOperationInProgress && (isPrivate || !profileUnavailable(activeProfileID))
    }
    var availableCommands: [BrowserCommand] {
        let addresses = focusedID.map { pinnedAddressActions(for: $0) } ?? .unavailable
        return BrowserCommand.allCases.filter { command in
            switch command {
            case .capturePage: return canRequestPageCapture
            case .exportEaselPNG, .exportEaselHTML: return canModifyLocalMetadata && focusedID.flatMap { easelContext(for: $0) } != nil
            case .reader:
                if pageEngine == .chromium { return nativeReaderAvailable?() == true }
                return (primaryPeekView ?? currentView).map { canToggleReader(for: $0) } ?? false
            case .pin: return canChangeTabMetadata && selectedTab?.url.isEmpty == false
            case .unpin: return canChangeTabMetadata && selectedTab?.pinned == true
            case .favorite: return canChangeTabMetadata && selectedTab?.url.isEmpty == false
            case .unfavorite: return canChangeTabMetadata && selectedTab?.favorite == true
            case .copyURL: return primaryAddressForCopy?() != nil
            case .profiles: return !isPrivate
            case .spaces,.deletedSpaces: return !isShuttingDown && !awaitingInitialMetadata
            case .newSpace,.renameSpace,.deleteSpace,.newFolder,.newEasel: return canManageSpace(space.id)
            case .collapsePinned: return space.pinnedShelfCollapsed != true && canManageSpace(space.id)
            case .expandPinned: return space.pinnedShelfCollapsed == true && canManageSpace(space.id)
            case .renameTab: return focusedID.map { (try? beginSidebarRename($0)) != nil } ?? false
            case .duplicateTab: return focusedID.map(canDuplicateSidebarTab) ?? false
            case .returnToPinnedURL: return addresses.canReturn
            case .returnToPinnedURLKeepingPage: return addresses.canKeepCurrent
            case .editPinnedURL: return addresses.canEdit
            case .useCurrentPinnedURL: return addresses.canUseCurrent
            case .restoreSpace: return canUndoSpaceDeletion
            case .splitLeft, .splitRight, .splitTop, .splitBottom:
                return !isShuttingDown && !awaitingInitialMetadata &&
                    visiblePaneIDs.count < BrowserSplitLayout.maximumPanes && !availableSplitTabs.isEmpty
            case .flipSplit: return splitLayout != nil
            default: return true
            }
        }
    }
    func runCommand(_ command: BrowserCommand) {
        guard availableCommands.contains(command) else { return }
        commandVisible = false; commandOpensNewTab = false
        switch command {
        case .newEasel: requestNewEasel()
        case .capturePage: requestPageCapture()
        case .exportEaselPNG: easelExportRequested?(.png)
        case .exportEaselHTML: easelExportRequested?(.html)
        case .reader:
            if pageEngine == .chromium { nativeReaderRequested?() }
            else if let web = primaryPeekView ?? currentView { toggleReader(web) }
        case .pin: if let tab = selectedTab, !tab.pinned { togglePin(tab.id) }
        case .unpin: if let tab = selectedTab, tab.pinned { togglePin(tab.id) }
        case .favorite: if let tab = selectedTab, tab.favorite != true { toggleFavorite(tab.id) }
        case .unfavorite: if let tab = selectedTab, tab.favorite == true { toggleFavorite(tab.id) }
        case .sidebar: sidebarVisible.toggle()
        case .split: toggleSplit()
        case .splitLeft: addSplit(at: .left)
        case .splitRight: addSplit(at: .right)
        case .splitTop: addSplit(at: .top)
        case .splitBottom: addSplit(at: .bottom)
        case .flipSplit: flipSplit()
        case .library: libraryVisible = true
        case .downloads: showDownloads()
        case .settings: settingsVisible = true
        case .extensions: requestExtensionManager()
        case .profiles: if !isPrivate { profilesVisible = true }
        case .spaces: showSpacesManager()
        case .deletedSpaces: showSpacesManager(deleted:true)
        case .newSpace: requestNewSpace()
        case .newFolder: requestNewTabFolder()
        case .collapsePinned: requestPinnedShelfCollapsed(true, in: space.id)
        case .expandPinned: requestPinnedShelfCollapsed(false, in: space.id)
        case .renameTab: if let id = focusedID { requestRenameSidebarTab(id) }
        case .duplicateTab: if let id = focusedID { duplicateSidebarTab(id) }
        case .returnToPinnedURL: if let id = focusedID { requestReturnToPinnedAddress(id) }
        case .returnToPinnedURLKeepingPage: if let id = focusedID { requestReturnToPinnedAddress(id, keepingCurrentPage: true) }
        case .editPinnedURL: if let id = focusedID { requestPinnedAddressEdit(id) }
        case .useCurrentPinnedURL: if let id = focusedID { requestUseCurrentAddressAsPinned(id) }
        case .renameSpace: requestRenameSpace(space.id)
        case .deleteSpace: requestDeleteSpace(space.id)
        case .restoreSpace: undoSpaceDeletion()
        case .siteSearch: presentedPanel = .siteSearch
        case .linkRouting: presentedPanel = .links
        case .boosts:
            do { try requestBoostEditor(for: primaryPeekView ?? currentView) } catch { message = error.localizedDescription }
        case .copyURL: copyPrimaryAddress(to: .general)
        }
    }
}
