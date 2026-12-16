import AppKit
import ArdiaCore
import BrowserCore
import CoreImage
import CoreMedia
import CryptoKit
import Darwin
import ScreenCaptureKit

private struct MotionLocation {
    let root: URL
    let input: URL
    var capture: URL { root.appendingPathComponent("capture", isDirectory: true) }
    var support: URL { root.appendingPathComponent("Application Support", isDirectory: true) }
    private var product: URL { support.appendingPathComponent(EngineDerivedIdentity.productDirectory, isDirectory: true) }
    var engine: URL {
        product.appendingPathComponent(EngineDerivedIdentity.namespaceDirectory, isDirectory: true)
            .appendingPathComponent("Chromium", isDirectory: true)
    }
    var normalMetadata: URL { product.appendingPathComponent("Metadata", isDirectory: true) }
    var privateMetadata: URL { root.appendingPathComponent("private-metadata", isDirectory: true) }

    static func inherited(_ environment: [String: String]) throws -> Self {
        guard let path = environment["ALCOVE_SIDEBAR_MOTION_INPUT"], let runner = environment["RUNNER_TEMP"],
              path.hasPrefix("/"), runner.hasPrefix("/"), !path.utf8.contains(0), !runner.utf8.contains(0) else {
            throw MotionFailure.oracle("Missing owned Chromium motion input")
        }
        let file = URL(fileURLWithPath: path).standardizedFileURL
        let root = file.deletingLastPathComponent()
        let runnerRoot = URL(fileURLWithPath: runner, isDirectory: true).resolvingSymlinksInPath()
        guard file.path == path, file.lastPathComponent == "input.json",
              root.deletingLastPathComponent().path == runnerRoot.path, root.lastPathComponent.hasPrefix("alcove-sidebar-motion-"),
              root.path == root.resolvingSymlinksInPath().path else { throw MotionFailure.oracle("Invalid owned motion directory") }
        let attributes = try FileManager.default.attributesOfItem(atPath: root.path)
        guard (attributes[.type] as? FileAttributeType) == .typeDirectory,
              (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
              (attributes[.posixPermissions] as? NSNumber)?.intValue == 0o700 else {
            throw MotionFailure.oracle("Invalid owned motion directory authority")
        }
        return Self(root: root, input: file)
    }
}

private struct MotionInput: Decodable {
    let root: URL
    let origin: URL
    let token: String

    static func read(_ location: MotionLocation) throws -> Self {
        let file = location.input
        let info = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard info.isRegularFile == true, file.path == file.resolvingSymlinksInPath().path,
              let size = info.fileSize, (1...4096).contains(size) else { throw MotionFailure.oracle("Invalid owned input file") }
        let bytes = try Data(contentsOf: file)
        guard bytes.count == size else { throw MotionFailure.oracle("Owned input changed while reading") }
        let input = try JSONDecoder().decode(Self.self, from: bytes)
        guard input.root.isFileURL, input.root.path == location.root.path, input.origin.scheme == "http",
              input.origin.host == "127.0.0.1", let port = input.origin.port, (1...65535).contains(port),
              input.origin.user == nil, input.origin.password == nil, input.origin.query == nil, input.origin.fragment == nil,
              input.origin.path.isEmpty || input.origin.path == "/", input.token.utf8.count == 32,
              input.token.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw MotionFailure.oracle("Invalid owned loopback origin, root or token")
        }
        for directory in [location.capture, location.support] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
        }
        return input
    }

    func page(_ path: String) -> URL {
        var parts = URLComponents()
        parts.scheme = "http"; parts.host = "127.0.0.1"; parts.port = origin.port
        parts.path = path; parts.queryItems = [URLQueryItem(name: "run", value: token)]
        return parts.url!
    }
}

@MainActor private final class MotionReply {
    private var continuation: CheckedContinuation<Data, Error>?
    var watchdog: Task<Void, Never>?

