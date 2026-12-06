import Foundation
import BrowserCore

@MainActor private final class RetirementBoundary {
    var allowed = true
    var current = true
    var removed = false
    var answer: (@MainActor (Bool) -> Void)?
    var immediateAnswer: Bool?
    var onAsk: (@MainActor () -> Void)?
    var onCurrent: (@MainActor () -> Void)?
    var onRemoved: (@MainActor () -> Void)?
    var onClose: (@MainActor () -> Void)?
    var askCount = 0
    var closeCount = 0
    var currentReads = 0
    var removalReads = 0
    var enteredDuringNativeDelivery = false
    var completionDuringNativeDelivery = false
    var results: [PageRetirementResult] = []
    func make() -> PageRetirement {
        PageRetirement(authority: { [weak self] in self?.allowed == true }, current: { [weak self] in
            guard let self else { return false }; currentReads += 1
            let action = onCurrent; onCurrent = nil; action?(); return current
        }, removed: { [weak self] in
            guard let self else { return false }; removalReads += 1
            let action = onRemoved; onRemoved = nil; action?(); return removed
        }, ask: { [weak self] callback in
            guard let self else { return }; askCount += 1; answer = callback
            enteredDuringNativeDelivery = enteredDuringNativeDelivery || EngineNativeEvents.isDelivering
            onAsk?(); if let immediateAnswer { callback(immediateAnswer) }
        }, close: { [weak self] in
            guard let self else { return }; closeCount += 1
            enteredDuringNativeDelivery = enteredDuringNativeDelivery || EngineNativeEvents.isDelivering
            onClose?()
        }, completion: { [weak self] result in
            guard let self else { return }
            completionDuringNativeDelivery = completionDuringNativeDelivery || EngineNativeEvents.isDelivering
            results.append(result)
        })
    }
}

