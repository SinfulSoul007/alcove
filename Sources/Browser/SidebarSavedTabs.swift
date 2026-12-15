import SwiftUI
import BrowserCore

enum SidebarFolderLinkFormat {
    case plainText, markdown
}

enum SidebarSavedSelection: Equatable {
    case shelf
    case folder(String)
}

fileprivate enum SidebarSavedRowID: Hashable {
    case tab(UUID)
    case folder(String)
    case emptyFolder(String)
}

fileprivate enum SidebarSavedRow: Identifiable {
    case tab(BrowserCore.Tab, depth: Int)
    case folder(SidebarFolderTree.Row)
    case emptyFolder(SidebarFolderTree.Row)

    var id: SidebarSavedRowID {
        switch self {
        case .tab(let tab, _): return tab.savedRowID
        case .folder(let folder): return folder.savedRowID
        case .emptyFolder(let folder): return .emptyFolder(folder.name)
        }
    }
}

private extension BrowserCore.Tab {
    var savedRowID: SidebarSavedRowID { .tab(id) }
}

private extension SidebarFolderTree.Row {
    var savedRowID: SidebarSavedRowID { .folder(name) }
}

/// The tab lists depend on the active Space. The sidebar can reuse them at any size.
final class SidebarSpaceLists {
    let space: Space
    let today: [BrowserCore.Tab]
    let todayPositions: [UUID: Int]
    let saved: SidebarSavedLayout

    init(space: Space) {
        self.space = space
        today = space.tabs.filter { !$0.pinned && !$0.url.isEmpty }
        todayPositions = sidebarTabPositions(today)
        saved = SidebarSavedLayout(space: space)
    }
}

struct SidebarSavedLayout {
    let spaceID: UUID
    let tree: SidebarFolderTree
    let topLevelTabs: [BrowserCore.Tab]
    let tabsByFolder: [String: [BrowserCore.Tab]]
    let folders: [SidebarFolderTree.Row]
    fileprivate let rows: [SidebarSavedRow]
    fileprivate let visiblePositions: [SidebarSavedRowID: Int]
    private let collapsedFolders: Set<String>
    private let visibleTabCount: Int
    private let emptyFolderCount: Int

    init(space: Space, collapsed: Set<String>? = nil) {
        let tree = SidebarFolderTree(space: space)
        let collapsedFolders = collapsed ?? Set(space.collapsedFolders ?? [])
        let folders = tree.visibleFolders(collapsed: collapsedFolders)
        let grouped = Dictionary(grouping: space.tabs.filter { $0.pinned && $0.favorite != true }, by: \.folder)
        let byFolder = Dictionary(uniqueKeysWithValues: grouped.compactMap { name, tabs in
            name.map { ($0, tabs) }
        })
        spaceID = space.id
        self.tree = tree
        self.collapsedFolders = collapsedFolders
        self.folders = folders
        topLevelTabs = grouped[nil] ?? []
        tabsByFolder = byFolder

        var rows = topLevelTabs.map { SidebarSavedRow.tab($0, depth: 0) }
        var visibleRows = topLevelTabs.map(\.savedRowID)
        var tabCount = topLevelTabs.count
        var emptyFolders = 0
        for folder in folders {
            rows.append(.folder(folder))
            visibleRows.append(folder.savedRowID)
            guard folder.expanded else { continue }
            let folderTabs = byFolder[folder.name, default: []]
            rows.append(contentsOf: folderTabs.map { .tab($0, depth: folder.depth + 1) })
            visibleRows.append(contentsOf: folderTabs.map(\.savedRowID))
            tabCount += folderTabs.count
            if folderTabs.isEmpty && tree.children(of: folder.name).isEmpty {
                emptyFolders += 1
                rows.append(.emptyFolder(folder))
            }
        }
        self.rows = rows
        visibleTabCount = tabCount
        visiblePositions = Dictionary(visibleRows.enumerated().map { ($0.element, $0.offset) },
                                      uniquingKeysWith: { first, _ in first })
        emptyFolderCount = emptyFolders
    }

    func height(rowHeight: Double) -> Double {
        Double(visibleTabCount) * (rowHeight + 3) + Double(folders.count) * 35 + Double(emptyFolderCount) * 24 + 8
    }

    func collapsedSelection(for tab: BrowserCore.Tab?, shelfCollapsed: Bool) -> SidebarSavedSelection? {
        guard let tab, tab.pinned, tab.favorite != true else { return nil }
        if shelfCollapsed { return .shelf }
        guard let folder = tab.folder,
              let visibleAncestor = tree.path(to: folder).first(where: collapsedFolders.contains) else { return nil }
        return .folder(visibleAncestor)
    }

    func copiedLinks(in folder: String, format: SidebarFolderLinkFormat) -> String? {
        guard tree.names.contains(folder) else { return nil }
        var links: [String] = []
        var pending = [folder]
        while let name = pending.popLast() {
            for tab in tabsByFolder[name, default: []] {
                if let link = Self.formattedLink(for: tab, format: format) { links.append(link) }
            }
            pending.append(contentsOf: tree.children(of: name).reversed())
        }
        return links.isEmpty ? nil : links.joined(separator: "\n")
    }

