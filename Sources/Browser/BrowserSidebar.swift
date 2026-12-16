import AppKit
import SwiftUI
import WebKit
import UniformTypeIdentifiers
import BrowserCore

/// Keep the resting viewport aligned to the tile grid. The 25-point badge
/// retains at least four points of space above and below in a compact row.
struct SidebarFavoriteGrid {
    static let gap = 7.0
    let tileHeight: Double
    let height: Double

    init(count: Int, columns: Int, budget: Double) {
        let rows = (count + columns - 1) / columns
        let pitch = 33 + Self.gap
        let limit = min(4, Double(rows))
        let visible = min(limit, max(1, floor((budget + Self.gap) / pitch)))
        guard visible > 0 else {
            tileHeight = 48
            height = 0
            return
        }
        tileHeight = min(48, max(33, floor((budget + Self.gap) / visible) - Self.gap))
        height = min(budget, visible * (tileHeight + Self.gap) - Self.gap)
    }
}

/// Keep keyboard focus on the same control as a floating panel docks.
private struct SidebarDockButton: NSViewRepresentable {
    let store: BrowserStore
    let reveal: SidebarRevealController
    let pinned: Bool
    let pendingHide: Bool
    let enabled: Bool
    let ink: Color

    final class Control: NSButton {
        weak var store: BrowserStore?
        weak var reveal: SidebarRevealController?
        var pinsSidebar = false
        private var acceptsAction = false

        func updateAvailability(_ enabled: Bool) {
            acceptsAction = enabled
            guard !enabled, window?.firstResponder === self else {
                if isEnabled != enabled { isEnabled = enabled }
                return
            }
            // Disabling a focused NSButton makes AppKit walk the key view loop.
            // Wait until the SwiftUI layout that hid the panel has completed.
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.acceptsAction else { return }
                if let window = self.window, window.firstResponder === self { window.makeFirstResponder(nil) }
                if !self.acceptsAction { self.isEnabled = false }
            }
        }

        @objc func activate() {
            guard acceptsAction, isEnabled, let store, store.sidebarVisible != pinsSidebar else { return }
            if !pinsSidebar, let window, window.firstResponder === self { window.makeFirstResponder(nil) }
            store.sidebarVisible = pinsSidebar
        }
        override func becomeFirstResponder() -> Bool {
            let accepted = super.becomeFirstResponder()
            if accepted { reveal?.setKeyboardFocus(true, source: self) }
            return accepted
        }
        override func resignFirstResponder() -> Bool {
            let accepted = super.resignFirstResponder()
            if accepted { reveal?.setKeyboardFocus(false, source: self) }
            return accepted
        }
    }

    func makeNSView(context: Context) -> Control {
        let button = Control()
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.symbolConfiguration = .init(pointSize: 12, weight: .medium)
        button.target = button
        button.action = #selector(Control.activate)
        return button
    }

    func updateNSView(_ button: Control, context: Context) {
        button.store = store
        button.reveal = reveal
        button.pinsSidebar = !pinned
        button.updateAvailability(enabled)
        button.contentTintColor = NSColor(ink)
        let title = pendingHide ? "Cancel Hiding Sidebar" : (pinned ? "Hide Sidebar" : "Pin Sidebar")
        if button.toolTip != title {
            let icon = pendingHide ? "arrow.uturn.backward" : (pinned ? "sidebar.left" : "pin")
            button.image = NSImage(systemSymbolName: icon, accessibilityDescription: title)
            button.setAccessibilityLabel(title)
            button.toolTip = title
        }
    }

    static func dismantleNSView(_ button: Control, coordinator: ()) {
        button.reveal?.setKeyboardFocus(false, source: button)
        button.store = nil
    }
}

extension BrowserStore {
    var sidebarInteractionBlocked: Bool {
        commandVisible || onboardingVisible || primaryPeekView != nil ||
            presentedPanel != nil || visibleRecentTabSwitcher != nil
    }
}

private struct SidebarSpaceHeading: View {
    @Environment(\.sidebarSpacePreview) private var preview
    @ObservedObject var store: BrowserStore
    let theme: AppearanceTheme