    init(_ continuation: CheckedContinuation<Data, Error>) { self.continuation = continuation }
    func resolve(_ result: Result<Data, Error>) {
        guard let continuation else { return }
        self.continuation = nil; watchdog?.cancel(); watchdog = nil
        continuation.resume(with: result)
    }
}

@available(macOS 15.4, *)
@MainActor private final class ChromiumSidebarMotion {
    private struct Window {
        let window: NSWindow
        let store: BrowserStore
        let session: ChromiumWindowRuntime.Session
    }

    private struct Document {
        let window: Window
        let id: UUID
        let tab: ArdiaCoreTab
        let view: NSView
        let presentation: BrowserPagePresentationIdentity
        let commit: Int32
        let url: String

        @MainActor func isCurrent(in host: AppDelegate) -> Bool {
            let owner = window
            guard host.windows[owner.window] === owner.store, host.activeBrowserWindow === owner.window,
                  owner.window.isKeyWindow, owner.window.isVisible, host.canPresentPrimaryWindow(owner.window),
                  owner.session.phase == .open, owner.session.activePage === tab, owner.store.focusedID == id,
                  owner.store.pageSourceOwnerID == owner.session.pageBackendOwnerID,
                  owner.store.isPrivate, owner.store.pageEngine == .chromium, owner.store.views.isEmpty,
                  owner.store.splitLayout == nil, !owner.store.commandVisible, owner.store.presentedPanel == nil,
                  tab.url == url, !tab.loading, tab.committedHTTPStatus == 200, tab.committedDocumentCount == commit,
                  tab.profile?.offTheRecord == true, tab.view === view, view.window === owner.window,
                  let current = owner.store.pagePresentation(forTabID: id), current.identity == presentation,
                  let mounted = current.resolve(), mounted.view === view, mounted.window === owner.window,
                  mounted.binding.context == owner.session.context(for: tab),
                  NativePageHost.isPresentedForPermission(view, identity: presentation, window: owner.window) else { return false }
            return owner.session.phase == .open && owner.session.activePage === tab && owner.store.focusedID == id &&
                view.window === owner.window && tab.committedDocumentCount == commit
        }
    }

    private let location: MotionLocation
    private let input: MotionInput
    private let key = SymmetricKey(size: .bits256)
    private var normalKeyReads = 0
    private var privateKeyReads = 0
    private var records: [[String: Any]] = []
    private var report: [String: Any] = [
        "verdict": "incomplete", "stage": "engine-startup", "scope": "actual private Chromium BrowserUI, state-triggered hide/show",
        "ownedProcessID": getpid(), "contentScope": "currentProcess", "permissionsRequested": false,
        "productQualified": false, "legacyWebKitOnly": ["#18cd78", "#fafafa", "#151515"].flatMap { css in [
            "Actual page paper follows the live " + css + " document background",
            "Actual page paper survives AppKit layer redraw for " + css
        ] }
    ]
    private(set) var exitCode: Int32 = 2

    init(_ location: MotionLocation, input: MotionInput) { self.location = location; self.input = input }

    func makeStore(isPrivate: Bool, engine: BrowserPageEngine) -> BrowserStore {
        let root = isPrivate ? location.privateMetadata : location.normalMetadata
        let store = BrowserStore(isPrivate: isPrivate, pageEngine: engine, dataRoot: root, keyProvider: { _ in
            if isPrivate { self.privateKeyReads += 1 }
            else { self.normalKeyReads += 1 }
            return self.key
        })
        store.preferences.onboardingCompleted = true; store.onboardingVisible = false
        store.preferences.automaticUpdateChecks = false
        store.preferences.suspendTabs = false; store.preferences.archiveAfterDays = 0
        var appearance = store.appearance; appearance.animationsEnabled = true; store.appearance = appearance
        return store
    }

