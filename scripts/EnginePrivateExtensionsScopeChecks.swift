import Foundation
import BrowserCore

@main struct EnginePrivateExtensionsScopeChecks {
    @MainActor static func main() async throws {
        typealias Application = EngineApplication<WindowProfiles, WindowSurface>
        var checks = 0, failures = 0
        func check(_ result: Bool, _ name: String) {
            checks += 1
            if !result { failures += 1 }
            print((result ? "PASS: " : "FAIL: ") + name)
        }

        let files = FileManager.default
        let base = files.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("alcove-private-extensions-" + UUID().uuidString)
        defer { try? files.removeItem(at: base) }
        let root = base.appendingPathComponent("Chromium")
        let directories = try EngineTransientProfileDirectories(root: root)
        let groups = EnginePrivateParentOwnership()
        let storage = try directories.claim(excluding: [])
        groups.registerFresh(storage)
        let logicalID = UUID(), normalStorage = UUID()
        let key = EngineProfileKey(storageID: storage, isPrivate: true)
        let binding = EngineWindowBinding(profileID: logicalID, key: key)
        let app = try Application(root: root), provider = WindowProfiles(root)
        provider.authority = app
        try app.setRegisteredStorage([storage, normalStorage])
        try app.begin(role: .browser)
        _ = try app.engineDidStart { try EngineProfilePool(provider: provider, authority: $0, root: root) }
        defer { app.runReturned() }
        let window = try await app.createWindow(binding: binding, makeSurface: WindowSurface.init)
        let normal = try await app.createWindow(
            binding: EngineWindowBinding(profileID: logicalID, key: EngineProfileKey(storageID: normalStorage, isPrivate: false)),
            makeSurface: WindowSurface.init)
        let directory = root.appendingPathComponent("Alcove-" + storage.uuidString.lowercased())
        let profile = provider.privates[directory.path]!, parent = provider.regular[directory.lastPathComponent]!
        func mint() -> EnginePrivateExtensionsNamespace? {
            directories.privateExtensionsNamespace(storage, validating: { groups.activeStorage.contains(storage) })
        }
        guard let namespace = mint(), let scope = window.privateExtensionsScope(profileID: logicalID, namespace: namespace) else {
            check(false, "A fresh namespace grants a scope for its exact held private binding")
            exit(1)
        }
        check(scope.profile === profile && scope.parent === parent && scope.parentScope.profile === parent &&
              scope.storageID == storage && scope.namespace === namespace && scope.directory == directory.path &&
              scope.parentScope.directory == directory.path && scope.isCurrent() && scope.parentScope.isCurrent(),
              "The scope pairs the held OTR object with the exact loaded regular parent and claimed path")
        check(window.privateExtensionsScope(profileID: UUID(), namespace: namespace) == nil,
              "A missing logical binding never loads or guesses an extension parent")
        check(normal.privateExtensionsScope(profileID: logicalID, namespace: namespace) == nil &&
              normal.extensionManagementScope(profileID: logicalID) != nil &&
              window.extensionManagementScope(profileID: logicalID) == nil,
              "The normal manager and private extension capabilities stay distinct")
        check(directories.privateExtensionsNamespace(normalStorage, validating: { true }) == nil,
              "An unclaimed normal storage ID cannot acquire private extension authority")
        let foreignStorage = try directories.claim(excluding: [])
        let foreign = directories.privateExtensionsNamespace(foreignStorage, validating: { true })!
        check(window.privateExtensionsScope(profileID: logicalID, namespace: foreign) == nil,
              "A claim for a different transient ID cannot authorize this OTR lease")
        let foreignDirectories = try EngineTransientProfileDirectories(root: base.appendingPathComponent("foreign/Chromium"))
        _ = try foreignDirectories.claim(excluding: [], makeID: { storage })
        let foreignPath = foreignDirectories.privateExtensionsNamespace(storage, validating: { true })!
        check(window.privateExtensionsScope(profileID: logicalID, namespace: foreignPath) == nil,
              "The same storage UUID from a different engine root cannot authorize this private group")
        let downloads = directories.privateDownloadsNamespace(storage, validating: { true })!
        check(window.downloadsScope(profileID: logicalID, privateNamespace: downloads)?.parent === parent,
              "The existing private downloads capability resolves the same group independently")

        let reads = profile.engineProfileReadCount + parent.engineProfileReadCount
        EngineNativeEvents.perform {
            check(scope.isOwnerCurrent() && namespace.isOwnerCurrent(), "Delivery can check cached private extension owner authority")
            check(!scope.isCurrent() && !scope.parentScope.isCurrent() && !namespace.isCurrent() &&
                  mint() == nil && window.privateExtensionsScope(profileID: logicalID, namespace: namespace) == nil &&
                  profile.engineProfileReadCount + parent.engineProfileReadCount == reads,
                  "Delivery cannot mint extension scopes or query either engine profile")
        }
        check(scope.isCurrent(), "A callback-time command denial leaves live owner authority intact")

        let unrelatedStorage = try directories.claim(excluding: [])
        try app.setRegisteredStorage([storage, normalStorage, unrelatedStorage])
        try app.setStorageSuspended(unrelatedStorage, true)
        try app.setStorageSuspended(unrelatedStorage, false)
        check(EngineNativeEvents.perform { scope.isOwnerCurrent() } && scope.parentScope.isCurrent(),
              "Publishing and suspending another private group's storage preserves this issued scope")
        let unrelatedReentry = window.privateExtensionsScope(profileID: logicalID, namespace: mint()!)!
        parent.onEngineProfileRead = {
            parent.onEngineProfileRead = nil
            try! app.setRegisteredStorage([storage, normalStorage])
        }
        check(unrelatedReentry.parentScope.isCurrent(), "Reentrant retirement of unrelated storage preserves the held private group's scope")

        let registered = window.privateExtensionsScope(profileID: logicalID, namespace: mint()!)!
        try app.setRegisteredStorage([normalStorage])
        try app.setRegisteredStorage([normalStorage, storage])
        check(!registered.isOwnerCurrent() && !registered.isCurrent(),
              "Removing and restoring the held storage invalidates an earlier scope even without an intermediate check")

        let suspended = window.privateExtensionsScope(profileID: logicalID, namespace: mint()!)!
        try app.setStorageSuspended(storage, true)
        try app.setStorageSuspended(storage, false)
        check(!suspended.isOwnerCurrent() && !suspended.isCurrent(),
              "Suspending and restoring the held storage invalidates an earlier scope even without an intermediate check")

        window.surface.cancelsCloseSynchronously = true
        _ = window.requestClose()
        check(window.phase == .open && !scope.isOwnerCurrent() && !scope.parentScope.isCurrent(),
              "A close request followed by cancellation cannot revive a previously issued scope")
        let reopened = window.privateExtensionsScope(profileID: logicalID, namespace: mint()!)!
        _ = app.requestQuit(); _ = app.quitCancelled()
        check(!reopened.isOwnerCurrent() && !reopened.isCurrent(),
              "Engine quit and cancellation cannot revive an earlier extension scope")

        let reentrant = window.privateExtensionsScope(profileID: logicalID, namespace: mint()!)!
        parent.onEngineProfileRead = {
            parent.onEngineProfileRead = nil
            _ = app.requestQuit(); _ = app.quitCancelled()
        }
        check(!reentrant.parentScope.isCurrent() && !reentrant.isOwnerCurrent(),
              "A reentrant authority change during the SDK profile read invalidates the result")

        let moved = root.appendingPathComponent("original-private-parent")
        let reentrantDirectory = window.privateExtensionsScope(profileID: logicalID, namespace: mint()!)!
        parent.onEngineProfileRead = {
            parent.onEngineProfileRead = nil
            try! files.moveItem(at: directory, to: moved)
            try! files.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        }
        check(!reentrantDirectory.parentScope.isCurrent() && !reentrantDirectory.isOwnerCurrent(),
              "Replacing the owned directory during the final parent getter invalidates this native dispatch")
        try files.removeItem(at: directory)
        try files.moveItem(at: moved, to: directory)

        let replaced = window.privateExtensionsScope(profileID: logicalID, namespace: mint()!)!
        try files.moveItem(at: directory, to: moved)
        try files.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        EngineNativeEvents.perform {
            check(replaced.isOwnerCurrent(), "A callback uses cached directory ownership without inspecting the filesystem")
        }
        check(!replaced.isCurrent() && !replaced.isOwnerCurrent() && mint() == nil,
              "A same-path directory replacement revokes the capability after a fresh directory check")
        try files.removeItem(at: directory)
        try files.moveItem(at: moved, to: directory)
        check(!replaced.parentScope.isCurrent() && !replaced.namespace.isCurrent(),
              "Restoring a directory cannot revive previously revoked extension authority")

        let previousPrivate = window.privateExtensionsScope(profileID: logicalID, namespace: mint()!)!
        profile.engineProfileState.isDestroyed = true
        let replacementWindow = try await app.createWindow(binding: binding, makeSurface: WindowSurface.init)
        let held = replacementWindow.privateExtensionsScope(profileID: logicalID, namespace: mint()!)!
        check(!previousPrivate.isOwnerCurrent() && !previousPrivate.isCurrent() && held.profile !== profile,
              "A newly loaded OTR object at the same path does not revive the previous lease's scope")
        let path = parent.engineProfileState.storageURL
        parent.engineProfileState.isDestroyed = true
        let replacement = WindowProfile(path)
        provider.regular[directory.lastPathComponent] = replacement
        _ = try await app.createWindow(
            binding: EngineWindowBinding(profileID: UUID(), key: EngineProfileKey(storageID: storage, isPrivate: false)),
            makeSurface: WindowSurface.init)
        check(!held.isOwnerCurrent() && !held.parentScope.isCurrent(),
              "A replacement loaded parent cannot take over an issued scope at the same path")

        window.surface.confirmClose(); replacementWindow.surface.confirmClose()
        groups.retireClaimant(storage)
        check(!held.isOwnerCurrent() && mint() == nil &&
              window.privateExtensionsScope(profileID: logicalID, namespace: namespace) == nil,
              "Confirmed closure and transient-group retirement prevent further private extension work")
        check(groups.retainCaptured(storage, ownerID: UUID()) && !held.isOwnerCurrent(),
              "A borrowed group returning to active cannot revive its closed original owner")

        print("\(checks) private extension scope checks, \(failures) failures")
        exit(failures == 0 ? 0 : 1)
    }
}
