import AppKit
import BrowserCore
import CryptoKit

@MainActor private final class DeferredTitleModel: LocalTitleGenerating {
    var ready = true
    var availabilityHook: (() -> Void)?
    var availability: LocalTitleAvailability {
        let hook = availabilityHook; availabilityHook = nil; hook?()
        return ready ? .available : .unavailable("Not available in this fixture")
    }
    private(set) var inputs: [PinnedTitleTidy.Input] = []
    private var pending: [CheckedContinuation<String, Error>] = []
    private(set) var inFlight = 0
    private(set) var maxInFlight = 0
    var pendingCount: Int { pending.count }
    func title(for input: PinnedTitleTidy.Input) async throws -> String {
        inputs.append(input); inFlight += 1; maxInFlight = max(maxInFlight, inFlight)
        defer { inFlight -= 1 }
        return try await withCheckedThrowingContinuation { pending.append($0) }
    }
    func resolve(_ text: String) { if !pending.isEmpty { pending.removeFirst().resume(returning: text) } }
    func fail() { if !pending.isEmpty { pending.removeFirst().resume(throwing: CancellationError()) } }
    func finishAll() { availabilityHook = nil; let old = pending; pending = []; for item in old { item.resume(throwing: CancellationError()) } }
}

@MainActor private final class WeakTitleStore {
    weak var value: BrowserStore?
    init(_ value: BrowserStore?) { self.value = value }
}