    private static func formattedLink(for tab: BrowserCore.Tab, format: SidebarFolderLinkFormat) -> String? {
        guard let url = URL(string: tab.homeURL ?? tab.url), let host = QuickBrowseRouting.host(for: url),
              url.user == nil, url.password == nil else { return nil }
        if case .plainText = format { return url.absoluteString }

        let title = tab.sidebarTitle.split { character in
            character.isWhitespace || character.unicodeScalars.contains { $0.value < 32 || $0.value == 127 }
        }.joined(separator: " ")
        let punctuation: Set<Character> = ["\\", "`", "*", "_", "[", "]", "<", ">", "&"]
        let label = (title.isEmpty ? host : title).reduce(into: "") {
            if punctuation.contains($1) { $0.append("\\") }
            $0.append($1)
        }
        return "[\(label)](<\(url.absoluteString)>)"
    }
}

struct SidebarSavedTabs: View {
    @ObservedObject var store: BrowserStore
    let theme: AppearanceTheme
    let appearance: AppearanceSettings
    let motion: Animation?
    let height: Double
    let layout: SidebarSavedLayout
    let collapsed: Bool

    var body: some View {
        let spaceID = layout.spaceID
        let selection = layout.collapsedSelection(for: store.selectedTab, shelfCollapsed: collapsed)
        let showsSelection = selection == .shelf
        VStack(spacing: 0) {
            HStack {
                Button { store.requestPinnedShelfCollapsed(!collapsed, in: spaceID) } label: {
                    HStack(spacing: 5) {
                        Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                            .font(.system(size: 8, weight: .semibold)).frame(width: 8)
                            .accessibilityHidden(true)
                        Text("Pinned").font(.system(size: 11, weight: showsSelection ? .bold : .semibold))
                        Spacer(minLength: 0)
                        if showsSelection { activeTabDot }
                    }.foregroundStyle(showsSelection ? theme.ink : theme.secondaryInk)
                        .frame(height: 26).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("Pinned")
                    .accessibilityValue(disclosureValue(expanded: !collapsed, showsSelection: showsSelection))
                    .help(collapsed ? "Expand Pinned" : "Collapse Pinned")
                    .disabled(!store.canManageSpace(spaceID))
                Button { store.requestNewTabFolder(in: spaceID) } label: {
                    Image(systemName: "folder.badge.plus").font(.system(size: 12)).frame(width: 26, height: 26)
                }.buttonStyle(.plain).help("New Folder").accessibilityLabel("New Folder")
                    .disabled(!store.canManageSpace(spaceID))
            }.padding(.horizontal, 16).frame(height: 26).contentShape(Rectangle())
                .onDrop(of: SidebarTabDrag.dropTypes, delegate: TabDrop(store: store, section: .pinned))
            if !collapsed { pinnedList(in: spaceID, selection: selection) }
        }
    }

    private func pinnedList(in spaceID: UUID, selection: SidebarSavedSelection?) -> some View {
        let empty = layout.topLevelTabs.isEmpty && layout.folders.isEmpty
        let focusedRow: SidebarSavedRowID?
        if case .folder(let name) = selection { focusedRow = .folder(name) }
        else { focusedRow = store.focusedID.map(SidebarSavedRowID.tab) }
        return SidebarTabScrollView(positions: layout.visiblePositions, focusedTab: focusedRow, theme: theme, motion: motion) {
            LazyVStack(alignment: .leading, spacing: 3) {
                // A tab keeps one ForEach parent when its folder changes. Moving
                // between nested ForEach scopes can retain its previous inset.
                ForEach(layout.rows) { row in
                    switch row {
                    case .tab(let tab, let depth):
                        savedRow(tab).padding(.leading, indentation(depth)).sidebarTabScrollTarget(row.id)
                    case .folder(let folder):
                        folderHeader(folder, in: spaceID, showsSelection: selection == .folder(folder.name))
                            .sidebarTabScrollTarget(row.id)
                    case .emptyFolder(let folder):
                        Text("Drop tabs here").font(.system(size: 11))
                            .foregroundStyle(theme.secondaryInk).frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.leading, indentation(folder.depth + 1) + 12).frame(height: 21)
                            .onDrop(of: SidebarTabDrag.dropTypes, delegate: TabDrop(store: store, section: .pinned, folder: folder.name))
                    }
                }
                if empty {
                    Text("Drop tabs here to pin").font(.system(size: 11))
                        .foregroundStyle(theme.secondaryInk).padding(.horizontal, 10)
                        .frame(maxWidth: .infinity, alignment: .leading).frame(height: height)
                } else {
                    Color.clear.frame(height: 8).contentShape(Rectangle())
                }
            }.padding(.horizontal, 8)
        }.frame(height: height).scrollDisabled(empty)
            .scrollIndicators(empty ? .hidden : .automatic)
            .accessibilityLabel("Pinned tabs")
            .onDrop(of: SidebarTabDrag.dropTypes, delegate: TabDrop(store: store, section: .pinned))
    }

