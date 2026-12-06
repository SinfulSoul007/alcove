import Foundation
import CoreFoundation

/// Pinned ac_device_chooser.mm State(): options are a complete, ordered snapshot,
/// not stable device identities. The title belongs to the requesting controller;
/// the public contract supplies no separate origin, frame, or device identifier.
public struct EngineDeviceChooserSnapshot: Equatable, Sendable {
    public struct Option: Equatable, Sendable {
        public let name: String, connected: Bool, paired: Bool, signal: Int32
    }
    public let id: Int32, isOpen: Bool
    public let title: String, okLabel: String, cancelLabel: String, noOptionsText: String, scanningText: String
    public let refreshing: Bool, canRefresh: Bool, adapterOff: Bool, unauthorized: Bool, bothButtonsEnabled: Bool, showSignal: Bool
    public let options: [Option]
    public static func identifier(in dictionary: [String: Any]) -> Int32? {
        guard let id = integer(dictionary["id"]), id > 0 else { return nil }; return id
    }
    private static func integer(_ value: Any?) -> Int32? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return Int32(number.stringValue)
    }
    static func boolean(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }
    private static func text(_ value: Any?, nonempty: Bool = false) -> String? {
        guard let text = value as? String, text.utf8.count <= 16384, !nonempty || !text.isEmpty else { return nil }
        return text
    }
    public init?(dictionary: [String: Any]) {
        guard let id = Self.identifier(in: dictionary), let isOpen = Self.boolean(dictionary["open"]),
              let rawOptions = dictionary["options"] as? [[String: Any]], rawOptions.count <= 4096 else { return nil }
        self.id = id; self.isOpen = isOpen
        if !isOpen {
            guard rawOptions.isEmpty else { return nil }
            title = ""; okLabel = ""; cancelLabel = ""; noOptionsText = ""; scanningText = ""
            refreshing = false; canRefresh = false; adapterOff = false; unauthorized = false
            bothButtonsEnabled = false; showSignal = false; options = []; return
        }
        guard let title = Self.text(dictionary["title"], nonempty: true),
              let okLabel = Self.text(dictionary["okLabel"], nonempty: true),
              let cancelLabel = Self.text(dictionary["cancelLabel"], nonempty: true),
              let noOptionsText = Self.text(dictionary["noOptionsText"]),
              let scanningText = Self.text(dictionary["scanningText"]),
              let refreshing = Self.boolean(dictionary["refreshing"]), let canRefresh = Self.boolean(dictionary["canRefresh"]),
              let adapterOff = Self.boolean(dictionary["adapterOff"]), let unauthorized = Self.boolean(dictionary["unauthorized"]),
              let bothButtonsEnabled = Self.boolean(dictionary["bothButtonsEnabled"]), let showSignal = Self.boolean(dictionary["showSignal"]) else { return nil }
        var options: [Option] = []
        for raw in rawOptions {
            guard let name = Self.text(raw["name"]), let connected = Self.boolean(raw["connected"]),
                  let paired = Self.boolean(raw["paired"]), let signal = Self.integer(raw["signal"]) else { return nil }
            options.append(Option(name: name, connected: connected, paired: paired, signal: signal))
        }
        self.title = title; self.okLabel = okLabel; self.cancelLabel = cancelLabel
        self.noOptionsText = noOptionsText; self.scanningText = scanningText
        self.refreshing = refreshing; self.canRefresh = canRefresh; self.adapterOff = adapterOff
        self.unauthorized = unauthorized; self.bothButtonsEnabled = bothButtonsEnabled; self.showSignal = showSignal
        self.options = options
    }
    public func permits(_ action: EngineDeviceChooserAction) -> Bool {
        guard isOpen else { return false }
        switch action {
        case .cancel: return true
        case .refresh: return canRefresh && !refreshing
        case .settings: return unauthorized
        case .select(let index):
            return !adapterOff && !unauthorized && ((index >= 0 && Int(index) < options.count) || (index == -1 && bothButtonsEnabled))
        }
    }
}