    var body: some View {
        let current = store.space.name.isEmpty ? "Space" : store.space.name
        let destination = preview.flatMap { cue in
            store.session.spaces.first(where: { $0.id == cue.destination }).map { $0.name.isEmpty ? "Space" : $0.name }
        }
        HStack(spacing: 6) {
            if let preview, let destination {
                let arrow = preview.forward ? "arrow.right.circle" : "arrow.left.circle"
                let origin = Text(current).foregroundStyle(theme.secondaryInk)
                let incoming = Text(destination).foregroundStyle(theme.ink)
                if preview.forward { origin } else { incoming }
                Image(systemName: preview.ready ? arrow + ".fill" : arrow)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(preview.ready ? theme.ink : theme.secondaryInk)
                    .accessibilityHidden(true)
                    .fixedSize()
                if preview.forward { incoming } else { origin }
            } else {
                Text(current).foregroundStyle(theme.ink)
            }
        }
        .font(.system(size: 12, weight: .semibold))
        .lineLimit(1)
        // Animate the shelf returning, without crossfading two copies of its title.
        .animation(nil, value: preview)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(current)
        .accessibilityValue(destination.map { preview?.ready == true ? "Release to switch to " + $0 : "Swipe toward " + $0 } ?? "")
    }
}

/// The complete sidebar keeps its native tracking and chrome models owned by
/// BrowserUI, while its layout has a separate SwiftUI dependency boundary.
struct BrowserSidebar: View {
    @ObservedObject var store: BrowserStore
    @ObservedObject var chrome: NativeWindowChrome
    @ObservedObject var reveal: SidebarRevealController
    @ObservedObject private var miniPlayer: SidebarMiniPlayerController
    @EnvironmentObject private var updates: UpdateController
    let width: Double
    let windowHeight: Double
    let motion: Animation?
    let interactionBlocked: Bool
    let resizing: Bool
    let pendingHide: Bool
    let showsExtensionControls: Bool
    init(store: BrowserStore, chrome: NativeWindowChrome, reveal: SidebarRevealController,
         width: Double, windowHeight: Double, motion: Animation?, interactionBlocked: Bool, resizing: Bool,
         pendingHide: Bool = false, showsExtensionControls: Bool? = nil) {
        self.pendingHide = pendingHide
        self.showsExtensionControls = showsExtensionControls ?? (store.sidebarVisible || pendingHide)
        self.store = store; self.chrome = chrome; self.reveal = reveal
        self.width = width; self.windowHeight = windowHeight; self.motion = motion
        self.interactionBlocked = interactionBlocked; self.resizing = resizing
        self.miniPlayer = store.sidebarMiniPlayer
    }
    private var showsMiniPlayer: Bool {
        guard let entry = miniPlayer.entry else { return false }
        return entry.profileID == store.activeProfileID && !store.visiblePaneIDs.contains(entry.owningTabID) &&
            store.sidebarPlaybackView(entry) != nil
    }
    private struct MiniPlayerContext: Hashable {
        let profile: UUID
        let visiblePanes: Set<UUID>
    }
    private var theme: AppearanceTheme { store.activeTheme }
    private var appearance: AppearanceSettings { store.appearance }
    private var nearbySpaces: SidebarSpaceSwipeRegion.Spaces {
        let spaces = store.session.spaces
        let index = store.spaceIndex
        return .init(current: store.space.id,
                     previous: index > spaces.startIndex ? spaces[index - 1].id : nil,
                     next: index + 1 < spaces.endIndex ? spaces[index + 1].id : nil)
    }

    private var canSwipeSpaces: Bool {
        (store.sidebarVisible || reveal.revealed) && !interactionBlocked &&
            store.boostPicker == nil && !store.profileDataOperationInProgress && !resizing
    }