    func run(_ runtime: ChromiumApplicationRuntime, _ events: ChromiumApplicationUIEvents) async {
        let previousWidth = UserDefaults.standard.object(forKey: "sidebarWidth")
        UserDefaults.standard.set(260.0, forKey: "sidebarWidth")
        defer {
            if let previousWidth { UserDefaults.standard.set(previousWidth, forKey: "sidebarWidth") }
            else { UserDefaults.standard.removeObject(forKey: "sidebarWidth") }
        }
        do {
            try await measure(runtime, events)
        } catch {
            report["error"] = String(describing: error)
            report["verdict"] = "incomplete"
            exitCode = 2
            fputs("Chromium sidebar motion: \(error)\n", stderr)
        }
        report["sharedCriteria"] = records
        report["normalStartup"] = ["keyReads": normalKeyReads,
            "metadataRootExists": FileManager.default.fileExists(atPath: location.normalMetadata.path),
            "scope": "ordinary startup with separate scratch metadata"]
        persistReport()
        if !runtime.requestQuit() {
            report["error"] = "Engine refused orderly quit"
            report["verdict"] = "incomplete"
            exitCode = 2
            persistReport()
        }
    }

    private func persistReport() {
        do { try writeJSON(report, "motion.json") }
        catch { exitCode = 2; fputs("Chromium sidebar motion receipt: \(error)\n", stderr) }
    }

