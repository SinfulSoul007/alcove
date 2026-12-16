import Foundation

/// Owns the transport and deadline for one extension transaction. The phase
/// changes before any cleanup, since a cancellation handle may call back inline.
@MainActor final class EngineExtensionTransaction<Phase: Equatable> {
    typealias Cancel = @MainActor () -> Void

    private(set) var phase: Phase
    private(set) var receivedReply = false
    var cancelledWhileFinishing = false
    private var stopped = false
    private var invoking = false
    private var deferredReply: Cancel?
    private var transport: Cancel?
    private var deadline: Cancel?

    init(_ phase: Phase) { self.phase = phase }

    func move(to phase: Phase) {
        self.phase = phase
        receivedReply = false
        let cancel = transport
        transport = nil
        cancel?()
    }

    func claimReply(in phase: Phase) -> Bool {
        guard !stopped, self.phase == phase, !receivedReply else { return false }
        receivedReply = true
        return true
    }

    /// Inline replies wait until the transport has returned its cancellation
    /// handle so teardown can revoke authority before the next handoff.
    @discardableResult func invoke(in phase: Phase, _ start: () -> Cancel?) -> Bool {
        invoking = true
        let cancel = start()
        invoking = false
        if let cancel {
            if stopped || self.phase != phase { cancel() } else { transport = cancel }
        }
        let reply = deferredReply
        deferredReply = nil
        reply?()
        return cancel != nil
    }

    func afterInvocation(_ deliver: @escaping Cancel) {
        if invoking { deferredReply = deliver } else { deliver() }
    }

    func setDeadline(_ cancel: @escaping Cancel) {
        if stopped { cancel() } else { deadline = cancel }
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        deferredReply = nil
        let stopDeadline = deadline
        let stopTransport = transport
        deadline = nil
        transport = nil
        stopDeadline?()
        stopTransport?()
    }
}

/// A private grant requires a fresh installed row both before the write and
/// after its acknowledgement. Every step stays bound to the original scope.
@MainActor public final class EnginePrivateExtensionActivationSession<Profile: AnyObject> {
    public typealias Scope = EngineExtensionCatalogScope<Profile>
    public typealias Cancel = @MainActor () -> Void
    public typealias Gate = @MainActor () -> Bool
    public typealias Completion = EngineExtensionInstallationSession<Profile>.Completion
    public typealias CatalogCompletion = @MainActor (Result<EngineExtensionCatalog, EngineExtensionCatalogFailure>) -> Void
    public typealias LoadCompletion = CatalogCompletion
    public typealias ConfigureCompletion = @MainActor (Result<Void, EngineExtensionCatalogFailure>) -> Void

    private enum Phase: Equatable {
        case queued, verifying, configuring, finishing
        case confirming(Int), waitingToConfirm(Int)
    }
    private static var maximumConfirmationAttempts: Int { 30 }

    @MainActor private final class Work {
        let extensionID: String
        let publishedDirectory: String
        let complete: Completion
        let transaction = EngineExtensionTransaction(Phase.queued)

        init(extensionID: String, publishedDirectory: String, complete: @escaping Completion) {
            self.extensionID = extensionID
            self.publishedDirectory = publishedDirectory
            self.complete = complete
        }
    }

    private let scope: Scope
    private let isReady: Gate
    private let schedule: @MainActor (@escaping Cancel) -> Void
    private let startTimeout: @MainActor (@escaping Cancel) -> Cancel
    private let scheduleRecheck: @MainActor (@escaping Cancel) -> Cancel
    private let load: @MainActor (Scope, @escaping Gate, @escaping CatalogCompletion) -> Cancel
    private let configure: @MainActor (Scope, String, @escaping Gate, @escaping ConfigureCompletion) -> Cancel
    private var pending: Work?
    public var busy: Bool { pending != nil }

    public init(scope: Scope, isReady: @escaping Gate, schedule: @escaping @MainActor (@escaping Cancel) -> Void,
                startTimeout: @escaping @MainActor (@escaping Cancel) -> Cancel,
                scheduleRecheck: @escaping @MainActor (@escaping Cancel) -> Cancel,
                load: @escaping @MainActor (Scope, @escaping Gate, @escaping CatalogCompletion) -> Cancel,
                configure: @escaping @MainActor (Scope, String, @escaping Gate, @escaping ConfigureCompletion) -> Cancel) {
        self.scope = scope
        self.isReady = isReady
        self.schedule = schedule
        self.startTimeout = startTimeout
        self.scheduleRecheck = scheduleRecheck
        self.load = load
        self.configure = configure
    }

    deinit {
        let work = pending
        Task { @MainActor in work?.transaction.stop() }
    }

