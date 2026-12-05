import Foundation

/// Internal wire identity shared by SDK consent payloads. It is never inferred
/// from an extension id, page URL or whichever window happens to be focused.
func engineConsentRequestIdentity(_ value:Any?) -> String? {
    guard let id = value as? String, !id.isEmpty, id.utf8.count <= 128,
          id.unicodeScalars.allSatisfy({ $0.value > 32 && $0.value < 127 }) else { return nil }
    return id
}

/// One physical-window sheet at a time. The injected scheduler must enqueue
/// work after native callback delivery; all external calls can reenter this type.
@MainActor public final class EngineConsentRequests<Choice: Equatable, Surface: AnyObject> {
    public typealias Target = EnginePermissionTarget<Surface>
    public typealias Cancel = @MainActor () -> Void
    public typealias Presentation = @MainActor (Target, @escaping @MainActor (Choice) -> Void) -> Cancel?
    private final class Pending {
        let id: String
        let presentation: Presentation?
        let locate: @MainActor () -> Target?
        var target: Target?, unobserve: Cancel?, dismiss: Cancel?
        var located = false, presenting = false, answered = false
        init(id:String,presentation:Presentation?,locate:@escaping @MainActor () -> Target?) {
            self.id = id; self.presentation = presentation; self.locate = locate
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
    private let cancellation: Choice
    private let resolve: @MainActor (String,Choice,Bool) -> Void
    private var pending: [String:Pending] = [:], order: [String] = []
    private var terminal: Set<String> = [], terminalOrder: [String] = []
    private var scheduled = false, stopped = false
    public var pendingCount: Int { pending.count }
    public init(cancellation:Choice,isReady:@escaping @MainActor () -> Bool,isAlive:@escaping @MainActor () -> Bool,
                schedule:@escaping @MainActor (@escaping @MainActor () -> Void) -> Void,
                resolve:@escaping @MainActor (String,Choice,Bool) -> Void) {
        self.cancellation = cancellation; self.isReady = isReady; self.isAlive = isAlive
        self.schedule = schedule; self.resolve = resolve
    }
    public func receive(id:String,presentation:Presentation?,locate:@escaping @MainActor () -> Target?) {
        guard engineConsentRequestIdentity(id) != nil, pending[id] == nil, replies[id] == nil, !terminal.contains(id) else { return }
        if stopped || pending.count >= 64 {
            remember(id)
            let reply = beginReply(id)
            schedule { self.deliver(reply,self.cancellation,isPrivate:false) }
            return
        }
        let item = Pending(id:id,presentation:presentation,locate:locate)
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
            guard !stopped, isReady(), isAlive(), item.presentation != nil else { finish(item,cancellation); continue }
            if !item.located {
                item.located = true
                let target = item.locate()
                guard current(item) else { continue }
                item.target = target
                guard usable(item), let target else { finish(item,cancellation); continue }
                let cancel = target.observe { [weak self] in self?.reconcile() }
                guard current(item) else { cancel(); continue }
                item.unobserve = cancel
            }
            guard usable(item), let target = item.target, let presenter = item.presentation else { finish(item,cancellation); continue }
            if item.presenting { continue }
            let occupied = pending.values.contains { other in other !== item && other.presenting && other.target?.surface === target.surface }
            guard !occupied, target.canPresent(), usable(item) else { continue }
            item.presenting = true
            let cancel = presenter(target) { [weak self, weak item] choice in
                guard let self,let item,self.current(item),!item.answered else { return }
                item.answered = true
                self.schedule { [weak self, weak item] in
                    guard let self,let item,self.current(item) else { return }
                    self.finish(item,self.usable(item) ? choice : self.cancellation)
                }
            }
            if current(item) {
                item.dismiss = cancel
                if cancel == nil { finish(item,cancellation) }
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
    private func finish(_ item:Pending,_ choice:Choice) {
        guard current(item) else { return }
        let target = item.target, reply = beginReply(item.id)
        remove(item); Self.clean(item)
        // Ending a native sheet/removing observations can synchronously revoke
        // the page. The final authority check must follow that teardown too.
        var result = choice
        if result != cancellation {
            guard isAlive() else { replies.removeValue(forKey:item.id); reconcile(); return }
            if stopped || !isReady() || target?.isCurrent() != true || stopped || !isReady() || stopped { result = cancellation }
        }
        deliver(reply,result,isPrivate:target?.isPrivate == true)
        reconcile()
    }
    private func beginReply(_ id:String) -> Reply {
        let reply = Reply(id); replies[id] = reply; return reply
    }
    private func deliver(_ reply:Reply,_ choice:Choice,isPrivate:Bool) {
        let alive = isAlive()
        guard replies[reply.id] === reply else { return }
        // Keep the token through sheet teardown and the final authority/native
        // queries. Engine dismissal can revoke it until this exact handoff.
        replies.removeValue(forKey:reply.id)
        if alive, !reply.revoked { resolve(reply.id,stopped ? cancellation : choice,isPrivate) }
    }
}