@main struct PageRetirementChecks {
    @MainActor static func main() async {
        var checks = 0, failures = 0
        func check(_ value: Bool, _ name: String) {
            checks += 1; if !value { failures += 1 }
            print("\(value ? "PASS" : "FAIL"): \(name)")
        }
        do {
            let b = RetirementBoundary(), transaction = b.make()
            transaction.start(); transaction.start()
            check(b.askCount == 1 && b.closeCount == 0 && b.results.isEmpty,
                  "A pending leave decision retains the page and coalesces repeated start")
            b.answer?(true)
            check(b.closeCount == 1 && b.results.isEmpty,"Consent requests native close without claiming removal")
            transaction.refresh()
            check(b.results.isEmpty,"A closing page is retained while native membership remains")
            b.removed = true; b.current = false; transaction.refresh(); transaction.refresh()
            check(b.results == [.closed],"Confirmed removal completes once after current-page authority expires")
        }
        do {
            let b = RetirementBoundary(); b.immediateAnswer = false
            let transaction = b.make(); transaction.start(); b.answer?(true); transaction.refresh()
            check(b.closeCount == 0 && b.results == [.cancelled],"Cancelling the leave prompt never closes or later completes twice")
        }
        do {
            let b = RetirementBoundary(); b.immediateAnswer = true
            let transaction = b.make(); transaction.start(); b.answer?(true); b.answer?(false)
            check(b.closeCount == 1 && b.results.isEmpty,"Duplicate engine replies issue at most one close")
            b.removed = true; transaction.refresh()
            check(b.results == [.closed],"A synchronous affirmative reply still waits for real removal")
        }
        do {
            let b = RetirementBoundary(); b.allowed = false
            let transaction = b.make(); transaction.start()
            check(b.askCount == 0 && b.currentReads == 0 && b.removalReads == 0 && b.results == [.unavailable],
                  "Revoked engine authority prevents all native inspection and prompts")
        }
        do {
            let b = RetirementBoundary(), transaction = b.make(); transaction.start()
            b.current = false; b.answer?(true)
            check(b.closeCount == 0 && b.results == [.unavailable],"A changed document or owner invalidates an old affirmative reply")
        }
        do {
            let b = RetirementBoundary(), transaction = b.make(); transaction.start()
            let reads = b.currentReads + b.removalReads; b.allowed = false; b.answer?(true)
            check(b.closeCount == 0 && b.currentReads + b.removalReads == reads && b.results == [.unavailable],
                  "Shutdown before the reply cannot touch a native page or close it")
        }
        do {
            let b = RetirementBoundary(), transaction = b.make()
            b.onCurrent = { [weak transaction] in transaction?.invalidate() }; transaction.start()
            check(b.askCount == 0 && b.results == [.unavailable],"Invalidation reentered from ownership validation prevents the prompt")
        }
        do {
            let b = RetirementBoundary(), transaction = b.make()
            b.onAsk = { [weak transaction] in transaction?.invalidate() }; b.immediateAnswer = true; transaction.start()
            check(b.closeCount == 0 && b.results == [.unavailable],"Invalidation during a synchronous prompt prevents its late close")
        }
        do {
            let b = RetirementBoundary(), transaction = b.make(); transaction.start()
            b.onClose = { [weak transaction, weak b] in b?.removed = true; transaction?.refresh() }
            b.answer?(true)
            check(b.closeCount == 1 && b.results == [.closed],"Synchronous removal from native close publishes one result")
        }
        do {
            let b = RetirementBoundary(), transaction = b.make(); transaction.start(); b.answer?(true)
            b.allowed = false; let reads = b.currentReads + b.removalReads; transaction.refresh()
            check(b.results == [.unavailable] && b.currentReads + b.removalReads == reads,
                  "Shutdown while waiting for removal performs no further native queries")
        }
        do {
            let b = RetirementBoundary(), transaction = b.make(); transaction.start(); b.answer?(true)
            b.removed = true; b.onRemoved = { [weak transaction] in transaction?.invalidate() }; transaction.refresh()
            check(b.results == [.unavailable],"Reentrant invalidation during removal inspection revokes the result")
        }
        do {
            let b = RetirementBoundary(), transaction = b.make()
            EngineNativeEvents.perform { transaction.start() }
            check(b.askCount == 0,"A request in a native notification does not enter the engine recursively")
            for _ in 0..<8 { await Task.yield() }
            check(b.askCount == 1 && !b.enteredDuringNativeDelivery,"The deferred prompt runs outside native delivery")
            EngineNativeEvents.perform { b.answer?(true); b.answer?(false) }
            check(b.closeCount == 0,"A native reply defers close until its notification stack returns")
            for _ in 0..<8 { await Task.yield() }
            check(b.closeCount == 1 && b.results.isEmpty && !b.enteredDuringNativeDelivery,
                  "The first native reply wins even when conflicting replies are deferred together")
            transaction.invalidate()
            check(b.results == [.unavailable],"Explicit invalidation releases a still-pending completion once")
        }
        do {
            let b = RetirementBoundary(), transaction = b.make(); transaction.start()
            EngineNativeEvents.perform { b.answer?(false) }
            b.removed = true; transaction.refresh()
            check(b.results == [.cancelled] && b.closeCount == 0,
                  "A deferred cancellation wins over a later removal event before its queued reply is applied")
        }
        do {
            let b = RetirementBoundary(), transaction = b.make(); transaction.start()
            let reads = b.currentReads + b.removalReads
            EngineNativeEvents.perform { transaction.invalidate(); b.answer?(true); transaction.refresh() }
            check(b.results.isEmpty && b.closeCount == 0,
                  "Native invalidation revokes close immediately while deferring completion publication")
            for _ in 0..<8 { await Task.yield() }
            check(b.results == [.unavailable] && !b.completionDuringNativeDelivery && b.currentReads + b.removalReads == reads,
                  "Invalidation publishes once outside native delivery without later native inspection")
        }
        print("\(checks) retirement checks, \(failures) failures")
        exit(failures == 0 ? 0 : 1)
    }
}
