import AppKit
import SwiftUI
import WebKit
import Vision
import CryptoKit
import Security
import BrowserCore

final class KeyGate: @unchecked Sendable {
    let started = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
    func pollStarted() -> Bool { started.wait(timeout: .now()) == .success }
    func key(_ key: SymmetricKey) -> SymmetricKey { started.signal(); release.wait(); return key }
}
@MainActor final class StartupApplication: NSApplication {
    var fixtureWindow: NSWindow?
    var fixtureActive: Bool?
    override var isActive: Bool { fixtureActive ?? super.isActive }
    override var keyWindow: NSWindow? { fixtureWindow ?? super.keyWindow }
}
@MainActor final class StartupWindow: NSWindow {
    override func makeKeyAndOrderFront(_ sender: Any?) { }
}
@MainActor final class WeakStore { weak var value: BrowserStore?; init(_ value: BrowserStore) { self.value = value } }
@main struct StartupChecks {
    @MainActor static func main() async throws {
        let application = StartupApplication.shared as! StartupApplication
        application.setActivationPolicy(.prohibited)
        setbuf(stdout, nil)
        var failures = 0
        func check(_ value: Bool, _ name: String) { print("\(value ? "PASS" : "FAIL"): \(name)"); if !value { failures += 1 } }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let key = SymmetricKey(size: .bits256)
        let welcomeStore = BrowserStore(dataRoot: root.appendingPathComponent("welcome"), keyProvider: { _ in key })
        func recognizedText(in image: CGImage) throws -> String {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            try VNImageRequestHandler(cgImage: image).perform([request])
            return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
        }
        func firstFrame<V: View>(of view: V, width: CGFloat = 800, height: CGFloat = 540) throws -> CGImage {
            let renderer = ImageRenderer(content: view.frame(width: width, height: height))
            guard let image = renderer.cgImage else { throw CocoaError(.coderInvalidValue) }
            return image
        }
        func firstWelcomeFrame(width: CGFloat = 800, height: CGFloat = 540) throws -> (text: String, image: CGImage) {
            let image = try firstFrame(of: OnboardingView(store: welcomeStore, updates: UpdateController(installedTag: "test")), width: width, height: height)
            return try (recognizedText(in: image), image)
        }
        let animatedWelcome = try firstWelcomeFrame()
        check(animatedWelcome.text.contains("Skip intro"),
              "Animation-enabled first launch opens the greeting before setup")
        check(try firstWelcomeFrame(width: 620, height: 385).text.contains("Skip intro"),
              "A compact welcome view keeps the Skip control inside the viewport")
        func openingEmblemPixels(in image: CGImage) -> Int {
            // Sample the upper center outside the wordmark's bounds for the emblem.
            let bounds = CGRect(x: image.width / 2 - 28, y: image.height / 4, width: 56, height: image.height / 8)
            let emblem = image.cropping(to: bounds)!
            var pixels = [UInt8](repeating: 0, count: emblem.width * emblem.height * 4)
            pixels.withUnsafeMutableBytes { bytes in
                let raster = CGContext(data: bytes.baseAddress, width: emblem.width, height: emblem.height,
                                       bitsPerComponent: 8, bytesPerRow: emblem.width * 4,
                                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                       bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                raster.draw(emblem, in: CGRect(x: 0, y: 0, width: emblem.width, height: emblem.height))
            }
            return stride(from: 0, to: pixels.count, by: 4).filter { offset in
                pixels[offset] > 195 && pixels[offset + 1] > 175 && pixels[offset + 2] > 150
            }.count
        }
        let litPixels = openingEmblemPixels(in: animatedWelcome.image)
        check(litPixels > 60, "Alcove's opening emblem is visible in the first frame")
        var welcomeAppearance = welcomeStore.appearance
        welcomeAppearance.animationsEnabled = false
        welcomeStore.appearance = welcomeAppearance
        let staticWelcome = try firstWelcomeFrame().text
        check(staticWelcome.contains("Skip setup") && !staticWelcome.contains("Skip intro"),
              "Disabling Alcove animations shows setup in the first rendered frame")
        var setup = WelcomeSpaceDraft(welcomeStore.space, index: welcomeStore.spaceIndex)
        setup.name = "  Design lab  "
        setup.symbol = .study
        var setupCallbacks = 0
        welcomeStore.onboardingDidFinish = { setupCallbacks += 1 }
        check(welcomeStore.space.name != "Design lab" && welcomeStore.space.icon != SpaceSymbol.study.rawValue,
              "Typing a name and choosing an icon do not publish a partial Space")
        let welcomeID = welcomeStore.space.id
        let initialPreferences = welcomeStore.preferences
        welcomeStore.savingEnabled = false
        do {
            try welcomeStore.finishOnboarding(space: setup, density: .spacious, automaticChecks: true)
            check(false, "Setup cannot save when local data is unavailable")
        } catch {
            check(welcomeStore.onboardingVisible && setupCallbacks == 0 && welcomeStore.space.name != "Design lab" &&
                  welcomeStore.preferences.automaticUpdateChecks == initialPreferences.automaticUpdateChecks &&
                  welcomeStore.preferences.onboardingCompleted == initialPreferences.onboardingCompleted &&
                  welcomeStore.appearance == initialPreferences.appearance,
                  "An unavailable store keeps setup open without publishing partial choices or starting update checks")
        }
        welcomeStore.savingEnabled = true
        try welcomeStore.finishOnboarding(space: setup, density: .spacious, automaticChecks: true)
        check(!welcomeStore.onboardingVisible && setupCallbacks == 1 && welcomeStore.space.id == welcomeID &&
              welcomeStore.space.name == "Design lab" && welcomeStore.space.icon == SpaceSymbol.study.rawValue,
              "Start browsing applies the draft to the original Space and finishes exactly once")
        do {
            try welcomeStore.finishOnboarding(space: setup, density: .compact, automaticChecks: false)
            check(false, "A late action cannot apply a completed form again")
        } catch {
            check(setupCallbacks == 1 && welcomeStore.appearance.density == .spacious,
                  "A repeated setup action neither overrides density nor repeats the completion callback")
        }
        welcomeStore.shutdown()
        let restoredWelcome = BrowserStore(dataRoot: root.appendingPathComponent("welcome"), keyProvider: { _ in key })
        check(restoredWelcome.space.id == welcomeID && restoredWelcome.space.name == "Design lab" &&
              restoredWelcome.space.icon == SpaceSymbol.study.rawValue && restoredWelcome.appearance.density == .spacious &&
              !restoredWelcome.appearance.animationsEnabled && restoredWelcome.preferences.automaticUpdateChecks == true &&
              restoredWelcome.preferences.onboardingCompleted == true && !restoredWelcome.onboardingVisible,
              "Reopening the encrypted session preserves the setup choices and skips the completed welcome screen")
        restoredWelcome.shutdown()
        let seed = BrowserStore(dataRoot: root, keyProvider: { _ in key }); seed.finishOnboarding(); try seed.setDefaultLinkDestination(.mostRecentSpace); seed.shutdown()
        let before = try Data(contentsOf: seed.sessionURL)
        let gate = KeyGate()
        var closed: BrowserStore? = BrowserStore(dataRoot: root, keyProvider: { _ in throw CocoaError(.fileReadNoPermission) })
        let weakClosed = WeakStore(closed!)
        check(closed!.unlockLocalData(keyProvider: { gate.key(key) }), "Retry starts once")
        for _ in 0..<100 where !gate.pollStarted() { try await Task.sleep(for: .milliseconds(10)) }
        closed!.shutdown(); closed = nil
        try await Task.sleep(for: .milliseconds(50))
        check(weakClosed.value == nil, "Closing during a blocked Keychain retry releases the store")
        gate.release.signal(); try await Task.sleep(for: .milliseconds(100))
        check(try Data(contentsOf: seed.sessionURL) == before, "Late Keychain completion cannot write a closed store")
        let startupGate = KeyGate()
        let access = MetadataKeyAccess { create, interactive in
            guard !Thread.isMainThread && !create && !interactive else { throw CocoaError(.coderInvalidValue) }
            return startupGate.key(key)
        }
        var initial: BrowserStore? = BrowserStore(dataRoot: root, metadataKeyAccess: access)
        check(initial!.awaitingInitialMetadata && initial!.unlocking && !initial!.savingEnabled && !initial!.onboardingVisible, "Initial window can render before a blocked key returns")
        check(!initial!.preparingFirstLaunch, "An existing profile does not enter the first-launch artwork route")
        initial!.showCommand(new: true)
        check(initial!.profileUnavailable(BrowserProfile.defaultID) && !initial!.commandVisible && initial!.namedDataStores.isEmpty, "Unknown saved identity blocks normal browsing and profile storage")
        let abandoned = WeakStore(initial!); initial!.shutdown(); initial = nil
        try await Task.sleep(for: .milliseconds(30))
        check(abandoned.value == nil, "Initial lookup does not retain an abandoned browser")
        let reopened = BrowserStore(dataRoot: root, metadataKeyAccess: access)
        let owner = BrowserWindowOwner(store: reopened); let lease = try owner.acquirePrimary()
        let link = URL(string: "https://example.com/queued")!
        check(try owner.dispatchExternal(link) == .pending && reopened.views.isEmpty, "OS link waits without opening a default-profile website")
        let hosting = NSHostingView(rootView: BrowserUI(store: reopened).environmentObject(UpdateController(installedTag: "test")))
        hosting.safeAreaRegions = []; hosting.sizingOptions = []
        let window = StartupWindow(contentRect: NSRect(x:0,y:0,width:800,height:540), styleMask:[.titled,.closable,.resizable], backing:.buffered, defer:false)
        window.isReleasedWhenClosed = false; window.contentView = hosting
        try await Task.sleep(for: .milliseconds(80)); hosting.layoutSubtreeIfNeeded()
        func descendants<T: NSView>(_ view: NSView, _ type: T.Type) -> [T] { (view as? T).map { [$0] } ?? view.subviews.flatMap { descendants($0,type) } }
        check(descendants(hosting, SidebarResizeHandle.Handle.self).isEmpty && descendants(hosting, WKWebView.self).isEmpty && reopened.views.isEmpty, "Mounted loading root creates no browsing chrome or website views")
        let delegate = AppDelegate(); delegate.windows[window] = reopened
        let savedDelegate = application.delegate; application.delegate = delegate
        let privateMenu = NSMenuItem(title:"Private",action:#selector(AppDelegate.privateWindow),keyEquivalent:"")
        let quitMenu = NSMenuItem(title:"Quit",action:#selector(AppDelegate.quit),keyEquivalent:"")
        application.fixtureWindow = window
        check(delegate.validateMenuItem(privateMenu) && delegate.validateMenuItem(quitMenu), "Private Window and Quit stay available during startup")
        let locationMenu = NSMenuItem(title:"Location",action:#selector(AppDelegate.location),keyEquivalent:"")
        let settingsMenu = NSMenuItem(title:"Settings",action:#selector(AppDelegate.settings),keyEquivalent:"")
        check(!delegate.validateMenuItem(locationMenu) && !delegate.validateMenuItem(settingsMenu), "Startup disables normal location and settings menu actions")
        application.fixtureWindow = nil
        application.delegate = savedDelegate; delegate.windows = [:]
        var callbacks = 0, readyAtCallback = false
        reopened.metadataDidLoad = { callbacks += 1; readyAtCallback = reopened.savingEnabled && !reopened.awaitingInitialMetadata && reopened.persistedProfileIDs.contains(BrowserProfile.defaultID) }
        let privateStore = BrowserStore(isPrivate: true, dataRoot: root.appendingPathComponent("private"), metadataKeyAccess: access)
        check(!privateStore.awaitingInitialMetadata && privateStore.privateDataStore?.isPersistent == false, "Private browsing is independent of a blocked normal key")
        for _ in 0..<100 where !startupGate.pollStarted() { try await Task.sleep(for: .milliseconds(10)) }
        // Exercise the actual OS-link handler's rejection while the provider stays blocked.
        delegate.normalOwner = owner; delegate.primaryOwners[window] = owner; delegate.windows[window] = reopened
        delegate.application(application, open: Array(repeating:link,count:64))
        let renderer = ImageRenderer(content:MetadataStartupView(store:reopened).frame(width:800,height:540))
        let raster = renderer.cgImage
        let recognition = VNRecognizeTextRequest(); recognition.recognitionLevel = .accurate
        if let raster { try VNImageRequestHandler(cgImage:raster).perform([recognition]) }
        let visibleFeedback = (recognition.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator:" ")
        check(reopened.unlocking && owner.pendingExternalURLs.count == 64 && visibleFeedback.contains("Too many links"), "The 65th OS link has visible rejection feedback while Keychain remains blocked")
        delegate.normalOwner = nil; delegate.primaryOwners = [:]; delegate.windows = [:]
        let overflowOwner = BrowserWindowOwner(store: reopened); let overflowLease = try overflowOwner.acquirePrimary()
        for _ in 0..<64 { _ = try overflowOwner.dispatchExternal(link) }
        var overflowRejected = false
        do { _ = try overflowOwner.dispatchExternal(link) } catch { overflowRejected = true }
        check(overflowRejected && overflowOwner.pendingExternalURLs.count == 64, "Waiting link queue is bounded and rejects overflow")
        // This owner shares a fixture store only to check queue teardown; do not release its final lease yet.
        startupGate.release.signal()
        for _ in 0..<200 where reopened.unlocking { try await Task.sleep(for: .milliseconds(10)) }
        check(reopened.savingEnabled && !reopened.awaitingInitialMetadata && !reopened.onboardingVisible, "Background lookup restores saved state after close/reopen")
        check(try Data(contentsOf: reopened.sessionURL) == before, "Unchanged saved document is not rewritten during initial restore")
        check(reopened.message?.contains("Too many links") == true, "Successful restore preserves the waiting-link rejection message")
        check(callbacks == 1 && readyAtCallback, "Ready callback follows durable profile identity and enabled saving")
        try await Task.sleep(for: .milliseconds(100)); hosting.layoutSubtreeIfNeeded()
        check(descendants(hosting, SidebarResizeHandle.Handle.self).count == 1, "Successful restore mounts normal chrome in the same native host")
        reopened.metadataDidLoad = nil; window.contentView = nil; window.close()
        let routed = owner.drainExternalLinks()
        check(routed.count == 64 && owner.pendingExternalURLs.isEmpty && routed.first == .space(reopened.space.id) && reopened.space.tabs.contains { $0.url == link.absoluteString }, "Queued link uses recovered routing once")
        check(owner.drainExternalLinks().isEmpty, "Repeated readiness cannot duplicate queued links")
        overflowOwner.release(overflowLease)
        check(overflowOwner.pendingExternalURLs.isEmpty && overflowOwner.drainExternalLinks().isEmpty, "Closed owners discard queued links and reject late draining")
        owner.release(lease); privateStore.shutdown()
        let rejected = BrowserStore(dataRoot: root, metadataKeyAccess: MetadataKeyAccess { _, _ in
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(errSecInteractionNotAllowed))
        })
        for _ in 0..<100 where rejected.unlocking { try await Task.sleep(for: .milliseconds(10)) }
        check(rejected.awaitingInitialMetadata && !rejected.unlocking && !rejected.savingEnabled && rejected.metadataLoadError != nil, "Rejected access leaves a responsive recovery state")
        let guidance = rejected.metadataLoadError ?? ""
        check(guidance.contains("encrypted") && guidance.contains("After an update") && !guidance.contains("prompt"),
              "Silent denial explains authorization after an update without directing people to an absent prompt")
        let missingKey = NSError(domain: NSOSStatusErrorDomain, code: Int(errSecItemNotFound))
        check(BrowserStore.keyAccessMessage(missingKey, creating: false).contains("missing") &&
              !BrowserStore.keyAccessMessage(missingKey, creating: true).contains("original copy"),
              "A missing key for saved data is distinct from a first launch")
        rejected.message = "A waiting link could not open."
        _ = rejected.unlockLocalData(keyProvider:{ throw CocoaError(.fileReadNoPermission) })
        for _ in 0..<100 where rejected.unlocking { try await Task.sleep(for: .milliseconds(10)) }
        check(rejected.message == "A waiting link could not open." && rejected.metadataLoadError != nil, "Failed key retry preserves unrelated link feedback")
        check(rejected.unlockLocalData(keyProvider: { key }), "Explicit retry can recover an initially rejected key")
        for _ in 0..<200 where rejected.unlocking { try await Task.sleep(for: .milliseconds(10)) }
        check(rejected.savingEnabled && !rejected.awaitingInitialMetadata, "Successful retry exits startup recovery")
        check(rejected.message == "A waiting link could not open." && rejected.metadataLoadError == nil, "Successful retry clears its obsolete protected-data error and preserves link feedback")
        rejected.shutdown()
        let rejectedBytes = try Data(contentsOf: rejected.sessionURL)
        let wrong = BrowserStore(dataRoot: root, metadataKeyAccess: MetadataKeyAccess { _, _ in SymmetricKey(size: .bits256) })
        for _ in 0..<100 where wrong.unlocking { try await Task.sleep(for: .milliseconds(10)) }
        wrong.flush()
        let afterWrong = try Data(contentsOf: wrong.sessionURL)
        check(!wrong.savingEnabled && wrong.awaitingInitialMetadata && afterWrong == rejectedBytes, "Wrong-key startup preserves unreadable ciphertext")
        check(wrong.metadataLoadError != nil && !(wrong.metadataLoadError ?? "").contains("Keychain"),
              "Failure to decrypt the document is separate from a Keychain permission failure")
        wrong.shutdown()
        let quickStore = BrowserStore(dataRoot:root.appendingPathComponent("background-quick"),keyProvider:{ _ in key })
        quickStore.finishOnboarding()
        let quickID = try quickStore.openQuickPage()
        let config = WKWebViewConfiguration(); config.websiteDataStore = .nonPersistent()
        quickStore.registerView(WKWebView(frame:.zero,configuration:config),for:quickID,profile:BrowserProfile.defaultID)
        let background = AppDelegate(); let quickOwner = background.makeOwner(quickStore)
        let quickController = try QuickBrowseWindowController(owner:quickOwner,pageID:quickID,requestPrimary:{},requestProfiles:{},didClose:{})
        quickController.window!.alphaValue = 0
        background.quickWindows[QuickWindowKey(ownerID:quickOwner.id,pageID:quickID)] = quickController
        let placeholder = NSWindow(contentRect:.zero,styleMask:[],backing:.buffered,defer:false)
        placeholder.isReleasedWhenClosed = false; placeholder.delegate = background
        background.primaryOwners[placeholder] = quickOwner; background.primaryLeases[placeholder] = try quickOwner.acquirePrimary(); background.windows[placeholder] = quickStore
        background.temporaryStartupOwners.insert(quickOwner.id)
        let foregroundPrivate = NSWindow(contentRect:.zero,styleMask:[],backing:.buffered,defer:false)
        foregroundPrivate.isReleasedWhenClosed = false
        let privateForegroundStore = BrowserStore(isPrivate:true)
        background.windows[foregroundPrivate] = privateForegroundStore; application.fixtureWindow = foregroundPrivate
        application.fixtureActive = true
        background.metadataDidLoad(quickOwner)
        check(quickController.window!.isVisible && background.primaryOwners[placeholder] == nil && !quickOwner.isClosed && application.keyWindow === foregroundPrivate, "Background restore reveals compact windows behind Private before closing its placeholder")
        quickController.window!.orderOut(nil); application.fixtureWindow = nil
        application.fixtureActive = false
        background.metadataDidLoad(quickOwner)
        check(quickController.window!.isVisible, "Inactive synchronization restores an existing hidden compact window")
        application.fixtureActive = nil
        quickController.window!.close(); placeholder.close(); foregroundPrivate.close(); privateForegroundStore.shutdown(); quickStore.shutdown()

        for (cancelBeforeReady,keepPrimary) in [(false,false),(true,false),(false,true)] {
            let pendingRoot=root.appendingPathComponent(cancelBeforeReady ? "cancel-new-quick":(keepPrimary ? "keep-main-new-quick":"queued-new-quick"))
            let seed=BrowserStore(dataRoot:pendingRoot,keyProvider:{_ in key});seed.finishOnboarding();seed.shutdown()
            let initialBytes=try Data(contentsOf:seed.sessionURL),gate=KeyGate()
            let waiting=BrowserStore(dataRoot:pendingRoot,metadataKeyAccess:MetadataKeyAccess{_,_ in gate.key(key)})
            let app=AppDelegate(),owner=app.makeOwner(waiting);app.normalOwner=owner
            application.fixtureWindow=nil;application.fixtureActive=false
            if keepPrimary {app.openPrimary(owner);app.primaryOwners.first(where:{$0.value === owner})?.key.alphaValue=0}
            for _ in 0..<200 where !gate.pollStarted() {try await Task.sleep(for:.milliseconds(10))}
            app.newQuick()
            let loading=app.primaryOwners.first(where:{$0.value === owner})?.key
            loading?.alphaValue=0
            check(waiting.awaitingInitialMetadata && waiting.allQuickPages.isEmpty && waiting.message==nil,"New Quick Browse waits for its protected profile without a misleading data-operation error")
            if cancelBeforeReady {loading?.close()}
            gate.release.signal()
            for _ in 0..<300 where waiting.unlocking {try await Task.sleep(for:.milliseconds(10))}
            try await Task.sleep(for:.milliseconds(100))
            if cancelBeforeReady {
                check(owner.isClosed && app.quickWindows.isEmpty && waiting.allQuickPages.isEmpty,"Closing the loading window cancels its deferred Quick Browse request")
                check(try Data(contentsOf:seed.sessionURL)==initialBytes,"A cancelled startup request cannot write after its owner closes")
            } else {
                check(waiting.allQuickPages.count==1 && app.quickWindows.count==1 && app.primaryOwners.count==(keepPrimary ? 1:0) && !owner.isClosed,keepPrimary ? "A deferred Quick Browse command preserves a main window explicitly opened by the user":"The cold-start Quick Browse command opens once after unlock and releases its temporary main window")
                app.metadataDidLoad(owner)
                check(waiting.allQuickPages.count==1 && app.quickWindows.count==1,"Repeated readiness cannot duplicate a deferred Quick Browse command")
            }
            for controller in Array(app.quickWindows.values) {controller.window?.close()}
            for window in Array(app.windows.keys) {window.close()}
            waiting.shutdown();application.fixtureActive=nil
        }

        let freshGate = KeyGate()
        let fresh = BrowserStore(dataRoot: root.appendingPathComponent("fresh"), metadataKeyAccess: MetadataKeyAccess { create, interactive in
            guard create && !interactive && !Thread.isMainThread else { throw CocoaError(.coderInvalidValue) }
            return freshGate.key(key)
        })
        let freshFrame = try firstFrame(of: MetadataStartupView(store: fresh))
        let freshStatus = try recognizedText(in: freshFrame)
        check(fresh.unlocking && openingEmblemPixels(in: freshFrame) == litPixels && !freshStatus.contains("Keychain"),
              "An automatic fresh lookup starts with the greeting artwork")
        let waitingFrame = NSRect(x: 0, y: 0, width: 800, height: 540)
        let waitingHost = NSHostingView(rootView: MetadataStartupView(store: fresh))
        let waitingWindow = StartupWindow(contentRect: waitingFrame, styleMask: [.titled], backing: .buffered, defer: false)
        waitingWindow.isReleasedWhenClosed = false
        waitingWindow.contentView = waitingHost
        waitingHost.layoutSubtreeIfNeeded()
        let clock = ContinuousClock()
        let statusDeadline = clock.now + .seconds(8)
        try await Task.sleep(for: .seconds(2))
        var showsPrivateWindowAction = false
        while fresh.unlocking && clock.now < statusDeadline {
            waitingHost.layoutSubtreeIfNeeded()
            if let bitmap = waitingHost.bitmapImageRepForCachingDisplay(in: waitingHost.bounds) {
                waitingHost.cacheDisplay(in: waitingHost.bounds, to: bitmap)
                if let image = bitmap.cgImage, try recognizedText(in: image).contains("Open Private Window") {
                    showsPrivateWindowAction = true
                    break
                }
            }
            try await Task.sleep(for: .milliseconds(160))
        }
        check(fresh.unlocking && showsPrivateWindowAction,
              "A slow fresh lookup reveals the Keychain status and private browsing")
        waitingWindow.close()
        freshGate.release.signal()
        for _ in 0..<100 where fresh.unlocking { try await Task.sleep(for: .milliseconds(10)) }
        check(fresh.savingEnabled && !fresh.awaitingInitialMetadata && fresh.onboardingVisible && FileManager.default.fileExists(atPath:fresh.sessionURL.path), "Fresh background startup durably creates its document before onboarding")
        fresh.shutdown()
        let failed = BrowserStore(dataRoot: root.appendingPathComponent("fresh-denied"), metadataKeyAccess: MetadataKeyAccess { _, _ in
            throw CocoaError(.fileReadNoPermission)
        })
        for _ in 0..<100 where failed.unlocking { try await Task.sleep(for: .milliseconds(10)) }
        check(failed.awaitingInitialMetadata && !failed.unlocking && !failed.preparingFirstLaunch && failed.metadataLoadError != nil,
              "A failed fresh lookup leaves first-launch artwork and enters startup recovery")
        failed.shutdown()
        let legacyRoot = root.appendingPathComponent("legacy")
        try FileManager.default.createDirectory(at:legacyRoot,withIntermediateDirectories:true)
        var legacy = Session(); legacy.spaces[0].tabs[0].url = "https://example.com/legacy"
        let legacyURL = legacyRoot.appendingPathComponent("session.json")
        try JSONEncoder().encode(legacy).write(to:legacyURL)
        let migrated = BrowserStore(dataRoot:legacyRoot,metadataKeyAccess:MetadataKeyAccess { _,_ in key })
        check(migrated.unlocking && !migrated.preparingFirstLaunch, "Legacy metadata does not enter the first-launch artwork route")
        for _ in 0..<100 where migrated.unlocking { try await Task.sleep(for: .milliseconds(10)) }
        check(migrated.savingEnabled && migrated.selectedTab?.url == "https://example.com/legacy" && !migrated.onboardingVisible && !FileManager.default.fileExists(atPath:legacyURL.path), "Background restore encrypts legacy tabs before removing the source")
        migrated.shutdown()
        exit(failures == 0 ? 0 : 1)
    }
}