    var body: some View {
        let swipeSpaces = nearbySpaces
        let lists = store.sidebarLists
        let space = lists.space
        let today = lists.today
        let favorites = store.favorites
        let columns = appearance.columns(for: width)
        let hasMiniPlayer = showsMiniPlayer
        // Reserve chrome, both section headers and the footer before dividing the scrollable space.
        let pool = max(0, windowHeight - chrome.height - 197 - (favorites.isEmpty ? 0 : 8) - (hasMiniPlayer ? 72 : 0))
        let rowHeight = appearance.rowHeight + 3
        let pinnedCollapsed = space.pinnedShelfCollapsed == true
        let pinnedDemand = pinnedCollapsed ? 0 : max(32, lists.saved.height(rowHeight: appearance.rowHeight))
        let todayDemand = max(32, Double(today.count) * rowHeight)
        let favoriteBudget = max(pool * 0.30, pool - pinnedDemand - todayDemand)
        let grid = SidebarFavoriteGrid(count: favorites.count, columns: columns, budget: favoriteBudget)
        let remaining = pool - grid.height
        // Keep the shelves separately scrollable and let them use space Today doesn't need.
        let pinnedBudget = max(min(260, remaining * 0.5), remaining - todayDemand)
        let pinnedHeight = min(pinnedDemand, pinnedBudget)
        let chromeLeading = max(10, Double(chrome.leadingEdge))
        let chromeTrailing = 10.0
        let availableChrome = max(0, width - chromeLeading - chromeTrailing)
        let navigationButtonsWidth = 4 * 20.0
        let extensionsWidth = 22.0
        // Use the extra space between the buttons before moving Extensions
        // beside the address. Keep all five hit targets at their normal size.
        let fiveButtonGap = (availableChrome - navigationButtonsWidth - extensionsWidth) / 4
        let extensionsInTitlebar = fiveButtonGap >= 4
        let chromeSpacing = max(0, min(7, extensionsInTitlebar ? fiveButtonGap : (availableChrome - navigationButtonsWidth) / 3))
        let navigation = store.primaryPageBackend?.navigationSnapshot?.state
        let address = store.primaryWebsiteView?.url ?? store.sidebarAddressURL
        let isWebsite = address.flatMap(QuickBrowseRouting.host(for:)) != nil
        let extensions = ExtensionControls(store: store, web: store.primaryWebsiteView)
            .frame(width: extensionsWidth, height: 26)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: chromeSpacing) {
                SidebarDockButton(store: store, reveal: reveal, pinned: store.sidebarVisible, pendingHide: pendingHide,
                                  enabled: !interactionBlocked && (store.sidebarVisible || reveal.revealed || pendingHide),
                                  ink: theme.ink)
                    .frame(width: 20, height: 24).opacity(0.65)
                mini("arrow.left", "Back") { store.primaryPageBackend?.navigate(.back) }.disabled(navigation?.canGoBack != true)
                mini("arrow.right", "Forward") { store.primaryPageBackend?.navigate(.forward) }.disabled(navigation?.canGoForward != true)
                mini(navigation?.isLoading == true ? "xmark" : "arrow.clockwise", "Reload / Stop") { store.primaryPageBackend?.navigate(.reloadOrStop) }
                if extensionsInTitlebar && showsExtensionControls { extensions }
            }.padding(.leading, chromeLeading).padding(.trailing, chromeTrailing)
                .frame(maxWidth: .infinity, alignment: .leading).frame(height: chrome.height)
                .background(NativeChromeReader(chrome: chrome))
            HStack(spacing: extensionsInTitlebar ? 8 : 4) {
                BrowserAddressControl(store: store, inTitlebar: false, compactInsets: !extensionsInTitlebar)
                ReaderControl(store: store, web: store.primaryPeekView ?? store.currentView)
                if !extensionsInTitlebar && showsExtensionControls { extensions }
            }.padding(.horizontal, 8).padding(.bottom, 8)
            VStack(alignment: .leading, spacing: 0) {
                if !favorites.isEmpty {
                    SidebarTabScrollView(positions: sidebarTabPositions(favorites), focusedTab: store.focusedID,
                                         theme: theme, motion: motion, showsIndicators: false) {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: SidebarFavoriteGrid.gap), count: columns),
                              spacing: SidebarFavoriteGrid.gap) {
                        ForEach(favorites) { tab in
                            let actions = tab.pinned ? store.pinnedAddressActions(for: tab.id) : .unavailable
                            Button { store.selectAny(tab.id) } label: {
                                SiteBadge(url: tab.homeURL ?? tab.url, large: true, image: appearance.showFavicons ? store.siteIcons[tab.id] : nil)
                                    .frame(maxWidth: .infinity).frame(height: grid.tileHeight)
                                    .background(store.focusedID == tab.id ? theme.selected : theme.tile, in: RoundedRectangle(cornerRadius: 10))
                            }.buttonStyle(.plain).help(tab.sidebarTitle).accessibilityLabel(tab.sidebarTitle)
                                .onDrag { store.beginSidebarTabDrag(tab.id) }.contextMenu {
                                    PinnedAddressMenu(store: store, tabID: tab.id, actions: actions)
                                    Button("Rename Tab…") { store.requestRenameSidebarTab(tab.id) }.disabled(!store.canModifyLocalMetadata)
                                    LocalTitleRestoreAction(store: store, tabID: tab.id)
                                    if tab.customTitle != nil {
                                        Button("Restore Tab Name") { store.restoreSidebarTabName(tab.id) }.disabled(!store.canModifyLocalMetadata)
                                    }
                                    SidebarTabAudioMenu(store:store,tabID:tab.id)
                                    Button("Duplicate Tab") { store.duplicateSidebarTab(tab.id) }.disabled(!store.canDuplicateSidebarTab(tab.id))
                                    TabFolderDestinations(store: store, tabID: tab.id, spaceID: store.space.id)
                                    Button("Remove from Favorites") { store.toggleFavorite(tab.id) }.disabled(!store.canModifyLocalMetadata)
                                    Button("Remove from Sidebar") { store.removeFromSidebar(tab.id) }.disabled(!store.canModifyLocalMetadata)
                                }
                                .overlay(alignment: .topTrailing) {
                                    if tab.homeURL != tab.url && actions.canReturn {
                                        PinnedAddressButton(store: store, tabID: tab.id, accent: theme.accent)
                                            .padding(4)
                                    }
                                }
                                .sidebarTabScrollTarget(tab.id)
                        }
                    }
                    }.frame(height: grid.height).accessibilityLabel("Favorites").padding(.horizontal, 8).padding(.bottom, 8).onDrop(of: SidebarTabDrag.dropTypes, delegate: TabDrop(store: store, section: .favorites))
                }
                HStack {
                    SidebarSpaceHeading(store: store, theme: theme)
                    Spacer()
                    Menu {
                        Button("Manage Spaces…") { store.showSpacesManager() }
                        Button("Rename Space…") { store.requestRenameSpace(store.space.id) }.disabled(!store.canManageSpace(store.space.id))
                        Button("New Space…") { store.requestNewSpace() }.disabled(!store.canModifyLocalMetadata || store.profileDataOperationInProgress || (!store.isPrivate && store.profileUnavailable(store.activeProfileID)))
                        Button("Customize…") { store.appearanceVisible = true }.disabled(!store.canModifyLocalMetadata)
                        Button("Boost This Site…") { do { try store.requestBoostEditor(for: store.primaryPeekView ?? store.currentView) } catch { store.message = error.localizedDescription } }
                        Button("Extensions…") {store.requestExtensionManager()}
                        Menu("Theme") {
                            if !store.savedThemes.isEmpty {
                                Section("My Themes") {
                                    ForEach(store.savedThemes) { item in
                                        Button {
                                            do { try withAnimation(motion) { try store.applyTheme(item, to: space.id) } }
                                            catch { store.message = error.localizedDescription }
                                        } label: {
                                            if item.palette == theme.palette { Label(item.name, systemImage: "checkmark") }
                                            else { Text(item.name) }
                                        }
                                    }
                                }
                            }
                            ForEach(SidebarTheme.allCases) { choice in
                                Button(choice.name) {
                                    guard store.space.id == space.id, store.canManageSpace(space.id) else { return }
                                    withAnimation(motion) { store.setTheme(choice) }
                                }
                            }
                        }.disabled(!store.canManageSpace(space.id))
                        Button("Split View") { store.toggleSplit() }
                        Button("Bookmark Page") { store.addBookmark() }
                            .disabled(store.isPrivate || !store.savingEnabled || store.profileUnavailable(store.activeProfileID) ||
                                      store.profileDataOperationInProgress || (store.pageEngine == .chromium && !isWebsite))
                        spaceProfileMenu
                    } label: { Image(systemName: "ellipsis") }.menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 20).accessibilityLabel("Space settings")
                }.padding(.horizontal, 16).frame(height: 36)
                SidebarSavedTabs(store: store, theme: theme, appearance: appearance, motion: motion,
                                 height: pinnedHeight, layout: lists.saved, collapsed: pinnedCollapsed)
                Rectangle().fill(theme.ink.opacity(0.12)).frame(height: 1).padding(.horizontal, 18).padding(.vertical, 6)
                HStack {
                    Text("Today").font(.system(size: 11, weight: .semibold)).foregroundStyle(theme.secondaryInk)
                    Spacer(minLength: 4)
                    if !today.isEmpty {
                        Button("Clear") { store.clearTodayTabs() }
                            .font(.system(size: 11)).buttonStyle(.plain).foregroundStyle(theme.secondaryInk)
                            .disabled(store.clearingToday).help("Close inactive Today tabs")
                    }
                    Button { store.showCommand(new: true) } label: {
                        Label("New Tab", systemImage: "plus").font(.system(size: 12, weight: .medium))
                    }.buttonStyle(.plain).help("New Tab (⌘T)")
                }.padding(.horizontal, 18).frame(height: 32).onDrop(of: SidebarTabDrag.dropTypes, delegate: TabDrop(store: store, section: .today))
                SidebarTabScrollView(positions: lists.todayPositions, focusedTab: store.focusedID, theme: theme, motion: motion) {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        ForEach(today) { tab in
                            SidebarTabRow(tab: tab, spaceID: space.id, store: store, theme: theme, appearance: appearance, motion: motion)
                                .sidebarTabScrollTarget(tab.id)
                        }
                    }.padding(.horizontal, 8)
                }.accessibilityLabel("Today tabs").onDrop(of: SidebarTabDrag.dropTypes, delegate: TabDrop(store: store, section: .today))
            }.animation(motion, value: pinnedCollapsed).modifier(SidebarSpaceSwipeRegion(
                spaces: swipeSpaces,
                reveal: reveal,
                enabled: canSwipeSpaces,
                motion: motion,
                select: { destination in
                    // A keyboard shortcut can open an overlay before SwiftUI updates this gesture.
                    guard nearbySpaces == swipeSpaces, canSwipeSpaces, !store.sidebarInteractionBlocked else { return }
                    store.selectSpace(destination)
                }
            ))
            if hasMiniPlayer, let target = miniPlayer.target {
                SidebarMiniPlayerControls(player: miniPlayer, target: target, title: target.entry.title, paused: miniPlayer.paused,
                    busy: miniPlayer.busy, enabled: !interactionBlocked && (store.sidebarVisible || reveal.revealed), textScale: appearance.textScale,
                    color: NSColor(theme.ink), focusChanged: { reveal.setKeyboardFocus($0, source: $1) })
                    .id(target.id)
                    .frame(height: 56)
                    .background(theme.tile, in: RoundedRectangle(cornerRadius: 10))
                    .padding(.horizontal, 8).padding(.vertical, 8)
                    // Ownership changes retire native controls immediately;
                    // outgoing cards must not overlap the next session's taps.
                    .transition(.identity)
                    .transaction { $0.animation = nil; $0.disablesAnimations = true }
            }
            HStack(spacing: 8) {
                HStack(spacing: 4) {
                    mini("archivebox", "Library") { store.libraryVisible = true }
                    SidebarPlaybackButton(store: store)
                    if store.hasDownloadsForActiveProfile {
                        mini("square.and.arrow.down", "Show Downloads") { store.showDownloads() }
                            .accessibilityLabel("Show Downloads")
                    }
                    if updates.offer != nil { mini("arrow.down.circle.fill", "An Alcove update is available") { store.updatesVisible = true }.foregroundStyle(theme.accent) }
                }
                Spacer(minLength: 0)
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 5) {
                            ForEach(Array(store.session.spaces.enumerated()), id: \.element.id) { index, space in
                                Button { store.selectSpace(space.id) } label: {
                                    let selected = store.session.selectedSpace == space.id
                                    Image(systemName: space.icon ?? SpaceSymbol.defaultName(at:index))
                                        .font(.system(size: 11, weight: selected ? .semibold : .regular))
                                        .foregroundStyle(selected ? theme.ink : theme.secondaryInk)
                                        .frame(width: 24, height: 24)
                                        .background(selected ? theme.selected : .clear, in: RoundedRectangle(cornerRadius: 7))
                                        .contentShape(Rectangle())
                                }.buttonStyle(.plain).help(store.isPrivate ? space.name : "\(space.name) · \(store.profiles.first(where: { $0.id == space.effectiveProfileID })?.name ?? "Profile")").id(space.id)
                                    .accessibilityLabel(space.name)
                                    .accessibilityAddTraits(store.session.selectedSpace == space.id ? .isSelected : [])
                                    .onDrag { NSItemProvider(object:("alcove-space:" + space.id.uuidString) as NSString) }
                                    .onDrop(of: SidebarTabDrag.dropTypes, delegate: SpaceDrop(store:store,target:space.id))
                                    .contextMenu { SpaceActionItems(store:store,spaceID:space.id) }
                            }
                        }.frame(minHeight: 26)
                    }
                    // The toolbar buttons also change the available width. On
                    // first layout or a resize, move only far enough to fit the
                    // selected icon. Ordinary scrolling leaves the width alone.
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                        guard width > 0 else { return }
                        withAnimation(nil) { proxy.scrollTo(store.session.selectedSpace) }
                    }
                    .onChange(of: store.session.selectedSpace) { _, id in
                        withAnimation(motion) { proxy.scrollTo(id, anchor: .center) }
                    }
                    .onChange(of: store.session.spaces.map(\.id)) { _, _ in
                        proxy.scrollTo(store.session.selectedSpace, anchor: .center)
                    }
                }
                Spacer(minLength: 0)
                Menu { Button("New Easel") { store.requestNewEasel() }.disabled(!store.canManageSpace(store.space.id)); Button("Capture Page to Easel…") { store.requestPageCapture() }.disabled(!store.canRequestPageCapture); Divider(); Button("Manage Spaces…") { store.showSpacesManager() }; Button("Recently Deleted Spaces") { store.showSpacesManager(deleted:true) }; spaceProfileMenu; Button("New Space…") { store.requestNewSpace() }.disabled(!store.canModifyLocalMetadata || store.profileDataOperationInProgress || (!store.isPrivate && store.profileUnavailable(store.activeProfileID))); Button("Settings…") { store.settingsVisible = true }; Button("Customize…") { store.appearanceVisible = true }.disabled(!store.canModifyLocalMetadata); ForEach(store.session.spaces) { s in Button(s.name) { store.selectSpace(s.id) } } } label: { Image(systemName: "plus").font(.system(size: 15)) }.menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 20).accessibilityLabel("Create an Easel, manage Spaces and settings")
            }.padding(.horizontal, 14).frame(height: 42)
        }.padding(.bottom, 4)
            .task(id: MiniPlayerContext(profile: store.activeProfileID, visiblePanes: Set(store.visiblePaneIDs))) {
                while !Task.isCancelled {
                    await miniPlayer.refresh()
                    try? await Task.sleep(for: .seconds(2))
                }
            }
            .onDisappear { miniPlayer.invalidate() }
    }
    @ViewBuilder private var spaceProfileMenu: some View {
        if store.isPrivate { Text("Private · Temporary website storage") }
        else {
            Menu("Profile: \(store.activeProfile.name)") {
                ForEach(store.profiles) { profile in
                    Button { store.requestAssignProfile(profile.id, to: store.space.id) } label: {
                        if profile.id == store.activeProfileID { Label(profile.name, systemImage: "checkmark") }
                        else { Text(profile.name) }
                    }.disabled(!store.canManageProfiles || store.profileUnavailable(profile.id) || store.profileUnavailable(store.activeProfileID) || profile.id == store.activeProfileID)
                }
                Divider()
                Button("Manage Profiles…") { store.profilesVisible = true }
            }
        }
    }
    private func mini(_ icon: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 12, weight: .medium))
                .frame(width: 20, height: 24).contentShape(Rectangle())
        }.buttonStyle(.plain).opacity(0.65).help(help).accessibilityLabel(help)
    }
}