    private func measure(_ runtime: ChromiumApplicationRuntime, _ events: ChromiumApplicationUIEvents) async throws {
        let host: AppDelegate = try await wait("ordinary Chromium startup", seconds: 40) {
            guard events.ui.phase == .running, runtime.application.engineIsReady, let host = events.ui.host,
                  host.windows.keys.contains(where: host.canPresentPrimaryWindow) else { return nil }
            return host
        }
        report["stage"] = "private-window"
        let normal = try await window(host, runtime, isPrivate: false)
        report["bootstrapNormalWindowID"] = normal.window.windowNumber
        host.openWindow(isPrivate: true)
        let own = try await window(host, runtime, isPrivate: true)
        report["ownedWindowID"] = own.window.windowNumber
        report["ownerID"] = own.session.pageBackendOwnerID.uuidString
        report["requestedOuterWindowSize"] = [1000, 650]
        own.window.setFrame(NSRect(origin: own.window.frame.origin, size: NSSize(width: 1000, height: 650)), display: true)
        own.window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        report["stage"] = "owned-document"
        let initialTabs = own.store.space.tabs.count
        let blank = input.page("/blank")
        let blanks = (0..<16).map { _ in own.store.newTab(url: blank, activate: false) }
        guard Set(blanks).count == 16, blanks.allSatisfy({ own.store.tab($0)?.url == blank.absoluteString }) else {
            throw MotionFailure.oracle("Could not seed the owned background tab records")
        }
        let page = input.page("/motion")
        let id = own.store.newTab(url: page)
        report["sidebarTabSeed"] = ["initial": initialTabs, "background": blanks.count, "observed": own.store.space.tabs.count]
        let document: Document = try await wait("owned Chromium marker page") {
            guard let tab = own.session.activePage, let presentation = own.store.pagePresentation(forTabID: id),
                  tab.committedDocumentCount > 0 else { return nil }
            let exact = Document(window: own, id: id, tab: tab, view: tab.view,
                                 presentation: presentation.identity, commit: tab.committedDocumentCount, url: page.absoluteString)
            return exact.isCurrent(in: host) ? exact : nil
        }
        guard let profile = document.tab.profile else { throw MotionFailure.oracle("Missing private native profile") }
        let profilePath = URL(fileURLWithPath: profile.path)
        guard profilePath.deletingLastPathComponent().path == location.engine.path,
              let profileID = EngineProfileDirectories.storageID(for: profilePath.lastPathComponent),
              profileID != own.store.activeProfileID else { throw MotionFailure.oracle("Invalid native private profile namespace") }
        report["privateProfileDirectory"] = profilePath.lastPathComponent
        normal.window.performClose(nil)
        _ = try await wait("ordinary bootstrap window retired") {
            normal.session.phase == .closed && normal.session.surface.isClosed && !normal.window.isVisible &&
                host.windows[normal.window] == nil && !runtime.application.windows.contains { $0 === normal.session } ? true : nil
        }
        report["bootstrapNormalClosed"] = true
        own.window.makeKeyAndOrderFront(nil)
        guard try await evaluate("typeof motionToken==='string' && !!document.querySelector('#draft')", document, host) as? Bool == true,
              try await evaluate("(()=>{\n" + SidebarMotionScene.dirtySeed + "\nreturn true;\n})()", document, host) as? Bool == true,
              try await evaluate(SidebarMotionScene.markers, document, host) as? Bool == true else {
            throw MotionFailure.oracle("Owned fixture did not establish original marker and draft stimulus")
        }
        let initial = try await evaluate(SidebarMotionScene.draftState, document, host) as? [String: Any]
        let token = initial?["token"] as? String
        check(own.window.isVisible && own.window.isKeyWindow, "Uses the actual shown production primary window")
        check(!NSWorkspace.shared.accessibilityDisplayShouldReduceMotion && own.store.appearance.animationsEnabled,
              "Normal sidebar motion is enabled in the disposable process")
        check(token?.isEmpty == false && initial?["draft"] as? String == "Actual unsaved draft" && initial?["dirty"] as? Bool == true,
              "Begins with a live document and genuinely dirty form")

        report["stage"] = "calibration"
        let observer = MotionFrames(streamTelemetryEnabled: false)
        let capture = try await SidebarMotionCapture.make(window: own.window, observer: observer)
        let geometry = pageGeometry(document)
        report["initialGeometry"] = geometry
        report["captureWindowRect"] = NSStringFromRect(capture.owned.frame)
        report["captureConfiguration"] = ["width": capture.configuration.width, "height": capture.configuration.height,
            "minimumFrameInterval": CMTimeGetSeconds(capture.configuration.minimumFrameInterval),
            "queueDepth": capture.configuration.queueDepth, "showsCursor": capture.configuration.showsCursor,
            "pixelFormat": capture.configuration.pixelFormat]
        report["screenRecordingStateBefore"] = capture.permissionBefore
        defer { report["screenRecordingStateUnchanged"] = CGPreflightScreenCaptureAccess() == capture.permissionBefore }
        guard capture.owned.frame.size == NSSize(width: 1000, height: 650),
              capture.configuration.width == 600, capture.configuration.height == 390 else {
            if let rejected = try? await still("pinned-reference", capture, document, host) { report["images"] = [rejected] }
            throw MotionFailure.oracle("Whole SCWindow geometry is not 1000 by 650 points")
        }
        var calibration = try await evaluate(SidebarMotionScene.markerCalibration, document, host) as? [String: Any] ?? [:]
        calibration["pageZoom"] = document.tab.zoomFactor; calibration["magnification"] = document.tab.pinchScale
        try writeJSON(calibration, "marker-calibration.json")
        let insets: (right: Double, bottom: Double)
        do { insets = try markerInsets(calibration, document: document) }
        catch {
            if let rejected = try? await still("pinned-reference", capture, document, host) { report["images"] = [rejected] }
            throw error
        }
        calibration["expectedRightCSSInsetWithScrollbar"] = insets.right
        calibration["expectedBottomCSSInsetWithScrollbar"] = insets.bottom
        try writeJSON(calibration, "marker-calibration.json")
        let pinned = try await still("pinned-reference", capture, document, host, markerInsets: insets)
        report["images"] = [pinned]
        let pinnedAligned = pinned["aligned"] as? Bool == true
        report["pinnedReferenceAligned"] = pinnedAligned
        report["pinnedReferenceRulerReadable"] = pinned["rulerReadable"] as? Bool == true

        report["stage"] = "temporal-stream"
        try await Task.sleep(for: .milliseconds(SidebarMotionScene.preludeMilliseconds))
        let baseline = SidebarRunLoopTelemetry.hostTime()
        observer.setPhase("pinned-start", at: baseline)
        var events: [[String: Any]] = [["phase": "pinned-start", "hostTime": baseline, "targetPinned": true]]
        var endpoints: [[String: Any]] = []
        try await capture.stream.startCapture()
        var phaseError: Error?
        do {
            for (name, visible) in SidebarMotionScene.phases {
                if name != "pinned-start" {
                    let stamp = SidebarRunLoopTelemetry.hostTime()
                    observer.setPhase(name, at: stamp)
                    events.append(["phase": name, "hostTime": stamp, "targetPinned": visible])
                }
                own.store.sidebarVisible = visible
                try await Task.sleep(for: .milliseconds(SidebarMotionScene.holdMilliseconds))
                let rect = own.window.contentView?.convert(document.view.bounds, from: document.view) ?? .zero
                check(abs(rect.minX - (visible ? 268 : 8)) <= 1, "\(name) reaches the intended native page position")
                var state: [String: Any]?
                if document.isCurrent(in: host) {
                    do { state = try await evaluate(SidebarMotionScene.draftState, document, host) as? [String: Any] }
                    catch { if document.isCurrent(in: host) { throw error } }
                }
                let same = token != nil && state?["token"] as? String == token &&
                    state?["draft"] as? String == "Actual unsaved draft" && state?["dirty"] as? Bool == true
                check(same, "\(name) retains the original live document and unsaved draft")
                endpoints.append(["phase": name, "geometry": pageGeometry(document), "sameDocumentAndDraft": same])
            }
        } catch { phaseError = error }
        do { try await capture.stream.stopCapture() }
        catch { if phaseError == nil { phaseError = error } }
        capture.queue.sync {}
        let (samples, errors) = observer.result()
        let integrity = observer.integrity()
        report["captureIntegrity"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(integrity))
        report["streamErrors"] = errors
        report["events"] = events; report["endpoints"] = endpoints
        report["lastStreamPresentation"] = samples.last?.time ?? -1
        try writeJSON(SidebarMotionEvidence.paintFrames(samples), "paint-frames.json")
        var pixelChecks: [(Bool, String)] = []
        report["metrics"] = SidebarMotionPixelOracle.evaluate(samples: samples, width: capture.configuration.width,
            height: capture.configuration.height, marked: true, markerRightInset: insets.right,
            markerBottomInset: insets.bottom) { pixelChecks.append(($0, $1)) }
        report["completeSampleCriteria"] = pixelChecks.map { ["id": $0.1, "passed": $0.0] }
        let context = CIContext(options: [.useSoftwareRenderer: true])
        var images = [pinned] + (try SidebarMotionEvidence.retainedImages(samples, context: context, output: location.capture))
        report["images"] = images
        if let phaseError { throw phaseError }
        report["stage"] = "restored-still"
        images.append(try await still("post-stream-restored", capture, document, host))
        report["images"] = images
        let permissionUnchanged = CGPreflightScreenCaptureAccess() == capture.permissionBefore
        report["screenRecordingStateUnchanged"] = permissionUnchanged
        check(errors.isEmpty, "Owned compositor stream stops without an asynchronous error")
        check(permissionUnchanged, "Capture permission remains unchanged without requesting desktop access")
        let privateRootExists = FileManager.default.fileExists(atPath: location.privateMetadata.path)
        let privateOK = privateKeyReads == 0 && !privateRootExists
        report["privateStoreCriterion"] = ["id": "Private Chromium motion store never requests a saved-data key or creates its metadata root",
            "passed": privateOK, "keyReads": privateKeyReads, "metadataRootExists": privateRootExists]
        for (passed, id) in pixelChecks { check(passed, id) }
        guard records.count == 33, integrity.completeSeen == integrity.accepted, integrity.invalidComplete == 0,
              integrity.overflow == 0, integrity.retentionFailures == 0,
              zip(samples, samples.dropFirst()).allSatisfy({ $0.time < $1.time }) else {
            throw MotionFailure.oracle("Incomplete original capture sample population or invalid PTS")
        }
        let passed = records.allSatisfy { $0["passed"] as? Bool == true } && privateOK && pinnedAligned
        report["verdict"] = passed ? "measured-pass" : "measured-red"
        report["stage"] = "complete"
        exitCode = passed ? 0 : 1
    }