    @discardableResult public func begin(extensionID: String, publishedDirectory: String, complete: @escaping Completion) -> Bool {
        guard pending == nil else { return false }
        let work = Work(extensionID: extensionID, publishedDirectory: publishedDirectory, complete: complete)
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

    private func gate(_ work: Work, phase: Phase) -> Gate {
        { [weak self, weak work] in
            guard let self, let work, !work.transaction.receivedReply, self.current(work, phase: phase) else { return false }
            return !work.transaction.receivedReply
        }
    }

    private func reply<Value>(to work: Work, phase: Phase,
                              receive: @escaping @MainActor (EnginePrivateExtensionActivationSession, Work, Value) -> Void) -> @MainActor (Value) -> Void {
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
        guard BrowserExtensionRecord.validExternalID(work.extensionID), work.publishedDirectory.hasPrefix("/"),
              work.publishedDirectory != "/", work.publishedDirectory.utf8.count <= 32768,
              !work.publishedDirectory.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else {
            finish(.failure(.invalidReply), work)
            return
        }
        work.transaction.move(to: .verifying)
        guard requireCurrent(work, phase: .verifying) else { return }
        work.transaction.setDeadline(startTimeout { [weak self, weak work] in
            guard let self, let work else { return }
            self.finish(.failure(.timedOut), work)
        })
        loadCatalog(work, phase: .verifying)
    }

    private func loadCatalog(_ work: Work, phase: Phase) {
        guard requireCurrent(work, phase: phase) else { return }
        work.transaction.invoke(in: phase) {
            load(scope, gate(work, phase: phase), reply(to: work, phase: phase) { session, work, result in
                session.readCatalog(result, work: work, phase: phase)
            })
        }
    }

    private func readCatalog(_ result: Result<EngineExtensionCatalog, EngineExtensionCatalogFailure>, work: Work, phase: Phase) {
        switch result {
        case .failure(let error):
            finish(.failure(error), work)
        case .success(let catalog):
            let publishedPath = work.publishedDirectory.utf8
            guard let entry = catalog.entries.first(where: { $0.id == work.extensionID }) else {
                if case .confirming(let attempt) = phase,
                   !catalog.entries.contains(where: { $0.path?.utf8.elementsEqual(publishedPath) == true }) {
                    waitForReload(work, after: attempt)
                } else {
                    finish(.failure(.invalidReply), work)
                }
                return
            }
            guard entry.path?.utf8.elementsEqual(publishedPath) == true else {
                finish(.failure(.invalidReply), work)
                return
            }
            guard entry.mayModify, !entry.blockedByPolicy else {
                finish(.failure(.unavailable), work)
                return
            }
            if !entry.enabled {
                // Chromium writes the preference before it disables and reloads
                // an unpacked extension. Never treat that preference as success.
                if case .confirming(let attempt) = phase, entry.state == "DISABLED", entry.incognito {
                    waitForReload(work, after: attempt)
                } else {
                    finish(.failure(.unavailable), work)
                }
                return
            }
            if phase == .verifying {
                configurePrivateAccess(work)
            } else {
                finish(entry.incognito ? .success(work.extensionID) : .failure(.invalidReply), work)
            }
        }
    }

    private func confirm(_ work: Work, attempt: Int) {
        let phase = Phase.confirming(attempt)
        work.transaction.move(to: phase)
        loadCatalog(work, phase: phase)
    }

    private func waitForReload(_ work: Work, after attempt: Int) {
        guard attempt < Self.maximumConfirmationAttempts else {
            finish(.failure(.timedOut), work)
            return
        }
        let phase = Phase.waitingToConfirm(attempt)
        work.transaction.move(to: phase)
        guard requireCurrent(work, phase: phase) else { return }
        let retry: @MainActor (()) -> Void = reply(to: work, phase: phase) { session, work, _ in
            session.confirm(work, attempt: attempt + 1)
        }
        var registered = false
        var firedInline = false
        work.transaction.invoke(in: phase) {
            let cancel = scheduleRecheck {
                guard registered else { firedInline = true; return }
                retry(())
            }
            registered = true
            return cancel
        }
        // The caller supplies a real delay. A synchronous timer cannot cause a
        // loop of catalog dispatches on the same stack.
        if firedInline { finish(.failure(.unavailable), work) }
    }

    private func configurePrivateAccess(_ work: Work) {
        work.transaction.move(to: .configuring)
        guard requireCurrent(work, phase: .configuring) else { return }
        work.transaction.invoke(in: .configuring) {
            configure(scope, work.extensionID, gate(work, phase: .configuring), reply(to: work, phase: .configuring) { session, work, result in
                switch result {
                case .failure(let error): session.finish(.failure(error), work)
                case .success: session.confirm(work, attempt: 1)
                }
            })
        }
    }

    private func finish(_ result: Result<String, EngineExtensionCatalogFailure>, _ work: Work) {
        guard pending === work, work.transaction.phase != .finishing else { return }
        work.transaction.move(to: .finishing)
        work.transaction.stop()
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
