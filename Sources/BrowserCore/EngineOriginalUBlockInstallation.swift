import Foundation

/// Preparation cannot install or enable code. Only an affirmative review for
/// the original scope advances to publication and the ordinary native loader.
@MainActor public final class EngineOriginalUBlockInstallationSession<Profile: AnyObject> {
    public typealias Scope = EngineExtensionCatalogScope<Profile>
    public typealias Cancel = @MainActor () -> Void
    public typealias Completion = EngineExtensionInstallationSession<Profile>.Completion
    public typealias PreparationCompletion = @MainActor (Result<PreparedExtensionPackage, EngineExtensionCatalogFailure>) -> Void
    public typealias PublicationCompletion = @MainActor (Result<URL, EngineExtensionCatalogFailure>) -> Void
    public typealias Activation = @MainActor (String, URL, @escaping Completion) -> Cancel

    private enum Phase { case queued, preparing, reviewing, publishing, installing, activating, finishing }
    @MainActor private final class Work {
        let complete: Completion
        let transaction = EngineExtensionTransaction(Phase.queued)
        var package: PreparedExtensionPackage?
        init(_ complete: @escaping Completion) { self.complete = complete }
    }

    private let scope: Scope
    private let isReady: @MainActor () -> Bool
    private let schedule: @MainActor (@escaping Cancel) -> Void
    private let startTimeout: @MainActor (@escaping Cancel) -> Cancel
    private let prepare: @MainActor (@escaping PreparationCompletion) -> Cancel
    private let review: @MainActor (PreparedExtensionPackage, @escaping @MainActor (Bool) -> Void) -> Cancel?
    private let publish: @MainActor (PreparedExtensionPackage, @escaping PublicationCompletion) -> Cancel
    private let install: @MainActor (EngineExtensionInstallationCommand, @escaping Completion) -> Cancel
    private let activate: Activation?
    private var pending: Work?
    public var busy: Bool { pending != nil }

    public init(scope: Scope, isReady: @escaping @MainActor () -> Bool, schedule: @escaping @MainActor (@escaping Cancel) -> Void,
                startTimeout: @escaping @MainActor (@escaping Cancel) -> Cancel,
                prepare: @escaping @MainActor (@escaping PreparationCompletion) -> Cancel,
                review: @escaping @MainActor (PreparedExtensionPackage, @escaping @MainActor (Bool) -> Void) -> Cancel?,
                publish: @escaping @MainActor (PreparedExtensionPackage, @escaping PublicationCompletion) -> Cancel,
                install: @escaping @MainActor (EngineExtensionInstallationCommand, @escaping Completion) -> Cancel,
                activate: Activation? = nil) {
        self.scope = scope
        self.isReady = isReady
        self.schedule = schedule
        self.startTimeout = startTimeout
        self.prepare = prepare
        self.review = review
        self.publish = publish
        self.install = install
        self.activate = activate
    }

    deinit {
        let work = pending
        Task { @MainActor in work?.transaction.stop() }
    }

    @discardableResult public func begin(complete: @escaping Completion) -> Bool {
        guard pending == nil else { return false }
        let work = Work(complete)
        pending = work
        schedule { [weak self, weak work] in
            guard let self, let work, self.pending === work, work.transaction.phase == .queued else { return }
            self.start(work)
        }
        return true
    }

    public func cancel() {
        guard let work = pending else { return }
        if work.transaction.phase == .finishing {
            work.transaction.cancelledWhileFinishing = true
        } else {
            finish(.failure(.cancelled), work)
        }
    }

    private func matches(_ work: Work, phase: Phase) -> Bool {
        pending === work && work.transaction.phase == phase && !work.transaction.cancelledWhileFinishing
    }

    private func current(_ work: Work, phase: Phase) -> Bool {
        guard matches(work, phase: phase), isReady(), matches(work, phase: phase), scope.isCurrent(),
              matches(work, phase: phase), isReady() else { return false }
        return matches(work, phase: phase)
    }

    private func requireCurrent(_ work: Work, phase: Phase) -> Bool {
        guard matches(work, phase: phase) else { return false }
        guard current(work, phase: phase) else { finish(.failure(.cancelled), work); return false }
        return true
    }

