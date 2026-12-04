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
        guard let id = dictionary["id"] as? String, !id.isEmpty, id.utf8.count <= 128,
              id.unicodeScalars.allSatisfy({ $0.value > 32 && $0.value < 127 }) else { return nil }
        return id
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
    public let isCurrent: @MainActor () -> Bool
    public let canPresent: @MainActor () -> Bool
    public let observe: @MainActor (@escaping @MainActor () -> Void) -> (@MainActor () -> Void)
    public init(surface:Surface,isPrivate:Bool,isCurrent:@escaping @MainActor () -> Bool,
                canPresent:@escaping @MainActor () -> Bool = { true },
                observe:@escaping @MainActor (@escaping @MainActor () -> Void) -> (@MainActor () -> Void)) {
        self.surface = surface; self.isPrivate = isPrivate; self.isCurrent = isCurrent
        self.canPresent = canPresent; self.observe = observe
    }
}

/// One physical-window sheet at a time. The injected scheduler must enqueue
/// work after native callback delivery; all external calls can reenter this type.
@MainActor public final class EnginePermissionRequests<Surface: AnyObject> {
    public typealias Target = EnginePermissionTarget<Surface>
    public typealias Cancel = @MainActor () -> Void
    private final class Pending {
        let id: String, request: EnginePermissionRequest?
        let locate: @MainActor () -> Target?
        var target: Target?, unobserve: Cancel?, dismiss: Cancel?
        var located = false, presenting = false, answered = false
        init(id:String,request:EnginePermissionRequest?,locate:@escaping @MainActor () -> Target?) {
            self.id = id; self.request = request; self.locate = locate
        }
    }
    private final class Reply {
        let id: String
        var revoked = false
        init(_ id:String) { self.id = id }
    }
    private var replies: [String:Reply] = [:]
    private let isReady: @MainActor () -> Bool, isAlive: @MainActor () -> Bool
    private let schedule: @MainActor (@escaping @MainActor () -> Void) -> Void
    private let present: @MainActor (EnginePermissionRequest,Target,@escaping @MainActor (EnginePermissionChoice) -> Void) -> Cancel?
    private let resolve: @MainActor (String,EnginePermissionChoice,Bool) -> Void
    private var pending: [String:Pending] = [:], order: [String] = []
    private var terminal: Set<String> = [], terminalOrder: [String] = []
    private var scheduled = false, stopped = false
    public var pendingCount: Int { pending.count }
    public init(isReady:@escaping @MainActor () -> Bool,isAlive:@escaping @MainActor () -> Bool,
                schedule:@escaping @MainActor (@escaping @MainActor () -> Void) -> Void,
                present:@escaping @MainActor (EnginePermissionRequest,Target,@escaping @MainActor (EnginePermissionChoice) -> Void) -> Cancel?,
                resolve:@escaping @MainActor (String,EnginePermissionChoice,Bool) -> Void) {
        self.isReady = isReady; self.isAlive = isAlive; self.schedule = schedule; self.present = present; self.resolve = resolve
    }
    public func receive(_ dictionary:[String:Any], locate:@escaping @MainActor () -> Target?) {
        guard let id = EnginePermissionRequest.requestID(in:dictionary), pending[id] == nil, replies[id] == nil, !terminal.contains(id) else { return }
        if stopped || pending.count >= 64 {
            remember(id)
            let reply = beginReply(id)
            schedule { self.deliver(reply,.dismiss,remember:false) }
            return
        }
        let item = Pending(id:id,request:EnginePermissionRequest(dictionary:dictionary),locate:locate)
        pending[id] = item; order.append(id); reconcile()
    }
    public func dismiss(_ id:String) {
        replies[id]?.revoked = true
        guard let item = pending[id] else { return }
        // Retire identity immediately, but presentation cleanup still leaves the
        // native delivery stack. A queued user answer can no longer grant it.
        remove(item)
        schedule { Self.clean(item) }
        reconcile()
    }
    public func reconcile() {
        guard !scheduled else { return }; scheduled = true
        schedule { [weak self] in guard let self else { return }; self.scheduled = false; self.drain() }
    }
    public func stop() {
        guard !stopped else { return }; stopped = true
        // Event delegates can disappear immediately after engine run return.
        // Retain this final cleanup until its owned sheets/observations end.
        schedule { self.drain() }
    }
    private func current(_ item:Pending) -> Bool { pending[item.id] === item }
    private func usable(_ item:Pending) -> Bool {
        guard current(item), !stopped, isReady(), isAlive(), current(item), let target = item.target,
              target.isCurrent() else { return false }
        return current(item) && !stopped && isReady() && isAlive()
    }
    private func drain() {
        for id in order {
            guard let item = pending[id] else { continue }
            guard !stopped, isReady(), isAlive(), item.request != nil else { finish(item,.dismiss); continue }
            if !item.located {
                item.located = true
                let target = item.locate()
                guard current(item) else { continue }
                item.target = target
                guard usable(item), let target else { finish(item,.dismiss); continue }
                let cancel = target.observe { [weak self] in self?.reconcile() }
                guard current(item) else { cancel(); continue }
                item.unobserve = cancel
            }
            guard usable(item), let target = item.target, let request = item.request else { finish(item,.dismiss); continue }
            if item.presenting { continue }
            let occupied = pending.values.contains { other in other !== item && other.presenting && other.target?.surface === target.surface }
            guard !occupied, target.canPresent(), usable(item) else { continue }
            item.presenting = true
            let cancel = present(request,target) { [weak self, weak item] choice in
                guard let self,let item,self.current(item),!item.answered else { return }
                item.answered = true
                self.schedule { [weak self, weak item] in
                    guard let self,let item,self.current(item) else { return }
                    self.finish(item,self.usable(item) ? choice : .dismiss)
                }
            }
            if current(item) {
                item.dismiss = cancel
                if cancel == nil { finish(item,.dismiss) }
            } else { cancel?() }
        }
    }
    private func remember(_ id:String) {
        terminal.insert(id); terminalOrder.append(id)
        if terminalOrder.count > 4096 { terminal.remove(terminalOrder.removeFirst()) }
    }
    private func remove(_ item:Pending) {
        pending.removeValue(forKey:item.id); order.removeAll { $0 == item.id }; remember(item.id)
    }
    private static func clean(_ item:Pending) {
        let cancel = item.dismiss, unobserve = item.unobserve
        item.dismiss = nil; item.unobserve = nil; item.target = nil
        unobserve?(); cancel?()
    }
    private func finish(_ item:Pending,_ choice:EnginePermissionChoice) {
        guard current(item) else { return }
        let target = item.target, reply = beginReply(item.id)
        remove(item); Self.clean(item)
        // Ending a native sheet/removing observations can synchronously revoke
        // the page. The final authority check must follow that teardown too.
        var result = choice
        if result != .dismiss {
            guard isAlive() else { replies.removeValue(forKey:item.id); reconcile(); return }
            if stopped || !isReady() || target?.isCurrent() != true || stopped || !isReady() { result = .dismiss }
        }
        deliver(reply,result,remember:result != .dismiss && target?.isPrivate == false)
        reconcile()
    }
    private func beginReply(_ id:String) -> Reply {
        let reply = Reply(id); replies[id] = reply; return reply
    }
    private func deliver(_ reply:Reply,_ choice:EnginePermissionChoice,remember:Bool) {
        let alive = isAlive()
        guard replies[reply.id] === reply else { return }
        // Keep the token through sheet teardown and the final authority/native
        // queries. Engine dismissal can revoke it until this exact handoff.
        replies.removeValue(forKey:reply.id)
        if alive, !reply.revoked { resolve(reply.id,choice,remember) }
    }
}
