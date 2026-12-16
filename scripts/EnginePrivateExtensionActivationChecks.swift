import Foundation
import BrowserCore

@main struct EnginePrivateExtensionActivationChecks {
    typealias Failure = EngineExtensionCatalogFailure
    typealias Outcome = Result<String, Failure>
    static let id = String(repeating: "a", count: 32)
    static let foreignID = String(repeating: "b", count: 32)
    static let path = "/held/parent/AlcoveExtensions/published"

    final class Profile {}

    @MainActor final class Fixture {
        typealias Session = EnginePrivateExtensionActivationSession<Profile>
        let profile = Profile()
        lazy var scope = Session.Scope(profile: profile, directory: "/held/parent") { [unowned self] in
            checkScope?()
            return current
        }!
        var current = true
        var ready = true
        var inline = false
        var checkReady: Session.Cancel?
        var checkScope: Session.Cancel?
        var cancelTransport: Session.Cancel?
        var startDeadline: Session.Cancel?
        var inlineLoad: EngineExtensionCatalog?
        var inlineConfigure = false
        var revokeWhenLoadCancels: Int?
        var blockOnConfiguration = false
        var queued = [Session.Cancel]()
        var expired: Session.Cancel?
        var rechecks = [Session.Cancel]()
        var cancelledRechecks = 0
        var inlineRecheck = false
        var events = [String]()
        var completed = [Outcome]()
        var catalogReplies = [Session.CatalogCompletion]()
        var configureReplies = [Session.ConfigureCompletion]()
        var catalogGates = [Session.Gate]()
        var configureGates = [Session.Gate]()
        var requestScopes = [Session.Scope]()
        var configuredIDs = [String]()
        var cleaned = [String]()

        lazy var session = Session(scope: scope, isReady: { [unowned self] in
            checkReady?()
            return ready
        }, schedule: { [unowned self] action in
            if inline { action() } else { queued.append(action) }
        }, startTimeout: { [unowned self] action in
            expired = action
            startDeadline?()
            return { [weak self] in self?.cleaned.append("deadline") }
        }, scheduleRecheck: { [unowned self] action in
            rechecks.append(action)
            if inlineRecheck { action() }
            return { [weak self] in self?.cancelledRechecks += 1 }
        }, load: { [unowned self] scope, gate, answer in
            requestScopes.append(scope)
            catalogGates.append(gate)
            catalogReplies.append(answer)
            events.append("load")
            let request = catalogReplies.count
            if let inlineLoad { answer(.success(inlineLoad)) }
            return { [weak self] in
                guard let self else { return }
                cleaned.append("load\(request)")
                if revokeWhenLoadCancels == request { current = false }
                cancelTransport?()
            }
        }, configure: { [unowned self] scope, id, gate, answer in
            requestScopes.append(scope)
            configureGates.append(gate)
            configureReplies.append(answer)
            events.append("configure")
            if !blockOnConfiguration, gate() { configuredIDs.append(id) }
            let request = configureReplies.count
            if inlineConfigure { answer(.success(())) }
            return { [weak self] in self?.cleaned.append("configure\(request)"); self?.cancelTransport?() }
        })

        @discardableResult func begin(id: String = EnginePrivateExtensionActivationChecks.id,
                                      path: String = EnginePrivateExtensionActivationChecks.path) -> Bool {
            session.begin(extensionID: id, publishedDirectory: path) { [weak self] in self?.completed.append($0) }
        }

        func flush() {
            var iterations = 0
            while !queued.isEmpty, iterations < 40 {
                queued.removeFirst()()
                iterations += 1
            }
            if !queued.isEmpty { check(false, "scheduled work drains") }
        }

        func beginLoad() { begin(); flush() }
        func verified(_ catalog: EngineExtensionCatalog) { catalogReplies.first?(.success(catalog)); flush() }
        func acknowledge() { configureReplies.first?(.success(())); flush() }
    }

    @MainActor static var failures = 0
    @MainActor static var count = 0

    @MainActor static func check(_ value: Bool, _ label: String) {
        count += 1
        if !value { failures += 1 }
        print("\(value ? "PASS" : "FAIL"): \(label)")
    }

    static func catalog(id: String = Self.id, path: String? = Self.path, enabled: Bool = true,
                        modifiable: Bool = true, blocked: Bool = false, incognito: Bool = false) throws -> EngineExtensionCatalog {
        let row: [String: Any] = [
            "id": id, "path": path.map { $0 as Any } ?? NSNull(), "name": "Inert Fixture", "version": "1",
            "description": "", "state": enabled ? "ENABLED" : "DISABLED", "location": "unpacked", "enabled": enabled,
            "incognito": incognito, "fileAccess": false, "userScriptsAvailable": false, "userScripts": false,
            "pinned": false, "mayModify": modifiable, "blockedByPolicy": blocked, "permissions": [], "sites": [], "errors": [],
            "siteAccess": NSNull(), "optionsUrl": NSNull(), "homepageUrl": NSNull()
        ]
        return try EngineExtensionCatalog(data: JSONSerialization.data(withJSONObject: ["extensions": [row]]))
    }

