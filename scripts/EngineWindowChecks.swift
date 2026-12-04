import Foundation
import BrowserCore

@MainActor final class WindowProfile: EngineProfileObject {
    var engineProfileState: EngineProfileState
    init(_ url: URL, privateMode: Bool = false) {
        engineProfileState = EngineProfileState(storageURL: url, isPrivate: privateMode, isDestroyed: false)
    }
}
@MainActor final class WindowAuthority: EngineProfileAuthority {
    var engineIsReady = true
    var allowed: Set<EngineProfileKey> = []
    func isStorageAvailable(_ key: EngineProfileKey) -> Bool { allowed.contains(key) }
}
@MainActor final class WindowProfiles: EngineProfileProvider {
    typealias Profile = WindowProfile
    var isAvailable = true
    let root: URL
    var regular: [String: WindowProfile] = [:]
    var privates: [String: WindowProfile] = [:]
    var delayed = false
    var pending: [(String, @MainActor (Result<WindowProfile, Error>) -> Void)] = []
    var released: [ObjectIdentifier] = []
    var onRelease: (@MainActor () -> Void)?
    init(_ root: URL) { self.root = root }
    func loadRegular(directory: String, completion: @escaping @MainActor (Result<WindowProfile, Error>) -> Void) {
        if delayed { pending.append((directory,completion)); return }
        let value = regular[directory] ?? WindowProfile(root.appendingPathComponent(directory, isDirectory: true))
        regular[directory] = value; completion(.success(value))
    }
    func loadPrivate(parent: WindowProfile, completion: @escaping @MainActor (Result<WindowProfile, Error>) -> Void) {
        let path = parent.engineProfileState.storageURL
        let old = privates[path.path]
        let value = old?.engineProfileState.isDestroyed == false ? old! : WindowProfile(path, privateMode: true)
        privates[path.path] = value; completion(.success(value))
    }
    func releasePrivate(_ profile: WindowProfile) {
        onRelease?(); released.append(ObjectIdentifier(profile)); profile.engineProfileState.isDestroyed = true
    }
}
@MainActor final class WindowPage: EnginePageObject {
    typealias Profile = WindowProfile
    weak var enginePageProfile: WindowProfile?
    var enginePageIsClosed = false
    init(_ profile: WindowProfile) { enginePageProfile = profile }
}
@MainActor private enum WindowFixtureNotifications { static var depth = 0 }
@MainActor final class WindowSurface: EngineWindowSurface {
    typealias Profile = WindowProfile
    typealias Page = WindowPage
    var isAvailable = true
    var isClosed = false
    var eventHandler: (@MainActor (EngineWindowEvent<WindowPage>) -> Void)?
    var nativePages: [WindowPage] = []
    var activeProfile: WindowProfile?
    var lastActivated: WindowPage?
    var reusedBlank: WindowPage?
    var defersNativeActivation = false
    var deferredNativeActivations: [WindowPage] = []
    var closeRequests = 0
    var tabCloseRequests: [ObjectIdentifier] = []
    func pages(for profile: WindowProfile) -> [WindowPage] { nativePages.filter { $0.enginePageProfile === profile } }
    func createBlank(profile: WindowProfile, foreground: Bool) -> WindowPage? {
        if let reusedBlank { return reusedBlank }
        let firstInProfile = pages(for: profile).isEmpty
        if activeProfile == nil { activeProfile = profile }
        let page = WindowPage(profile); nativePages.append(page)
        emit(.inserted(page, opener: nil))
        // A Browser's first background tab becomes that Browser's active tab,
        // even while a different profile is active in the physical window.
        if foreground || firstInProfile { emit(.activated(page)) }
        return page
    }
    func activate(_ page: WindowPage) {
        if defersNativeActivation && WindowFixtureNotifications.depth > 0 { deferredNativeActivations.append(page); return }
        activeProfile = page.enginePageProfile; lastActivated = page; emit(.activated(page))
    }
    private func emit(_ event: EngineWindowEvent<WindowPage>) {
        WindowFixtureNotifications.depth += 1; defer { WindowFixtureNotifications.depth -= 1 }; eventHandler?(event)
    }
    func flushNativeActivations() {
        let requests = deferredNativeActivations; deferredNativeActivations.removeAll()
        for page in requests { activate(page) }
    }
    func close(_ page: WindowPage) { tabCloseRequests.append(ObjectIdentifier(page)) }
    func requestClose() { closeRequests += 1; eventHandler?(.closeRequested) }
    func remove(_ page: WindowPage) {
        nativePages.removeAll { $0 === page }; eventHandler?(.removed(page))
    }
    func confirmClose() {
        isClosed = true; nativePages.removeAll(); eventHandler?(.closed)
    }
}

