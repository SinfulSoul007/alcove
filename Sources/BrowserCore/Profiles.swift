import Foundation

public enum MetadataFormatError: LocalizedError {
    case unsupportedVersion
    public var errorDescription: String? { "This data needs a different version of Alcove. Update Alcove before opening it. Existing files were kept." }
}

public struct BrowserProfile: Codable, Identifiable, Equatable {
    public static let defaultID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
    public static let zeroID = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!
    public static var defaultProfile: BrowserProfile { BrowserProfile(id: defaultID, name: "Default") }
    public var id: UUID
    public var name: String
    public var icon: String
    public var pendingDeletion: Bool?
    public var pendingDataClear: Bool?
    public var extensionControllerID: UUID?
    public var isDefault: Bool { id == Self.defaultID }
    public var isPendingDeletion: Bool { pendingDeletion == true }
    public var isPendingClear: Bool { pendingDataClear == true }
    public init(id: UUID = UUID(), name: String, icon: String = "person.crop.circle") {
        self.id = id; self.name = Self.cleanedName(name); self.icon = icon; pendingDeletion = false; pendingDataClear = false
    }
    public static func cleanedName(_ name: String) -> String {
        let trimmed = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
        return trimmed.isEmpty ? "Profile" : trimmed
    }
}

public struct ProfileLibrary: Codable, Identifiable {
    public var profileID: UUID
    public var library: BrowserLibrary
    public var id: UUID { profileID }
    public init(profileID: UUID, library: BrowserLibrary = BrowserLibrary()) { self.profileID = profileID; self.library = library }
}

extension Space {
    public var effectiveProfileID: UUID { profileID ?? BrowserProfile.defaultID }
}

