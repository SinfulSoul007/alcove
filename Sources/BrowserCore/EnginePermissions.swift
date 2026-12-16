import Foundation

public enum EnginePermissionKind: String, CaseIterable, Sendable {
    case camera, microphone, cameraPanTiltZoom, location, notifications, clipboard, midi
    case multipleDownloads, localFonts, idleDetection, storageAccess, windowManagement, fileSystem
    case keyboardLock, pointerLock, protocolHandler, sensors, localNetwork, vr, ar, handTracking
    case identityProvider, webAppInstallation, capturedSurfaceControl, diskQuota
}

/// The requesting frame's serialized origin is deliberately separate from a
/// tab's visible URL. A partial/unknown capability list never authorizes access.
public struct EnginePermissionRequest: Equatable, Sendable {
    public let id: String, origin: String
    public let permissions: [EnginePermissionKind]
    public static func requestID(in dictionary: [String:Any]) -> String? {
        engineConsentRequestIdentity(dictionary["id"])
    }
    public init?(dictionary: [String:Any]) {
        guard let id = Self.requestID(in:dictionary), let raw = dictionary["origin"] as? String,
              !raw.isEmpty, raw.utf8.count <= 2048,
              !raw.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.union(.controlCharacters).contains($0) }),
              var parts = URLComponents(string:raw), let scheme = parts.scheme,
              ["http","https","chrome-extension"].contains(scheme),
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil, ["","/"].contains(parts.percentEncodedPath),
              parts.port.map({ (1...65535).contains($0) }) ?? true,
              let rawKinds = dictionary["permissions"] as? [String], !rawKinds.isEmpty, rawKinds.count <= 64 else { return nil }
        if scheme == "chrome-extension" {
            guard parts.port == nil, host.count == 32, host.allSatisfy({ ("a"..."p").contains(String($0)) }) else { return nil }
        }
        var kinds: [EnginePermissionKind] = []
        for rawKind in rawKinds {
            guard let kind = EnginePermissionKind(rawValue:rawKind) else { return nil }
            if !kinds.contains(kind) { kinds.append(kind) }
        }
        parts.path = ""
        guard let origin = parts.string else { return nil }
        self.id = id; self.origin = origin; self.permissions = kinds
    }
}
public enum EnginePermissionChoice: String, Sendable { case allow, block, dismiss }

@MainActor public final class EnginePermissionTarget<Surface: AnyObject> {
    public let surface: Surface, isPrivate: Bool
    public let profileName: String?
    public let isCurrent: @MainActor () -> Bool
    public let canPresent: @MainActor () -> Bool
    public let observe: @MainActor (@escaping @MainActor () -> Void) -> (@MainActor () -> Void)
    public init(surface:Surface,isPrivate:Bool,profileName:String? = nil,isCurrent:@escaping @MainActor () -> Bool,
                canPresent:@escaping @MainActor () -> Bool = { true },
                observe:@escaping @MainActor (@escaping @MainActor () -> Void) -> (@MainActor () -> Void)) {
        self.surface = surface; self.isPrivate = isPrivate; self.profileName = profileName; self.isCurrent = isCurrent
        self.canPresent = canPresent; self.observe = observe
    }
}

/// Website permissions preserve their existing API while sharing the same
/// tested queue/reply lifetime machinery as extension installation consent.
@MainActor public final class EnginePermissionRequests<Surface:AnyObject> {
    public typealias Target = EnginePermissionTarget<Surface>
    public typealias Cancel = @MainActor () -> Void
    private let broker: EngineConsentRequests<EnginePermissionChoice,Surface>
    private let present: @MainActor (EnginePermissionRequest,Target,@escaping @MainActor (EnginePermissionChoice) -> Void) -> Cancel?
    public var pendingCount:Int { broker.pendingCount }
    public init(isReady:@escaping @MainActor () -> Bool,isAlive:@escaping @MainActor () -> Bool,
                schedule:@escaping @MainActor (@escaping @MainActor () -> Void) -> Void,
                present:@escaping @MainActor (EnginePermissionRequest,Target,@escaping @MainActor (EnginePermissionChoice) -> Void) -> Cancel?,
                resolve:@escaping @MainActor (String,EnginePermissionChoice,Bool) -> Void) {
        self.present = present
        broker = EngineConsentRequests(cancellation:.dismiss,isReady:isReady,isAlive:isAlive,schedule:schedule,
            resolve:{ id,choice,isPrivate in resolve(id,choice,choice != .dismiss && !isPrivate) })
    }
    public func receive(_ dictionary:[String:Any],locate:@escaping @MainActor () -> Target?) {
        guard let id = EnginePermissionRequest.requestID(in:dictionary) else { return }
        let presentation: EngineConsentRequests<EnginePermissionChoice,Surface>.Presentation?
        if let request = EnginePermissionRequest(dictionary:dictionary) {
            let presenter = present
            presentation = { target,answer in presenter(request,target,answer) }
        } else { presentation = nil }
        broker.receive(id:id,presentation:presentation,locate:locate)
    }
    public func dismiss(_ id:String) { broker.dismiss(id) }
    public func reconcile() { broker.reconcile() }
    public func stop() { broker.stop() }
}
