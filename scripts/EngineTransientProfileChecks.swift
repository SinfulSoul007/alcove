import Foundation
import BrowserCore

@main struct EngineTransientProfileChecks {
    @MainActor static func main() async throws {
        setbuf(stdout, nil)
        var count = 0, failures = 0
        func check(_ value: Bool, _ name: String) { count += 1; if !value { failures += 1 }; print("\(value ? "PASS" : "FAIL"): \(name)") }
        let files = FileManager.default
        let base = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("Alcove.TransientProfiles." + UUID().uuidString)
        try files.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: base) }
        let zero = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!
        for root in [URL(fileURLWithPath: "/"), URL(string: "file://other-host/tmp/not-local")!, URL(fileURLWithPath: "relative", relativeTo: base)] {
            do { _ = try EngineTransientProfileDirectories(root: root); check(false, "Transient parents refuse noncanonical or unsafe roots") }
            catch { check(true, "Transient parents refuse noncanonical or unsafe roots") }
        }
        do {
            let root = base.appendingPathComponent("fresh/Chromium"), excluded = UUID(), existing = UUID(), fresh = UUID()
            let directory = try EngineProfileDirectories(root: root)
            _ = try EngineDataDirectory.prepare(root)
            let existingPath = try directory.url(for: EngineProfileKey(storageID: existing, isPrivate: false))
            try files.createDirectory(at: existingPath, withIntermediateDirectories: false)
            let marker = existingPath.appendingPathComponent("keep.txt"), bytes = Data("Existing account data".utf8)
            try bytes.write(to: marker)
            let allocator = try EngineTransientProfileDirectories(root: root)
            var ids = [zero, excluded, existing, fresh], calls = 0
            let id = try allocator.claim(excluding: [excluded], makeID: { calls += 1; return ids.removeFirst() })
            check(id == fresh && calls == 4, "Transient allocation skips zero, metadata IDs and existing directories before a fresh claim")
            check(try Data(contentsOf: marker) == bytes && !allocator.contains(existing), "An existing profile directory is never adopted or changed")
            let path = try directory.url(for: EngineProfileKey(storageID: id, isPrivate: false))
            let attributes = try files.attributesOfItem(atPath: path.path)
            check((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o700 && allocator.contains(id), "Fresh private parents have private permissions and explicit ownership")
            try allocator.validate(id); check(true, "An unchanged claimed parent validates without native engine access")
            do { try allocator.validate(existing); check(false, "Transient validation refuses an unowned profile identifier") }
            catch { check(true, "Transient validation refuses an unowned profile identifier") }
            calls = 0
            do { _ = try allocator.claim(excluding: [excluded], makeID: { calls += 1; return excluded }); check(false, "Transient allocation has a bounded collision budget") }
            catch { check(calls == 64, "Transient allocation has a bounded collision budget") }
            try files.moveItem(at: path, to: root.appendingPathComponent("original-parent"))
            try files.createDirectory(at: path, withIntermediateDirectories: false)
            do { try allocator.validate(id); check(false, "A replaced private-parent directory loses its reservation authority") }
            catch { check(true, "A replaced private-parent directory loses its reservation authority") }
        }
        do {
            let root = base.appendingPathComponent("symlink-child/Chromium"), allocator = try EngineTransientProfileDirectories(root: root)
            check(!files.fileExists(atPath: root.path), "Transient allocator construction does not create browser storage")
            let id = try allocator.claim(excluding: [])
            let path = try EngineProfileDirectories(root: root).url(for: EngineProfileKey(storageID: id, isPrivate: false))
            try files.moveItem(at: path, to: root.appendingPathComponent("retained-child"))
            try files.createSymbolicLink(at: path, withDestinationURL: base)
            do { try allocator.validate(id); check(false, "A symlink cannot replace an owned private parent") }
            catch { check(true, "A symlink cannot replace an owned private parent") }
        }
        do {
            let root = base.appendingPathComponent("moved-root/Chromium"), allocator = try EngineTransientProfileDirectories(root: root)
            let id = try allocator.claim(excluding: [])
            try files.moveItem(at: root, to: base.appendingPathComponent("original-root"))
            try files.createDirectory(at: root, withIntermediateDirectories: false)
            do { try allocator.validate(id); check(false, "A replaced engine root invalidates existing transient parents") }
            catch { check(true, "A replaced engine root invalidates existing transient parents") }
            do { _ = try allocator.claim(excluding: []); check(false, "An allocator cannot silently switch to a replacement engine root") }
            catch { check(true, "An allocator cannot silently switch to a replacement engine root") }
        }
        do {
            let root = base.appendingPathComponent("root-link/Chromium")
            try files.createDirectory(at: root.deletingLastPathComponent(), withIntermediateDirectories: true)
            try files.createSymbolicLink(at: root, withDestinationURL: base)
            let allocator = try EngineTransientProfileDirectories(root: root)
            do { _ = try allocator.claim(excluding: []); check(false, "A transient allocator refuses a symlink engine root") }
            catch { check(true, "A transient allocator refuses a symlink engine root") }
        }
        let root = base.appendingPathComponent("application"), storage = UUID()
        typealias Application = EngineApplication<WindowProfiles, WindowSurface>
        let app = try Application(root: root), provider = WindowProfiles(root); provider.authority = app
        try app.begin(role: .browser); try app.setRegisteredStorage([storage])
        try app.engineDidStart { try EngineProfilePool(provider: provider, authority: $0, root: root) }
        let regular = try app.createStartupWindow(isPrivate: false, makeSurface: WindowSurface.init)
        try await regular.bind(EngineWindowBinding(profileID: UUID(), key: EngineProfileKey(storageID: storage, isPrivate: false)))
        do { _ = try app.evictStorage(storage); check(false, "Application eviction refuses a live regular profile lease") }
        catch { check(true, "Application eviction refuses a live regular profile lease") }
        regular.surface.confirmClose()
        check(try app.evictStorage(storage) != nil, "Confirmed last regular closure allows cache eviction without claiming data erasure")
        let privateWindow = try app.createStartupWindow(isPrivate: true, makeSurface: WindowSurface.init)
        try await privateWindow.bind(EngineWindowBinding(profileID: UUID(), key: EngineProfileKey(storageID: storage, isPrivate: true)))
        do { _ = try app.evictStorage(storage); check(false, "Application eviction refuses a live private profile lease") }
        catch { check(true, "Application eviction refuses a live private profile lease") }
        provider.preservesPrivateProfile = true; privateWindow.surface.confirmClose()
        let releases = provider.released.count
        EngineNativeEvents.perform {
            do { _ = try app.evictStorage(storage); check(false, "Eviction inside native delivery performs no release or cache mutation") }
            catch { check(provider.released.count == releases, "Eviction inside native delivery performs no release or cache mutation") }
        }
        do { _ = try app.evictStorage(storage); check(false, "A live retired private context prevents parent reuse") }
        catch { check(true, "A live retired private context prevents parent reuse") }
        provider.onRelease = { _ = app.requestQuit() }
        do { _ = try app.evictStorage(storage); check(false, "A reentrant engine quit revokes an in-progress storage eviction") }
        catch { check(!app.engineIsReady, "A reentrant engine quit revokes an in-progress storage eviction") }
        provider.onRelease = nil; provider.preservesPrivateProfile = false; _ = app.quitCancelled()
        check(try app.evictStorage(storage) != nil, "Actual private destruction permits parent reuse after quit cancellation")
        provider.delayed = true
        let pendingWindow = try app.createStartupWindow(isPrivate: false, makeSurface: WindowSurface.init)
        let pending = Task { try await pendingWindow.bind(EngineWindowBinding(profileID: UUID(), key: EngineProfileKey(storageID: storage, isPrivate: false))) }
        for _ in 0..<300 { if !provider.pending.isEmpty { break }; try await Task.sleep(for: .milliseconds(5)) }
        check(provider.pending.count == 1, "Pending-eviction fixture reaches the production profile loader")
        do { _ = try app.evictStorage(storage); check(false, "A pending acquisition prevents parent reuse") }
        catch { check(true, "A pending acquisition prevents parent reuse") }
        pendingWindow.surface.confirmClose()
        if let request = provider.pending.first {
            request.1(.success(WindowProfile(root.appendingPathComponent(request.0))))
        }
        _ = try? await pending.value
        _ = app.engineWillShutDown()
        let reads = provider.regular.values.reduce(0) { $0 + $1.engineProfileReadCount } + provider.privates.values.reduce(0) { $0 + $1.engineProfileReadCount }
        do { _ = try app.evictStorage(storage); check(false, "Stopped application eviction performs no native-profile query") }
        catch {
            let after = provider.regular.values.reduce(0) { $0 + $1.engineProfileReadCount } + provider.privates.values.reduce(0) { $0 + $1.engineProfileReadCount }
            check(after == reads, "Stopped application eviction performs no native-profile query")
        }
        let lateRoot = base.appendingPathComponent("late/Chromium"), lateID = UUID()
        let lateApp = try Application(root: lateRoot), lateProvider = WindowProfiles(lateRoot)
        lateProvider.authority = lateApp; lateProvider.delayedPrivate = true
        try lateApp.begin(role: .browser); try lateApp.setRegisteredStorage([lateID])
        try lateApp.engineDidStart { try EngineProfilePool(provider: lateProvider, authority: $0, root: lateRoot) }
        let lateWindow = try lateApp.createStartupWindow(isPrivate: true, makeSurface: WindowSurface.init)
        let lateBind = Task { try await lateWindow.bind(EngineWindowBinding(profileID: UUID(), key: EngineProfileKey(storageID: lateID, isPrivate: true))) }
        for _ in 0..<300 { if !lateProvider.pendingPrivate.isEmpty { break }; try await Task.sleep(for: .milliseconds(5)) }
        check(lateProvider.pendingPrivate.count == 1, "Late-private fixture dispatches the actual private provider before cancellation")
        lateWindow.surface.confirmClose(); _ = try? await lateBind.value
        do { _ = try lateApp.evictStorage(lateID); check(false, "Cancelling the last waiter cannot make an outstanding native private request reusable") }
        catch { check(true, "Cancelling the last waiter cannot make an outstanding native private request reusable") }
        if let request = lateProvider.pendingPrivate.first {
            let privateProfile = WindowProfile(request.0.engineProfileState.storageURL, privateMode: true)
            lateProvider.preservesPrivateProfile = true; request.1(.success(privateProfile))
            do { _ = try lateApp.evictStorage(lateID); check(false, "A cancelled request's late private result remains reserved until actual destruction") }
            catch { check(true, "A cancelled request's late private result remains reserved until actual destruction") }
            privateProfile.engineProfileState.isDestroyed = true
            do { _ = try lateApp.evictStorage(lateID); check(true, "Late private destruction finally permits parent reuse") }
            catch { check(false, "Late private destruction finally permits parent reuse") }
        }
        let regularID = UUID(); try lateApp.setRegisteredStorage([lateID, regularID]); lateProvider.delayed = true
        let lateRegularWindow = try lateApp.createStartupWindow(isPrivate: false, makeSurface: WindowSurface.init)
        let lateRegular = Task { try await lateRegularWindow.bind(EngineWindowBinding(profileID: UUID(), key: EngineProfileKey(storageID: regularID, isPrivate: false))) }
        for _ in 0..<300 { if !lateProvider.pending.isEmpty { break }; try await Task.sleep(for: .milliseconds(5)) }
        lateRegularWindow.surface.confirmClose(); _ = try? await lateRegular.value
        do { _ = try lateApp.evictStorage(regularID); check(false, "A cancelled regular provider request also blocks parent reuse until its callback") }
        catch { check(true, "A cancelled regular provider request also blocks parent reuse until its callback") }
        if let request = lateProvider.pending.first { request.1(.success(WindowProfile(lateRoot.appendingPathComponent(request.0)))) }
        do { _ = try lateApp.evictStorage(regularID); check(true, "The last cancelled regular callback releases its reservation") }
        catch { check(false, "The last cancelled regular callback releases its reservation") }
        lateApp.runReturned()
        print("\(count) transient-profile checks, \(failures) failures")
        exit(failures == 0 ? 0 : 1)
    }
}