extension BrowserDocument {
    public func library(for profileID: UUID) -> BrowserLibrary {
        profileLibraries?.first(where: { $0.profileID == profileID })?.library ?? (profileID == BrowserProfile.defaultID ? library : BrowserLibrary())
    }
    public mutating func setLibrary(_ value: BrowserLibrary, for profileID: UUID) {
        var entries = profileLibraries ?? []
        if let index = entries.firstIndex(where: { $0.profileID == profileID }) { entries[index].library = value }
        else { entries.append(ProfileLibrary(profileID: profileID, library: value)) }
        profileLibraries = entries
        if profileID == BrowserProfile.defaultID { library = value }
    }
    /// Repair metadata without moving an existing valid profile to another cookie store.
    public mutating func repairProfiles() throws {
        let version = formatVersion ?? 1
        guard (1...Self.currentFormatVersion).contains(version) else { throw MetadataFormatError.unsupportedVersion }
        if version < 6 { windowRestore = nil }
        formatVersion = Self.currentFormatVersion
        let replacementForZero = UUID()
        func valid(_ id: UUID) -> UUID { id == BrowserProfile.zeroID ? replacementForZero : id }
        var registry = profiles ?? []
        for index in registry.indices {
            if registry[index].id == BrowserProfile.zeroID { registry[index].extensionControllerID = nil }
            registry[index].id = valid(registry[index].id); registry[index].name = BrowserProfile.cleanedName(registry[index].name)
        }
        for index in session.spaces.indices {
            if let id = session.spaces[index].profileID { session.spaces[index].profileID = valid(id) }
        }
        var spaceIDs = Set<UUID>(); var tabIDs = Set<UUID>()
        for index in session.spaces.indices {
            if !spaceIDs.insert(session.spaces[index].id).inserted { session.spaces[index].id = UUID(); spaceIDs.insert(session.spaces[index].id) }
            var localIDs = Set<UUID>()
            for tabIndex in session.spaces[index].tabs.indices {
                let old = session.spaces[index].tabs[tabIndex].id
                let firstInSpace = localIDs.insert(old).inserted
                if !tabIDs.insert(old).inserted {
                    let replacement = UUID(); session.spaces[index].tabs[tabIndex].id = replacement; tabIDs.insert(replacement)
                    if firstInSpace && session.spaces[index].selected == old { session.spaces[index].selected = replacement }
                }
            }
        }
        var entries = profileLibraries ?? []
        for index in entries.indices {
            let previousOwner = entries[index].profileID
            entries[index].profileID = valid(previousOwner)
            if entries[index].profileID != previousOwner {
                entries[index].library.siteBoosts = entries[index].library.siteBoosts?.map { boost in
                    var value = boost; value.approvedJavaScriptHash = nil; return value
                }
            }
        }
        let referenced = [BrowserProfile.defaultID] + registry.map(\.id) + session.spaces.map(\.effectiveProfileID) + entries.map(\.profileID)
        var ids: [UUID] = []
        for id in referenced where !ids.contains(id) { ids.append(id) }
        var usedControllers = Set<UUID>()
        var reservedControllers = Set(registry.compactMap(\.extensionControllerID))
        profiles = ids.map { id in
            var result = registry.first(where: { $0.id == id }) ?? (id == BrowserProfile.defaultID ? .defaultProfile : BrowserProfile(id: id, name: "Recovered Profile"))
            if registry.contains(where: { $0.id == id && $0.isPendingDeletion }) { result.pendingDeletion = true }
            if registry.contains(where: { $0.id == id && $0.isPendingClear }) { result.pendingDataClear = true }
            if id == BrowserProfile.defaultID { result.pendingDeletion = false }
            let candidates = Set(registry.filter { $0.id == id }.compactMap(\.extensionControllerID))
            if candidates.count > 1 || result.extensionControllerID == nil || result.extensionControllerID == BrowserProfile.zeroID || result.extensionControllerID.map({ usedControllers.contains($0) }) == true {
                var fresh = UUID()
                while reservedControllers.contains(fresh) || fresh == BrowserProfile.zeroID { fresh = UUID() }
                result.extensionControllerID = fresh; reservedControllers.insert(fresh)
            }
            usedControllers.insert(result.extensionControllerID!)
            return result
        }
        profileLibraries = ids.map { id in
            let matching = entries.filter { $0.profileID == id }
            var result = matching.first?.library ?? (id == BrowserProfile.defaultID ? library : BrowserLibrary())
            for duplicate in matching.dropFirst() { result.mergePreservingRecords(duplicate.library) }
            return ProfileLibrary(profileID: id, library: result)
        }
        // Favorites belong to a profile, even when it has no associated Space.
        var savedFavoriteIDs = Set<UUID>()
        // The previous pass made live tab IDs unique. While normalizing we
        // only replace rows in place, so these positions stay valid.
        var mounted: [UUID: [(space: Int, tab: Int)]] = [:]
        for (s, space) in session.spaces.enumerated() {
            for t in space.tabs.indices where space.tabs[t].favorite == true {
                mounted[space.effectiveProfileID, default: []].append((s, t))
            }
        }
        for index in (profileLibraries ?? []).indices {
            if let saved = profileLibraries![index].library.easels {
                profileLibraries![index].library.easels = Easel.merged(saved, [])
            }
            if let saved = profileLibraries![index].library.siteBoosts {
                profileLibraries![index].library.siteBoosts = BoostCatalog(saved).entries
            }
            let owner = profileLibraries![index].profileID
            if let saved = profileLibraries![index].library.extensions, let profile = profiles?.first(where:{$0.id == owner}), let controller = profile.extensionControllerID {
                profileLibraries![index].library.extensions = ExtensionCatalog.repaired(saved,profileID:owner,controllerID:controller,paused:profile.isPendingClear || profile.isPendingDeletion)
            }
            if let snapshots = profileLibraries![index].library.deletedSpaces {
                profileLibraries![index].library.deletedSpaces = DeletedSpace.uniqueSnapshots(snapshots.map { var record = $0; record.space.profileID = owner; return record })
            }
            var favorites = profileLibraries![index].library.favoriteTabs ?? []
            var savedPositions: [UUID: Int] = [:]
            for (position, tab) in favorites.enumerated() where savedPositions[tab.id] == nil {
                savedPositions[tab.id] = position
            }
            var locations: [UUID: (space: Int, tab: Int)] = [:]
            for location in mounted[owner] ?? [] {
                let tab = session.spaces[location.space].tabs[location.tab]
                locations[tab.id] = location
                if let existing = savedPositions[tab.id] { favorites[existing] = tab }
                else { favorites.append(tab) }
            }
            var normalized: [Tab] = []
            var positions: [UUID: Int] = [:]
            for var tab in favorites {
                if let previous = positions[tab.id], normalized[previous] == tab { continue }
                if savedFavoriteIDs.contains(tab.id) || (tabIDs.contains(tab.id) && locations[tab.id] == nil) {
                    tab.id = UUID()
                }
                tab.favorite = true; tab.pinned = true; tab.folder = nil
                tab.homeURL = tab.homeURL ?? tab.url; tab.pinnedTitle = tab.pinnedTitle ?? tab.title
                savedFavoriteIDs.insert(tab.id)
                positions[tab.id] = normalized.count
                normalized.append(tab)
                if let location = locations[tab.id] {
                    session.spaces[location.space].tabs[location.tab] = tab
                }
            }
            profileLibraries![index].library.favoriteTabs = normalized
        }
        var occupied = tabIDs.union(savedFavoriteIDs)
        for index in (profileLibraries ?? []).indices {
            let owner = profileLibraries![index].profileID
            var normalized: [QuickPage] = []; var originals: [QuickPage] = []
            for original in profileLibraries![index].library.quickPages ?? [] {
                if originals.contains(original) { continue }
                originals.append(original); var page = original
                if !occupied.insert(page.id).inserted { page.tab.id = UUID(); occupied.insert(page.id) }
                page.tab.pinned = false; page.tab.favorite = nil; page.tab.folder = nil
                page.tab.homeURL = nil; page.tab.pinnedTitle = nil; page.tab.originalPinnedTitle = nil
                if !session.spaces.contains(where: { $0.id == page.intendedSpaceID && $0.effectiveProfileID == owner }) { page.intendedSpaceID = nil }
                normalized.append(page)
            }
            profileLibraries![index].library.quickPages = normalized
        }
        let choices = (preferences.quickDomainChoices ?? []).map { choice in QuickDomainChoice(host: choice.host, profileID: valid(choice.profileID)) }
        preferences.quickDomainChoices = QuickBrowseRouting.repairedChoices(choices, knownProfiles: Set(ids))
        if let recent = session.lastUsedSpaces {
            session.lastUsedSpaces = recent.filter { owner, spaceID in
                ids.contains(owner) && session.spaces.contains { $0.id == spaceID && $0.effectiveProfileID == owner }
            }
        }
        protectDeletedSpaceRoutes()
        library = self.library(for: BrowserProfile.defaultID)
        windowRestore = windowRestore?.repaired(for: session)
    }
}

