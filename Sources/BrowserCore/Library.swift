import Foundation

public struct PageRecord: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var title: String
    public var url: String
    public var date: Date
    public init(title: String, url: String, date: Date = Date()) { id = UUID(); self.title = title; self.url = url; self.date = date }
}
public struct BrowserLibrary: Codable {
    public var easels: [Easel]?
    public var extensions: [BrowserExtensionRecord]?
    public var siteBoosts: [SiteBoost]?
    public var deletedSpaces: [DeletedSpace]?
    public var favoriteTabs: [Tab]?
    public var quickPages: [QuickPage]?
    public var bookmarks: [PageRecord] = []
    public var history: [PageRecord] = []
    public var closedTabs: [Tab] = []
    public var archive: [Tab] = []
    public init() {}
    public mutating func record(title: String, url: String) {
        guard let scheme = URL(string: url)?.scheme?.lowercased(), ["http", "https"].contains(scheme) else { return }
        if history.first?.url == url { history.removeFirst() }
        history.insert(PageRecord(title: title, url: url), at: 0)
        history = Array(history.prefix(1000))
    }
    public mutating func bookmark(title: String, url: String) {
        guard let scheme = URL(string: url)?.scheme?.lowercased(), ["http", "https"].contains(scheme) else { return }
        bookmarks.removeAll { $0.url == url }
        bookmarks.insert(PageRecord(title: title, url: url), at: 0)
    }
}
public struct Preferences: Codable {
    public var boostsEnabled: Bool?
    public var localTitleTidyEnabled: Bool?
    public var suspendTabs = false
    public var archiveAfterDays = 0
    public var appearance: AppearanceSettings?
    public var savedThemes: SavedThemes?
    public var onboardingCompleted: Bool? = false
    public var automaticUpdateChecks: Bool? = false
    public var updateChannel: String? = "preview"
    public var quickBrowseExternalLinks: Bool? = true
    public var quickBrowseArchiveHours: Int? = 6
    public var quickDomainChoices: [QuickDomainChoice]?
    public var siteSearches: [SiteSearch]?
    public var linkRules: [LinkRule]?
    public var linkDefaultDestination: LinkDestination?
    public init() {}
}
public struct BrowserDocument: Codable {
    public static let currentFormatVersion = 11
    /// Identifies the live window-group snapshot used to prepare a transaction.
    /// Excluded from disk data and the encrypted document format.
    public var workingRevision: UUID? = nil
    private enum CodingKeys: String, CodingKey {
        case formatVersion, session, library, preferences, profiles, profileLibraries, windowRestore
    }
    public var formatVersion: Int?
    public var session: Session
    public var library: BrowserLibrary
    public var preferences: Preferences
    public var profiles: [BrowserProfile]?
    public var profileLibraries: [ProfileLibrary]?
    public var windowRestore: BrowserWindowRestoreState?
    public init(session: Session = Session(), library: BrowserLibrary = BrowserLibrary(), preferences: Preferences = Preferences(), profiles: [BrowserProfile]? = nil, profileLibraries: [ProfileLibrary]? = nil) {
        formatVersion = Self.currentFormatVersion
        self.session = session; self.library = library; self.preferences = preferences; self.profiles = profiles; self.profileLibraries = profileLibraries
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        formatVersion = try values.decodeIfPresent(Int.self, forKey: .formatVersion)
        session = try values.decode(Session.self, forKey: .session)
        library = try values.decode(BrowserLibrary.self, forKey: .library)
        preferences = try values.decode(Preferences.self, forKey: .preferences)
        profiles = try values.decodeIfPresent([BrowserProfile].self, forKey: .profiles)
        profileLibraries = try values.decodeIfPresent([ProfileLibrary].self, forKey: .profileLibraries)
        // Window geometry and selection can be discarded independently of the protected library.
        windowRestore = try? values.decodeIfPresent(BrowserWindowRestoreState.self, forKey: .windowRestore)
    }
}
