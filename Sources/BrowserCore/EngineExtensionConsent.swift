import Foundation

public enum EngineExtensionConsentKind: String, CaseIterable, Sendable {
    case install, reEnable = "re-enable", permissions, remote, repair
}
public enum EngineExtensionConsentChoice: Sendable { case install, cancel }

/// Exact metadata from the pinned native install prompt. Permission strings are
/// Chrome's localized warnings; neither an icon nor package code is evaluated.
public struct EngineExtensionConsentRequest: Equatable, Sendable {
    public let requestID:String, extensionID:String, name:String, version:String
    public let kind:EngineExtensionConsentKind
    public let warnings:[String]
    public static func requestID(in dictionary:[String:Any]) -> String? {
        engineConsentRequestIdentity(dictionary["requestId"])
    }
    private static func hasVisibleNameContent(_ name:String) -> Bool {
        name.unicodeScalars.contains { scalar in
            switch scalar.properties.generalCategory {
            case .uppercaseLetter,.lowercaseLetter,.titlecaseLetter,.modifierLetter,.otherLetter,
                 .decimalNumber,.letterNumber,.otherNumber,.connectorPunctuation,.dashPunctuation,
                 .openPunctuation,.closePunctuation,.initialPunctuation,.finalPunctuation,.otherPunctuation,
                 .mathSymbol,.currencySymbol,.modifierSymbol,.otherSymbol: return true
            default: return false
            }
        }
    }
    public init?(dictionary:[String:Any]) {
        guard let requestID = Self.requestID(in:dictionary), let id = dictionary["id"] as? String,
              id.utf8.count == 32, id.utf8.allSatisfy({ (97...112).contains($0) }),
              let name = dictionary["name"] as? String, name.utf8.count <= 1024,
              !name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
              !name.unicodeScalars.contains(where:{
                  $0.properties.generalCategory == .control || $0.properties.generalCategory == .lineSeparator || $0.properties.generalCategory == .paragraphSeparator
              }), Self.hasVisibleNameContent(name),
              let version = dictionary["version"] as? String, ExtensionManifest.compareVersions(version,version) != nil,
              let rawKind = dictionary["type"] as? String, let kind = EngineExtensionConsentKind(rawValue:rawKind),
              let warnings = dictionary["permissions"] as? [String], warnings.count <= 128 else { return nil }
        var total = 0
        for warning in warnings {
            let bytes = warning.utf8.count
            guard bytes <= 16384, !warning.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
                  !warning.unicodeScalars.contains(where: {
                      $0.properties.generalCategory == .control && ![9,10,13].contains($0.value)
                  }) else { return nil }
            total += bytes
            guard total <= 262144 else { return nil }
        }
        self.requestID = requestID; extensionID = id; self.name = name; self.version = version
        self.kind = kind; self.warnings = warnings
    }
}

@MainActor public final class EngineExtensionConsentRequests<Surface:AnyObject> {
    public typealias Target = EnginePermissionTarget<Surface>
    public typealias Cancel = @MainActor () -> Void
    private let broker: EngineConsentRequests<EngineExtensionConsentChoice,Surface>
    private let present: @MainActor (EngineExtensionConsentRequest,Target,@escaping @MainActor (EngineExtensionConsentChoice) -> Void) -> Cancel?
    public var pendingCount:Int { broker.pendingCount }
    public init(isReady:@escaping @MainActor () -> Bool,isAlive:@escaping @MainActor () -> Bool,
                schedule:@escaping @MainActor (@escaping @MainActor () -> Void) -> Void,
                present:@escaping @MainActor (EngineExtensionConsentRequest,Target,@escaping @MainActor (EngineExtensionConsentChoice) -> Void) -> Cancel?,
                resolve:@escaping @MainActor (String,Bool) -> Void) {
        self.present = present
        broker = EngineConsentRequests(cancellation:.cancel,isReady:isReady,isAlive:isAlive,schedule:schedule,
            resolve:{ id,choice,_ in resolve(id,choice == .install) })
    }
    public func receive(_ dictionary:[String:Any],locate:@escaping @MainActor () -> Target?) {
        guard let id = EngineExtensionConsentRequest.requestID(in:dictionary) else { return }
        let presentation: EngineConsentRequests<EngineExtensionConsentChoice,Surface>.Presentation?
        if let request = EngineExtensionConsentRequest(dictionary:dictionary) {
            let presenter = present
            presentation = { target,answer in presenter(request,target,answer) }
        } else { presentation = nil }
        broker.receive(id:id,presentation:presentation,locate:{
            guard let target = locate(), !target.isPrivate else { return nil }
            return target
        })
    }
    public func dismiss(_ id:String) { broker.dismiss(id) }
    public func reconcile() { broker.reconcile() }
    public func stop() { broker.stop() }
}

/// Profile-wide extension approval uses the exact callback profile. The SDK's
/// tab is a current presentation anchor, not evidence of an initiating document.
@MainActor public final class EngineExtensionConsentProfileScope<Profile:AnyObject> {
    private weak var expected:Profile?
    public init(expected:Profile) { self.expected = expected }
    public func matches(page:Profile?,storeIsPrivate:Bool,pageIsPrivate:Bool,destroyed:Bool) -> Bool {
        guard let expected,let page,!storeIsPrivate,!pageIsPrivate,!destroyed else { return false }
        return page === expected
    }
}
