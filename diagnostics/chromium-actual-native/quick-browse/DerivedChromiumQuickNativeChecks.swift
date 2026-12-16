import AppKit
import ArdiaCore
import BrowserCore
import CryptoKit
import Foundation

private struct FixtureFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
    init(_ message: String) { self.message = message }
}

private struct FixtureInput: Decodable {
    enum Phase: String, Decodable { case create, resume }
    let phase: Phase
    let root: URL
    let urls: [String: URL]

    var engineRoot: URL { QuickFixtureLaunchLocation.engineRoot(in: root) }
    var metadataRoot: URL { QuickFixtureLaunchLocation.product(in: root).appendingPathComponent("Metadata", isDirectory: true) }
    var state: URL { root.appendingPathComponent("handoff.json") }
    var report: URL { root.appendingPathComponent(phase.rawValue + ".json") }

    static func read(at location: QuickFixtureLaunchLocation) throws -> Self {
        let input = try JSONDecoder().decode(Self.self, from: Data(contentsOf: location.inputFile))
        guard input.root.isFileURL, input.root.path == location.root.path,
              location.inputFile.lastPathComponent == input.phase.rawValue + "-input.json",
              !FileManager.default.fileExists(atPath: input.report.path),
              Set(input.urls.keys) == ["start", "settled", "after-primary", "draft", "rapid"],
              let start = input.urls["start"], let port = start.port, (1...65535).contains(port) else {
            throw FixtureFailure("Invalid or reused diagnostic input")
        }
        let prefix = start.deletingLastPathComponent().path
        guard prefix.count == 25, prefix.dropFirst().allSatisfy({ $0.isHexDigit }),
              input.urls.allSatisfy({ name, url in
                  url.scheme == "http" && url.host == "127.0.0.1" && url.port == port &&
                      url.path == prefix + "/" + name && url.query == nil && url.fragment == nil && url.user == nil
              }) else { throw FixtureFailure("Fixture URLs must be the owned loopback routes") }
        return Self(phase: input.phase, root: location.root, urls: input.urls)
    }
}

private struct SavedQuick: Codable {
    let profile: UUID
    let page: UUID
    let url: String
    let title: String
    let process: Int32
    let physicalOwner: UUID
}

private struct FixtureReport: Encodable {
    let phase: String
    let process = getpid()
    var assertions: [String] = []
    var ownedKeyDowns = 0
    var physicalCloses: [UUID] = []
    var model: SavedQuick?
    var rapidPreMergeObserved: Bool?
    var rapidOutcome: String?
    var quitRequested = false
    var failure: String?
}

@MainActor private final class Fixture {
    typealias Session = ChromiumApplicationRuntime.Application.Session
    struct Compact {
        let session: Session
        let page: ArdiaCoreTab
        let context: PageContext
        let window: NSWindow
    }

    let input: FixtureInput
    let key: SymmetricKey
    var report: FixtureReport

    init(_ input: FixtureInput, key: SymmetricKey) {
        self.input = input
        self.key = key
        report = FixtureReport(phase: input.phase.rawValue)
    }

