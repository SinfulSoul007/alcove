import Foundation
import BrowserCore

enum LocalTitleAvailability: Equatable, Sendable { case available, unavailable(String) }
@MainActor protocol LocalTitleGenerating: AnyObject {
    var availability: LocalTitleAvailability { get }
    func title(for input: PinnedTitleTidy.Input) async throws -> String
}
@MainActor final class UnavailableLocalTitleGenerator: LocalTitleGenerating {
    var availability: LocalTitleAvailability { .unavailable("On-device title cleanup is not available.") }
    func title(for input: PinnedTitleTidy.Input) async throws -> String { throw CancellationError() }
}
private enum LocalTitleTidyError: LocalizedError {
    case stale, unavailable
    var errorDescription: String? {
        switch self {
        case .stale: "This tab or its saved name changed. Try the action again."
        case .unavailable: "On-device title cleanup is not available."
        }
    }
}

/// One actual async provider call, with at most eight waiting jobs across owners.
/// Revoking a logical job never frees the provider slot before its real return.
@MainActor final class LocalTitleTidyScheduler {
    static let shared = LocalTitleTidyScheduler()
    private struct Work {
        let id: UUID
        let input: PinnedTitleTidy.Input
        let generator: any LocalTitleGenerating
        let isCurrent: @MainActor () -> Bool
        let completion: @MainActor (Result<String, Error>) -> Void
    }
    private struct Active { let work: Work; var revoked = false }
    private var pending: [Work] = []
    private var active: Active?
    private var task: Task<Void, Never>?

    @discardableResult func enqueue(id: UUID, input: PinnedTitleTidy.Input, generator: any LocalTitleGenerating,
                                    isCurrent: @escaping @MainActor () -> Bool,
                                    completion: @escaping @MainActor (Result<String, Error>) -> Void) -> Bool {
        guard pending.count < 8, active?.work.id != id, !pending.contains(where: { $0.id == id }) else { return false }
        pending.append(Work(id: id, input: input, generator: generator, isCurrent: isCurrent, completion: completion))
        startNext(); return true
    }
    func cancel(_ id: UUID) {
        pending.removeAll { $0.id == id }
        if active?.work.id == id { active?.revoked = true; task?.cancel() }
    }
    private func owns(_ id: UUID) -> Bool { active?.work.id == id && active?.revoked == false }
    private func startNext() {
        guard active == nil, !pending.isEmpty else { return }
        let work = pending.removeFirst(); active = Active(work: work)
        task = Task { @MainActor in await self.run(work) }
    }
    private func run(_ work: Work) async {
        var result: Result<String, Error> = .failure(CancellationError())
        if owns(work.id), work.isCurrent(), owns(work.id) {
            let availability = work.generator.availability
            // Both external getters may revoke/reenter before generation starts.
            if owns(work.id), work.isCurrent(), owns(work.id), availability == .available {
                do { result = .success(try await work.generator.title(for: work.input)) }
                catch { result = .failure(error) }
            } else { result = .failure(LocalTitleTidyError.unavailable) }
        }
        if owns(work.id), work.isCurrent(), owns(work.id) { work.completion(result) }
        // Completion can enqueue/cancel, but cannot clear the physical lease.
        // Release only this exact completed call, then start the next owner.
        guard active?.work.id == work.id else { return }
        active = nil; task = nil; startNext()
    }
}

struct LocalTitleTabContext: Equatable {
    let tab: BrowserCore.Tab
    let profileID: UUID
    let spaceID: UUID
}

@MainActor final class LocalTitleTidyController {
    private struct Job {
        let id: UUID, tabID: UUID, epoch: UUID
        let request: PinnedTitleTidy.Request
    }
    private weak var store: BrowserStore?
    private let scheduler: LocalTitleTidyScheduler
    private let generator: any LocalTitleGenerating
    private var jobs: [UUID: Job] = [:]
    private var invalidated = false
    private var profileObserver: UUID?
    init(store: BrowserStore) {
        self.store = store; scheduler = store.localTitleScheduler; generator = store.localTitleGenerator
        profileObserver = ProfileDataOperations.shared.observe { [weak self] in self?.reconcile() }
    }
    func enqueue(_ id: UUID) {
        reconcile()
        guard !invalidated, jobs[id] == nil, let store, store.localTitleTidyEnabled,
              let context = store.localTitleTabContext(id) else { return }
        let epoch = UUID()
        guard let request = PinnedTitleTidy.request(tab: context.tab, profileID: context.profileID,
                                                  spaceID: context.spaceID, epoch: epoch) else { return }
        let job = Job(id: UUID(), tabID: id, epoch: epoch, request: request)
        jobs[id] = job
        let accepted = scheduler.enqueue(id: job.id, input: request.input, generator: generator,
            isCurrent: { [weak self] in self?.isCurrent(job) == true },
            completion: { [weak self] result in self?.completed(job, result: result) })
        if !accepted { cancel(job) }
    }
    private func isCurrent(_ job: Job) -> Bool {
        guard !invalidated, jobs[job.tabID]?.id == job.id, let store, store.localTitleTidyEnabled,
              let context = store.localTitleTabContext(job.tabID) else { return false }
        return PinnedTitleTidy.request(tab: context.tab, profileID: context.profileID,
                                      spaceID: context.spaceID, epoch: job.epoch) == job.request &&
            !invalidated && jobs[job.tabID]?.id == job.id
    }
    private func cancel(_ job: Job) {
        guard jobs[job.tabID]?.id == job.id else { return }
        jobs.removeValue(forKey: job.tabID); scheduler.cancel(job.id)
    }
    func reconcile() { for job in Array(jobs.values) where !isCurrent(job) { cancel(job) } }
    func invalidate() {
        invalidated = true
        for job in Array(jobs.values) { cancel(job) }
    }
    private func completed(_ job: Job, result: Result<String, Error>) {
        guard isCurrent(job), let store else { cancel(job); return }
        // The logical job is consumed before metadata publication can reenter.
        jobs.removeValue(forKey: job.tabID)
        guard case .success(let output) = result, let context = store.localTitleTabContext(job.tabID),
              store.localTitleTidyEnabled,
              let changed = PinnedTitleTidy.applying(output, to: context.tab, profileID: context.profileID,
                                                    spaceID: context.spaceID, epoch: job.epoch, request: job.request) else { return }
        do { try store.commitLocalTitleTab(changed, expected: context) }
        catch { /* Existing protected transaction reports write errors; the old label stays published. */ }
    }
    deinit {
        let observer = profileObserver
        if let observer { Task { @MainActor in ProfileDataOperations.shared.removeObserver(observer) } }
    }
}