    private func markerInsets(_ calibration: [String: Any], document: Document) throws -> (right: Double, bottom: Double) {
        let windowRect = document.view.convert(document.view.bounds, to: nil)
        guard document.tab.zoomFactor == 1, document.tab.pinchScale == 1,
              let innerWidth = calibration["innerWidth"] as? Double, let clientWidth = calibration["clientWidth"] as? Double,
              let innerHeight = calibration["innerHeight"] as? Double, let clientHeight = calibration["clientHeight"] as? Double,
              let right = calibration["right"] as? Double, let bottom = calibration["bottom"] as? Double,
              calibration["scale"] as? Double == 1, calibration["rightWidth"] as? Double == 8,
              calibration["bottomHeight"] as? Double == 8,
              abs(clientWidth - right - 12) <= 0.5, abs(clientHeight - bottom - 12) <= 0.5,
              (0...30).contains(innerWidth - clientWidth), (0...30).contains(innerHeight - clientHeight),
              abs(windowRect.minX - 268) <= 1, abs(windowRect.maxX - 992) <= 1, abs(windowRect.minY - 8) <= 1,
              abs(windowRect.width - innerWidth) <= 1, abs(windowRect.height - innerHeight) <= 1 else {
            throw MotionFailure.oracle("Marked Chromium viewport needs original unit scale, aperture, and literal CSS insets")
        }
        return (12 + innerWidth - clientWidth, 12 + innerHeight - clientHeight)
    }

