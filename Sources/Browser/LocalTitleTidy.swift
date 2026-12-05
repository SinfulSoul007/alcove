import Foundation
import BrowserCore

@MainActor enum LocalTitleAvailability: Equatable { case available, unavailable(String) }
@MainActor protocol LocalTitleGenerating: AnyObject {
    var availability: LocalTitleAvailability { get }
    func title(for input: PinnedTitleTidy.Input) async throws -> String
}
@MainActor final class UnavailableLocalTitleGenerator: LocalTitleGenerating {
    var availability: LocalTitleAvailability { .unavailable("On-device title cleanup is not available.") }
    func title(for input: PinnedTitleTidy.Input) async throws -> String { throw CancellationError() }
}
@MainActor final class LocalTitleTidyScheduler { static let shared = LocalTitleTidyScheduler() }
@MainActor final class LocalTitleTidyController {
    init(store: BrowserStore) {}
    func enqueue(_ id: UUID) {}
    func reconcile() {}
    func invalidate() {}
}
extension BrowserStore {
    var localTitleTidyEnabled: Bool { metadataWriter.preferences.localTitleTidyEnabled == true }
    func setLocalTitleTidyEnabled(_ enabled: Bool) throws {}
    func requestLocalTitleTidy(_ id: UUID) {}
    func restoreOriginalPinnedTitle(_ id: UUID) throws {}
}
