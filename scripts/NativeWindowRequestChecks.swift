import Foundation
import BrowserCore

enum NativeRequestFixtureError: Error { case failed }

@MainActor final class NativeRequestProfiles: EngineProfileProvider {
    typealias Profile = WindowProfile
    weak var authority: (any EngineProfileAuthority)?
    var available = true
    var isAvailable: Bool { available && authority?.engineIsReady == true }
    var regular: [(String,@MainActor (Result<WindowProfile,Error>) -> Void)] = []
    var privateLoads: [(WindowProfile,@MainActor (Result<WindowProfile,Error>) -> Void)] = []
    var released: [ObjectIdentifier] = []
    var releaseDeliveryStates: [Bool] = []
    var destroysOnRelease = true
    var onPrivateLoad: (@MainActor () -> Void)?
    func loadRegular(directory: String, completion: @escaping @MainActor (Result<WindowProfile,Error>) -> Void) { regular.append((directory,completion)) }
    func loadPrivate(parent: WindowProfile, completion: @escaping @MainActor (Result<WindowProfile,Error>) -> Void) { privateLoads.append((parent,completion)); onPrivateLoad?() }
    func releasePrivate(_ profile: WindowProfile) {
        released.append(ObjectIdentifier(profile)); releaseDeliveryStates.append(EngineNativeEvents.isDelivering)
        if destroysOnRelease { profile.engineProfileState.isDestroyed = true }
    }
}