    private func indentation(_ depth: Int) -> Double { Double(min(depth, 4)) * 11 }

    private func savedRow(_ tab: BrowserCore.Tab) -> some View {
        SidebarTabRow(tab: tab, spaceID: layout.spaceID, store: store, theme: theme, appearance: appearance, motion: motion)
    }

    private var activeTabDot: some View {
        Circle().fill(theme.accent).frame(width: 6, height: 6)
            .accessibilityHidden(true)
    }

    private func disclosureValue(expanded: Bool, showsSelection: Bool) -> String {
        if expanded { return "Expanded" }
        return showsSelection ? "Collapsed, contains active tab" : "Collapsed"
    }

    private func folderHeader(_ folder: SidebarFolderTree.Row, in spaceID: UUID, showsSelection: Bool) -> some View {
        let name = folder.name
        let path = layout.tree.path(to: name)
        return Button {
            withAnimation(motion) {
                do { try store.setTabFolderExpanded(name, expanded: !folder.expanded, in: spaceID) }
                catch { store.message = error.localizedDescription }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: folder.expanded ? "chevron.down" : "chevron.right")
                    .font(.system(size: 8, weight: .semibold)).frame(width: 9)
                    .foregroundStyle(theme.secondaryInk).accessibilityHidden(true)
                Label {
                    Text(name).foregroundStyle(theme.ink)
                } icon: {
                    Image(systemName: "folder.fill").foregroundStyle(theme.accent)
                }
                    .font(.system(size: 12 * appearance.textScale, weight: showsSelection ? .semibold : .medium))
                    .lineLimit(1)
                if showsSelection {
                    Spacer(minLength: 2)
                    activeTabDot
                }
            }.padding(.leading, indentation(folder.depth) + 9).padding(.trailing, 8)
                .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(path.joined(separator: ", ")))
        .accessibilityValue(disclosureValue(expanded: folder.expanded, showsSelection: showsSelection))
        .help(path.joined(separator: " › "))
        .disabled(!store.canManageSpace(spaceID))
        .onDrag { NSItemProvider(object: SidebarFolderDrag(spaceID: spaceID, name: name).text as NSString) }
        .onDrop(of: SidebarTabDrag.dropTypes, delegate: TabDrop(store: store, section: .pinned, folder: name))
        .contextMenu {
            Button("New Subfolder…") { store.requestNewTabFolder(in: spaceID, parent: name) }
            Button("Rename Folder…") { store.requestRenameTabFolder(name, in: spaceID) }
            Menu("Move Folder") {
                if layout.tree.parents[name] != nil {
                    Button("Top Level") { move(name, under: nil, in: spaceID) }
                }
                ForEach(layout.tree.names.filter { layout.tree.parents[name] != $0 && layout.tree.canMove(name, under: $0) }, id: \.self) { target in
                    Button(layout.tree.path(to: target).joined(separator: " › ")) { move(name, under: target, in: spaceID) }
                }
            }.disabled(layout.tree.parents[name] == nil && !layout.tree.names.contains { layout.tree.canMove(name, under: $0) })
            Divider()
            Button("Copy All Links") { store.copyPinnedFolderLinks(name, in: spaceID, format: .plainText) }
            Button("Copy All Links as Markdown") { store.copyPinnedFolderLinks(name, in: spaceID, format: .markdown) }
            Divider()
            Button("Remove Folder, Keep Contents") {
                do { try store.removeTabFolder(name, in: spaceID) }
                catch { store.message = error.localizedDescription }
            }
        }
    }

    private func move(_ name: String, under parent: String?, in spaceID: UUID) {
        withAnimation(motion) {
            do { try store.moveTabFolder(name, under: parent, in: spaceID) }
            catch { store.message = error.localizedDescription }
        }
    }
}

struct TabFolderDestinations: View {
    @ObservedObject var store: BrowserStore
    let tabID: UUID
    let spaceID: UUID

    var body: some View {
        let tree = store.session.spaces.first(where: { $0.id == spaceID }).map(SidebarFolderTree.init(space:))
        Menu("Move to Folder") {
            ForEach(tree?.visibleFolders(collapsed: []) ?? []) { folder in
                let name = tree?.path(to: folder.name).joined(separator: " › ") ?? folder.name
                Button { move(to: folder.name) } label: {
                    if store.tab(tabID)?.folder == folder.name { Label(name, systemImage: "checkmark") }
                    else { Text(name) }
                }
            }
            if store.tab(tabID)?.folder != nil { Button("Ungrouped") { move(to: nil) } }
            Divider()
            Button("New Folder…") { store.requestNewTabFolder(in: spaceID, adding: tabID) }
        }.disabled(!store.canManageSpace(spaceID))
    }

    private func move(to name: String?) {
        do { try store.moveTabToFolder(tabID, folder: name, in: spaceID) }
        catch { store.message = error.localizedDescription }
    }
}
