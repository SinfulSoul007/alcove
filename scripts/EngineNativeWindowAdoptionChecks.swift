import Foundation
import BrowserCore

/// The browser can insert its initial page between returning a native surface
/// and deferred Alcove registration. This checks real session/page authority.
@main struct EngineNativeWindowAdoptionChecks {
    @MainActor static func main() async throws {
        var checks = 0, failures = 0
        func check(_ value: Bool, _ name: String) {
            checks += 1; if !value { failures += 1 }
            print(value ? "PASS: \(name)" : "FAIL: \(name)")
        }
        typealias Application = EngineApplication<WindowProfiles,WindowSurface>
        let root = URL(fileURLWithPath: "/tmp/alcove-native-window-adoption/Chromium", isDirectory: true)
        let app = try Application(root: root), provider = WindowProfiles(root)
        let storage = UUID(uuidString: "aabbccdd-0000-4000-8000-000000000001")!
        let logical = UUID(uuidString: "aabbccdd-0000-4000-8000-000000000002")!
        let key = EngineProfileKey(storageID: storage, isPrivate: false)
        let directories = try EngineProfileDirectories(root: root)
        try app.setRegisteredStorage([storage]); try app.begin(role: .browser)
        _ = try app.engineDidStart { authority in
            provider.authority = authority
            return try EngineProfilePool(provider: provider, authority: authority, root: root)
        }
        let supplied = WindowProfile(try directories.url(for: key)), surface = WindowSurface()
        // The engine owns this page already; its insertion callback predates the
        // session and must not force Alcove to synthesize a replacement page.
        let suppliedPage = surface.createBlank(profile: supplied, foreground: true)!
        let foreign = WindowProfile(try directories.url(for: EngineProfileKey(storageID: UUID(), isPrivate: false)))
        let foreignPage = surface.createBlank(profile: foreign, foreground: false)!
        let creations = surface.blankCreations
        let session = try app.createNativeWindow(binding: EngineWindowBinding(profileID: logical, key: key), profile: supplied) { surface }
        check(session.context(for: suppliedPage)?.profileID == logical,
              "Deferred native adoption registers the engine's existing page under the exact supplied profile")
        check(session.context(for: foreignPage) == nil,
              "A preexisting page from a different profile receives no adopted authority")
        check(surface.blankCreations == creations && surface.adoptCalls == 0 && suppliedPage.inputSentinel == "dirty document",
              "Native adoption preserves the live page without reopening, moving, or cloning it")
        let source = EngineStoredPages<WindowProfiles,WindowSurface>(application: app, isPrivate: false)
        let tabID = UUID(uuidString: "aabbccdd-0000-4000-8000-000000000003")!
        do {
            let binding = try source.bind(tabID: tabID, page: suppliedPage, in: session)
            check(source.page(for: binding) === suppliedPage,
                  "The native-created page can bind to Alcove's saved tab model")
        } catch {
            check(false, "The native-created page can bind to Alcove's saved tab model")
        }
        _ = session.requestClose(); surface.eventHandler?(.closeCancelled)
        check(session.phase == .open && session.context(for: suppliedPage) != nil,
              "Cancelling native close preserves the adopted page and its exact owner")
        surface.confirmClose()
        check(app.windows.isEmpty && session.context(for: suppliedPage) == nil,
              "Actual close retires native-created page ownership")
        app.runReturned()

        let interrupted = try Application(root: root), interruptedProvider = WindowProfiles(root)
        try interrupted.setRegisteredStorage([storage]); try interrupted.begin(role: .browser)
        _ = try interrupted.engineDidStart { authority in
            interruptedProvider.authority = authority
            return try EngineProfilePool(provider: interruptedProvider, authority: authority, root: root)
        }
        let interruptedProfile = WindowProfile(try directories.url(for: key)), interruptedSurface = WindowSurface()
        var revoked = false, refused = false
        interruptedSurface.onPagesRead = {
            interruptedProfile.onEngineProfileRead = {
                interruptedProfile.onEngineProfileRead = nil
                revoked = interrupted.requestQuit() && interrupted.quitCancelled()
            }
        }
        do {
            _ = try interrupted.createNativeWindow(binding: EngineWindowBinding(profileID: logical, key: key), profile: interruptedProfile) { interruptedSurface }
        } catch { refused = true }
        check(revoked && refused,
              "Quit then cancellation inside the final profile getter invalidates native capture")
        check(interrupted.windows.count == 1 && interrupted.windows.first?.phase == .closing && interruptedSurface.closeRequests == 1,
              "Interrupted capture retains the physical owner's normal close lifetime")
        interruptedSurface.confirmClose(); interrupted.runReturned()
        print("\(checks) native-window adoption checks, \(failures) failures")
        exit(failures == 0 ? 0 : 1)
    }
}