extension BrowserLibrary {
    public mutating func mergePreservingRecords(_ other: BrowserLibrary) {
        if easels != nil || other.easels != nil { easels = Easel.merged(easels ?? [], other.easels ?? []) }
        if extensions != nil || other.extensions != nil { extensions = ExtensionCatalog.merged(extensions ?? [],other.extensions ?? []) }
        if siteBoosts != nil || other.siteBoosts != nil { siteBoosts = BoostCatalog((siteBoosts ?? []) + (other.siteBoosts ?? [])).entries }
        func pages(_ current: [PageRecord], _ incoming: [PageRecord]) -> [PageRecord] {
            var result = current
            for var record in incoming where !result.contains(record) {
                if result.contains(where: { $0.id == record.id }) { record.id = UUID() }
                result.append(record)
            }
            return result
        }
        func tabs(_ current: [Tab], _ incoming: [Tab]) -> [Tab] {
            var result = current
            for var tab in incoming where !result.contains(tab) {
                if result.contains(where: { $0.id == tab.id }) { tab.id = UUID() }
                result.append(tab)
            }
            return result
        }
        if quickPages != nil || other.quickPages != nil {
            var merged = quickPages ?? []; var originals = merged
            for original in other.quickPages ?? [] {
                if originals.contains(original) { continue }
                originals.append(original); var page = original
                if merged.contains(where: { $0.id == page.id }) { page.tab.id = UUID() }
                merged.append(page)
            }
            quickPages = merged
        }
        if deletedSpaces != nil || other.deletedSpaces != nil {
            deletedSpaces = DeletedSpace.uniqueSnapshots((deletedSpaces ?? []) + (other.deletedSpaces ?? []))
        }
        if favoriteTabs != nil || other.favoriteTabs != nil { favoriteTabs = tabs(favoriteTabs ?? [], other.favoriteTabs ?? []) }
        bookmarks = pages(bookmarks, other.bookmarks); history = pages(history, other.history)
        closedTabs = tabs(closedTabs, other.closedTabs); archive = tabs(archive, other.archive)
    }
}