public enum EngineDeviceChooserAction: Equatable, Sendable { case select(Int32), cancel, refresh, settings }
@MainActor public struct EngineDeviceChooserPresentation {
    public let update: @MainActor (EngineDeviceChooserSnapshot, UInt64) -> Void
    public let dismiss: @MainActor () -> Void
    public init(update: @escaping @MainActor (EngineDeviceChooserSnapshot, UInt64) -> Void, dismiss: @escaping @MainActor () -> Void) {
        self.update = update; self.dismiss = dismiss
    }
}

/// All presentation/SDK work leaves the native callback stack. Each full update
/// revokes old row actions, even if its labels happen to be identical. Authority
/// remains bound to the original page locator through sheet teardown and handoff.
@MainActor public final class EngineDeviceChooserRequests<Surface: AnyObject> {
    public typealias Target = EnginePermissionTarget<Surface>
    public typealias Present = @MainActor (EngineDeviceChooserSnapshot, UInt64, Target, @escaping @MainActor (EngineDeviceChooserAction, UInt64) -> Void) -> EngineDeviceChooserPresentation?
    private final class Pending {
        let id: Int32, source: AnyObject
        let locate: @MainActor () -> Target?
        var state: EngineDeviceChooserSnapshot?, revision: UInt64 = 1, actionRevision: UInt64?
        var target: Target?, unobserve: (@MainActor () -> Void)?, presentation: EngineDeviceChooserPresentation?
        var located = false, presenting = false, dirty = true, cancelRequested = false
        init(id: Int32, source: AnyObject, state: EngineDeviceChooserSnapshot?, locate: @escaping @MainActor () -> Target?) {
            self.id = id; self.source = source; self.state = state; self.locate = locate
        }
    }
    private final class Reply {
        let id: Int32, item: Pending
        var revoked = false, changed = false, cancelRequested = false
        init(_ item: Pending) { self.id = item.id; self.item = item }
    }
    private let isReady: @MainActor () -> Bool, isAlive: @MainActor () -> Bool
    private let schedule: @MainActor (@escaping @MainActor () -> Void) -> Void
    private let present: Present, perform: @MainActor (Int32, EngineDeviceChooserAction) -> Void
    private var pending: [Int32: Pending] = [:], replies: [Int32: Reply] = [:], order: [Int32] = []
    // The pinned engine monotonically allocates IDs for its entire run. Keeping
    // tombstones prevents delayed native/UI events from resurrecting old consent.
    private var terminal: Set<Int32> = []
    private var stopped = false, scheduled = false
    public var pendingCount: Int { pending.count }
    public init(isReady: @escaping @MainActor () -> Bool, isAlive: @escaping @MainActor () -> Bool,
                schedule: @escaping @MainActor (@escaping @MainActor () -> Void) -> Void,
                present: @escaping Present, perform: @escaping @MainActor (Int32, EngineDeviceChooserAction) -> Void) {
        self.isReady = isReady; self.isAlive = isAlive; self.schedule = schedule; self.present = present; self.perform = perform
    }
    public func receive(_ dictionary: [String: Any], source: AnyObject, locate: @escaping @MainActor () -> Target?) {
        guard let id = EngineDeviceChooserSnapshot.identifier(in: dictionary) else { return }
        if EngineDeviceChooserSnapshot.boolean(dictionary["open"]) == false {
            replies[id]?.revoked = true; terminal.insert(id)
            if let item = pending[id] { remove(item); schedule { Self.clean(item) } }
            reconcile(); return
        }
        if let reply = replies[id] { reply.changed = true; return }
        guard !terminal.contains(id) else { return }
        let state = EngineDeviceChooserSnapshot(dictionary: dictionary)
        if let item = pending[id] {
            item.state = item.source === source ? state : nil
            item.revision &+= 1; item.actionRevision = nil; item.dirty = true
        } else {
            let item = Pending(id: id, source: source, state: pending.count < 64 && !stopped ? state : nil, locate: locate)
            pending[id] = item; order.append(id)
        }
        reconcile()
    }
    public func reconcile() {
        guard !scheduled else { return }; scheduled = true
        schedule { [weak self] in guard let self else { return }; self.scheduled = false; self.drain() }
    }
    public func stop() {
        guard !stopped else { return }; stopped = true
        schedule { self.drain() }
    }
    private func current(_ item: Pending) -> Bool { pending[item.id] === item }
    private func usable(_ item: Pending) -> Bool {
        guard current(item), !stopped, isReady(), isAlive(), current(item), let target = item.target, target.isCurrent() else { return false }
        return current(item) && !stopped && isReady() && isAlive()
    }
    private func drain() {
        for id in order {
            guard let item = pending[id] else { continue }
            guard !stopped, isReady(), isAlive(), item.state != nil else { finish(item, .cancel); continue }
            if !item.located {
                item.located = true; let target = item.locate()
                guard current(item) else { continue }; item.target = target
                guard usable(item), let target else { finish(item, .cancel); continue }
                let cancel = target.observe { [weak self] in self?.reconcile() }
                guard current(item) else { cancel(); continue }; item.unobserve = cancel
            }
            guard usable(item), let target = item.target, let state = item.state else { finish(item, .cancel); continue }
            let revision = item.revision
            if let presentation = item.presentation {
                if item.dirty { item.dirty = false; presentation.update(state, revision) }
                continue
            }
            let occupied = pending.values.contains { $0 !== item && $0.presenting && $0.target?.surface === target.surface }
            guard !occupied, target.canPresent(), usable(item), current(item), item.revision == revision, !item.cancelRequested else { continue }
            item.presenting = true; item.dirty = false
            let presentation = present(state, revision, target) { [weak self, weak item] action, revision in
                guard let self, let item else { return }; self.answer(item, action, revision: revision)
            }
            if current(item) {
                item.presentation = presentation
                if presentation == nil { finish(item, .cancel) }
            } else { presentation?.dismiss() }
        }
    }
    private func answer(_ item: Pending, _ action: EngineDeviceChooserAction, revision: UInt64) {
        // Explicit cancellation stays authoritative after Pending is removed for
        // teardown, until this exact request's reply reaches the native handoff.
        if action == .cancel, let reply = replies[item.id], reply.item === item { reply.cancelRequested = true; return }
        guard current(item), action == .cancel || (!item.cancelRequested && item.revision == revision && item.actionRevision == nil && item.state?.permits(action) == true) else { return }
        if action == .cancel { item.cancelRequested = true }
        item.actionRevision = revision
        schedule { [weak self, weak item] in
            guard let self, let item, self.current(item) else { return }
            if item.cancelRequested { self.finish(item, .cancel); return }
            guard item.revision == revision, item.actionRevision == revision else { return }
            item.actionRevision = nil
            guard self.usable(item) else { self.finish(item, .cancel); return }
            // usable() calls target.isCurrent(), which can synchronously update
            // the option order or cancel. Revalidate the original action token.
            guard self.current(item), item.revision == revision, !item.cancelRequested, item.state?.permits(action) == true else { return }
            switch action {
            case .select: self.finish(item, action, expectedRevision: revision)
            case .refresh, .settings:
                // The final guard follows all potentially reentrant authority queries.
                guard self.current(item), item.revision == revision, !self.stopped, self.isReady(), self.isAlive(), self.current(item), item.revision == revision, !item.cancelRequested else { return }
                self.perform(item.id, action)
            case .cancel: break
            }
        }
    }
    private func remove(_ item: Pending) {
        pending.removeValue(forKey: item.id); order.removeAll { $0 == item.id }; terminal.insert(item.id)
    }
    private static func clean(_ item: Pending) {
        let unobserve = item.unobserve, presentation = item.presentation
        item.unobserve = nil; item.presentation = nil; item.target = nil
        unobserve?(); presentation?.dismiss()
    }
    private func finish(_ item: Pending, _ action: EngineDeviceChooserAction, expectedRevision: UInt64? = nil) {
        guard current(item) else { return }
        if action != .cancel {
            guard let expectedRevision, item.revision == expectedRevision, !item.cancelRequested else { return }
        }
        let target = item.target, reply = Reply(item)
        replies[item.id] = reply; remove(item); Self.clean(item)
        var choice = action
        if action != .cancel && (stopped || !isReady() || target?.isCurrent() != true || item.revision != expectedRevision || item.cancelRequested || stopped || !isReady()) { choice = .cancel }
        let alive = isAlive()
        guard replies[item.id] === reply else { reconcile(); return }
        replies.removeValue(forKey: item.id)
        if alive && !reply.revoked { perform(item.id, stopped || reply.changed || reply.cancelRequested ? .cancel : choice) }
        reconcile()
    }
}
