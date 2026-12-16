import Foundation
import BrowserCore

extension BrowserStore {
    /// Append the entire import in one saved document. Never activate a Space
    /// or select a URL as a side effect of adding links.
    @discardableResult
    func importSidebarMarkdown(_ imported: SidebarMarkdownImport, into profile: UUID,
                               useSharedFavorites: Bool) throws -> [UUID] {
        guard !isPrivate else { throw ProfileError.privateMode }
        guard !awaitingInitialMetadata, extensionPopupProfileID == nil else { throw ProfileError.locked }
        try requireSpaceProfile(profile)

        var candidate = makeDocument()
        var library = candidate.library(for: profile)
        var bookmarked = Set(library.bookmarks.map(\.url))
        let shared = useSharedFavorites ? imported.sharedFavoriteCount : 0
        var shelf = favorites(for: profile)
        var favoritesByAddress = Set(shelf.map { $0.homeURL ?? $0.url })
        var ids: [UUID] = []
        let names = imported.spaceNames(avoiding: candidate.session.spaces.map(\.name))
        for (index, collection) in imported.spaces.enumerated() {
            var space = Space(name: names[index])
            space.profileID = profile
            space.icon = SpaceSymbol.defaultName(at: candidate.session.spaces.count)
            space.folders = collection.folders.map(\.name)
            space.folderParents = Dictionary(uniqueKeysWithValues: collection.folders.compactMap { folder in
                folder.parent.map { (folder.name, $0) }
            })
            for (position, link) in collection.links.enumerated() {
                if position < shared && index > 0 { continue }
                if bookmarked.insert(link.url).inserted {
                    library.bookmarks.append(PageRecord(title: link.title, url: link.url))
                }
                var tab = BrowserCore.Tab(title: link.title, url: link.url, pinned: true)
                tab.homeURL = link.url
                tab.pinnedTitle = link.title
                if position < shared {
                    guard favoritesByAddress.insert(link.url).inserted else { continue }
                    tab.favorite = true
                    shelf.append(tab)
                } else {
                    tab.folder = link.folder
                    space.tabs.append(tab)
                }
            }
            ids.append(space.id)
            candidate.session.spaces.append(space)
        }
        if shared > 0 { library.favoriteTabs = shelf }
        candidate.setLibrary(library, for: profile)
        try commitProfileDocument(candidate)
        message = ids.count == 1 ? "Imported \(names[0])." : "Imported \(ids.count) Spaces."
        return ids
    }
}