    private func window(_ host: AppDelegate, _ runtime: ChromiumApplicationRuntime, isPrivate: Bool) async throws -> Window {
        try await wait("actual \(isPrivate ? "private" : "normal") primary window") {
            guard let window = NSApp.keyWindow, host.activeBrowserWindow === window, window.isVisible,
                  let store = host.windows[window], store.pageEngine == .chromium, store.isPrivate == isPrivate,
                  host.canPresentPrimaryWindow(window), !store.awaitingInitialMetadata,
                  let session = runtime.application.windows.first(where: {
                      $0.surface.nativeWindow === window && $0.phase == .open && $0.isPrivate == isPrivate
                  }), session.pageBackendOwnerID == store.pageSourceOwnerID else { return nil }
            return Window(window: window, store: store, session: session)
        }
    }

    private func still(_ name: String, _ capture: SidebarMotionCapture, _ document: Document, _ host: AppDelegate,
                       markerInsets: (right: Double, bottom: Double)? = nil) async throws -> [String: Any] {
        let owner = document.window
        func windowIsCurrent() -> Bool {
            host.windows[owner.window] === owner.store && owner.session.phase == .open && owner.window.isVisible &&
                owner.session.surface.nativeWindow === owner.window && CGWindowID(owner.window.windowNumber) == capture.owned.windowID
        }
        let started = SidebarRunLoopTelemetry.hostTime()
        let windows = try await SCShareableContent.currentProcess
        guard let selected = windows.windows.first(where: {
            $0.windowID == capture.owned.windowID && $0.owningApplication?.processID == capture.pid
        }), windowIsCurrent(), selected.frame.size == capture.owned.frame.size else {
            throw MotionFailure.missingOwnedWindow
        }
        let image = try await SCScreenshotManager.captureImage(
            contentFilter: SCContentFilter(desktopIndependentWindow: selected), configuration: capture.configuration)
        guard image.width == capture.configuration.width, image.height == capture.configuration.height,
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw MotionFailure.oracle("Independent full-window still differs from original capture dimensions")
        }
        let completed = SidebarRunLoopTelemetry.hostTime()
        let digest = SHA256.hash(data: png).map { String(format: "%02x", $0) }.joined()
        try png.write(to: location.capture.appendingPathComponent(name + ".png"), options: .atomic)
        var evidence: [String: Any] = ["file": name + ".png", "phase": name, "method": "SCScreenshotManager.desktopIndependentWindow",
            "contentScope": "currentProcess", "permissionsRequested": false, "ownedProcessID": capture.pid,
            "ownedWindowID": selected.windowID, "captureStarted": started, "captureCompleted": completed,
            "width": image.width, "height": image.height, "sha256": digest,
            "windowRect": NSStringFromRect(selected.frame), "sameDocument": document.isCurrent(in: host),
            "screenRecordingStateUnchanged": CGPreflightScreenCaptureAccess() == capture.permissionBefore]
        if let markerInsets {
            let pixels = try rawStillPixels(png, width: image.width, height: image.height)
            let bottomInset = Int((Double(image.width) * 8.0 / 1000.0).rounded())
            let rightGap = pixels.headerRight - pixels.pageRight
            let bottomGap = image.height - 1 - bottomInset - pixels.pageBottom
            evidence["pixels"] = ["left": pixels.edge, "right": pixels.pageRight, "bottom": pixels.pageBottom,
                                  "headerRight": pixels.headerRight, "rightMarker": pixels.rightMarker, "bottomMarker": pixels.bottomMarker,
                                  "rightGap": rightGap, "bottomGap": bottomGap]
            evidence["rulerReadable"] = pixels.headerRight >= 0
            let scale = Double(image.width) / 1000.0
            let expectedRuler = (1000.0 - 8) * scale
            evidence["expectedRulerRight"] = expectedRuler
            evidence["aligned"] = pixels.edge >= 0 && pixels.headerRight >= 0 &&
                abs(Double(pixels.headerRight) - expectedRuler) <= 2 && rightGap <= 2 && pixels.pageBottom >= 0 &&
                bottomGap <= 2 && pixels.rightMarker >= 0 && pixels.bottomMarker >= 0 &&
                abs(Double(pixels.rightMarker) - (Double(pixels.headerRight) - markerInsets.right * scale)) <= 2 &&
                abs(Double(pixels.bottomMarker) - (Double(image.height - 1) - (8 + markerInsets.bottom) * scale)) <= 2
        }
        try writeJSON(evidence, name + ".json")
        guard windowIsCurrent() else { throw MotionFailure.oracle("Still lost its original Chromium window") }
        return evidence
    }

    private func rawStillPixels(_ data: Data, width: Int, height: Int) throws -> SidebarMotionPixels {
        guard let bitmap = NSBitmapImageRep(data: data), bitmap.pixelsWide == width, bitmap.pixelsHigh == height,
              bitmap.bitsPerSample == 8, bitmap.samplesPerPixel == (bitmap.hasAlpha ? 4 : 3),
              bitmap.colorSpace.colorSpaceModel == .rgb else { throw MotionFailure.oracle("Unable to decode original pinned pixels") }
        let offset = bitmap.hasAlpha && bitmap.bitmapFormat.contains(.alphaFirst) ? 1 : 0
        var pixel = Array(repeating: 0, count: bitmap.samplesPerPixel)
        var bgra = Array(repeating: UInt8(0), count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                bitmap.getPixel(&pixel, atX: x, y: y)
                let index = (y * width + x) * 4
                bgra[index] = UInt8(pixel[offset + 2]); bgra[index + 1] = UInt8(pixel[offset + 1])
                bgra[index + 2] = UInt8(pixel[offset])
            }
        }
        return bgra.withUnsafeBufferPointer {
            SidebarMotionPixels.scan($0.baseAddress, width: width, height: height, stride: width * 4)
        }
    }

    private func pageGeometry(_ document: Document) -> [String: Any] {
        let view = document.view, window = document.window.window
        return ["windowFrame": NSStringFromRect(window.frame), "contentRect": NSStringFromRect(window.contentView?.bounds ?? .zero),
            "pageWindowRect": NSStringFromRect(view.convert(view.bounds, to: nil)), "viewFrame": NSStringFromRect(view.frame),
            "viewBounds": NSStringFromRect(view.bounds), "hostFrame": NSStringFromRect(view.superview?.frame ?? .zero),
            "hostBounds": NSStringFromRect(view.superview?.bounds ?? .zero), "backingScale": window.backingScaleFactor]
    }

    private func evaluate(_ expression: String, _ document: Document, _ host: AppDelegate) async throws -> Any {
        guard !EngineNativeEvents.isDelivering, document.isCurrent(in: host) else {
            throw MotionFailure.oracle("Document read lost the exact Chromium page")
        }
        let data: Data = try await withCheckedThrowingContinuation { continuation in
            let reply = MotionReply(continuation)
            reply.watchdog = Task { @MainActor in
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                reply.resolve(.failure(MotionFailure.timeout("bounded Ardia marker read")))
            }
            document.tab.evaluate("post(" + expression + ");") { json in
                MainActor.assumeIsolated {
                    EngineNativeEvents.scheduleAfterDelivery {
                        guard let json, json.utf8.count <= 4096 else {
                            reply.resolve(.failure(MotionFailure.oracle("Invalid Ardia marker response")))
                            return
                        }
                        reply.resolve(.success(Data(json.utf8)))
                    }
                }
            }
        }
        guard document.isCurrent(in: host) else { throw MotionFailure.oracle("Document changed during Ardia read") }
        return try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
    }

    private func check(_ value: Bool, _ id: String) {
        records.append(["id": id, "passed": value])
        print("\(value ? "PASS" : "FAIL"): \(id)")
    }

    private func writeJSON(_ value: Any, _ name: String) throws {
        try JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys])
            .write(to: location.capture.appendingPathComponent(name), options: .atomic)
    }

    private func wait<T>(_ label: String, seconds: Int = 12, _ observe: () -> T?) async throws -> T {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(seconds))
        while clock.now < deadline {
            if let result = observe() { return result }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw MotionFailure.timeout(label)
    }
}