    func run(_ runtime: ChromiumApplicationRuntime, _ events: ChromiumApplicationUIEvents) async {
        var host: AppDelegate?
        do {
            try await until("actual Ardia startup and mounted primary") {
                guard events.ui.phase == .running, runtime.application.engineIsReady,
                      let candidate = events.ui.host else { return false }
                host = candidate
                return candidate.windows.keys.contains(where: candidate.canPresentPrimaryWindow)
            }
            guard let host, let writer = host.normalOwner?.store else { throw FixtureFailure("Missing actual metadata writer") }
            let primary = try await focusedPrimary(host, writer: writer)
            try check(writer.savingEnabled && writer.vault != nil, "real app startup opens a writable fixture vault")
            switch input.phase {
            case .create: try await create(runtime, host, writer, primary: primary)
            case .resume: try await resume(runtime, host, writer, primary: primary)
            }
            let quit = try menuItem(#selector(AppDelegate.quit), host: host)
            report.quitRequested = true
            try writeReport()
            try dispatch(quit, host: host)
        } catch {
            report.failure = error.localizedDescription
            do { try writeReport() } catch { fputs("Unable to retain fixture report: \(error)\n", stderr) }
            _ = runtime.requestQuit()
        }
    }

    private func create(_ runtime: ChromiumApplicationRuntime, _ host: AppDelegate, _ writer: BrowserStore,
                        primary: NSWindow) async throws {
        try check(writer.allQuickPages.isEmpty, "fresh fixture has no saved Quick rows")
        let profile = try writer.createProfile(name: "Quick Fixture Profile")
        guard let primaryStore = host.windows[primary],
              let space = primaryStore.session.spaces.first(where: { $0.effectiveProfileID == profile }) else {
            throw FixtureFailure("Named fixture profile lacks its own Space")
        }
        primaryStore.selectSpace(space.id)
        let newQuick = try menuItem(#selector(AppDelegate.newQuick), host: host)
        try await until("named profile and New Quick menu authority") {
            primaryStore.activeProfileID == profile && runtime.application.isStorageAvailable(self.profileKey(profile)) &&
                host.activeBrowserWindow === primary && host.validateMenuItem(newQuick)
        }
        try dispatch(newQuick, host: host)
        let compact = try await focusedCompact(runtime, host, profile: profile)
        try check(writer.allQuickPages.count == 1 && writer.quickProfileID(writer.allQuickPages[0].id) == profile,
                  "New Quick owns one visible native page and one exact normal-profile row")
        let id = writer.allQuickPages[0].id
        try await navigate(input.urls["start"]!, compact: compact, host: host)
        try await committed(input.urls["settled"]!, title: "Quick settled canary", compact: compact, writer: writer, id: id)
        try check(primaryStore.session.spaces.flatMap(\.tabs).allSatisfy { $0.url != input.urls["settled"]!.absoluteString },
                  "owned compact address events leave primary tab URLs unchanged")
        let primaries = Array(host.windows.keys)
        try await confirmedPrimaryClose(primaries, runtime: runtime, host: host)
        try await until("same compact remains focused after last primary closes") {
            self.owns(compact, runtime: runtime, host: host) && host.activeBrowserWindow === compact.window
        }
        try check(host.windows.isEmpty && host.normalOwner?.store === writer && writer.acceptsNewRuntimeWork &&
                  runtime.application.isStorageAvailable(profileKey(profile)), "last primary close preserves compact window, writer and profile authority")
        try await navigate(input.urls["after-primary"]!, compact: compact, host: host)
        try await committed(input.urls["after-primary"]!, title: "Quick post-primary canary", compact: compact, writer: writer, id: id)
        let saved = SavedQuick(profile: profile, page: id, url: input.urls["after-primary"]!.absoluteString,
                              title: "Quick post-primary canary", process: getpid(), physicalOwner: compact.session.pageBackendOwnerID)
        try JSONEncoder().encode(saved).write(to: input.state, options: .withoutOverwriting)
        report.model = saved
    }

    private func resume(_ runtime: ChromiumApplicationRuntime, _ host: AppDelegate, _ writer: BrowserStore,
                        primary: NSWindow) async throws {
        let saved = try JSONDecoder().decode(SavedQuick.self, from: Data(contentsOf: input.state))
        try check(saved.process != getpid() && saved.url == input.urls["after-primary"]!.absoluteString &&
                  writer.quickProfileID(saved.page) == saved.profile && writer.allQuickPages.map(\.id) == [saved.page] &&
                  (try disks(writer)).library(for: saved.profile).quickPages?.first?.tab.url == saved.url,
                  "new process reads the original singleton Quick record in the same profile")
        guard let primaryStore = host.windows[primary] else { throw FixtureFailure("Restart primary disappeared") }
        primaryStore.librarySection = .archive
        try dispatch(menuItem(#selector(AppDelegate.showLibrary), host: host), host: host)
        try await pressResume(saved, in: primary, store: primaryStore)
        let compact = try await focusedCompact(runtime, host, profile: saved.profile)
        try check(compact.session.pageBackendOwnerID != saved.physicalOwner,
                  "Library Resume creates a fresh physical owner after process restart")
        try await committed(URL(string: saved.url)!, title: saved.title, compact: compact, writer: writer, id: saved.page)
        try check(writer.allQuickPages.map(\.id) == [saved.page], "Resume keeps the exact original durable Quick UUID")
        if let sheet = primary.attachedSheet {
            sheet.makeKeyAndOrderFront(nil)
        } else {
            primary.makeKeyAndOrderFront(nil)
            try dispatch(menuItem(#selector(AppDelegate.showLibrary), host: host), host: host)
        }
        try await pressResume(saved, in: primary, store: primaryStore)
        let resurfaced = try await focusedCompact(runtime, host, profile: saved.profile)
        try check(resurfaced.session === compact.session && resurfaced.page === compact.page &&
                  writer.allQuickPages.map(\.id) == [saved.page], "second owned Library press reuses the same native page and row")
        report.model = saved
        try await rapidClose(compact, runtime: runtime, host: host, writer: writer, saved: saved)
    }

    private func rapidClose(_ compact: Compact, runtime: ChromiumApplicationRuntime, host: AppDelegate,
                            writer: BrowserStore, saved: SavedQuick) async throws {
        let rapid = input.urls["rapid"]!
        try await navigate(rapid, compact: compact, host: host)
        try await until("real native rapid document commit and title") {
            let actual = self.metadata(compact.page)
            return actual.committedURL == rapid.absoluteString && actual.title == "Quick rapid canary"
        }
        let modelBeforeClose = writer.quickPage(saved.page)?.tab.url
        guard owns(compact, runtime: runtime, host: host), writer.quickProfileID(saved.page) == saved.profile,
              modelBeforeClose == saved.url || modelBeforeClose == rapid.absoluteString,
              !writer.library(for: saved.profile).archive.contains(where: { $0.id == saved.page }) else {
            throw FixtureFailure("Rapid close precondition lost the exact native owner or original row")
        }
        report.rapidPreMergeObserved = modelBeforeClose == saved.url
        let close = PhysicalClose(compact.window)
        defer { close.remove() }
        compact.window.performClose(nil)
        try await until("matching real compact close") { close.delivered && compact.session.phase == .closed && compact.session.surface.isClosed }
        report.physicalCloses.append(compact.session.pageBackendOwnerID)
        try await until("archive or visible retained-row recovery") {
            writer.library(for: saved.profile).archive.contains { $0.id == saved.page } ||
                host.windows.values.contains { $0.libraryVisible && $0.nativeQuickRecoveryError != nil && $0.metadataWriter === writer }
        }
        let disk = try disks(writer).library(for: saved.profile)
        if let archived = disk.archive.first(where: { $0.id == saved.page }) {
            try check(archived.url == rapid.absoluteString && archived.title == "Quick rapid canary" &&
                      !(disk.quickPages ?? []).contains { $0.id == saved.page }, "confirmed close archives the observed latest native commit")
            report.rapidOutcome = "latest-commit-archived"
        } else {
            let pending = QuickBrowseError.pendingNativeMetadata.localizedDescription
            try check(report.rapidPreMergeObserved == true && disk.quickPages?.first(where: { $0.id == saved.page })?.tab.url == saved.url &&
                      host.windows.values.contains { $0.libraryVisible && $0.nativeQuickRecoveryError?.contains(pending) == true && $0.metadataWriter === writer },
                      "confirmed close with unresolved metadata preserves the prior row and exposes recovery")
            report.rapidOutcome = "prior-row-recoverable"
        }
    }

    private func profileKey(_ profile: UUID) -> EngineProfileKey { EngineProfileKey(storageID: profile, isPrivate: false) }

    private func focusedPrimary(_ host: AppDelegate, writer: BrowserStore) async throws -> NSWindow {
        try await until("focused ordinary primary") {
            guard let window = host.activeBrowserWindow else { return false }
            return host.windows[window]?.metadataWriter === writer && window.isKeyWindow && host.canPresentPrimaryWindow(window)
        }
        guard let window = host.activeBrowserWindow else { throw FixtureFailure("Focused primary was revoked") }
        return window
    }

    private func focusedCompact(_ runtime: ChromiumApplicationRuntime, _ host: AppDelegate, profile: UUID) async throws -> Compact {
        var found: Compact?
        let expectedDirectory = try EngineProfileDirectories(root: input.engineRoot).url(for: profileKey(profile)).path
        try await until("visible owned compact for profile \(profile)") {
            guard let window = host.activeBrowserWindow, host.windows[window] == nil,
                  let session = runtime.application.windows.first(where: { $0.surface.nativeWindow === window }),
                  let page = session.activePage, let context = session.context(for: page), context.profileID == profile,
                  let scope = session.extensionManagementScope(profileID: profile), scope.profile === page.profile,
                  scope.isCurrent(), scope.directory == expectedDirectory else { return false }
            let candidate = Compact(session: session, page: page, context: context, window: window)
            guard self.owns(candidate, runtime: runtime, host: host) else { return false }
            found = candidate
            return true
        }
        guard let found else { throw FixtureFailure("Owned compact disappeared") }
        return found
    }

    private func owns(_ compact: Compact, runtime: ChromiumApplicationRuntime, host: AppDelegate) -> Bool {
        runtime.application.engineIsReady && runtime.application.windows.contains { $0 === compact.session } &&
            compact.session.phase == .open && compact.session.activePage === compact.page &&
            compact.session.context(for: compact.page) == compact.context && !compact.context.isPrivate &&
            compact.window.isVisible && !compact.session.surface.isClosed && compact.page.view.window === compact.window &&
            host.activePageBackend?.navigationSnapshot?.context == compact.context
    }

    private func confirmedPrimaryClose(_ primaries: [NSWindow], runtime: ChromiumApplicationRuntime, host: AppDelegate) async throws {
        for window in primaries {
            guard let session = runtime.application.windows.first(where: { $0.surface.nativeWindow === window }) else {
                throw FixtureFailure("Primary lacked its own engine session before close")
            }
            let close = PhysicalClose(window)
            defer { close.remove() }
            window.performClose(nil)
            try await until("physical primary close and registry retirement") {
                close.delivered && session.phase == .closed && session.surface.isClosed && host.windows[window] == nil
            }
            report.physicalCloses.append(session.pageBackendOwnerID)
        }
    }

    private func metadata(_ page: ArdiaCoreTab) -> ChromiumInitialNavigation.Metadata {
        ChromiumInitialNavigation(origin: .existingPage).metadata(title: page.title,
            committedInitial: page.committedInitial, navigationEntries: page.navigationEntries)
    }

    private func disks(_ writer: BrowserStore) throws -> BrowserDocument {
        guard let document = try MetadataStore(url: writer.sessionURL, key: key).load(BrowserDocument.self) else {
            throw FixtureFailure("No durable fixture document")
        }
        return document
    }

    private func committed(_ url: URL, title: String, compact: Compact, writer: BrowserStore, id: UUID) async throws {
        try await until("native commit and durable record \(url.lastPathComponent)") {
            let actual = self.metadata(compact.page)
            guard compact.session.phase == .open, actual.committedURL == url.absoluteString, actual.title == title,
                  let live = writer.quickPage(id), live.tab.url == url.absoluteString, live.tab.title == title,
                  let disk = try? self.disks(writer).library(for: compact.context.profileID).quickPages?.first(where: { $0.id == id }) else { return false }
            return disk.tab.url == actual.committedURL && disk.tab.title == actual.title
        }
        report.assertions.append("native commit and sealed Quick record agree for \(url.lastPathComponent)")
    }

    private func navigate(_ url: URL, compact: Compact, host: AppDelegate) async throws {
        try dispatch(menuItem(#selector(AppDelegate.location), host: host), host: host)
        let window = compact.window
        try await until("exact compact address editor") {
            guard let editor = self.address(in: window)?.currentEditor() else { return false }
            return editor === window.firstResponder
        }
        guard let address = address(in: window), let editor = address.currentEditor(), editor === window.firstResponder else {
            throw FixtureFailure("Missing owned address editor")
        }
        let keyboard = OwnedKeyboard(window)
        defer { keyboard.remove(); report.ownedKeyDowns += keyboard.delivered }
        try await keyboard.send("a", keyCode: 0, modifiers: [.command], wait: until)
        for character in url.absoluteString {
            try await keyboard.send(String(character), keyCode: 0, wait: until)
        }
        try await until("address input accepted by owned field editor") {
            (address.currentEditor() as? NSTextView)?.string == url.absoluteString
        }
        try await keyboard.send("\r", keyCode: 36, wait: until)
    }

    private func address(in window: NSWindow) -> NSTextField? {
        func find(_ view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.accessibilityLabel() == "Quick Browse address" { return field }
            return view.subviews.lazy.compactMap(find).first
        }
        return window.contentView.flatMap(find)
    }

    private func pressResume(_ saved: SavedQuick, in primary: NSWindow, store: BrowserStore) async throws {
        let identifier = "AlcoveResumeNativeQuick-" + saved.page.uuidString
        var element: AnyObject?
        try await until("exact owned Library sheet Resume control") {
            guard let sheet = primary.attachedSheet, NSApp.keyWindow === sheet, sheet.sheetParent === primary,
                  store.libraryVisible, store.librarySection == .archive, let view = sheet.contentView else { return false }
            element = accessibilityElement(identifier, in: view)
            return element != nil
        }
        guard let element, accessibilityAttribute(element, .role) as? String == NSAccessibility.Role.button.rawValue ||
                  element.accessibilityRole?()?.rawValue == NSAccessibility.Role.button.rawValue,
              press(element) else { throw FixtureFailure("Owned Resume was not an accepted accessible button") }
        report.assertions.append("owned Library sheet Resume accessibility action delivered")
    }

    private func menuItem(_ action: Selector, host: AppDelegate) throws -> NSMenuItem {
        func find(_ menu: NSMenu) -> NSMenuItem? {
            for item in menu.items {
                if item.action == action { return item }
                if let child = item.submenu, let item = find(child) { return item }
            }
            return nil
        }
        guard let menu = host.builtMainMenu, NSApp.mainMenu === menu, let item = find(menu),
              item.target === host else { throw FixtureFailure("Missing real host menu action \(NSStringFromSelector(action))") }
        return item
    }

    private func dispatch(_ item: NSMenuItem, host: AppDelegate) throws {
        guard let action = item.action, host.validateMenuItem(item),
              NSApp.sendAction(action, to: item.target, from: item) else {
            throw FixtureFailure("Actual host menu action was unavailable: \(item.title)")
        }
    }

    private func check(_ condition: @autoclosure () throws -> Bool, _ label: String) throws {
        guard try condition() else { throw FixtureFailure(label) }
        report.assertions.append(label)
    }

    private func until(_ label: String, _ condition: () -> Bool) async throws {
        let clock = ContinuousClock(), deadline = clock.now.advanced(by: .seconds(10))
        while !condition() {
            guard clock.now < deadline else { throw FixtureFailure("Timed out: " + label) }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private func writeReport() throws {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(report).write(to: input.report, options: .atomic)
    }
}

@MainActor private final class PhysicalClose: NSObject {
    private let window: NSWindow
    private(set) var delivered = false
    init(_ window: NSWindow) {
        self.window = window
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(closed(_:)),
            name: NSWindow.willCloseNotification, object: window)
    }
    @objc private func closed(_ notification: Notification) { delivered = notification.object as? NSWindow === window }
    func remove() { NotificationCenter.default.removeObserver(self) }
}

@MainActor private final class OwnedKeyboard {
    let window: NSWindow
    private var monitor: Any?
    private var pending: (time: TimeInterval, characters: String, code: UInt16)?
    private(set) var delivered = 0

    init(_ window: NSWindow) {
        self.window = window
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if let self, let pending = self.pending, event.window === self.window,
               event.timestamp == pending.time, event.characters == pending.characters, event.keyCode == pending.code {
                self.delivered += 1
            }
            return event
        }
    }

    func send(_ characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags = [],
              wait: (String, () -> Bool) async throws -> Void) async throws {
        guard monitor != nil, pending == nil, window.isVisible, window.isKeyWindow, NSApp.keyWindow === window else {
            throw FixtureFailure("Owned key dispatch lost its exact key window")
        }
        let time = ProcessInfo.processInfo.systemUptime
        let previous = delivered
        pending = (time, characters, keyCode)
        defer { pending = nil }
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers, timestamp: time,
                windowNumber: window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode) else {
                throw FixtureFailure("AppKit refused owned fixture key creation")
            }
            NSApp.postEvent(event, atStart: false)
        }
        try await wait("delivery of owned compact key", { self.delivered > previous })
        guard delivered == previous + 1 else { throw FixtureFailure("Duplicate owned key delivery") }
    }

    func remove() { if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil } }
}

@MainActor private func accessibilityAttribute(_ node: AnyObject, _ name: NSAccessibility.Attribute) -> Any? {
    let selector = NSSelectorFromString("accessibilityAttributeValue:")
    guard let object = node as? NSObject, object.responds(to: selector) else { return nil }
    return object.perform(selector, with: name.rawValue)?.takeUnretainedValue()
}

@MainActor private func accessibilityElement(_ id: String, in root: NSView) -> AnyObject? {
    var visited: Set<ObjectIdentifier> = []
    func find(_ node: AnyObject) -> AnyObject? {
        guard visited.count < 1500, visited.insert(ObjectIdentifier(node)).inserted else { return nil }
        let identifier = accessibilityAttribute(node, .identifier) as? String ?? node.accessibilityIdentifier?()
        if identifier == id { return node }
        let children = (accessibilityAttribute(node, .children) as? [Any] ?? []) + (node.accessibilityChildren?() ?? [])
        for child in children {
            if let found = find(child as AnyObject) { return found }
        }
        return nil
    }
    return find(root)
}

@MainActor private func press(_ node: AnyObject) -> Bool {
    let names = NSSelectorFromString("accessibilityActionNames")
    let action = NSSelectorFromString("accessibilityPerformAction:")
    if let object = node as? NSObject, object.responds(to: names), object.responds(to: action),
       let supported = object.perform(names)?.takeUnretainedValue() as? [String],
       supported.contains(NSAccessibility.Action.press.rawValue) {
        _ = object.perform(action, with: NSAccessibility.Action.press.rawValue)
        return true
    }
    return node.accessibilityPerformPress?() == true
}

let status: Int32 = MainActor.assumeIsolated {
    do {
        let environment = ProcessInfo.processInfo.environment
        let location = try QuickFixtureLaunchLocation(inputPath: environment["ALCOVE_DERIVED_QUICK_FIXTURE_INPUT"],
                                                      runnerTempPath: environment["RUNNER_TEMP"])
        let launch = try EngineLaunchPlan(arguments: CommandLine.arguments, dataRoot: location.engineRoot)
        if launch.role == .helper {
            return try ChromiumApplicationRuntime(arguments: CommandLine.arguments, dataRoot: location.engineRoot,
                                                  engineStorage: .alcoveDerivedV1) { _ in
                throw FixtureFailure("A helper attempted to initialize browser UI")
            }.run()
        }
        guard CaptureRuntime.qualified() else { throw FixtureFailure("Requires qualified hosted macOS 26 ARM and Xcode/SDK 26.5") }
        let input = try FixtureInput.read(at: location)
        let keyBytes = try Data(contentsOf: input.root.appendingPathComponent("key"))
        guard keyBytes.count == 32 else { throw FixtureFailure("Invalid private fixture key length") }
        let fixture = Fixture(input, key: SymmetricKey(data: keyBytes))
        let runtime = try ChromiumApplicationRuntime(arguments: CommandLine.arguments, dataRoot: location.engineRoot,
                                                       engineStorage: .alcoveDerivedV1) { runtime in
            let events = try ChromiumApplicationUIEvents(runtime: runtime,
                makeServices: { ChromiumPreviewServices(runtime: runtime, ui: $0) },
                openURLs: { ChromiumPreviewServices.open($0, in: $1) }, openArguments: { _, _ in },
                makeStore: { isPrivate, engine in
                    let store = BrowserStore(isPrivate: isPrivate, pageEngine: engine, dataRoot: input.metadataRoot,
                                             keyProvider: { _ in fixture.key })
                    if !isPrivate && input.phase == .create {
                        store.preferences.onboardingCompleted = true
                        store.onboardingVisible = false
                    }
                    return store
                })
            Task { @MainActor in await fixture.run(runtime, events) }
            return events
        }
        let result = try runtime.run()
        if fixture.report.failure != nil || !fixture.report.quitRequested { return 1 }
        return result
    } catch {
        fputs("Derived Chromium Quick test: \(error.localizedDescription)\n", stderr)
        return 1
    }
}
exit(status)
