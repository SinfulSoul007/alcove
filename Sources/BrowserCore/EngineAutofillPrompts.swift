import Foundation
import CoreFoundation

/// Public ArdiaCore summaries contain addresses or a masked card description,
/// never a password, complete card number, or CVC. Storage stays in Chromium.
public struct EngineAutofillPrompt: Equatable, Sendable {
    public enum Kind: String, Sendable { case saveAddress, updateAddress, saveCard }
    public struct Change: Equatable, Sendable {
        public let field: String, oldValue: String, newValue: String
    }
    public let id: Int
    public let kind: Kind
    public let origin: String, title: String, message: String, accept: String, decline: String, footer: String
    public let lines: [String], changes: [Change]
    public let newLabel: String, oldLabel: String

    public static func requestID(in payload: [String: Any]) -> Int? {
        guard let number = payload["id"] as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID(),
              ["s", "i", "l", "q", "S", "I", "L", "Q"].contains(String(cString: number.objCType)),
              number.int64Value > 0, number.int64Value <= Int64(Int32.max) else { return nil }
        return Int(number.int64Value)
    }
    public static func isClosed(_ payload: [String: Any]) -> Bool {
        guard let value = payload["closed"] as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() else { return false }
        return value.boolValue
    }
    public init?(_ payload: [String: Any]) {
        func text(_ key: String, in dictionary: [String: Any], nonempty: Bool = false) -> String? {
            guard let value = dictionary[key] as? String, value.utf8.count <= 8192,
                  !nonempty || !value.isEmpty,
                  !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) && $0 != "\n" && $0 != "\t" }) else { return nil }
            return value
        }
        guard payload["closed"] == nil, let id = Self.requestID(in: payload),
              let rawKind = payload["kind"] as? String, let kind = Kind(rawValue: rawKind),
              let origin = payload["origin"] as? String, origin.utf8.count <= 2048,
              origin.unicodeScalars.allSatisfy({ $0.value > 32 && $0.value < 127 }),
              let parts = URLComponents(string: origin), ["http", "https"].contains(parts.scheme),
              parts.host?.isEmpty == false, parts.user == nil, parts.password == nil,
              parts.percentEncodedPath.isEmpty, parts.query == nil, parts.fragment == nil,
              parts.port.map({ (1...65535).contains($0) }) ?? true,
              let title = text("title", in: payload, nonempty: true), let message = text("message", in: payload),
              let accept = text("accept", in: payload, nonempty: true), let decline = text("decline", in: payload, nonempty: true),
              let footer = text("footer", in: payload), let lines = payload["lines"] as? [String], lines.count <= 64,
              lines.allSatisfy({ text("line", in: ["line": $0]) != nil }) else { return nil }
        var changes: [Change] = [], newLabel = "", oldLabel = ""
        if kind == .updateAddress {
            guard let rawChanges = payload["changes"] as? [[String: Any]], rawChanges.count <= 64,
                  let new = text("newLabel", in: payload), let old = text("oldLabel", in: payload) else { return nil }
            newLabel = new; oldLabel = old
            for raw in rawChanges {
                guard let field = raw["field"] as? String, ["name", "address", "email", "phone", "other"].contains(field),
                      let old = text("from", in: raw), let new = text("to", in: raw) else { return nil }
                changes.append(Change(field: field, oldValue: old, newValue: new))
            }
        }
        let displayed = [title, message, accept, decline, footer, newLabel, oldLabel] + lines + changes.flatMap { [$0.oldValue, $0.newValue] }
        guard displayed.reduce(0, { $0 + $1.utf8.count }) <= 16384 else { return nil }
        self.id = id; self.kind = kind; self.origin = origin; self.title = title; self.message = message
        self.accept = accept; self.decline = decline; self.footer = footer; self.lines = lines
        self.changes = changes; self.newLabel = newLabel; self.oldLabel = oldLabel
    }
}

public enum EngineAutofillChoice: String, Equatable, Sendable { case accept, decline, dismiss }

/// Uses the same tested sheet lifetime rules as website permissions. A close
/// callback revokes the outgoing reply before any deferred UI cleanup.
@MainActor public final class EngineAutofillPrompts<Surface: AnyObject> {
    public typealias Target = EnginePermissionTarget<Surface>
    public typealias Cancel = @MainActor () -> Void
    private final class Item {
        let resolve: @MainActor (EngineAutofillChoice) -> Void
        init(resolve: @escaping @MainActor (EngineAutofillChoice) -> Void) { self.resolve = resolve }
    }
    private var items: [String: Item] = [:], terminal: Set<String> = [], terminalOrder: [String] = []
    private let isReady: @MainActor () -> Bool, isAlive: @MainActor () -> Bool
    private let schedule: @MainActor (@escaping @MainActor () -> Void) -> Void
    private let present: @MainActor (EngineAutofillPrompt, Target, @escaping @MainActor (EngineAutofillChoice) -> Void) -> Cancel?
    private lazy var broker = EngineConsentRequests<EngineAutofillChoice, Surface>(cancellation: .dismiss,
        isReady: isReady, isAlive: isAlive, schedule: schedule, resolve: { [weak self] id, choice, _ in
            self?.items.removeValue(forKey: id)?.resolve(choice)
        })
    public var pendingCount: Int { broker.pendingCount }
    public init(isReady: @escaping @MainActor () -> Bool, isAlive: @escaping @MainActor () -> Bool,
                schedule: @escaping @MainActor (@escaping @MainActor () -> Void) -> Void,
                present: @escaping @MainActor (EngineAutofillPrompt, Target, @escaping @MainActor (EngineAutofillChoice) -> Void) -> Cancel?) {
        self.isReady = isReady; self.isAlive = isAlive; self.schedule = schedule; self.present = present
    }
    public func receive(_ payload: [String: Any], locate: @escaping @MainActor () -> Target?,
                        resolve: @escaping @MainActor (EngineAutofillChoice) -> Void) {
        guard let id = EngineAutofillPrompt.requestID(in: payload) else { return }
        let key = "autofill:\(id)"
        if EngineAutofillPrompt.isClosed(payload) {
            remember(key); items.removeValue(forKey: key); broker.dismiss(key); return
        }
        guard items[key] == nil, !terminal.contains(key) else { return }
        remember(key); items[key] = Item(resolve: resolve)
        let presentation: EngineConsentRequests<EngineAutofillChoice, Surface>.Presentation?
        if let request = EngineAutofillPrompt(payload) {
            let presenter = present
            presentation = { target, answer in
                guard !target.isPrivate else { return nil }
                return presenter(request, target, answer)
            }
        } else { presentation = nil }
        broker.receive(id: key, presentation: presentation, locate: locate)
    }
    private func remember(_ id: String) {
        guard terminal.insert(id).inserted else { return }; terminalOrder.append(id)
        if terminalOrder.count > 4096 { terminal.remove(terminalOrder.removeFirst()) }
    }
    public func reconcile() { broker.reconcile() }
    public func stop() {
        broker.stop()
        // A stopped engine intentionally receives no reply; release its retained
        // exact-tab closures after the broker has removed sheets/observations.
        schedule { self.items.removeAll() }
    }
}
