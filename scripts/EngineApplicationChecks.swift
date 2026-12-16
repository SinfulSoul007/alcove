import Foundation
import BrowserCore

enum StartupFixtureError: Error { case failed }

@main struct EngineApplicationChecks {
    @MainActor static func main() async throws {
        var checks = 0, failures = 0
        func check(_ value: Bool, _ name: String) { checks += 1; if !value { failures += 1 }; print(value ? "PASS: \(name)" : "FAIL: \(name)") }
        func wait(_ condition: @MainActor () -> Bool) async {
            for _ in 0..<5000 { if condition() { return }; try? await Task.sleep(for: .milliseconds(1)) }
            print("FAIL: Timed out waiting for controlled startup event"); exit(1)
        }
        let root = URL(fileURLWithPath: "/tmp/alcove-startup-model/Chromium", isDirectory: true)
        let executable = "/Applications/Alcove.app/Contents/MacOS/Alcove"
        let originals = [executable, "https://example.test/?q=hello", "--private"]
        let plan = try EngineLaunchPlan(arguments: originals, dataRoot: root)
        check(plan.role == .browser && plan.arguments == [executable,"--user-data-dir="+root.path],
              "Browser startup uses only the executable and the exact owned data root")
        check(plan.deferredArguments == Array(originals.dropFirst()), "Application launch requests wait for the UI/security router")
        let helperArgs = [executable,"--type=utility","--channel=pipe-17","a value with spaces"]
        let helper = try EngineLaunchPlan(arguments: helperArgs, dataRoot: root)
        check(helper.role == .helper && helper.arguments == helperArgs && helper.deferredArguments.isEmpty,
              "Engine helper arguments are preserved exactly without browser launch requests")
        let unicode = try EngineLaunchPlan(arguments: [executable,"--type=renderer","管道 café"], dataRoot: root)
        let roundTrip = unicode.withCStringArguments { count, values in
            (0..<Int(count)).map { String(cString: values[$0]!) } == unicode.arguments && values[Int(count)] == nil
        }
        check(roundTrip, "Native argv preserves UTF-8, spaces, argc and the trailing null sentinel")
        let nested = plan.withCStringArguments { _, outer in
            let before = String(cString: outer[0]!)
            return helper.withCStringArguments { _, inner in String(cString: inner[2]!) == helperArgs[2] } && String(cString: outer[0]!) == before
        }
        check(nested, "Nested C argument buffers preserve the outer run-call lifetime")
        let reordered = helper.withCStringArguments { count, values in
            let first = values[0]; values[0] = values[1]; values[1] = first
            return count == Int32(helperArgs.count) && String(cString:values[0]!) == helperArgs[1]
        }
        check(reordered && helper.withCStringArguments { _, values in String(cString:values[0]!) == executable },
              "Native argv pointer reordering does not change ownership or later argument buffers")
        var deferredCalls = 0, ranDuringDelivery = false
        EngineNativeEvents.perform {
            EngineNativeEvents.perform {
                EngineNativeEvents.scheduleAfterDelivery {
                    ranDuringDelivery = EngineNativeEvents.isDelivering; deferredCalls += 1
                }
                check(deferredCalls == 0,"Deferred native work waits for every nested callback scope")
            }
            check(deferredCalls == 0,"Deferred native work stays queued until the outer callback returns")
        }
        check(deferredCalls == 0,"Deferred native work also leaves the callback stack before execution")
        await wait { deferredCalls == 1 }
        check(!ranDuringDelivery,"Deferred native work executes once outside native delivery")
        for args in [[],[""],[executable,"bad\0argument"]] {
            do { _ = try EngineLaunchPlan(arguments: args, dataRoot: root); check(false,"Invalid or truncated native arguments are rejected") }
            catch { check(true,"Invalid or truncated native arguments are rejected") }
        }
        do { _ = try EngineLaunchPlan(arguments: [executable], dataRoot: URL(string:"https://example.test")!); check(false,"A non-file launch data root is rejected") }
        catch { check(true,"A non-file launch data root is rejected") }

        let files = FileManager.default
        let base = URL(fileURLWithPath: files.currentDirectoryPath, isDirectory: true)
            .appendingPathComponent(".build/bootstrap-storage-"+UUID().uuidString, isDirectory: true).resolvingSymlinksInPath()
        try files.createDirectory(at: base, withIntermediateDirectories: true, attributes: [.posixPermissions:0o700])
        defer { try? files.removeItem(at: base) }
        let privateRoot = base.appendingPathComponent("Chromium", isDirectory: true)
        let prepared = try EngineDataDirectory.prepare(privateRoot)
        let attributes = try files.attributesOfItem(atPath: prepared.path)
        check(prepared.path == privateRoot.path && (attributes[.posixPermissions] as? NSNumber)?.intValue == 0o700,
              "Browser storage is created with private directory permissions")
        check(try EngineDataDirectory.prepare(privateRoot).path == privateRoot.path, "A valid existing private directory remains usable")
        let unsafeRoot = base.appendingPathComponent("unsafe/Chromium", isDirectory: true)
        try files.createDirectory(at: unsafeRoot, withIntermediateDirectories: true, attributes: [.posixPermissions:0o755])
        do { _ = try EngineDataDirectory.prepare(unsafeRoot); check(false,"An existing shared storage directory is refused without mutation") }
        catch { check((try files.attributesOfItem(atPath:unsafeRoot.path)[.posixPermissions] as? NSNumber)?.intValue == 0o755,
                      "An existing shared storage directory is refused without mutation") }
        let linkedParent = base.appendingPathComponent("linked", isDirectory: true)
        try files.createDirectory(at: linkedParent, withIntermediateDirectories: false)
        let linked = linkedParent.appendingPathComponent("Chromium", isDirectory: true)
        try files.createSymbolicLink(at: linked, withDestinationURL: privateRoot)
        do { _ = try EngineDataDirectory.prepare(linked); check(false,"A symlink cannot replace the browser data directory") }
        catch { check(true,"A symlink cannot replace the browser data directory") }
        let danglingParent = base.appendingPathComponent("dangling",isDirectory:true)
        try files.createDirectory(at:danglingParent,withIntermediateDirectories:false)
        let dangling = danglingParent.appendingPathComponent("Chromium",isDirectory:true)
        let missingTarget = base.appendingPathComponent("missing",isDirectory:true)
        try files.createSymbolicLink(at:dangling,withDestinationURL:missingTarget)
        do { _ = try EngineDataDirectory.prepare(dangling); check(false,"A dangling storage symlink is refused without creating its target") }
        catch { check(!files.fileExists(atPath:missingTarget.path),"A dangling storage symlink is refused without creating its target") }

        func chmod(_ arguments: [String]) throws {
            let command = Process(); command.executableURL = URL(fileURLWithPath:"/bin/chmod"); command.arguments = arguments
            try command.run(); command.waitUntilExit()
            guard command.terminationStatus == 0 else { throw StartupFixtureError.failed }
        }
        let aclRoot = base.appendingPathComponent("acl/Chromium",isDirectory:true)
        try files.createDirectory(at:aclRoot,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        try chmod(["+a","everyone allow read,execute",aclRoot.path])
        defer { try? chmod(["-N",aclRoot.path]) }
        do { _ = try EngineDataDirectory.prepare(aclRoot); check(false,"A mode700 directory with an access-granting ACL is refused") }
        catch { check(true,"A mode700 directory with an access-granting ACL is refused") }
        let inheritedParent = base.appendingPathComponent("inherited",isDirectory:true)
        try files.createDirectory(at:inheritedParent,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        try chmod(["+a","everyone allow read,execute,directory_inherit",inheritedParent.path])
        let inheritedRoot = inheritedParent.appendingPathComponent("Chromium",isDirectory:true)
        defer { try? chmod(["-N",inheritedRoot.path]); try? chmod(["-N",inheritedParent.path]) }
        do { _ = try EngineDataDirectory.prepare(inheritedRoot); check(false,"New storage refuses inherited access-granting ACLs") }
        catch { check(true,"New storage refuses inherited access-granting ACLs") }
        let denyRoot = base.appendingPathComponent("deny/Chromium",isDirectory:true)
        try files.createDirectory(at:denyRoot,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        try chmod(["+a","everyone deny delete",denyRoot.path])
        defer { try? chmod(["-N",denyRoot.path]) }
        check(try EngineDataDirectory.prepare(denyRoot).path == denyRoot.path,"A restrictive deny-only ACL does not expose or reject private storage")

        typealias Application = EngineApplication<WindowProfiles,WindowSurface>
        let storage = UUID(uuidString:"aaaaaaaa-0000-4000-8000-000000000001")!
        let key = EngineProfileKey(storageID:storage,isPrivate:false)
        let privateKey = EngineProfileKey(storageID:storage,isPrivate:true)
        let binding = EngineWindowBinding(profileID:UUID(),key:key)
        let app = try Application(root:root), profiles = WindowProfiles(root)
        try app.setRegisteredStorage([storage])
        var surfaceCreated = false
        do { _ = try await app.createWindow(binding:binding) { surfaceCreated = true; return WindowSurface() }; check(false,"No window can be created before native readiness") }
        catch { check(!surfaceCreated && !app.engineIsAlive && !app.engineIsReady,"No window can be created before native readiness") }
        try app.begin(role:.browser)
        var poolCreations = 0
        check(try app.engineDidStart { authority in
            poolCreations += 1; profiles.authority = authority
            return try EngineProfilePool(provider:profiles,authority:authority,root:root)
        }, "The real start event creates the owned pool before granting readiness")
        check(app.engineIsReady && app.engineIsAlive && app.isStorageAvailable(key) && app.isStorageAvailable(privateKey),
              "Only registered storage is available in a running browser")
        check(try !app.engineDidStart { _ in poolCreations += 1; throw StartupFixtureError.failed } && poolCreations == 1,
              "A duplicate start cannot replace the live profile pool")
        check(!app.isStorageAvailable(EngineProfileKey(storageID:UUID(),isPrivate:false)), "Last-used or unregistered storage never becomes a fallback profile")
        do { try app.setRegisteredStorage([storage,UUID(uuidString:"00000000-0000-0000-0000-000000000000")!]); check(false,"Invalid storage registration is atomic") }
        catch { check(app.isStorageAvailable(key),"Invalid storage registration is atomic") }

        let surface = WindowSurface()
        let window = try await app.createWindow(binding:binding) { surface }
        let page = window.createBlank(profileID:binding.profileID,foreground:true)!
        let context = window.context(for:page)!
        check(app.windows.count == 1, "The engine coordinator retains its actual window session")
        check(app.requestQuit() && !app.engineIsReady && app.engineIsAlive && window.context(for:page) == nil,
              "Quit confirmation suspends new authority while the engine stays alive")
        check(app.quitCancelled() && app.engineIsReady && window.context(for:page) == context && app.windows.first === window,
              "Cancelled quit restores the same window, profile and page context")
        try app.setStorageSuspended(storage,true)
        let suspended = window.context(for:page) == nil
        try app.setStorageSuspended(storage,false)
        check(suspended && window.context(for:page) == context, "Storage operations revoke access without replacing its native session")
        var uiChanges = 0; window.onChange = { uiChanges += 1 }
        surface.confirmClose()
        check(app.windows.isEmpty && uiChanges > 0, "Native close removes coordinator ownership independently of the UI observer")
        check(app.engineIsAlive && app.engineIsReady, "Closing the final window does not quit the browser engine")

        let privateSurface = WindowSurface()
        let privateWindow = try await app.createWindow(binding:EngineWindowBinding(profileID:UUID(),key:privateKey)) { privateSurface }
        let newStorage = UUID(); try app.setRegisteredStorage([storage,newStorage]); profiles.delayed = true
        var lateSurfaceCreated = false
        let pending = Task { @MainActor in
            try await app.createWindow(binding:EngineWindowBinding(profileID:UUID(),key:EngineProfileKey(storageID:newStorage,isPrivate:false))) {
                lateSurfaceCreated = true; return WindowSurface()
            }
        }
        await wait { profiles.pending.count == 1 }
        let releases = profiles.released.count
        check(app.engineWillShutDown() && !app.engineIsAlive && !app.engineIsReady && privateWindow.phase == .stopped,
              "Terminal shutdown revokes authority before invalidating owned windows")
        do { _ = try await pending.value; check(false,"Terminal shutdown resumes pending window acquisition") }
        catch { check(!lateSurfaceCreated,"Terminal shutdown resumes pending window acquisition") }
        check(privateSurface.closeRequests == 0 && profiles.released.count == releases,
              "After loop shutdown the coordinator calls neither native close nor private release")
        profiles.pending[0].1(.success(WindowProfile(try EngineProfileDirectories(root:root).url(for:EngineProfileKey(storageID:newStorage,isPrivate:false)))))
        check(app.windows.isEmpty && !app.quitCancelled(), "Late callbacks and quit cancellation cannot revive a stopped engine")
        app.runReturned()
        check(app.phase == .stopped, "Native run return finishes terminal cleanup")
        do { try app.begin(role:.browser); check(false,"An engine lifetime cannot restart after return") }
        catch { check(true,"An engine lifetime cannot restart after return") }

        let helperApp = try Application(root:root); try helperApp.begin(role:.helper)
        var helperPoolMade = false
        check(try !helperApp.engineDidStart { _ in helperPoolMade = true; throw StartupFixtureError.failed } && !helperPoolMade && !helperApp.engineIsAlive,
              "A helper cannot construct the browser pool or grant UI ownership")
        helperApp.runReturned()
        let failed = try Application(root:root); try failed.begin(role:.browser)
        do { _ = try failed.engineDidStart { _ in throw StartupFixtureError.failed }; check(false,"Pool initialization failure grants no live authority") }
        catch { check(!failed.engineIsReady && !failed.engineIsAlive && !failed.quitCancelled(),"Pool initialization failure grants no live authority") }
        failed.runReturned()

        let foreignAuthority = WindowAuthority(); foreignAuthority.allowed = [key]
        let foreignProfiles = WindowProfiles(root)
        let foreignPool = try EngineProfilePool(provider:foreignProfiles,authority:foreignAuthority,root:root)
        let mismatched = try Application(root:root); try mismatched.begin(role:.browser)
        do { _ = try mismatched.engineDidStart { _ in foreignPool }; check(false,"A foreign authority cannot supply the application's profile pool") }
        catch { check(!mismatched.engineIsReady,"A foreign authority cannot supply the application's profile pool") }
        let foreignLease = try await foreignPool.acquire(key)
        check(foreignLease.profile != nil,"Rejecting a foreign pool does not shut down its owner's storage")
        foreignLease.close(); foreignPool.shutdown(); mismatched.runReturned()

        let interruptedStartup = try Application(root:root); try interruptedStartup.begin(role:.browser)
        var interruptedPool: EngineProfilePool<WindowProfiles>?
        do {
            _ = try interruptedStartup.engineDidStart { authority in
                let candidate = try EngineProfilePool(provider:WindowProfiles(root),authority:authority,root:root)
                interruptedPool = candidate; interruptedStartup.runReturned(); return candidate
            }
            check(false,"A terminal event during the pool factory cannot install or accept its candidate")
        } catch {
            check(interruptedStartup.phase == .stopped && interruptedPool?.hasOwner(interruptedStartup,root:root) == false,
                  "A terminal event during the pool factory cannot install or accept its candidate")
        }
        interruptedPool?.shutdown()
        let throwingStartup = try Application(root:root); try throwingStartup.begin(role:.browser)
        do { _ = try throwingStartup.engineDidStart { _ in throwingStartup.runReturned(); throw StartupFixtureError.failed } }
        catch {}
        check(throwingStartup.phase == .stopped,"A throwing factory cannot overwrite a terminal stopped state")

        let interruptedWindowApp = try Application(root:root), interruptedProfiles = WindowProfiles(root)
        try interruptedWindowApp.setRegisteredStorage([storage]); try interruptedWindowApp.begin(role:.browser)
        _ = try interruptedWindowApp.engineDidStart { authority in
            interruptedProfiles.authority = authority
            return try EngineProfilePool(provider:interruptedProfiles,authority:authority,root:root)
        }
        let interruptedSurface = WindowSurface()
        do {
            _ = try await interruptedWindowApp.createWindow(binding:EngineWindowBinding(profileID:UUID(),key:privateKey)) {
                _ = interruptedWindowApp.requestQuit(); return interruptedSurface
            }
            check(false,"Interrupted creation retains an owner and close handler until actual native closure")
        } catch {
            check(interruptedWindowApp.windows.count == 1 && interruptedSurface.eventHandler != nil && interruptedProfiles.released.isEmpty,
                  "Interrupted creation retains an owner and close handler until actual native closure")
        }
        interruptedSurface.eventHandler?(.closeCancelled)
        _ = interruptedWindowApp.quitCancelled()
        check(interruptedWindowApp.windows.first?.phase == .open && interruptedProfiles.released.isEmpty,
              "A cancelled close after interrupted creation preserves the private window's lease")
        interruptedSurface.confirmClose()
        check(interruptedWindowApp.windows.isEmpty && interruptedProfiles.released.count == 1,
              "Confirmed close finally retires an interrupted creation's private ownership")
        interruptedWindowApp.runReturned()

        let cancelledApp = try Application(root:root), cancelledProfiles = WindowProfiles(root)
        try cancelledApp.setRegisteredStorage([storage]); try cancelledApp.begin(role:.browser)
        _ = try cancelledApp.engineDidStart { authority in
            cancelledProfiles.authority = authority
            return try EngineProfilePool(provider:cancelledProfiles,authority:authority,root:root)
        }
        let cancelledSurface = WindowSurface(); cancelledSurface.cancelsCloseSynchronously = true
        let cancelledCreation = Task { @MainActor in
            try await cancelledApp.createWindow(binding:EngineWindowBinding(profileID:UUID(),key:privateKey)) {
                withUnsafeCurrentTask { $0?.cancel() }; return cancelledSurface
            }
        }
        do { _ = try await cancelledCreation.value; check(false,"Cancellation after surface creation retains private ownership until close") }
        catch { check(cancelledApp.windows.count == 1 && cancelledProfiles.released.isEmpty,
                      "Cancellation after surface creation retains private ownership until close") }
        check(cancelledSurface.closeRequests == 1 && cancelledApp.windows.first?.phase == .open,
              "A failed creation respects synchronous close cancellation without requesting close twice")
        cancelledSurface.confirmClose()
        check(cancelledApp.windows.isEmpty && cancelledProfiles.released.count == 1,
              "A cancelled creation releases its owner only on confirmed close")
        cancelledApp.runReturned()
        let startupApp = try Application(root:root), startupProfiles = WindowProfiles(root)
        var startupFactoryCalls = 0
        func startupSurface() -> WindowSurface { startupFactoryCalls += 1; return WindowSurface() }
        do { _ = try startupApp.createStartupWindow(isPrivate:false,makeSurface:startupSurface); check(false,"Startup UI waits for actual engine readiness") }
        catch { check(startupFactoryCalls == 0,"Startup UI waits for actual engine readiness") }
        try startupApp.begin(role:.browser)
        _ = try startupApp.engineDidStart { authority in
            startupProfiles.authority = authority
            return try EngineProfilePool(provider:startupProfiles,authority:authority,root:root)
        }
        let startup = try startupApp.createStartupWindow(isPrivate:false,makeSurface:startupSurface)
        let startupOwner = startup.pageBackendOwnerID
        check(startupApp.windows.first === startup && startup.phase == .open && !startup.isPrivate,
              "Startup UI receives an owned normal window before profile metadata")
        check(startupProfiles.regular.isEmpty && startupProfiles.privates.isEmpty && startupProfiles.pending.isEmpty && startup.activePage == nil,
              "Empty startup touches no normal or private profile and creates no page")
        do { try await startup.bind(binding); check(false,"Startup cannot bind guessed or unregistered profile storage") }
        catch { check(startupProfiles.regular.isEmpty,"Startup cannot bind guessed or unregistered profile storage") }
        try startupApp.setRegisteredStorage([storage])
        do { try await startup.bind(EngineWindowBinding(profileID:UUID(),key:privateKey)); check(false,"Startup privacy remains immutable when metadata arrives") }
        catch { check(startupProfiles.privates.isEmpty,"Startup privacy remains immutable when metadata arrives") }
        try await startup.bind(binding)
        let startupPage = startup.createBlank(profileID:binding.profileID,foreground:true)!
        check(startup.pageBackendOwnerID == startupOwner && startup.context(for:startupPage)?.profileID == binding.profileID && startupApp.windows.first === startup,
              "Exact later binding opens a page in the same startup window and owner")
        check(startupApp.requestQuit() && startupApp.windows.first === startup,"Pending quit retains startup-window ownership")
        let factoriesBeforeQuit = startupFactoryCalls
        do { _ = try startupApp.createStartupWindow(isPrivate:false,makeSurface:startupSurface); check(false,"Pending quit blocks new startup windows") }
        catch { check(startupFactoryCalls == factoriesBeforeQuit,"Pending quit blocks new startup windows") }
        check(startupApp.quitCancelled() && startup.context(for:startupPage)?.ownerID == startupOwner,
              "Cancelled quit restores the startup window's same page authority")
        EngineNativeEvents.perform {
            do { _ = try startupApp.createStartupWindow(isPrivate:false,makeSurface:startupSurface); check(false,"Startup creation cannot mutate native windows inside engine delivery") }
            catch { check(startupFactoryCalls == factoriesBeforeQuit,"Startup creation cannot mutate native windows inside engine delivery") }
        }
        let privateStartup = try startupApp.createStartupWindow(isPrivate:true,makeSurface:startupSurface)
        let privateStartupOwner = privateStartup.pageBackendOwnerID
        check(privateStartup.isPrivate && startupProfiles.privates.isEmpty,
              "Private startup creates no regular fallback or private profile")
        do { try await privateStartup.bind(binding); check(false,"A private startup window refuses normal profile bindings") }
        catch { check(startupProfiles.privates.isEmpty,"A private startup window refuses normal profile bindings") }
        try await privateStartup.bind(EngineWindowBinding(profileID:binding.profileID,key:privateKey))
        let privateStartupPage = privateStartup.createBlank(profileID:binding.profileID,foreground:true)!
        check(privateStartup.pageBackendOwnerID == privateStartupOwner && privateStartup.context(for:privateStartupPage)?.isPrivate == true,
              "Private startup binds only the explicitly supplied registered private parent")
        privateStartup.surface.cancelsCloseSynchronously = true
        check(privateStartup.requestClose() && privateStartup.phase == .open && startupApp.windows.contains(where:{$0 === privateStartup}) && startupProfiles.released.isEmpty,
              "Cancelled startup-window close retains the same owner and private lease")
        privateStartup.surface.confirmClose()
        check(!startupApp.windows.contains(where:{$0 === privateStartup}) && startupProfiles.released.count == 1,
              "Confirmed startup-window close finally releases private ownership")
        let emptyClosing = try startupApp.createStartupWindow(isPrivate:false,makeSurface:startupSurface)
        check(emptyClosing.closeCurrentOrWindow() && emptyClosing.phase == .closing && startupApp.windows.contains(where:{$0 === emptyClosing}),
              "Closing an empty startup window requests native close and retains ownership")
        emptyClosing.surface.confirmClose()
        do { try await emptyClosing.bind(binding); check(false,"Late metadata cannot revive a closed startup window") }
        catch { check(emptyClosing.phase == .closed,"Late metadata cannot revive a closed startup window") }
        startup.surface.confirmClose()
        check(startupApp.windows.isEmpty && startupApp.engineIsReady,"Last startup-window close leaves the browser engine running")
        let interruptedStartupSurface = WindowSurface()
        do {
            _ = try startupApp.createStartupWindow(isPrivate:false) {
                _ = startupApp.requestQuit(); return interruptedStartupSurface
            }
            check(false,"Reentrant quit during startup construction cannot return an unowned window")
        } catch {
            check(startupApp.windows.count == 1 && interruptedStartupSurface.eventHandler != nil && interruptedStartupSurface.closeRequests == 1,
                  "Reentrant quit during startup construction cannot return an unowned window")
        }
        interruptedStartupSurface.eventHandler?(.closeCancelled)
        _ = startupApp.quitCancelled()
        check(startupApp.windows.first?.phase == .open,"Interrupted startup close cancellation preserves its owned native session")
        interruptedStartupSurface.confirmClose()
        let lateStorage = UUID()
        let delayedBinding = EngineWindowBinding(profileID:UUID(),key:EngineProfileKey(storageID:lateStorage,isPrivate:false))
        try startupApp.setRegisteredStorage([storage,lateStorage]); startupProfiles.delayed = true
        let waitingStartup = try startupApp.createStartupWindow(isPrivate:false,makeSurface:startupSurface)
        let pendingMetadata = Task { @MainActor in try await waitingStartup.bind(delayedBinding) }
        await wait { startupProfiles.pending.count == 1 }
        check(waitingStartup.requestClose(),"Closing startup UI cancels its delayed metadata bind")
        do { try await pendingMetadata.value; check(false,"Pending startup binding returns without waiting for a late native profile") }
        catch { check(waitingStartup.phase == .closing,"Pending startup binding returns without waiting for a late native profile") }
        waitingStartup.surface.confirmClose()
        let lateProfile = WindowProfile(try EngineProfileDirectories(root:root).url(for:delayedBinding.key))
        startupProfiles.pending[0].1(.success(lateProfile))
        await Task.yield()
        check(waitingStartup.phase == .closed && waitingStartup.activePage == nil && waitingStartup.surface.nativePages.isEmpty && startupApp.windows.isEmpty,
              "Late native profile delivery cannot revive closed startup UI or create a page")
        startupProfiles.delayed = false
        let cancelledStartupSurface = WindowSurface()
        let cancelledStartup = Task { @MainActor in
            try startupApp.createStartupWindow(isPrivate:false) {
                withUnsafeCurrentTask { $0?.cancel() }; return cancelledStartupSurface
            }
        }
        do { _ = try await cancelledStartup.value; check(false,"Cancellation during startup construction retains its physical close owner") }
        catch { check(startupApp.windows.count == 1 && cancelledStartupSurface.closeRequests == 1 && cancelledStartupSurface.eventHandler != nil,
                      "Cancellation during startup construction retains its physical close owner") }
        cancelledStartupSurface.confirmClose()
        check(startupApp.windows.isEmpty,"Confirmed close cleans up cancelled startup construction")
        let foreignStartupSurface = WindowSurface(); foreignStartupSurface.eventHandler = { _ in }
        do { _ = try startupApp.createStartupWindow(isPrivate:false) { foreignStartupSurface }; check(false,"Startup creation cannot adopt another owner's native surface") }
        catch { check(startupApp.windows.isEmpty && foreignStartupSurface.closeRequests == 0 && foreignStartupSurface.eventHandler != nil,
                      "Startup creation cannot adopt another owner's native surface") }
        _ = startupApp.engineWillShutDown()
        let beforeStoppedFactory = startupFactoryCalls
        do { _ = try startupApp.createStartupWindow(isPrivate:false,makeSurface:startupSurface); check(false,"Stopped engine refuses startup creation without touching native windows") }
        catch { check(startupFactoryCalls == beforeStoppedFactory && startupApp.windows.isEmpty,"Stopped engine refuses startup creation without touching native windows") }
        startupApp.runReturned()
        let helperStartup = try Application(root:root); try helperStartup.begin(role:.helper)
        do { _ = try helperStartup.createStartupWindow(isPrivate:false,makeSurface:startupSurface); check(false,"Helpers never create startup UI") }
        catch { check(startupFactoryCalls == beforeStoppedFactory,"Helpers never create startup UI") }
        helperStartup.runReturned()
        let stoppingStartupApp = try Application(root:root), stoppingStartupProfiles = WindowProfiles(root)
        try stoppingStartupApp.begin(role:.browser)
        _ = try stoppingStartupApp.engineDidStart { authority in
            stoppingStartupProfiles.authority = authority
            return try EngineProfilePool(provider:stoppingStartupProfiles,authority:authority,root:root)
        }
        let stoppingStartupSurface = WindowSurface()
        do {
            _ = try stoppingStartupApp.createStartupWindow(isPrivate:false) {
                _ = stoppingStartupApp.engineWillShutDown(); return stoppingStartupSurface
            }
            check(false,"Engine shutdown during startup construction revokes ownership without native close")
        } catch {
            check(stoppingStartupApp.windows.isEmpty && stoppingStartupSurface.eventHandler == nil && stoppingStartupSurface.closeRequests == 0,
                  "Engine shutdown during startup construction revokes ownership without native close")
        }
        stoppingStartupApp.runReturned()
        let registeringStartupApp = try Application(root:root), registeringProfiles = WindowProfiles(root)
        try registeringStartupApp.begin(role:.browser)
        _ = try registeringStartupApp.engineDidStart { authority in
            registeringProfiles.authority = authority
            return try EngineProfilePool(provider:registeringProfiles,authority:authority,root:root)
        }
        var registeredDuringStartup = false
        let registrationObserver = registeringStartupApp.observe {
            guard !registeredDuringStartup, !registeringStartupApp.windows.isEmpty else { return }
            registeredDuringStartup = true
            try? registeringStartupApp.setRegisteredStorage([storage])
        }
        let registeringSurface = WindowSurface()
        let registeredWindow = try? registeringStartupApp.createStartupWindow(isPrivate:false) { registeringSurface }
        check(registeredDuringStartup && registeredWindow?.phase == .open && registeringSurface.closeRequests == 0 && registeringStartupApp.windows.count == 1,
              "Metadata registration during startup tracking preserves the healthy native window")
        check(registeringProfiles.regular.isEmpty && registeringProfiles.privates.isEmpty,
              "Metadata registration alone never loads a startup profile")
        registeringStartupApp.removeObserver(registrationObserver)
        registeringSurface.confirmClose()
        let unavailableStartupSurface = WindowSurface(); unavailableStartupSurface.isAvailable = false
        do {
            _ = try registeringStartupApp.createStartupWindow(isPrivate:false) { unavailableStartupSurface }
            check(false,"An unavailable startup surface cannot be returned to UI")
        } catch { check(true,"An unavailable startup surface cannot be returned to UI") }
        check(registeringStartupApp.engineIsReady && registeringStartupApp.windows.count == 1 && unavailableStartupSurface.eventHandler != nil && unavailableStartupSurface.closeRequests == 0,
              "An unavailable nonclosed startup surface retains its physical close owner")
        if let unavailable = registeringStartupApp.windows.first {
            do { try await unavailable.bind(binding); check(false,"Failed startup UI cannot attach late metadata") }
            catch { check(unavailable.phase == .closing,"Failed startup UI cannot attach late metadata") }
        } else { check(false,"Failed startup UI cannot attach late metadata") }
        unavailableStartupSurface.isAvailable = true; unavailableStartupSurface.confirmClose()
        check(registeringStartupApp.windows.isEmpty && unavailableStartupSurface.eventHandler == nil,
              "Confirmed native closure cleans up a previously unavailable startup surface")
        registeringStartupApp.runReturned()
        print("\(checks) startup checks, \(failures) failures")
        exit(failures == 0 ? 0 : 1)
    }
}