@main struct LocalTitleTidyChecks {
    @MainActor static func main() async {
        guard CaptureRuntime.qualified() else { fputs("Refusing native checks outside the qualified disposable runner\n", stderr); exit(78) }
        NSApplication.shared.setActivationPolicy(.prohibited); setbuf(stdout, nil)
        do { try await run() } catch { print("FAIL: Local title fixture:", error); exit(2) }
    }
    @MainActor static func run() async throws {
        var checks = 0, failures = 0
        func check(_ value: Bool, _ name: String) { checks += 1; print("\(value ? "PASS" : "FAIL"): \(name)"); if !value { failures += 1 } }
        func pump() async { try? await Task.sleep(for: .milliseconds(70)) }
        func wait(_ condition: () -> Bool) async -> Bool {
            let deadline = ContinuousClock.now.advanced(by: .seconds(1))
            while !condition(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(10)) }
            return condition()
        }
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("Alcove.TitleTidy." + UUID().uuidString)
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        func store(_ name: String, model: DeferredTitleModel, scheduler: LocalTitleTidyScheduler? = nil, isPrivate: Bool = true) -> BrowserStore {
            BrowserStore(isPrivate: isPrivate, dataRoot: root.appendingPathComponent(name), keyProvider: { _ in SymmetricKey(size: .bits256) },
                         localTitleGenerator: model, localTitleScheduler: scheduler ?? LocalTitleTidyScheduler())
        }
        func add(_ store: BrowserStore, _ suffix: String = "one") -> UUID {
            let id = store.newTab(activate: false)
            store.update(id) { $0.title = "A complete guide to Swift concurrency " + suffix; $0.url = "https://docs.example/" + suffix + "?token=private" }
            return id
        }
        do {
            let model = DeferredTitleModel(), s = store("off", model: model)
            defer { s.shutdown(); model.finishAll() }
            let id = add(s); s.togglePin(id); await pump()
            check(!s.localTitleTidyEnabled && model.inputs.isEmpty && s.tab(id)?.originalPinnedTitle == nil, "Disabled cleanup keeps pinned titles and never sends model input")
        }
        do {
            let model = DeferredTitleModel(), s = store("pin", model: model)
            defer { s.shutdown(); model.finishAll() }
            try s.setLocalTitleTidyEnabled(true)
            let id = add(s); s.togglePin(id)
            check(await wait { model.pendingCount == 1 }, "An explicitly enabled pin reaches the asynchronous provider")
            check(model.inputs.first?.host == "docs.example" && model.inputs.first?.title == "A complete guide to Swift concurrency one", "The provider receives the saved title and hostname without URL tokens")
            model.resolve("Swift Guide")
            check(await wait { s.tab(id)?.pinnedTitle == "Swift Guide" }, "A valid response updates the actual stored pinned title")
            check(s.tab(id)?.title == "A complete guide to Swift concurrency one" && s.tab(id)?.url == "https://docs.example/one?token=private" && s.tab(id)?.customTitle == nil, "Title cleanup leaves website state and manual-name storage untouched")
            check(s.tab(id)?.originalPinnedTitle == "A complete guide to Swift concurrency one", "The original pinned title is retained for undo")
            try s.restoreOriginalPinnedTitle(id)
            check(s.tab(id)?.pinnedTitle == "A complete guide to Swift concurrency one" && s.tab(id)?.originalPinnedTitle == nil, "The stored-title undo action restores the exact original name")
            s.togglePin(id)
            check(s.tab(id)?.originalPinnedTitle == nil && s.tab(id)?.pinnedTitle == nil, "Unpinning removes saved-label and undo state")
        }
        do {
            let model = DeferredTitleModel(), s = store("manual", model: model)
            defer { s.shutdown(); model.finishAll() }
            s.preferences.localTitleTidyEnabled = true
            let id = add(s); s.update(id) { $0.customTitle = "My project" }; s.togglePin(id); await pump()
            check(model.inputs.isEmpty && s.tab(id)?.sidebarTitle == "My project", "A manually named tab is never submitted or overwritten")
            let restored = add(s, "restored"); s.update(restored) { $0.pinned = true; $0.homeURL = $0.url; $0.pinnedTitle = $0.title }; await pump()
            check(model.inputs.isEmpty && s.tab(restored)?.originalPinnedTitle == nil, "Installing restored session values does not initiate cleanup")
        }
        do {
            let model = DeferredTitleModel(), s = store("drag", model: model)
            defer { s.shutdown(); model.finishAll() }
            s.preferences.localTitleTidyEnabled = true
            let id = add(s, "drag")
            check(s.placeTab(id, in: s.space.id, section: .pinned), "The real sidebar placement action pins the tab")
            check(await wait { model.pendingCount == 1 }, "Dragging a Today tab into Pinned starts one cleanup")
            model.resolve("Swift Drag"); _ = await wait { s.tab(id)?.pinnedTitle == "Swift Drag" }
            check(s.tab(id)?.pinnedTitle == "Swift Drag", "The drag-created pin receives its own label")
            let favorite = add(s, "favorite"); s.toggleFavorite(favorite)
            check(await wait { model.pendingCount == 1 }, "Promoting a Today tab to Favorite starts cleanup")
            model.resolve("Swift Favorite"); _ = await wait { s.tab(favorite)?.pinnedTitle == "Swift Favorite" }
            check(s.favorites.first(where: { $0.id == favorite })?.pinnedTitle == "Swift Favorite", "Favorite library and session labels are updated together")
        }
        do {
            let model = DeferredTitleModel(), s = store("disable-aba", model: model)
            defer { s.shutdown(); model.finishAll() }
            s.preferences.localTitleTidyEnabled = true
            let id = add(s); s.togglePin(id); _ = await wait { model.pendingCount == 1 }
            try s.setLocalTitleTidyEnabled(false); try s.setLocalTitleTidyEnabled(true)
            model.resolve("Old result"); await pump()
            check(s.tab(id)?.pinnedTitle == "A complete guide to Swift concurrency one", "Disabling then re-enabling cleanup does not revive a pending result")
        }
        do {
            let model = DeferredTitleModel(), s = store("rename-aba", model: model)
            defer { s.shutdown(); model.finishAll() }
            s.preferences.localTitleTidyEnabled = true
            let id = add(s); s.togglePin(id); _ = await wait { model.pendingCount == 1 }
            try s.renameSidebarTab(s.beginSidebarRename(id), to: "Mine")
            try s.renameSidebarTab(s.beginSidebarRename(id), to: "")
            model.resolve("Stale rename"); await pump()
            check(s.tab(id)?.customTitle == nil && s.tab(id)?.pinnedTitle == "A complete guide to Swift concurrency one", "A manual name changed away and back still revokes the older result")
        }
        do {
            let model = DeferredTitleModel(), s = store("move-aba", model: model)
            defer { s.shutdown(); model.finishAll() }
            s.preferences.localTitleTidyEnabled = true
            let id = add(s), first = s.space.id; s.togglePin(id); _ = await wait { model.pendingCount == 1 }
            let other = Space(name: "Other"); s.session.spaces.append(other)
            _ = s.placeTab(id, in: other.id, section: .pinned); _ = s.placeTab(id, in: first, section: .pinned)
            model.resolve("Stale move"); await pump()
            check(s.tab(id)?.pinnedTitle == "A complete guide to Swift concurrency one", "Moving away and back cannot restore the original request authority")
        }
        do {
            let model = DeferredTitleModel(), s = store("clear-aba", model: model, isPrivate: false)
            defer { s.shutdown(); model.finishAll() }
            s.preferences.localTitleTidyEnabled = true
            let id = add(s); s.togglePin(id); _ = await wait { model.pendingCount == 1 }
            let profile = s.activeProfileID
            check(ProfileDataOperations.shared.begin(profile), "The native profile operation acquires its real exclusion")
            ProfileDataOperations.shared.finish(profile)
            model.resolve("Stale profile"); await pump()
            check(s.tab(id)?.pinnedTitle == "A complete guide to Swift concurrency one", "A completed clear exclusion does not revive stale profile work")
        }
        do {
            let model = DeferredTitleModel(), scheduler = LocalTitleTidyScheduler(), s = store("physical", model: model, scheduler: scheduler)
            defer { s.shutdown(); model.finishAll() }
            s.preferences.localTitleTidyEnabled = true
            let id = add(s); s.togglePin(id); _ = await wait { model.pendingCount == 1 }
            s.togglePin(id); s.togglePin(id); await pump()
            check(model.inputs.count == 1 && model.inFlight == 1, "Cancel and repin retain one physical model request until its actual return")
            model.resolve("Stale result")
            check(await wait { model.inputs.count == 2 && model.pendingCount == 1 }, "The replacement request starts after the canceled request returns")
            model.resolve("Fresh label"); _ = await wait { s.tab(id)?.pinnedTitle == "Fresh label" }
            check(s.tab(id)?.pinnedTitle == "Fresh label" && model.maxInFlight == 1, "Only the replacement result applies without overlapping generation")
        }
        do {
            let model = DeferredTitleModel(), scheduler = LocalTitleTidyScheduler(), s = store("bound", model: model, scheduler: scheduler)
            defer { s.shutdown(); model.finishAll() }
            s.preferences.localTitleTidyEnabled = true
            var ids: [UUID] = []
            for index in 0..<10 { let id = add(s, String(index)); ids.append(id); s.togglePin(id) }
            _ = await wait { model.pendingCount == 1 }
            for index in 0..<9 {
                model.resolve("Short \(index)")
                if index < 8 { _ = await wait { model.inputs.count >= index + 2 && model.pendingCount == 1 } }
            }
            await pump()
            check(ids.prefix(9).enumerated().allSatisfy { index,id in s.tab(id)?.pinnedTitle == "Short \(index)" }, "One active and eight queued pins receive their own ordered labels")
            check(s.tab(ids[9])?.pinnedTitle == "A complete guide to Swift concurrency 9" && model.inputs.count == 9 && model.maxInFlight == 1, "A tenth pin keeps its original name without unbounded queue growth")
        }
        do {
            let model = DeferredTitleModel(), s = store("reentrant", model: model)
            defer { s.shutdown(); model.finishAll() }
            s.preferences.localTitleTidyEnabled = true
            model.availabilityHook = { s.preferences.localTitleTidyEnabled = false; s.preferences.localTitleTidyEnabled = true }
            let id = add(s); s.togglePin(id); await pump()
            check(model.inputs.isEmpty && s.tab(id)?.originalPinnedTitle == nil, "Reentrant availability cannot submit a request revoked by a preference change")
        }
        do {
            let model = DeferredTitleModel(), s = store("errors", model: model)
            defer { s.shutdown(); model.finishAll() }
            s.preferences.localTitleTidyEnabled = true
            let id = add(s); s.togglePin(id); _ = await wait { model.pendingCount == 1 }; model.resolve("Unsafe\nLabel"); await pump()
            check(s.tab(id)?.originalPinnedTitle == nil && s.tab(id)?.pinnedTitle == "A complete guide to Swift concurrency one", "Invalid generated text preserves the original stored name")
            let next = add(s, "error"); s.togglePin(next); _ = await wait { model.pendingCount == 1 }; model.fail(); await pump()
            check(s.tab(next)?.originalPinnedTitle == nil, "A generation error does not partially rename a tab")
            model.ready = false
            let unavailable = add(s, "unavailable"); s.togglePin(unavailable); await pump()
            check(s.tab(unavailable)?.originalPinnedTitle == nil && model.inputs.count == 2, "An unavailable provider leaves new pins usable and unchanged")
        }
        do {
            let model = DeferredTitleModel(), scheduler = LocalTitleTidyScheduler(), s = store("shared", model: model, scheduler: scheduler, isPrivate: false)
            defer { s.shutdown(); model.finishAll() }
            s.preferences.localTitleTidyEnabled = true
            let id = add(s)
            let group = try BrowserWindowGroup(root: s)
            let first = try group.openPrimary(copying: nil, claimSelection: false)
            let second = try group.openPrimary(copying: first, claimSelection: false)
            defer { group.closePrimary(second) }
            second.togglePin(id); first.requestLocalTitleTidy(id); second.requestLocalTitleTidy(id)
            _ = await wait { model.pendingCount == 1 }; model.resolve("Shared Swift"); _ = await wait { s.tab(id)?.pinnedTitle == "Shared Swift" }
            check(model.inputs.count == 1 && first.tab(id)?.pinnedTitle == "Shared Swift" && second.tab(id)?.pinnedTitle == "Shared Swift", "Shared windows submit once and publish the same stored label")
        }
        do {
            let model = DeferredTitleModel(), scheduler = LocalTitleTidyScheduler()
            var original: BrowserStore? = store("shutdown", model: model, scheduler: scheduler)
            let weakOriginal = WeakTitleStore(original)
            original!.preferences.localTitleTidyEnabled = true
            let id = add(original!); original!.togglePin(id); _ = await wait { model.pendingCount == 1 }
            let copy = store("copy", model: model, scheduler: scheduler)
            defer { copy.shutdown(); model.finishAll() }
            copy.session = original!.session; copy.preferences = original!.preferences
            original!.shutdown(); original = nil
            model.resolve("Dead owner"); await pump()
            check(weakOriginal.value == nil && copy.tab(id)?.pinnedTitle == "A complete guide to Swift concurrency one", "A pending result neither retains its closed owner nor renames a cloned session")
        }
        do {
            let model = DeferredTitleModel(), scheduler = LocalTitleTidyScheduler(), directory = root.appendingPathComponent("durable"), key = SymmetricKey(size: .bits256)
            let s = BrowserStore(dataRoot: directory, keyProvider: { _ in key }, localTitleGenerator: model, localTitleScheduler: scheduler)
            defer { model.finishAll() }
            try s.setLocalTitleTidyEnabled(true)
            let id = add(s); s.togglePin(id); _ = await wait { model.pendingCount == 1 }; model.resolve("Saved Swift")
            _ = await wait { s.tab(id)?.pinnedTitle == "Saved Swift" }; s.flush(); s.shutdown()
            let restored = BrowserStore(dataRoot: directory, keyProvider: { _ in key }, localTitleGenerator: model, localTitleScheduler: scheduler)
            defer { restored.shutdown() }
            await pump()
            check(restored.localTitleTidyEnabled && restored.tab(id)?.pinnedTitle == "Saved Swift" && restored.tab(id)?.originalPinnedTitle == "A complete guide to Swift concurrency one", "Encrypted relaunch restores opt-in, result and undo record")
            let bytes = try Data(contentsOf: restored.sessionURL)
            check(bytes.range(of: Data("Saved Swift".utf8)) == nil && model.inputs.count == 1, "The result stays encrypted and relaunch starts no new generation")
        }
        do {
            let model = DeferredTitleModel(), directory = root.appendingPathComponent("private-never")
            var keyReads = 0
            let s = BrowserStore(isPrivate: true, dataRoot: directory, keyProvider: { _ in keyReads += 1; return SymmetricKey(size: .bits256) }, localTitleGenerator: model, localTitleScheduler: LocalTitleTidyScheduler())
            defer { s.shutdown(); model.finishAll() }
            try s.setLocalTitleTidyEnabled(true); let id = add(s); s.togglePin(id); _ = await wait { model.pendingCount == 1 }; model.resolve("Private Swift"); _ = await wait { s.tab(id)?.pinnedTitle == "Private Swift" }; s.flush()
            check(s.tab(id)?.pinnedTitle == "Private Swift" && keyReads == 0 && !files.fileExists(atPath: directory.path), "Private cleanup changes only in-memory labels without requesting a key or creating files")
        }
        do {
            let model = DeferredTitleModel(), s = store("failed-save", model: model, isPrivate: false)
            defer { s.shutdown(); model.finishAll() }
            s.preferences.localTitleTidyEnabled = true
            let id = add(s); s.togglePin(id); s.flush(); _ = await wait { model.pendingCount == 1 }
            let backup = s.sessionURL.deletingLastPathComponent().appendingPathComponent("original.sealed")
            try files.moveItem(at: s.sessionURL, to: backup); let before = try Data(contentsOf: backup)
            try files.createDirectory(at: s.sessionURL, withIntermediateDirectories: false)
            model.resolve("Must not publish"); await pump()
            check(!s.savingEnabled && s.tab(id)?.originalPinnedTitle == nil && s.tab(id)?.pinnedTitle == "A complete guide to Swift concurrency one", "A real metadata write failure publishes no partial generated name")
            check(try Data(contentsOf: backup) == before, "A failed title commit preserves the original encrypted data")
        }
        print("Local title checks: \(checks) checked, \(failures) failed")
        exit(failures == 0 ? 0 : 1)
    }
}