extension BrowserStore {
    var localTitleTidyEnabled: Bool { metadataWriter.preferences.localTitleTidyEnabled == true }
    func setLocalTitleTidyEnabled(_ enabled: Bool) throws {
        let writer = metadataWriter
        guard acceptsNewRuntimeWork else { throw CancellationError() }
        if writer !== self { try writer.setLocalTitleTidyEnabled(enabled); return }
        try requireSpaceProfile(activeProfileID)
        guard localTitleTidyEnabled != enabled else { return }
        var document = makeDocument(); document.preferences.localTitleTidyEnabled = enabled
        try commitQuickDocument(document)
    }
    func requestLocalTitleTidy(_ id: UUID) {
        guard acceptsNewRuntimeWork, extensionPopupProfileID == nil else { return }
        let writer = metadataWriter
        guard writer.localTitleTidyEnabled else { return }
        writer.localTitleTidyController.enqueue(id)
    }
    func localTitleTabContext(_ id: UUID) -> LocalTitleTabContext? {
        guard acceptsNewRuntimeWork, metadataWriter === self, !awaitingInitialMetadata,
              extensionPopupProfileID == nil,
              let space = session.spaces.first(where: { $0.tabs.contains(where: { $0.id == id }) }),
              let tab = space.tabs.first(where: { $0.id == id }), let profile = profileID(for: id),
              isPrivate || profile == space.effectiveProfileID, !profileUnavailable(profile) else { return nil }
        do { try requireSpaceProfile(profile) } catch { return nil }
        return LocalTitleTabContext(tab: tab, profileID: profile, spaceID: space.id)
    }
    func restoreOriginalPinnedTitle(_ id: UUID) throws {
        let writer = metadataWriter
        guard acceptsNewRuntimeWork else { throw CancellationError() }
        if writer !== self { try writer.restoreOriginalPinnedTitle(id); return }
        guard let context = localTitleTabContext(id), let changed = PinnedTitleTidy.restoring(context.tab) else { return }
        try commitLocalTitleTab(changed, expected: context)
    }
    func commitLocalTitleTab(_ changed: BrowserCore.Tab, expected: LocalTitleTabContext) throws {
        guard localTitleTabContext(changed.id) == expected else { throw LocalTitleTidyError.stale }
        var document = makeDocument()
        guard localTitleTabContext(changed.id) == expected,
              let spaceIndex = document.session.spaces.firstIndex(where: { $0.id == expected.spaceID }),
              let tabIndex = document.session.spaces[spaceIndex].tabs.firstIndex(where: { $0.id == changed.id }),
              document.session.spaces[spaceIndex].tabs[tabIndex] == expected.tab else { throw LocalTitleTidyError.stale }
        document.session.spaces[spaceIndex].tabs[tabIndex].pinnedTitle = changed.pinnedTitle
        document.session.spaces[spaceIndex].tabs[tabIndex].originalPinnedTitle = changed.originalPinnedTitle
        if expected.tab.favorite == true {
            var library = document.library(for: expected.profileID)
            var shelf = library.favoriteTabs ?? favorites(for: expected.profileID)
            guard let index = shelf.firstIndex(where: { $0.id == changed.id }),
                  shelf[index].customTitle == expected.tab.customTitle,
                  shelf[index].originalPinnedTitle == expected.tab.originalPinnedTitle,
                  (shelf[index].homeURL ?? shelf[index].url) == (expected.tab.homeURL ?? expected.tab.url),
                  (shelf[index].pinnedTitle ?? shelf[index].title) == (expected.tab.pinnedTitle ?? expected.tab.title) else { throw LocalTitleTidyError.stale }
            shelf[index].pinnedTitle = changed.pinnedTitle; shelf[index].originalPinnedTitle = changed.originalPinnedTitle
            library.favoriteTabs = shelf; document.setLibrary(library, for: expected.profileID)
        }
        try commitQuickDocument(document)
    }
}