    private func reply<Value>(to work: Work, phase: Phase,
                              receive: @escaping @MainActor (EngineOriginalUBlockInstallationSession, Work, Value) -> Void) -> @MainActor (Value) -> Void {
        { [weak self, weak work] value in
            guard let self, let work, self.matches(work, phase: phase), work.transaction.claimReply(in: phase) else { return }
            work.transaction.afterInvocation { [weak self, weak work] in
                guard let self else { return }
                self.schedule { [weak self, weak work] in
                    guard let self, let work, self.requireCurrent(work, phase: phase) else { return }
                    receive(self, work, value)
                }
            }
        }
    }

    private func start(_ work: Work) {
        work.transaction.move(to: .preparing)
        guard requireCurrent(work, phase: .preparing) else { return }
        work.transaction.setDeadline(startTimeout { [weak self, weak work] in
            guard let self, let work else { return }
            self.finish(.failure(.timedOut), work)
        })
        guard requireCurrent(work, phase: .preparing) else { return }
        work.transaction.invoke(in: .preparing) {
            prepare(reply(to: work, phase: .preparing) { session, work, result in
                switch result {
                case .failure(let error): session.finish(.failure(error), work)
                case .success(let package): session.present(package, work)
                }
            })
        }
    }

    private func present(_ package: PreparedExtensionPackage, _ work: Work) {
        work.transaction.move(to: .reviewing)
        guard requireCurrent(work, phase: .reviewing) else { return }
        work.package = package
        let presented = work.transaction.invoke(in: .reviewing) {
            review(package, reply(to: work, phase: .reviewing) { session, work, accepted in
                guard accepted else { session.finish(.failure(.cancelled), work); return }
                session.publishApproved(work)
            })
        }
        if !presented, !work.transaction.receivedReply, matches(work, phase: .reviewing) {
            finish(.failure(.unavailable), work)
        }
    }

    private func publishApproved(_ work: Work) {
        work.transaction.move(to: .publishing)
        guard requireCurrent(work, phase: .publishing), let package = work.package else { return }
        work.transaction.invoke(in: .publishing) {
            publish(package, reply(to: work, phase: .publishing) { session, work, result in
                switch result {
                case .failure(let error): session.finish(.failure(error), work)
                case .success(let url): session.installPublished(url, work)
                }
            })
        }
    }

    private func installPublished(_ url: URL, _ work: Work) {
        work.transaction.move(to: .installing)
        guard requireCurrent(work, phase: .installing) else { return }
        guard let command = EngineExtensionInstallationCommand(kind: .unpacked, url: url) else {
            finish(.failure(.invalidReply), work)
            return
        }
        work.transaction.invoke(in: .installing) {
            install(command, reply(to: work, phase: .installing) { session, work, result in
                if case .success(let id) = result, let activate = session.activate {
                    session.activateInstalled(id, publishedURL: url, using: activate, work: work)
                } else {
                    session.finish(result, work)
                }
            })
        }
    }

    private func activateInstalled(_ extensionID: String, publishedURL: URL, using activate: Activation, work: Work) {
        work.transaction.move(to: .activating)
        guard requireCurrent(work, phase: .activating) else { return }
        guard BrowserExtensionRecord.validExternalID(extensionID) else { finish(.failure(.invalidReply), work); return }
        work.transaction.invoke(in: .activating) {
            activate(extensionID, publishedURL, reply(to: work, phase: .activating) { session, work, result in
                switch result {
                case .failure(let error): session.finish(.failure(error), work)
                case .success(let confirmedID):
                    session.finish(confirmedID == extensionID ? .success(extensionID) : .failure(.invalidReply), work)
                }
            })
        }
    }

    private func finish(_ result: Result<String, EngineExtensionCatalogFailure>, _ work: Work) {
        guard pending === work, work.transaction.phase != .finishing else { return }
        work.transaction.move(to: .finishing)
        work.transaction.stop()
        work.package = nil
        let delivered: Result<String, EngineExtensionCatalogFailure>
        if case .success = result, !current(work, phase: .finishing) {
            delivered = .failure(.cancelled)
        } else {
            delivered = result
        }
        pending = nil
        work.complete(delivered)
    }
}