let status: Int32 = MainActor.assumeIsolated {
    do {
        let location = try MotionLocation.inherited(ProcessInfo.processInfo.environment)
        let launch = try EngineLaunchPlan(arguments: CommandLine.arguments, dataRoot: location.engine)
        if launch.role == .helper {
            return try ChromiumApplicationRuntime(arguments: CommandLine.arguments, dataRoot: location.engine,
                                                  engineStorage: .alcoveDerivedV1) { _ in
                throw MotionFailure.oracle("A helper attempted to initialize the motion diagnostic UI")
            }.run()
        }
        guard #available(macOS 15.4, *), CaptureRuntime.qualified() else {
            throw MotionFailure.oracle("Requires qualified hosted macOS 26 ARM64 and Xcode/SDK 26.5")
        }
        let fixture = try ChromiumSidebarMotion(location, input: MotionInput.read(location))
        let runtime = try ChromiumApplicationRuntime(arguments: CommandLine.arguments, dataRoot: location.engine,
                                                       engineStorage: .alcoveDerivedV1) { runtime in
            let events = try ChromiumApplicationUIEvents(runtime: runtime,
                makeServices: { ChromiumPreviewServices(runtime: runtime, ui: $0) },
                openURLs: { ChromiumPreviewServices.open($0, in: $1) }, openArguments: { _, _ in },
                makeStore: { fixture.makeStore(isPrivate: $0, engine: $1) })
            Task { @MainActor in await fixture.run(runtime, events) }
            return events
        }
        let result = try runtime.run()
        return result == 0 ? fixture.exitCode : 2
    } catch {
        fputs("Chromium sidebar motion startup: \(error)\n", stderr)
        return 2
    }
}
exit(status)