@main struct NativeWindowRequestChecks {
    @MainActor static func main() async throws {
        typealias Pool = EngineProfilePool<NativeRequestProfiles>
        typealias Application = EngineApplication<NativeRequestProfiles,WindowSurface>
        var checks = 0, failures = 0
        func check(_ value: Bool, _ name: String) { checks += 1; if !value { failures += 1 }; print(value ? "PASS: \(name)" : "FAIL: \(name)") }
        func refused(_ name: String, _ action: @MainActor () throws -> Void) {
            do { try action(); check(false,name) } catch { check(true,name) }
        }
        func wait(_ condition: @MainActor () -> Bool) async {
            for _ in 0..<5000 { if condition() { return }; try? await Task.sleep(for:.milliseconds(1)) }
            print("FAIL: Timed out waiting for controlled native-window event"); exit(1)
        }
        let root = URL(fileURLWithPath:"/tmp/alcove-native-requests/Chromium",isDirectory:true)
        let directories = try EngineProfileDirectories(root:root)
        let storageA = UUID(), storageB = UUID()
        let a = EngineProfileKey(storageID:storageA,isPrivate:false), ap = EngineProfileKey(storageID:storageA,isPrivate:true)
        let b = EngineProfileKey(storageID:storageB,isPrivate:false), bp = EngineProfileKey(storageID:storageB,isPrivate:true)
        func setup() throws -> (Application,NativeRequestProfiles,Pool) {
            let app = try Application(root:root), provider = NativeRequestProfiles()
            try app.setRegisteredStorage([storageA,storageB]); try app.begin(role:.browser)
            var pool: Pool!
            _ = try app.engineDidStart { authority in
                provider.authority = authority
                pool = try Pool(provider:provider,authority:authority,root:root); return pool
            }
            return (app,provider,pool)
        }
        let (app,provider,pool) = try setup()
        let regularA = WindowProfile(try directories.url(for:a))
        let binding = EngineWindowBinding(profileID:UUID(),key:a), surface = WindowSurface()
        let window = try EngineNativeEvents.perform {
            let session = try app.createNativeWindow(binding:binding,profile:regularA) { surface }
            check(app.windows.first === session && surface.eventHandler != nil,
                  "Native callback returns a window whose lifetime and handler are already owned")
            return session
        }
        check(provider.regular.isEmpty && provider.privateLoads.isEmpty,
              "Adopting an engine-provided profile never starts a provider load or nested wait")
        let page = surface.createBlank(profile:regularA,foreground:true)!
        check(window.context(for:page)?.profileID == binding.profileID,
              "Tabs inserted after native window return inherit the exact registered logical profile")
        let extra = try pool.acquireNative(a,profile:regularA)
        check(extra.profile === regularA,"An identical ready native profile reuses its exact ownership")
        extra.close()
        var made = false
        refused("Another native object at the same ready path cannot replace the existing profile") {
            _ = try app.createNativeWindow(binding:binding,profile:WindowProfile(try directories.url(for:a))) { made = true; return WindowSurface() }
        }
        check(!made && window.context(for:page) != nil && app.windows.count == 1,
              "Rejected native adoption leaves the original window and page untouched")
        refused("A supplied native private flag must match the requested storage scope") { _ = try pool.acquireNative(ap,profile:regularA) }
        refused("Native adoption rejects an unregistered storage UUID") {
            let unknown = EngineProfileKey(storageID:UUID(),isPrivate:false)
            _ = try pool.acquireNative(unknown,profile:WindowProfile(try directories.url(for:unknown)))
        }
        refused("A native profile outside the application data root is rejected") {
            _ = try pool.acquireNative(b,profile:WindowProfile(URL(fileURLWithPath:"/other/Chromium").appendingPathComponent(try directories.directory(for:b))))
        }
        let destroyed = WindowProfile(try directories.url(for:b)); destroyed.engineProfileState.isDestroyed = true
        refused("A destroyed incoming native profile cannot receive a lease") { _ = try pool.acquireNative(b,profile:destroyed) }
        let privateB = WindowProfile(try directories.url(for:bp),privateMode:true)
        refused("A first incoming private profile requires its already-owned regular parent") { _ = try pool.acquireNative(bp,profile:privateB) }

        let regularB = WindowProfile(try directories.url(for:b))
        let parent = try pool.acquireNative(b,profile:regularB); parent.close()
        let privateSurface = WindowSurface()
        let privateWindow = try app.createNativeWindow(binding:EngineWindowBinding(profileID:UUID(),key:bp),profile:privateB) { privateSurface }
        check(privateWindow.isPrivate && provider.privateLoads.isEmpty,
              "An incoming private browser is synchronously adopted without loading a different private profile")
        let sharedPrivate = try pool.acquireNative(bp,profile:privateB)
        privateSurface.confirmClose()
        check(provider.released.isEmpty && sharedPrivate.profile === privateB,
              "Native private ownership survives closure while another lease still holds it")
        sharedPrivate.close()
        check(provider.released == [ObjectIdentifier(privateB)],"The final confirmed private owner retires the supplied native profile once")
        refused("A destroyed native private profile is never revived") { _ = try pool.acquireNative(bp,profile:privateB) }

        made = false
        refused("An already-owned native surface cannot have its lifetime handler stolen") {
            _ = try app.createNativeWindow(binding:binding,profile:regularA) { made = true; return surface }
        }
        check(made && surface.closeRequests == 0 && window.context(for:page) != nil,
              "Refusing an owned surface neither closes it nor releases its original page context")
        try app.setStorageSuspended(storageA,true)
        refused("Suspended storage cannot acquire an incoming native profile") { _ = try pool.acquireNative(a,profile:regularA) }
        try app.setStorageSuspended(storageA,false)
        check(app.requestQuit(),"Native-window fixture enters normal quit confirmation")
        made = false
        refused("Pending quit refuses native window creation before invoking its surface factory") {
            _ = try app.createNativeWindow(binding:binding,profile:regularA) { made = true; return WindowSurface() }
        }
        check(!made && app.quitCancelled() && window.context(for:page) != nil,
              "Quit cancellation preserves the existing native ownership without replacement")
        surface.confirmClose(); app.runReturned()
        refused("Stopped engine authority cannot adopt a native profile") { _ = try pool.acquireNative(a,profile:regularA) }

        let (pendingApp,pendingProvider,pendingPool) = try setup()
        let pending = Task { @MainActor in try await pendingPool.acquire(a) }
        await wait { pendingProvider.regular.count == 1 }
        let pendingProfile = WindowProfile(try directories.url(for:a))
        let native = try pendingPool.acquireNative(a,profile:pendingProfile)
        let waiting = try await pending.value
        check(native.profile === pendingProfile && waiting.profile === pendingProfile && pendingProvider.regular.count == 1,
              "Synchronous native adoption coalesces a pending regular load onto the exact incoming profile")
        pendingProvider.regular[0].1(.success(WindowProfile(try directories.url(for:a))))
        check(native.profile === pendingProfile && waiting.profile === pendingProfile,
              "A late different regular callback cannot replace the synchronously adopted profile")
        native.close(); waiting.close()
        let cancelled = Task { @MainActor in try await pendingPool.acquire(ap) }
        let surviving = Task { @MainActor in try await pendingPool.acquire(ap) }
        await wait { pendingProvider.privateLoads.count == 1 }
        cancelled.cancel()
        do { _ = try await cancelled.value; check(false,"One cancelled private waiter does not cancel native adoption for another") }
        catch { check(true,"One cancelled private waiter does not cancel native adoption for another") }
        let incomingPrivate = WindowProfile(try directories.url(for:ap),privateMode:true)
        let adoptedPrivate = try pendingPool.acquireNative(ap,profile:incomingPrivate)
        let privateWaiter = try await surviving.value
        check(adoptedPrivate.profile === incomingPrivate && privateWaiter.profile === incomingPrivate,
              "Pending private waiters share the actual incoming private object and its regular parent")
        pendingProvider.privateLoads[0].1(.success(incomingPrivate))
        check(privateWaiter.profile === incomingPrivate && pendingProvider.released.isEmpty,
              "A late same-object private callback cannot retire an active native lease")
        adoptedPrivate.close(); privateWaiter.close()
        check(pendingProvider.released == [ObjectIdentifier(incomingPrivate)],
              "Coalesced native/private waiters release their private ownership exactly once")
        pendingApp.runReturned()

        let (reentrantApp,reentrantProvider,reentrantPool) = try setup()
        let reentrantParent = WindowProfile(try directories.url(for:a)); let rpl = try reentrantPool.acquireNative(a,profile:reentrantParent); rpl.close()
        let reentrantPrivate = WindowProfile(try directories.url(for:ap),privateMode:true)
        var reentrantWindow: Application.Session?, reentrantError: Error?, loaderWasCancelled = false
        let reentrantSurface = WindowSurface()
        reentrantProvider.onPrivateLoad = {
            do {
                reentrantWindow = try EngineNativeEvents.perform {
                    try reentrantApp.createNativeWindow(binding:EngineWindowBinding(profileID:UUID(),key:ap),profile:reentrantPrivate) { reentrantSurface }
                }
            } catch { reentrantError = error }
            loaderWasCancelled = Task.isCancelled
        }
        let reentrantWaiter = try await reentrantPool.acquire(ap)
        check(reentrantError == nil && !loaderWasCancelled && reentrantWindow?.phase == .open,
              "Native arrival inside a private loader does not cancel the callback's current task")
        check(reentrantWaiter.profile === reentrantPrivate && reentrantApp.windows.count == 1,
              "Reentrant native adoption keeps both the waiting lease and returned browser window")
        reentrantWaiter.close(); reentrantSurface.confirmClose(); reentrantApp.runReturned()

        let (retiredApp,retiredProvider,retiredPool) = try setup()
        let retiredParent = WindowProfile(try directories.url(for:a)); let rp = try retiredPool.acquireNative(a,profile:retiredParent); rp.close()
        retiredProvider.destroysOnRelease = false
        let retiredProfile = WindowProfile(try directories.url(for:ap),privateMode:true)
        let retiredLease = try retiredPool.acquireNative(ap,profile:retiredProfile); retiredLease.close()
        refused("A native profile waiting for private destruction cannot be regranted") { _ = try retiredPool.acquireNative(ap,profile:retiredProfile) }
        refused("An unfinished private retirement prevents another object claiming the same private key") {
            _ = try retiredPool.acquireNative(ap,profile:WindowProfile(try directories.url(for:ap),privateMode:true))
        }
        retiredProfile.engineProfileState.isDestroyed = true; retiredPool.reconcileRetiredProfiles()
        let fresh = try retiredPool.acquireNative(ap,profile:WindowProfile(try directories.url(for:ap),privateMode:true))
        check(fresh.profile != nil,"Confirmed private destruction permits a genuinely new native private lifetime")
        fresh.close(); retiredApp.runReturned()

        let (interruptedApp,interruptedProvider,interruptedPool) = try setup()
        let interruptedParent = WindowProfile(try directories.url(for:a)); let ip = try interruptedPool.acquireNative(a,profile:interruptedParent); ip.close()
        let interruptedPrivate = WindowProfile(try directories.url(for:ap),privateMode:true), interruptedSurface = WindowSurface()
        refused("A reentrant quit cannot return a newly created native window as ready") {
            try EngineNativeEvents.perform {
                _ = try interruptedApp.createNativeWindow(binding:EngineWindowBinding(profileID:UUID(),key:ap),profile:interruptedPrivate) {
                    _ = interruptedApp.requestQuit(); return interruptedSurface
                }
            }
        }
        check(interruptedApp.windows.count == 1 && interruptedSurface.closeRequests == 0 && interruptedProvider.released.isEmpty,
              "Failed native creation retains private ownership and defers close beyond native delivery")
        await wait { interruptedSurface.closeRequests == 1 }
        interruptedSurface.eventHandler?(.closeCancelled); _ = interruptedApp.quitCancelled()
        check(interruptedApp.windows.first?.phase == .open && interruptedSurface.closeRequests == 1 && interruptedProvider.released.isEmpty,
              "Cancelled native cleanup preserves the window without retrying close")
        interruptedSurface.confirmClose()
        check(interruptedApp.windows.isEmpty && interruptedProvider.released == [ObjectIdentifier(interruptedPrivate)],
              "Actual native close finally releases an interrupted incoming private browser")
        interruptedApp.runReturned()

        let (failedApp,failedProvider,failedPool) = try setup()
        let failedParent = WindowProfile(try directories.url(for:a)); let fp = try failedPool.acquireNative(a,profile:failedParent); fp.close()
        let failedPrivate = WindowProfile(try directories.url(for:ap),privateMode:true)
        EngineNativeEvents.perform {
            refused("A throwing native surface factory reports its failure") {
                _ = try failedApp.createNativeWindow(binding:EngineWindowBinding(profileID:UUID(),key:ap),profile:failedPrivate) {
                    throw NativeRequestFixtureError.failed
                }
            }
            check(failedProvider.released.isEmpty && !failedPrivate.engineProfileState.isDestroyed,
                  "A pre-session failure retains its private lease throughout native delivery")
        }
        await wait { failedProvider.released.count == 1 }
        check(failedProvider.releaseDeliveryStates == [false] && failedApp.windows.isEmpty,
              "Pre-session private cleanup runs only after the native callback unwinds")
        let heldSurface = WindowSurface()
        let heldWindow = try failedApp.createNativeWindow(binding:binding,profile:failedParent) { heldSurface }
        let heldPage = heldSurface.createBlank(profile:failedParent,foreground:true)!
        let refusedPrivate = WindowProfile(try directories.url(for:ap),privateMode:true)
        EngineNativeEvents.perform {
            refused("A native private request cannot steal another profile's existing surface") {
                _ = try failedApp.createNativeWindow(binding:EngineWindowBinding(profileID:UUID(),key:ap),profile:refusedPrivate) { heldSurface }
            }
            check(failedProvider.released.count == 1 && heldSurface.closeRequests == 0 && heldWindow.context(for:heldPage) != nil,
                  "Refusing an owned surface retains both private cleanup and the original live window")
        }
        await wait { failedProvider.released.count == 2 }
        check(failedProvider.releaseDeliveryStates == [false,false],
              "Owned-surface rejection also retires private ownership outside native delivery")
        let closedSurface = WindowSurface(); closedSurface.isClosed = true
        let closedPrivate = WindowProfile(try directories.url(for:ap),privateMode:true)
        EngineNativeEvents.perform {
            refused("An already-closed native surface cannot become a new live session") {
                _ = try failedApp.createNativeWindow(binding:EngineWindowBinding(profileID:UUID(),key:ap),profile:closedPrivate) { closedSurface }
            }
            check(failedProvider.released.count == 2 && !closedPrivate.engineProfileState.isDestroyed,
                  "An already-closed failed surface also retains private cleanup through native delivery")
        }
        await wait { failedProvider.released.count == 3 }
        check(failedProvider.releaseDeliveryStates == [false,false,false] && failedApp.windows.count == 1,
              "Closed-surface failure retires its session and private lease after callback unwind")
        heldSurface.confirmClose(); failedApp.runReturned()

        let (stoppingApp,stoppingProvider,stoppingPool) = try setup()
        let stoppingParent = WindowProfile(try directories.url(for:a)); let sp = try stoppingPool.acquireNative(a,profile:stoppingParent); sp.close()
        let stoppingSurface = WindowSurface()
        refused("Terminal shutdown inside the native surface factory cannot revive window ownership") {
            _ = try stoppingApp.createNativeWindow(binding:binding,profile:stoppingParent) { stoppingApp.runReturned(); return stoppingSurface }
        }
        check(stoppingApp.windows.isEmpty && stoppingSurface.closeRequests == 0 && stoppingProvider.released.isEmpty,
              "Terminal native creation cleanup issues no calls into the stopped engine")
        print("\(checks) native-window checks, \(failures) failures")
        exit(failures == 0 ? 0 : 1)
    }
}