@main struct EngineWindowChecks {
    @MainActor static func main() async throws {
        var checks = 0, failures = 0
        func check(_ value: Bool, _ name: String) { checks += 1; if !value { failures += 1 }; print(value ? "PASS: \(name)" : "FAIL: \(name)") }
        func wait(_ condition: @MainActor () -> Bool) async {
            for _ in 0..<5000 { if condition() { return }; try? await Task.sleep(for: .milliseconds(1)) }
            print("FAIL: Timed out waiting for controlled engine event"); exit(1)
        }
        typealias Session = EngineWindowSession<WindowProfiles, WindowSurface>
        let root = URL(fileURLWithPath: "/tmp/alcove-window-model", isDirectory: true)
        let storageA = UUID(uuidString: "aaaaaaaa-0000-4000-8000-000000000001")!
        let storageB = UUID(uuidString: "bbbbbbbb-0000-4000-8000-000000000002")!
        let a = EngineProfileKey(storageID: storageA, isPrivate: false)
        let b = EngineProfileKey(storageID: storageB, isPrivate: false)
        let ap = EngineProfileKey(storageID: storageA, isPrivate: true)
        let bindingA = EngineWindowBinding(profileID: UUID(), key: a)
        let bindingB = EngineWindowBinding(profileID: UUID(), key: b)
        let profiles = WindowProfiles(root), authority = WindowAuthority(); authority.allowed = [a,b,ap]
        let pool = try EngineProfilePool(provider: profiles, authority: authority, root: root)
        defer { pool.shutdown() }
        let surface = WindowSurface()
        let session = try await Session.create(initialBinding: bindingA, pool: pool) { surface }
        let first = session.createBlank(profileID: bindingA.profileID, foreground: true)!
        let firstContext = session.context(for: first)!
        check(firstContext.profileID == bindingA.profileID && firstContext.pageID == ObjectIdentifier(first), "Synchronous native insertion receives the exact opening binding")
        check(session.activePage === first && session.isPageContextAvailable(firstContext), "The current page is a live owned native member")
        authority.allowed.remove(a)
        let revoked = session.context(for: first) == nil
        authority.allowed.insert(a)
        check(revoked && session.context(for: first) == firstContext, "Storage authority loss suspends access without losing the restored native context")
        try await session.bind(bindingB)
        let background = session.createBlank(profileID: bindingB.profileID, foreground: false)!
        check(session.activePage === first && surface.activeProfile === first.enginePageProfile,
              "A first background tab in an inactive profile cannot replace the visible current page")
        check(session.closeCurrentOrWindow() && surface.tabCloseRequests.last == ObjectIdentifier(first),
              "Close targets the visible profile after another profile's background activation")
        check(session.context(for: background)?.profileID == bindingB.profileID, "An inactive profile's background page keeps its correct independent ownership")
        surface.tabCloseRequests.removeAll()
        let second = session.createBlank(profileID: bindingB.profileID, foreground: true)!
        check(session.context(for: second)?.profileID == bindingB.profileID && first.enginePageProfile !== second.enginePageProfile,
              "One native window supports Spaces with different verified profiles")
        do { try await session.bind(EngineWindowBinding(profileID: bindingA.profileID, key: b)); check(false,"A logical binding cannot silently change storage") }
        catch { check(true,"A logical binding cannot silently change storage") }
        do { try await session.bind(EngineWindowBinding(profileID: UUID(), key: ap)); check(false,"Regular and private bindings cannot mix in one physical window") }
        catch { check(true,"Regular and private bindings cannot mix in one physical window") }
        let foreign = WindowPage(first.enginePageProfile!)
        check(session.context(for: foreign) == nil, "A matching profile without actual native window membership grants no page authority")
        surface.eventHandler?(.removed(first))
        check(session.context(for: first) == firstContext, "A stale removal callback cannot revoke a still-owned native page")
        surface.remove(first)
        check(session.context(for: first) == nil && !session.isPageContextAvailable(firstContext), "Native removal or adoption revokes the old window context immediately")
        let inherited = WindowPage(second.enginePageProfile!); surface.nativePages.append(inherited)
        surface.eventHandler?(.inserted(inherited, opener: second))
        check(session.context(for: inherited)?.profileID == bindingB.profileID, "A verified opener attributes an external page to its logical Space")
        let alias = EngineWindowBinding(profileID: UUID(), key: b); try await session.bind(alias)
        let aliasPage = session.createBlank(profileID: alias.profileID, foreground: true)!
        surface.eventHandler?(.inserted(second, opener: aliasPage))
        check(session.context(for: second)?.profileID == bindingB.profileID, "Duplicate insertion cannot retag a known physical page into another logical Space")
        surface.reusedBlank = second
        let reused = session.createBlank(profileID: alias.profileID, foreground: false)
        check(reused == nil && surface.tabCloseRequests.isEmpty, "A rejected create result cannot close a preexisting page from another logical Space")
        surface.reusedBlank = nil; surface.tabCloseRequests.removeAll()
        _ = session.select(second)
        var redirected = false
        session.onChange = { [weak session] in
            guard let session, !redirected, session.activePage === aliasPage else { return }
            redirected = true; _ = session.select(second)
        }
        _ = session.select(aliasPage)
        await wait { session.activePage === second }
        check(session.activePage === second && surface.lastActivated === second,
              "The newest reentrant selection wins even when both pages share one physical profile")
        var repeatedSelectionChanges = 0
        session.onChange = { repeatedSelectionChanges += 1 }
        _ = session.select(second)
        check(repeatedSelectionChanges == 0, "Selecting the same current page does not recursively notify observers")
        session.onChange = nil

        let deferredSurface = WindowSurface()
        let deferred = try await Session.create(initialBinding: bindingA, pool: pool) { deferredSurface }
        let deferredA = deferred.createBlank(profileID: bindingA.profileID, foreground: true)!
        let deferredB = deferred.createBlank(profileID: bindingA.profileID, foreground: true)!
        let deferredC = deferred.createBlank(profileID: bindingA.profileID, foreground: true)!
        deferredSurface.defersNativeActivation = true
        var queuedChoice = false
        deferred.onChange = { [weak deferred] in
            guard let deferred, !queuedChoice, deferred.activePage === deferredB else { return }
            queuedChoice = true; _ = deferred.select(deferredA)
        }
        _ = deferred.select(deferredB)
        check(deferredSurface.deferredNativeActivations.isEmpty,
              "Reentrant activation is deferred by Alcove before entering the engine's opaque queue")
        _ = deferred.select(deferredC)
        deferredSurface.flushNativeActivations()
        await Task.yield()
        deferredSurface.flushNativeActivations()
        check(deferred.activePage === deferredC && deferredSurface.lastActivated === deferredC,
              "A deferred older native activation cannot override a newer explicit selection")
        _ = deferred.select(deferredC)
        let driverSurface = WindowSurface()
        let driver = try await Session.create(initialBinding: bindingA, pool: pool) { driverSurface }
        let driverA = driver.createBlank(profileID: bindingA.profileID, foreground: true)!
        let driverB = driver.createBlank(profileID: bindingA.profileID, foreground: true)!
        _ = driver.select(driverA)
        var crossWindowChoice = false
        driver.onChange = { [weak driver, weak deferred] in
            guard driver?.activePage === driverB, !crossWindowChoice else { return }
            crossWindowChoice = true; _ = deferred?.select(deferredA)
        }
        _ = driver.select(driverB)
        _ = deferred.select(deferredC)
        deferredSurface.flushNativeActivations(); await Task.yield(); deferredSurface.flushNativeActivations()
        check(deferred.activePage === deferredC && deferredSurface.lastActivated === deferredC,
              "Cross-window callbacks also discard deferred selections superseded by a newer choice")
        driverSurface.confirmClose()
        deferredSurface.confirmClose()
        check(session.select(second), "Selecting an owned page uses native activation")
        check(session.closeCurrentOrWindow() && surface.tabCloseRequests == [ObjectIdentifier(second)] && session.context(for: second) != nil,
              "Closing a tab waits for native removal and preserves cancellation ownership")
        let beforeClose = session.context(for: second)
        check(session.requestClose() && session.phase == .closing && session.context(for: second) == beforeClose,
              "A window close request preserves pages and leases until native confirmation")
        _ = session.requestClose()
        check(surface.closeRequests == 1, "Repeated close requests invoke the native window only once")
        surface.eventHandler?(.closeCancelled)
        check(session.phase == .open && session.context(for: second) == beforeClose, "Cancelling native window closure restores the same live session")
        surface.confirmClose()
        check(session.phase == .closed && session.context(for: second) == nil, "Actual native closure revokes all page contexts")
        check(session.createBlank(profileID: bindingA.profileID, foreground: true) == nil && !session.requestClose(), "Closed sessions cannot create pages or close the native window again")

        let emptySurface = WindowSurface()
        let empty = try await Session.create(initialBinding: bindingA, pool: pool) { emptySurface }
        check(empty.closeCurrentOrWindow() && emptySurface.closeRequests == 1, "Close with no current tab requests window closure without an engine quit")
        emptySurface.confirmClose()

        let interruptedSurface = WindowSurface()
        let interrupted = try await Session.create(initialBinding: bindingA, pool: pool) { interruptedSurface }
        interrupted.onChange = { [weak interrupted] in
            guard let interrupted, interrupted.phase == .closing else { return }
            interruptedSurface.isAvailable = false; interrupted.engineStopped()
        }
        check(!interrupted.requestClose() && interruptedSurface.closeRequests == 0,
              "A reentrant engine exit prevents a native close request after invalidation")

        let reentrantSurface = WindowSurface()
        let reentrant = try await Session.create(initialBinding: bindingA, pool: pool) { reentrantSurface }
        reentrant.onChange = { [weak reentrant] in
            if reentrant?.phase == .open { reentrantSurface.confirmClose() }
        }
        check(reentrant.createBlank(profileID: bindingA.profileID, foreground: true) == nil && reentrant.phase == .closed,
              "Native closure during insertion cannot return a usable orphan page")

        let nestedSurface = WindowSurface()
        let nested = try await Session.create(initialBinding: bindingA, pool: pool) { nestedSurface }
        var nestedAttempted = false
        var nestedResult: WindowPage?
        nested.onChange = { [weak nested] in
            guard !nestedAttempted else { return }; nestedAttempted = true
            nestedResult = nested?.createBlank(profileID: bindingA.profileID, foreground: true)
        }
        let outer = nested.createBlank(profileID: bindingA.profileID, foreground: true)
        check(outer != nil && nestedResult == nil && nestedSurface.nativePages.count == 1,
              "Native insertion observers cannot reenter tab-strip creation")
        nestedSurface.confirmClose()

        let choiceSurface = WindowSurface()
        let choice = try await Session.create(initialBinding: bindingA, pool: pool) { choiceSurface }
        let originalChoice = choice.createBlank(profileID: bindingA.profileID, foreground: true)!
        var choiceRedirected = false
        choice.onChange = { [weak choice] in
            guard !choiceRedirected else { return }; choiceRedirected = true
            _ = choice?.select(originalChoice)
        }
        let createdChoice = choice.createBlank(profileID: bindingA.profileID, foreground: true)
        await wait { choice.activePage === originalChoice }
        check(createdChoice != nil && choice.activePage === originalChoice,
              "A newer selection during insertion survives the older foreground-create request")
        choiceSurface.confirmClose()

        let closeCallbackSurface = WindowSurface()
        let closeCallback = try await Session.create(initialBinding: bindingA, pool: pool) { closeCallbackSurface }
        var closeAttempted = false, callbackCloseAccepted = false
        closeCallback.onChange = { [weak closeCallback] in
            guard !closeAttempted else { return }; closeAttempted = true
            callbackCloseAccepted = closeCallback?.requestClose() ?? false
        }
        _ = closeCallback.createBlank(profileID: bindingA.profileID, foreground: true)
        check(!callbackCloseAccepted && closeCallbackSurface.closeRequests == 0,
              "Native insertion observers cannot reenter destructive window closure")
        closeCallbackSurface.confirmClose()

        let tabCallbackSurface = WindowSurface()
        let tabCallback = try await Session.create(initialBinding: bindingA, pool: pool) { tabCallbackSurface }
        var tabAttempted = false, callbackTabCloseAccepted = false
        tabCallback.onChange = { [weak tabCallback] in
            guard let tabCallback, tabCallback.activePage != nil, !tabAttempted else { return }; tabAttempted = true
            callbackTabCloseAccepted = tabCallback.closeCurrentOrWindow()
        }
        _ = tabCallback.createBlank(profileID: bindingA.profileID, foreground: true)
        check(!callbackTabCloseAccepted && tabCallbackSurface.tabCloseRequests.isEmpty,
              "Native activation observers cannot reenter destructive tab closure")
        tabCallbackSurface.confirmClose()

        let lateSurface = WindowSurface()
        let late = try await Session.create(initialBinding: bindingA, pool: pool) { lateSurface }
        profiles.delayed = true
        let c = EngineProfileKey(storageID: UUID(), isPrivate: false); authority.allowed.insert(c)
        let lateBinding = EngineWindowBinding(profileID: UUID(), key: c)
        let pending = Task { @MainActor in try await late.bind(lateBinding) }
        await wait { profiles.pending.count == 1 }
        do { try await late.bind(lateBinding); check(false,"A pending logical binding refuses competing registration") }
        catch { check(true,"A pending logical binding refuses competing registration") }
        lateSurface.confirmClose()
        do { try await pending.value; check(false,"Actual window closure cancels pending profile acquisition") }
        catch { check(true,"Actual window closure cancels pending profile acquisition") }
        let path = try EngineProfileDirectories(root: root).url(for: c)
        profiles.pending[0].1(.success(WindowProfile(path)))
        check(late.createBlank(profileID: lateBinding.profileID, foreground: true) == nil, "A late native load cannot install a binding after window closure")
        profiles.delayed = false

        let privateBinding = EngineWindowBinding(profileID: UUID(), key: ap)
        let privateSurface = WindowSurface(), otherPrivateSurface = WindowSurface()
        let privateSession = try await Session.create(initialBinding: privateBinding, pool: pool) { privateSurface }
        let otherPrivate = try await Session.create(initialBinding: privateBinding, pool: pool) { otherPrivateSurface }
        _ = privateSession.createBlank(profileID: privateBinding.profileID, foreground: true)
        let privatePage = otherPrivate.createBlank(profileID: privateBinding.profileID, foreground: true)!
        _ = privateSession.requestClose()
        check(profiles.released.isEmpty, "A private window close request does not release an active private profile")
        privateSurface.confirmClose()
        check(profiles.released.isEmpty && otherPrivate.context(for: privatePage) != nil, "Closing one private window preserves another window's shared profile")
        var releaseAfterNativeClose = false
        profiles.onRelease = { releaseAfterNativeClose = otherPrivateSurface.isClosed }
        otherPrivateSurface.confirmClose()
        check(releaseAfterNativeClose && profiles.released.count == 1, "The final private lease releases only after actual native window closure")

        profiles.onRelease = nil
        let lifetimeSurface = WindowSurface()
        var lifetime: Session? = try await Session.create(initialBinding: privateBinding, pool: pool) { lifetimeSurface }
        weak var observedLifetime: Session?
        observedLifetime = lifetime; lifetime = nil
        check(observedLifetime != nil && profiles.released.count == 1, "An open native window retains its session and private lease when a UI caller releases it")
        lifetimeSurface.confirmClose()
        await Task.yield()
        check(observedLifetime == nil && profiles.released.count == 2, "Actual window closure releases the session and its final private ownership")

        let stoppedSurface = WindowSurface()
        let stopped = try await Session.create(initialBinding: bindingA, pool: pool) { stoppedSurface }
        let stoppedPage = stopped.createBlank(profileID: bindingA.profileID, foreground: true)!
        stopped.engineStopped()
        check(stopped.phase == .stopped && stopped.context(for: stoppedPage) == nil && stoppedSurface.closeRequests == 0,
              "Engine-stop invalidation revokes ownership without calling native close after exit")
        print("\(checks) window checks, \(failures) failures")
        exit(failures == 0 ? 0 : 1)
    }
}
