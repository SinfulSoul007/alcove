import Foundation

public enum PageRetirementResult: Equatable, Sendable {
    case closed, cancelled, unavailable
}

/// Consent authorizes a close request. Only confirmed native removal authorizes
/// retiring the saved model. All native access stays behind the live authority.
@MainActor public final class PageRetirement {
    private enum Phase { case idle, queued, asking, answerPending, cancelPending, closing, finished }
    private enum Inspection { case current, removed, unavailable }
    private var phase = Phase.idle
    private let authority: @MainActor () -> Bool
    private let current: @MainActor () -> Bool
    private let removed: @MainActor () -> Bool
    private let ask: @MainActor (@escaping @MainActor (Bool) -> Void) -> Void
    private let close: @MainActor () -> Void
    private var completion: (@MainActor (PageRetirementResult) -> Void)?

    public init(authority: @escaping @MainActor () -> Bool,
                current: @escaping @MainActor () -> Bool,
                removed: @escaping @MainActor () -> Bool,
                ask: @escaping @MainActor (@escaping @MainActor (Bool) -> Void) -> Void,
                close: @escaping @MainActor () -> Void,
                completion: @escaping @MainActor (PageRetirementResult) -> Void) {
        self.authority = authority; self.current = current; self.removed = removed
        self.ask = ask; self.close = close; self.completion = completion
    }
    public func start() {
        guard phase == .idle else { return }; phase = .queued
        outsideDelivery { [weak self] in self?.begin() }
    }
    private func outsideDelivery(_ action: @escaping @MainActor () -> Void) {
        if EngineNativeEvents.isDelivering { EngineNativeEvents.scheduleAfterDelivery(action) }
        else { action() }
    }
    private func inspect(_ expected: Phase) -> Inspection {
        guard phase == expected, authority(), phase == expected else { return .unavailable }
        let gone = removed()
        guard phase == expected, authority(), phase == expected else { return .unavailable }
        if gone { return .removed }
        let valid = current()
        guard phase == expected, authority(), phase == expected else { return .unavailable }
        return valid ? .current : .unavailable
    }
    private func begin() {
        guard phase == .queued else { return }
        switch inspect(.queued) {
        case .removed: finish(.closed)
        case .unavailable: finish(.unavailable)
        case .current:
            guard phase == .queued else { return }; phase = .asking
            ask { [weak self] answer in self?.received(answer) }
        }
    }
    private func received(_ answer: Bool) {
        // Claim the first answer before deferring: engine callbacks can submit
        // conflicting replies while the native notification stack is active.
        guard phase == .asking else { return }; phase = answer ? .answerPending : .cancelPending
        outsideDelivery { [weak self] in self?.apply(answer) }
    }
    private func apply(_ answer: Bool) {
        guard phase == (answer ? .answerPending : .cancelPending) else { return }
        guard answer else { finish(.cancelled); return }
        switch inspect(.answerPending) {
        case .removed: finish(.closed)
        case .unavailable: finish(.unavailable)
        case .current:
            guard phase == .answerPending else { return }; phase = .closing
            close(); refresh()
        }
    }
    public func refresh() {
        outsideDelivery { [weak self] in self?.refreshNow() }
    }
    private func refreshNow() {
        if phase == .cancelPending { finish(.cancelled); return }
        guard phase == .asking || phase == .answerPending || phase == .closing else { return }
        switch inspect(phase) {
        case .removed: finish(.closed)
        case .unavailable: finish(.unavailable)
        case .current: break
        }
    }
    public func invalidate() { finish(.unavailable) }
    private func finish(_ result: PageRetirementResult) {
        guard phase != .finished else { return }; phase = .finished
        let callback = completion; completion = nil
        outsideDelivery { callback?(result) }
    }
}
