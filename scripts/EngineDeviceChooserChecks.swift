import Foundation
import BrowserCore

// Audited Foundation-only fixture: no AppKit, SDK, hardware, files, credentials,
// network, task spawning, or application initialization.
@main struct EngineDeviceChooserChecks {
    @MainActor static func main() {
        var checks = 0, failures = 0
        func check(_ condition: Bool, _ name: String) {
            checks += 1
            if !condition { failures += 1 }
            print("\(condition ? "PASS" : "FAIL"): \(name)")
        }
        func payload(_ id: Int32 = 7, names: [String] = ["Ardia Test Device"]) -> [String: Any] {
            ["id": id, "open": true, "title": "example.test wants to pair", "okLabel": "Pair",
             "cancelLabel": "Cancel", "noOptionsText": "No devices found", "scanningText": "Scanning…",
             "refreshing": false, "canRefresh": true, "adapterOff": false, "unauthorized": false,
             "bothButtonsEnabled": false, "showSignal": true,
             "options": names.map { ["name": $0, "connected": false, "paired": false, "signal": 3] as [String: Any] }]
        }
        let snapshot = EngineDeviceChooserSnapshot(dictionary: payload())
        check(snapshot?.id == 7 && snapshot?.options.first?.name == "Ardia Test Device", "Pinned complete snapshot accepts engine option order")
        check(EngineDeviceChooserSnapshot(dictionary: ["id": 7, "open": false, "options": []])?.isOpen == false, "Engine terminal snapshot needs no open-state fields")
        for (key, value) in [("id", true as Any), ("id", 1.25 as Any), ("open", 1 as Any), ("refreshing", 1 as Any), ("options", [["name": "missing metadata"]] as Any)] {
            var malformed = payload(); malformed[key] = value
            check(EngineDeviceChooserSnapshot(dictionary: malformed) == nil, "Malformed \(key) cannot become consent")
        }
        final class Surface {}; final class Page {}
        struct Presented { let id: Int32; var revision: UInt64; var firstName: String?; let act: @MainActor (EngineDeviceChooserAction, UInt64) -> Void }
        var queue: [@MainActor () -> Void] = [], visible: [Int32: Presented] = [:]
        var commands: [(Int32, EngineDeviceChooserAction)] = [], closed: [Int32] = []
        var alive = true, ready = true, current = true
        var revokeOnDismiss: (@MainActor () -> Void)?
        var validationHook: (@MainActor () -> Void)?
        var presentationValidationHook: (@MainActor () -> Void)?
        let window = Surface(), page = Page(), otherPage = Page()
        let target = EnginePermissionTarget(surface: window, isPrivate: true, isCurrent: {
            let hook = validationHook; validationHook = nil; hook?(); return current
        }, canPresent: {
            let hook = presentationValidationHook; presentationValidationHook = nil; hook?(); return true
        }, observe: { _ in {} })
        let requests = EngineDeviceChooserRequests<Surface>(isReady: { ready }, isAlive: { alive }, schedule: { queue.append($0) }, present: { state, revision, _, act in
            visible[state.id] = Presented(id: state.id, revision: revision, firstName: state.options.first?.name, act: act)
            return EngineDeviceChooserPresentation(update: { state, revision in
                visible[state.id]?.revision = revision
                visible[state.id]?.firstName = state.options.first?.name
            }, dismiss: {
                visible.removeValue(forKey: state.id); closed.append(state.id); revokeOnDismiss?()
            })
        }, perform: { commands.append(($0, $1)) })
        func drain() { var count = 0; while !queue.isEmpty { count += 1; precondition(count < 1000); queue.removeFirst()() } }
        func receive(_ state: [String: Any], source: Page? = nil) { requests.receive(state, source: source ?? page, locate: { target }) }
        receive(payload()); check(visible.isEmpty && commands.isEmpty, "Native callback only caches state")
        drain(); check(visible[7] != nil && commands.isEmpty, "Explicit chooser appears without auto selection or grant")
        let first = visible[7]!
        first.act(.select(0), first.revision)
        receive(payload(names: ["Replacement device"]))
        drain(); check(commands.isEmpty && visible[7]?.revision != first.revision, "Live option removal revokes queued row selection")
        let second = visible[7]!
        second.act(.select(0), second.revision); receive(payload(names: ["Replacement device"]))
        drain(); check(commands.isEmpty, "Even identical full snapshots revoke old row indices")
        let third = visible[7]!
        third.act(.select(4), third.revision); drain()
        check(commands.isEmpty && visible[7] != nil, "An out of range row does not authorize a device")
        third.act(.refresh, third.revision); drain()
        check(commands.count == 1 && commands[0].0 == 7 && commands[0].1 == .refresh, "Explicit rescan retains the original chooser token")
        third.act(.settings, third.revision); drain()
        check(commands.count == 1, "Settings require an unauthorized adapter snapshot")
        third.act(.select(0), third.revision); third.act(.select(0), third.revision); drain()
        check(commands.count == 2 && commands.last?.1 == .select(0) && closed == [7], "One explicit row selection resolves and dismisses exactly once")
        third.act(.cancel, third.revision); receive(payload()); drain()
        check(commands.count == 2 && visible[7] == nil, "Retired ID and old control actions cannot reopen or cancel another request")
        receive(payload(8)); drain(); let eight = visible[8]!
        eight.act(.select(0), eight.revision); receive(["id": 8, "open": false, "options": []]); drain()
        check(commands.count == 2 && visible[8] == nil, "Engine close revokes a queued answer without stale cancellation")
        receive(payload(9)); drain(); let nine = visible[9]!
        nine.act(.select(0), nine.revision); current = false; drain(); current = true
        check(commands.last?.0 == 9 && commands.last?.1 == .cancel, "Page profile, mount, document or window revocation cancels consent")
        receive(payload(10)); drain(); let ten = visible[10]!
        revokeOnDismiss = { receive(["id": 10, "open": false, "options": []]) }
        let before = commands.count; ten.act(.select(0), ten.revision); drain(); revokeOnDismiss = nil
        check(commands.count == before, "Reentrant engine close during sheet teardown revokes selection")
        var unauthorized = payload(11); unauthorized["unauthorized"] = true
        receive(unauthorized); drain(); let eleven = visible[11]!
        eleven.act(.settings, eleven.revision); drain()
        check(commands.last?.0 == 11 && commands.last?.1 == .settings && visible[11] != nil, "Explicit unauthorized settings action leaves selection pending")
        receive(payload(12)); drain()
        check(visible[12] == nil, "Requests on one physical window wait for its current sheet")
        eleven.act(.cancel, eleven.revision); drain()
        check(visible[12] != nil && commands.last?.0 == 11 && commands.last?.1 == .cancel, "Cancel advances the original window queue")
        receive(payload(12), source: otherPage); drain()
        check(visible[12] == nil && commands.last?.0 == 12 && commands.last?.1 == .cancel, "A token delivered for a different initiating page fails closed")
        receive(payload(13)); drain(); let thirteen = visible[13]!
        thirteen.act(.select(0), thirteen.revision); thirteen.act(.cancel, thirteen.revision); drain()
        check(commands.last?.0 == 13 && commands.last?.1 == .cancel, "User cancellation revokes a selection before native handoff")
        receive(payload(14)); drain(); let fourteen = visible[14]!
        revokeOnDismiss = { receive(payload(14, names: ["Moved row"])) }
        fourteen.act(.select(0), fourteen.revision); drain(); revokeOnDismiss = nil
        check(commands.last?.0 == 14 && commands.last?.1 == .cancel, "Reentrant live update during sheet teardown cannot select a replacement row")
        receive(payload(16)); drain(); let sixteen = visible[16]!
        let beforeReindex = commands.count
        sixteen.act(.select(0), sixteen.revision)
        validationHook = { receive(payload(16, names: ["Replacement at the same row"])) }
        drain()
        check(commands.count == beforeReindex && visible[16] != nil,
              "Reindexing inside final page validation revokes the captured row action")
        if let updated = visible[16] { updated.act(.cancel, updated.revision); drain() }
        receive(payload(17)); drain(); let seventeen = visible[17]!
        seventeen.act(.select(0), seventeen.revision)
        validationHook = { seventeen.act(.cancel, seventeen.revision) }
        drain()
        check(commands.last?.0 == 17 && commands.last?.1 == .cancel,
              "Cancellation inside final page validation revokes the queued confirmation")
        receive(payload(18)); drain(); let eighteen = visible[18]!
        revokeOnDismiss = { eighteen.act(.cancel, eighteen.revision) }
        eighteen.act(.select(0), eighteen.revision); drain(); revokeOnDismiss = nil
        check(commands.last?.0 == 18 && commands.last?.1 == .cancel,
              "Explicit cancellation during teardown revokes the finishing selection reply")
        receive(payload(19)); drain(); let nineteen = visible[19]!
        revokeOnDismiss = { validationHook = { nineteen.act(.cancel, nineteen.revision) } }
        nineteen.act(.select(0), nineteen.revision); drain(); revokeOnDismiss = nil
        check(commands.last?.0 == 19 && commands.last?.1 == .cancel,
              "Explicit cancellation during final handoff validation revokes the finishing reply")
        receive(payload(20))
        presentationValidationHook = { receive(payload(20, names: ["Current device after presentation validation"])) }
        drain()
        check(visible[20]?.firstName == "Current device after presentation validation",
              "Reentrant presentation validation cannot pair old option labels with a new revision")
        if let twenty = visible[20] { twenty.act(.cancel, twenty.revision); drain() }
        receive(payload(15)); drain(); alive = false; ready = false; requests.stop(); drain()
        check(visible.isEmpty && commands.last?.0 == 20, "Engine shutdown dismisses UI without a native call after death")
        print("\(checks) device chooser core checks, \(failures) failures")
        if failures > 0 { exit(1) }
    }
}
