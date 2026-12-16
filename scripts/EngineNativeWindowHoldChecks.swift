import Foundation
import BrowserCore

@main struct EngineNativeWindowHoldChecks {
    @MainActor static func main() async throws {
        typealias Application = EngineApplication<WindowProfiles,WindowSurface>
        var checks = 0, failures = 0
        func check(_ value: Bool, _ name: String) { checks += 1; if !value { failures += 1 }; print((value ? "PASS: " : "FAIL: ") + name) }
        let root = URL(fileURLWithPath: "/tmp/alcove-native-window-hold/Chromium", isDirectory: true)
        let storage = UUID(), logical = UUID(), app = try Application(root: root), provider = WindowProfiles(root)
        try app.setRegisteredStorage([storage]); try app.begin(role: .browser)
        _ = try app.engineDidStart { authority in
            provider.authority = authority
            return try EngineProfilePool(provider: provider, authority: authority, root: root)
        }
        let directories = try EngineProfileDirectories(root: root), regularKey = EngineProfileKey(storageID: storage, isPrivate: false)
        let parent = WindowProfile(try directories.url(for: regularKey)), parentSurface = WindowSurface()
        let normal = try app.createNativeWindow(binding: EngineWindowBinding(profileID: logical, key: regularKey), profile: parent) { parentSurface }
        let privateKey = EngineProfileKey(storageID: storage, isPrivate: true), supplied = WindowProfile(try directories.url(for: privateKey), privateMode: true)
        let originalSurface = WindowSurface()
        _ = try app.createNativeWindow(binding: EngineWindowBinding(profileID: logical, key: privateKey), profile: supplied) { originalSurface }
        let before = supplied.engineProfileReadCount
        let hold = EngineNativeEvents.perform { app.retainNativeProfileIdentity(supplied) }
        check(hold?.key == privateKey && supplied.engineProfileReadCount == before,
              "Callback-time native reservation retains the exact known private profile without SDK getters")
        originalSurface.confirmClose(); parentSurface.confirmClose()
        check(provider.released.isEmpty && normal.phase == .closed,
              "Pending native child keeps the private profile alive after every original parent window closes")
        let childSurface = WindowSurface(); var child: Application.Session?
        do { child = try app.createNativeWindow(binding: EngineWindowBinding(profileID: logical, key: privateKey), profile: supplied) { childSurface } } catch {}
        hold?.close()
        check(child?.isPrivate == true && provider.released.isEmpty,
              "Deferred child registration uses the supplied private object and takes over its held lifetime")
        childSurface.confirmClose()
        check(provider.released == [ObjectIdentifier(supplied)],
              "Only final actual native child closure releases the original private profile")
        let stranger = WindowProfile(try directories.url(for: regularKey))
        let unknownReads = stranger.engineProfileReadCount
        check(app.retainNativeProfileIdentity(stranger) == nil && stranger.engineProfileReadCount == unknownReads,
              "An unknown same-path profile gains no cached native reservation")
        app.runReturned()
        check(app.retainNativeProfileIdentity(parent) == nil,
              "Stopped application authority cannot retain native profile identities")
        print("\(checks) native-window hold checks, \(failures) failures")
        exit(failures == 0 ? 0 : 1)
    }
}