    @MainActor static func main() throws {
        let installed = try catalog()
        let granted = try catalog(incognito: true)

        do {
            let f = Fixture()
            check(f.begin() && f.session.busy && f.events.isEmpty, "activation is deferred and owns one transaction")
            check(!f.begin(id: foreignID), "a second request cannot replace the original extension")
            f.flush()
            let originalAnswer = f.catalogReplies.first
            originalAnswer?(.success(installed))
            originalAnswer?(.failure(.unavailable))
            check(f.queued.count == 1 && f.catalogGates.first?() == false, "first catalog reply retires its gate and schedules one advance")
            f.flush()
            check(f.events == ["load", "configure"] && f.configuredIDs == [id], "only the validated installed extension can be configured")
            originalAnswer?(.success(granted))
            f.configureReplies.first?(.success(()))
            f.configureReplies.first?(.success(()))
            check(f.queued.count == 1 && f.configureGates.first?() == false, "first acknowledgement retires its gate and schedules one advance")
            f.flush()
            check(f.events == ["load", "configure", "load"] && f.completed.isEmpty && f.session.busy,
                  "acknowledgement alone cannot report private access")
            check(f.requestScopes.count == 3 && f.requestScopes.allSatisfy { $0 === f.scope && $0.profile === f.profile },
                  "both catalogs and configure use the original scope")
            f.catalogReplies.last?(.success(granted))
            f.catalogReplies.last?(.success(granted))
            f.flush()
            check(f.completed == [.success(id)] && !f.session.busy && f.cleaned.sorted() == ["configure1", "deadline", "load1", "load2"],
                  "fresh registry confirms exactly once and all handles retire")
            f.expired?()
            check(f.completed == [.success(id)], "late deadline cannot change the result")
        }

        let missing = try EngineExtensionCatalog(data: Data(#"{"extensions":[]}"#.utf8))
        let reloading = try catalog(enabled: false, incognito: true)
        let invalidFirstRows: [(String, EngineExtensionCatalog, Failure)] = [
            ("missing installed row", missing, .invalidReply),
            ("wrong native ID", try catalog(id: foreignID), .invalidReply),
            ("wrong exact path", try catalog(path: path + "/other"), .invalidReply),
            ("absent path", try catalog(path: nil), .invalidReply),
            ("disabled extension", try catalog(enabled: false), .unavailable),
            ("immutable extension", try catalog(modifiable: false), .unavailable),
            ("policy-blocked extension", try catalog(blocked: true), .unavailable)
        ]
        for (reason, catalog, error) in invalidFirstRows {
            let f = Fixture()
            f.beginLoad()
            f.verified(catalog)
            check(f.events == ["load"] && f.completed == [.failure(error)], "\(reason) cannot dispatch configure")
        }
        do {
            let f = Fixture()
            f.begin(path: path + "/caf\u{00E9}")
            f.flush()
            f.verified(try catalog(path: path + "/cafe\u{0301}"))
            check(f.events == ["load"] && f.completed == [.failure(.invalidReply)], "path matching uses the exact published bytes")
        }
        for (id, path) in [("short", path), (id, "relative"), (id, "/"), (id, "/bad\0path")] {
            let f = Fixture()
            f.begin(id: id, path: path)
            f.flush()
            check(f.events.isEmpty && f.completed == [.failure(.invalidReply)], "invalid activation input never starts a native request")
        }

        for (reason, catalog, error) in [("incognito unchanged", installed, Failure.invalidReply)] + invalidFirstRows.dropFirst() {
            let f = Fixture()
            f.beginLoad()
            f.verified(installed)
            f.acknowledge()
            f.catalogReplies.last?(.success(catalog))
            f.flush()
            check(f.events == ["load", "configure", "load"] && f.completed == [.failure(error)] && f.rechecks.isEmpty,
                  "fresh catalog with \(reason) fails immediately")
        }
        do {
            let f = Fixture()
            f.beginLoad()
            f.verified(installed)
            f.configureReplies.first?(.failure(.engine("Policy refused")))
            f.flush()
            check(f.events == ["load", "configure"] && f.completed == [.failure(.engine("Policy refused"))], "configure failures are preserved without retry")
        }
        do {
            let f = Fixture()
            f.beginLoad()
            f.catalogReplies.first?(.failure(.tooLarge))
            f.flush()
            check(f.events == ["load"] && f.completed == [.failure(.tooLarge)], "catalog failure is preserved without configure")
        }

        do {
            let f = Fixture()
            f.beginLoad()
            f.catalogReplies.first?(.success(installed))
            f.current = false
            f.flush()
            check(f.events == ["load"] && f.completed == [.failure(.cancelled)], "revocation between catalog reply and dispatch prevents configure")
        }
        do {
            let f = Fixture()
            f.beginLoad()
            f.verified(installed)
            f.configureReplies.first?(.success(()))
            f.ready = false
            f.flush()
            check(f.events == ["load", "configure"] && f.completed == [.failure(.cancelled)], "loss of readiness after acknowledgement prevents confirmation")
        }
        do {
            let f = Fixture()
            f.beginLoad()
            f.verified(installed)
            f.acknowledge()
            f.catalogReplies.last?(.success(granted))
            f.current = false
            f.flush()
            check(f.completed == [.failure(.cancelled)], "revocation before delivery blocks private success")
        }
        do {
            let f = Fixture()
            f.beginLoad()
            f.verified(installed)
            f.acknowledge()
            f.cancelTransport = { [unowned f] in f.current = false }
            f.catalogReplies.last?(.success(granted))
            f.flush()
            check(f.completed == [.failure(.cancelled)], "revocation during final transport cleanup blocks private success")
        }
        do {
            let f = Fixture()
            f.beginLoad()
            f.cancelTransport = { [unowned f] in f.current = false }
            f.verified(installed)
            check(f.events == ["load"] && f.completed == [.failure(.cancelled)], "revocation in the first transport cleanup prevents configure")
        }
        do {
            let f = Fixture()
            f.blockOnConfiguration = true
            f.beginLoad()
            f.verified(installed)
            check(f.configureGates.first?() == true, "configure gate is live for the exact pending phase")
            f.current = false
            check(f.configureGates.first?() == false, "configure gate independently fences late native dispatch")
            f.session.cancel()
        }
        do {
            let f = Fixture()
            f.beginLoad()
            let oldReply = f.catalogReplies.first
            let oldGate = f.catalogGates.first
            let oldDeadline = f.expired
            f.session.cancel()
            f.beginLoad()
            oldReply?(.success(installed))
            oldDeadline?()
            f.flush()
            check(oldGate?() == false && f.events == ["load", "load"] && f.completed == [.failure(.cancelled)] && f.session.busy,
                  "cancel and restart fence old callbacks, gates, and deadline")
            f.session.cancel()
        }
        do {
            let f = Fixture()
            f.beginLoad()
            f.verified(installed)
            f.expired?()
            f.configureReplies.first?(.success(()))
            f.flush()
            check(f.completed == [.failure(.timedOut)] && f.events == ["load", "configure"] && f.cleaned.contains("configure1"),
                  "timeout retires pending configure and ignores late acknowledgement")
        }
        do {
            let f = Fixture()
            f.startDeadline = { [unowned f] in f.expired?() }
            f.beginLoad()
            check(f.completed == [.failure(.timedOut)] && f.events.isEmpty && f.cleaned == ["deadline"],
                  "inline deadline prevents dispatch and releases the returned deadline")
        }
        do {
            let f = Fixture()
            f.checkReady = { [unowned f] in f.session.cancel() }
            f.beginLoad()
            check(f.events.isEmpty && f.completed == [.failure(.cancelled)], "reentrant readiness cancellation prevents catalog dispatch")
        }
        do {
            let f = Fixture()
            f.beginLoad()
            f.verified(installed)
            f.acknowledge()
            f.checkScope = { [unowned f] in f.session.cancel() }
            f.catalogReplies.last?(.success(granted))
            f.flush()
            check(f.completed == [.failure(.cancelled)], "reentrant scope cancellation prevents success")
        }
        do {
            let f = Fixture()
            f.inline = true
            f.inlineLoad = granted
            f.inlineConfigure = true
            check(f.begin() && f.events == ["load", "configure", "load"] && f.completed == [.success(id)],
                  "inline scheduling and replies preserve the native sequence")
            check(f.cleaned.sorted() == ["configure1", "deadline", "load1", "load2"], "inline replies release handles returned after advancing")
        }
        do {
            let f = Fixture()
            f.inline = true
            f.inlineLoad = installed
            f.inlineConfigure = true
            f.begin()
            check(f.completed == [.failure(.invalidReply)] && f.configuredIDs == [id], "inline acknowledgement also needs confirmed incognito")
        }

        do {
            let f = Fixture()
            f.beginLoad()
            f.verified(installed)
            f.acknowledge()
            var scopeChecks = 0
            f.checkScope = { [unowned f] in
                scopeChecks += 1
                if scopeChecks == 2 { f.ready = false }
            }
            f.catalogReplies.last?(.success(granted))
            f.flush()
            check(f.completed == [.failure(.cancelled)], "readiness lost inside scope validation blocks success")
        }
        for request in [1, 2] {
            let f = Fixture()
            f.inline = true
            f.inlineLoad = granted
            f.inlineConfigure = true
            f.revokeWhenLoadCancels = request
            f.begin()
            let expectedEvents = request == 1 ? ["load"] : ["load", "configure", "load"]
            check(f.completed == [.failure(.cancelled)] && f.events == expectedEvents,
                  "inline catalog reply waits for its transport cleanup before advancement")
        }

        do {
            let f = Fixture()
            f.beginLoad()
            f.verified(installed)
            f.acknowledge()
            let firstConfirmation = f.catalogReplies.last
            let firstGate = f.catalogGates.last
            firstConfirmation?(.success(missing))
            f.flush()
            check(f.completed.isEmpty && f.rechecks.count == 1 && f.events == ["load", "configure", "load"],
                  "a temporarily absent extension schedules one later read")
            f.rechecks.first?()
            f.rechecks.first?()
            f.flush()
            check(f.events == ["load", "configure", "load", "load"] && firstGate?() == false,
                  "duplicate timer callbacks cannot open a second catalog request or reactivate an old gate")
            firstConfirmation?(.success(granted))
            f.catalogReplies.last?(.success(reloading))
            f.flush()
            check(f.completed.isEmpty && f.rechecks.count == 2 && f.configuredIDs == [id],
                  "same-path disabled row with the written preference waits for Chromium to finish reloading")
            f.rechecks.last?()
            f.flush()
            f.catalogReplies.last?(.success(granted))
            f.flush()
            check(f.completed == [.success(id)] && f.configuredIDs == [id] && f.cancelledRechecks == 2 && !f.session.busy,
                  "a later enabled incognito catalog confirms exactly one write")
        }
        do {
            let f = Fixture()
            f.beginLoad()
            f.verified(installed)
            f.acknowledge()
            for _ in 1...30 where f.session.busy {
                f.catalogReplies.last?(.success(reloading))
                f.flush()
                if f.session.busy { f.rechecks.last?(); f.flush() }
            }
            check(f.events.filter { $0 == "load" }.count == 31 && f.rechecks.count == 29 &&
                  f.configuredIDs == [id] && f.completed == [.failure(.timedOut)] && f.cancelledRechecks == 29,
                  "confirmation exhaustion bounds read-only requests to 30 attempts")
        }
        for stop in ["cancel", "deadline", "revocation"] {
            let f = Fixture()
            f.beginLoad()
            f.verified(installed)
            f.acknowledge()
            f.catalogReplies.last?(.success(reloading))
            f.flush()
            switch stop {
            case "cancel": f.session.cancel()
            case "deadline": f.expired?()
            default: f.current = false
            }
            f.rechecks.last?()
            f.flush()
            let expected: Failure = stop == "deadline" ? .timedOut : .cancelled
            check(f.completed == [.failure(expected)] && f.cancelledRechecks == 1 &&
                  f.events == ["load", "configure", "load"], "\(stop) during a reload wait prevents another native read")
        }
        for (reason, catalog, error) in [
            ("mismatched published path", try catalog(path: path + "/elsewhere", enabled: false, incognito: true), Failure.invalidReply),
            ("replacement at the published path", try catalog(id: foreignID, enabled: false, incognito: true), .invalidReply),
            ("policy block with incognito preference", try catalog(enabled: false, blocked: true, incognito: true), .unavailable),
            ("lost authority with incognito preference", try catalog(enabled: false, modifiable: false, incognito: true), .unavailable)
        ] {
            let f = Fixture()
            f.beginLoad()
            f.verified(installed)
            f.acknowledge()
            f.catalogReplies.last?(.success(catalog))
            f.flush()
            check(f.completed == [.failure(error)] && f.rechecks.isEmpty, "\(reason) cannot be reclassified as a reload")
        }
        do {
            let f = Fixture()
            f.inline = true
            f.inlineConfigure = true
            f.inlineRecheck = true
            f.begin()
            f.verified(installed)
            f.catalogReplies.last?(.success(reloading))
            check(f.completed == [.failure(.unavailable)] && f.events == ["load", "configure", "load"] && f.cancelledRechecks == 1,
                  "an inline recheck scheduler cannot run a busy loop")
        }

        print("Private extension activation: \(count) checks, \(failures) failures")
        exit(failures == 0 ? 0 : 1)
    }
}
