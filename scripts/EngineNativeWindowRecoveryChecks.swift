import Foundation
import BrowserCore

@main struct EngineNativeWindowRecoveryChecks {
    @MainActor static func main() async throws {
        typealias Application = EngineApplication<WindowProfiles,WindowSurface>
        var checks = 0, failures = 0
        func check(_ value: Bool, _ name: String) { checks += 1; if !value { failures += 1 }; print((value ? "PASS: " : "FAIL: ") + name) }
        let root = URL(fileURLWithPath: "/tmp/alcove-native-recovery/Chromium", isDirectory: true), storage = UUID(), logical = UUID()
        func setup() throws -> (Application, WindowProfiles) {
            let app = try Application(root: root), provider = WindowProfiles(root)
            try app.setRegisteredStorage([storage]); try app.begin(role: .browser)
            _ = try app.engineDidStart { authority in provider.authority = authority; return try EngineProfilePool(provider: provider, authority: authority, root: root) }
            return (app, provider)
        }
        let key = EngineProfileKey(storageID: storage, isPrivate: false), directories = try EngineProfileDirectories(root: root)
        let (app, provider) = try setup(), profile = WindowProfile(try directories.url(for: key)), surface = WindowSurface()
        let page = surface.createBlank(profile: profile, foreground: true)!
        let session = try app.createNativeWindow(binding: EngineWindowBinding(profileID: logical, key: key), profile: profile) { surface }
        let state = EngineNativeWindowAdoptionState<WindowPage>(), table = EngineStoredPages<WindowProfiles,WindowSurface>(application: app, isPrivate: false), tabID = UUID()
        let context = session.context(for: page)!
        var factories = 0
        let make: @MainActor () throws -> StoredPageBinding = { factories += 1; return try table.bind(tabID: tabID, page: page, in: session) }
        let first = try state.binding(for: page, tabID: tabID, context: context, isCurrent: table.isCurrentBinding, make: make)
        let second = try state.binding(for: page, tabID: tabID, context: context, isCurrent: table.isCurrentBinding, make: make)
        check(first == second && factories == 1 && table.page(for: second) === page,
              "Unchanged native imports reuse the exact live binding without rebuilding its backend")
        _ = table.unbind(first)
        let rebound = try state.binding(for: page, tabID: tabID, context: context, isCurrent: table.isCurrentBinding, make: make)
        check(rebound.id != first.id && factories == 2,
              "A retired import generation is rebound instead of reviving a stale backend")
        _ = session.requestClose()
        let paused = !state.canWork(phase: session.phase), shownFailure = state.fail(phase: session.phase)
        check(paused && !shownFailure && !state.failed,
              "Beforeunload closing pauses native import without latching an error overlay")
        surface.eventHandler?(.closeCancelled)
        check(state.canWork(phase: session.phase) && session.context(for: page) == context,
              "Cancelled close resumes import for the same page without a retry action")
        _ = state.fail(phase: session.phase)
        check(state.failed && !state.canWork(phase: session.phase), "A real open-window import failure remains latched for explicit retry")
        state.retry(); surface.confirmClose()
        check(!state.canWork(phase: session.phase) && !state.fail(phase: session.phase), "Confirmed close never restarts native import or failure presentation")
        app.runReturned(); withExtendedLifetime(provider) {}

        let (interrupted, interruptedProvider) = try setup(), supplied = WindowProfile(try directories.url(for: key)), existing = WindowSurface()
        let original = existing.createBlank(profile: supplied, foreground: true)!
        var published: Application.Session?, refused = false
        do {
            _ = try interrupted.createNativeWindow(binding: EngineWindowBinding(profileID: logical, key: key), profile: supplied, onCreated: { value in
                published = value; _ = interrupted.requestQuit()
            }) { existing }
        } catch { refused = true }
        check(refused && published != nil && interrupted.windows.first === published && existing.closeRequests == 1,
              "Interrupted native creation publishes and retains its original physical session before final validation")
        _ = interrupted.quitCancelled(); existing.eventHandler?(.closeCancelled)
        var recovered = false
        do { try published?.recoverNativePages(profileID: logical); recovered = published?.context(for: original) != nil } catch {}
        check(recovered && existing.blankCreations == 1 && existing.adoptCalls == 0,
              "Creation cancellation recovers original inserted pages without reopening or stealing the surface")
        existing.confirmClose(); interrupted.runReturned(); withExtendedLifetime(interruptedProvider) {}
        print("\(checks) native-window recovery checks, \(failures) failures")
        exit(failures == 0 ? 0 : 1)
    }
}
extension EngineStoredPages {
    @MainActor func isCurrentBinding(_ binding: StoredPageBinding) -> Bool { page(for: binding) != nil }
}
