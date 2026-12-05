import XCTest
@testable import BrowserCore

final class PinnedTitleTidyTests: XCTestCase {
    private let profile = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
    private let space = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!
    private let epoch = UUID(uuidString: "33333333-3333-3333-3333-333333333333")!
    private func tab() -> Tab {
        var value = Tab(title: "A complete guide to Swift concurrency and actors", url: "https://docs.example/guide?q=private", pinned: true)
        value.homeURL = "https://person:secret@docs.example/guide?token=private#section"
        value.pinnedTitle = "A complete guide to Swift concurrency and actors"
        value.folder = "Development"; value.favorite = true
        return value
    }
    private func request(_ value: Tab) throws -> PinnedTitleTidy.Request {
        try XCTUnwrap(PinnedTitleTidy.request(tab: value, profileID: profile, spaceID: space, epoch: epoch))
    }
    private func apply(_ name: String, _ value: Tab, _ request: PinnedTitleTidy.Request,
                       profileID: UUID? = nil, spaceID: UUID? = nil, epochID: UUID? = nil) -> Tab? {
        PinnedTitleTidy.applying(name, to: value, profileID: profileID ?? profile,
                                spaceID: spaceID ?? space, epoch: epochID ?? epoch, request: request)
    }
    func testModelInputContainsOnlySavedTitleAndHost() throws {
        let r = try request(tab())
        XCTAssertEqual(r.input.title, "A complete guide to Swift concurrency and actors")
        XCTAssertEqual(r.input.host, "docs.example")
        let json = String(decoding: try JSONEncoder().encode(r.input), as: UTF8.self)
        for forbidden in ["person", "secret", "private", "token", "section", "/guide"] { XCTAssertFalse(json.contains(forbidden)) }
    }
    func testShorterLabelPreservesPageAndCanRestoreOriginal() throws {
        let original = tab(), r = try request(original)
        let changed = try XCTUnwrap(apply("Swift Concurrency", original, r))
        XCTAssertEqual(changed.sidebarTitle, "Swift Concurrency")
        XCTAssertEqual(changed.originalPinnedTitle, "A complete guide to Swift concurrency and actors")
        var expected = original; expected.pinnedTitle = "Swift Concurrency"; expected.originalPinnedTitle = original.pinnedTitle
        XCTAssertEqual(changed, expected)
        XCTAssertEqual(PinnedTitleTidy.restoring(changed), original)
    }
    func testOnlySavedLabelChangesWhileLivePageNavigates() throws {
        let original = tab(), r = try request(original)
        var navigated = original; navigated.title = "Another page"; navigated.url = "https://docs.example/another"; navigated.lastAccessed = Date(timeIntervalSince1970: 42)
        let changed = try XCTUnwrap(apply("Swift Guide", navigated, r))
        XCTAssertEqual(changed.title, "Another page"); XCTAssertEqual(changed.url, "https://docs.example/another")
        XCTAssertEqual(changed.homeURL, original.homeURL); XCTAssertEqual(changed.lastAccessed, Date(timeIntervalSince1970: 42))
    }
    func testForeignTabProfileSpaceAndEpochCannotReceiveResult() throws {
        let original = tab(), r = try request(original)
        XCTAssertNotNil(apply("Swift Guide", original, r))
        var changed = original; changed.id = UUID(); XCTAssertNil(apply("Swift Guide", changed, r))
        XCTAssertNil(apply("Swift Guide", original, r, profileID: UUID()))
        XCTAssertNil(apply("Swift Guide", original, r, spaceID: UUID()))
        XCTAssertNil(apply("Swift Guide", original, r, epochID: UUID()))
        // A value restored after a rename must still use a new epoch.
        XCTAssertNil(apply("Swift Guide", original, r, epochID: UUID(uuidString: "44444444-4444-4444-4444-444444444444")!))
    }
    func testChangedBookmarkOrManualNameRejectsLateOutput() throws {
        let original = tab(), r = try request(original)
        XCTAssertNotNil(apply("Swift Guide", original, r))
        var changed = original; changed.homeURL = "https://docs.example/new"; XCTAssertNil(apply("Swift Guide", changed, r))
        changed = original; changed.pinnedTitle = "New saved name"; XCTAssertNil(apply("Swift Guide", changed, r))
        changed = original; changed.customTitle = "My name"; XCTAssertNil(apply("Swift Guide", changed, r))
        XCTAssertNil(PinnedTitleTidy.request(tab: changed, profileID: profile, spaceID: space, epoch: epoch))
        changed = original; changed.pinned = false; XCTAssertNil(apply("Swift Guide", changed, r))
    }
    func testAlreadyTidiedLabelsAreNotAutomaticallyRetidied() throws {
        let original = tab(), r = try request(original)
        let changed = try XCTUnwrap(apply("Swift Guide", original, r))
        XCTAssertNil(PinnedTitleTidy.request(tab: changed, profileID: profile, spaceID: space, epoch: epoch))
        XCTAssertNil(apply("Swift", changed, r))
    }
    func testMalformedOrNonWebBookmarksNeverBecomeModelInput() {
        for address in ["", "about:blank", "file:///private/report.pdf", "javascript:alert(1)", "alcove://easel/one", "https://", "https://" + String(repeating: "a", count: 254) + "/"] {
            var value = tab(); value.homeURL = address
            XCTAssertNil(PinnedTitleTidy.request(tab: value, profileID: profile, spaceID: space, epoch: epoch), address)
        }
        var value = tab(); value.pinned = false
        XCTAssertNil(PinnedTitleTidy.request(tab: value, profileID: profile, spaceID: space, epoch: epoch))
    }
    func testUnsafeEmptyLongAndUnhelpfulResponsesCannotRename() throws {
        let original = tab(), r = try request(original)
        XCTAssertNotNil(apply("Swift", original, r))
        for output in ["", "  \n ", "Two\nLines", "One\rTwo", "Hidden\u{0000}text", "Hidden\u{202e}text", "Hidden\u{2066}text", String(repeating: "x", count: 41), original.pinnedTitle!, String(repeating: "x", count: 100_000), "e" + String(repeating: "\u{0301}", count: 300)] {
            XCTAssertNil(apply(output, original, r), "Invalid model output must leave the bookmark unchanged")
        }
        var short = original; short.pinnedTitle = "Swift Guide"
        let shortRequest = try request(short)
        XCTAssertNotNil(apply("Swift", short, shortRequest))
        XCTAssertNil(apply("Swift Guide", short, shortRequest))
        XCTAssertNil(apply("Swift Reference Guide", short, shortRequest))
    }
    func testBoundedUnicodeAndOuterQuotesProduceReadableLabels() throws {
        let original = tab(), r = try request(original)
        XCTAssertEqual(apply("  \"Swift Guide\"\n", original, r)?.pinnedTitle, "Swift Guide")
        XCTAssertEqual(apply("📚 Swift 入門", original, r)?.pinnedTitle, "📚 Swift 入門")
        var long = original; long.pinnedTitle = String(repeating: "Long ", count: 40)
        let longRequest = try request(long)
        XCTAssertEqual(apply(String(repeating: "名", count: 40), long, longRequest)?.pinnedTitle?.count, 40)
    }
    func testLargeUnicodeInputIsBoundedBeforeModelSerialization() throws {
        var value = tab(); value.pinnedTitle = String(repeating: "🐈 Swift  ", count: 2000)
        let r = try request(value)
        XCTAssertFalse(r.input.title.isEmpty); XCTAssertLessThanOrEqual(r.input.title.utf8.count, 512)
        XCTAssertTrue(r.input.title.hasPrefix("🐈 Swift")); XCTAssertFalse(r.input.title.contains("�"))
    }
    func testOldMetadataLoadsWithoutOptInOrUndoAndNewMetadataRoundTrips() throws {
        let old = Data("{\"id\":\"55555555-5555-5555-5555-555555555555\",\"title\":\"Original\",\"url\":\"https://example.com\",\"pinned\":true}".utf8)
        XCTAssertNil(try JSONDecoder().decode(Tab.self, from: old).originalPinnedTitle)
        let oldPreferences = Data("{\"suspendTabs\":false,\"archiveAfterDays\":0}".utf8)
        XCTAssertNotEqual(try JSONDecoder().decode(Preferences.self, from: oldPreferences).localTitleTidyEnabled, true)
        let original = tab(), changed = try XCTUnwrap(apply("Swift", original, request(original)))
        XCTAssertEqual(try JSONDecoder().decode(Tab.self, from: JSONEncoder().encode(changed)), changed)
        var prefs = Preferences(); prefs.localTitleTidyEnabled = true
        XCTAssertEqual(try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(prefs)).localTitleTidyEnabled, true)
    }
    func testMovingBackToTodayDiscardsUndoFromOldPin() throws {
        let original = tab(), changed = try XCTUnwrap(apply("Swift", original, request(original)))
        var session = Session(); session.spaces[0].tabs = [changed]
        let destination = session.spaces[0].id
        session.placeTab(changed.id, in: destination, section: .today)
        XCTAssertNil(session.spaces[0].tabs[0].originalPinnedTitle)
        XCTAssertNil(session.spaces[0].tabs[0].pinnedTitle)
        XCTAssertFalse(session.spaces[0].tabs[0].pinned)
    }
    func testUndoDoesNotRemoveAManualName() throws {
        let original = tab(); var changed = try XCTUnwrap(apply("Swift", original, request(original)))
        changed.customTitle = "My project"
        XCTAssertNil(PinnedTitleTidy.restoring(changed))
        XCTAssertEqual(changed.sidebarTitle, "My project")
    }
}
