import AppKit
import WebKit

// Diagnostic spike: stock public AppKit/WebKit only. This app observes media;
// it never calls native pause/suspend/resume or changes playback policy.
private struct ControlError: Error, CustomStringConvertible {
    let description: String
}

@MainActor private final class Reply<T: Sendable> {
    var continuation: CheckedContinuation<T, Error>?
    var timer: Task<Void, Never>?
    init(_ continuation: CheckedContinuation<T, Error>) { self.continuation = continuation }
    func finish(_ result: Result<T, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        timer?.cancel()
        timer = nil
        continuation.resume(with: result)
    }
}

@MainActor private final class Control: NSObject, WKScriptMessageHandler {
    private var caseID = "initializing"
    private var sequence = 0
    private var setupFailures = 0
    private var observationFailures = 0
    private var completedCases = 0
    private var documentIDs: Set<String> = []
    private let started = ProcessInfo.processInfo.systemUptime

    func emit(_ kind: String, _ fields: [String: Any] = [:]) {
        sequence += 1
        var record = fields
        record["kind"] = kind
        record["case"] = caseID
        record["sequence"] = sequence
        record["hostElapsedSeconds"] = ProcessInfo.processInfo.systemUptime - started
        record["pid"] = ProcessInfo.processInfo.processIdentifier
        guard let data = try? JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]),
              let line = String(data: data, encoding: .utf8) else {
            fputs("Unable to encode diagnostic record\n", stderr)
            exit(3)
        }
        print(line)
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        emit("pageEvent", ["event": message.body])
    }

    private func bounded<T: Sendable>(_ label: String, seconds: Double = 3,
                            _ start: (@escaping (Result<T, Error>) -> Void) -> Void) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            let reply = Reply(continuation)
            reply.timer = Task { @MainActor in
                do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
                reply.finish(.failure(ControlError(description: "\(label) exceeded \(seconds)s")))
            }
            start { reply.finish($0) }
        }
    }

    private func javascript(_ web: WKWebView, _ code: String) async throws -> Any {
        let data: Data = try await bounded("evaluateJavaScript") { done in
            web.evaluateJavaScript(code) { value, error in
                if let error { done(.failure(error)) }
                else {
                    do { done(.success(try JSONSerialization.data(withJSONObject: value ?? NSNull(), options: [.fragmentsAllowed]))) }
                    catch { done(.failure(error)) }
                }
            }
        }
        return try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
    }

    private func pagePlay(_ web: WKWebView) async -> [String: Any] {
        let before = ProcessInfo.processInfo.systemUptime
        do {
            let result: Bool = try await bounded("HTMLMediaElement.play() promise", seconds: 5) { done in
                web.callAsyncJavaScript("await document.getElementById('player').play(); return true;", arguments: [:], in: nil, in: .page, completionHandler: { result in
                    switch result {
                    case .success(let value):
                        if let value = value as? Bool { done(.success(value)) }
                        else { done(.failure(ControlError(description: "Unexpected page-play return value"))) }
                    case .failure(let error): done(.failure(error))
                    }
                })
            }
            return ["settled": "fulfilled", "result": result, "elapsedSeconds": ProcessInfo.processInfo.systemUptime - before]
        } catch {
            return ["settled": "rejectedOrTimedOut", "error": String(describing: error), "elapsedSeconds": ProcessInfo.processInfo.systemUptime - before]
        }
    }

    private func native(_ web: WKWebView) async throws -> [String: Any] {
        let state: WKMediaPlaybackState = try await bounded("requestMediaPlaybackState") { done in
            web.requestMediaPlaybackState { done(.success($0)) }
        }
        let name: String
        switch state {
        case .none: name = "none"
        case .playing: name = "playing"
        case .paused: name = "paused"
        case .suspended: name = "suspended"
        @unknown default: name = "unknown"
        }
        return ["rawValue": state.rawValue, "name": name]
    }

    private func eventually(_ label: String, seconds: Double = 12,
                            _ condition: () async throws -> Bool) async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + seconds
        while ProcessInfo.processInfo.systemUptime < deadline {
            if try await condition() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw ControlError(description: "\(label) was not established within \(seconds)s")
    }

    private let snapshotJS = """
    (() => {
      const a = document.getElementById('player');
      if (!a) return {missingPlayer:true, visibilityState:document.visibilityState};
      return {paused:a.paused,currentTime:a.currentTime,readyState:a.readyState,
        ended:a.ended,muted:a.muted,volume:a.volume,duration:Number.isFinite(a.duration)?a.duration:null,
        loop:a.loop,networkState:a.networkState,errorCode:a.error?.code ?? null,
        visibilityState:document.visibilityState,documentHidden:document.hidden,
        documentID:window.ownedDocument ?? null,href:location.href,
        pagePerformanceMS:performance.now(),eventCount:window.__stockEventCount ?? 0};
    })()
    """

    private let eventJS = """
    (() => {
      window.__stockEventCount = 0;
      function record(e) {
        const a = document.getElementById('player');
        if (e.type !== 'visibilitychange' && e.target !== a) return;
        window.__stockEventCount++;
        window.webkit.messageHandlers.stockAudio.postMessage({
          type:e.type,caseID:'__CASE_ID__',sequence:window.__stockEventCount,pagePerformanceMS:performance.now(),
          eventTrusted:e.isTrusted,paused:a?.paused ?? null,currentTime:a?.currentTime ?? null,
          readyState:a?.readyState ?? null,ended:a?.ended ?? null,
          muted:a?.muted ?? null,volume:a?.volume ?? null,
          visibilityState:document.visibilityState,documentHidden:document.hidden
        });
      }
      for (const type of ['play','playing','pause','waiting','stalled','suspend',
          'canplay','canplaythrough','emptied','ended','error','abort','loadedmetadata',
          'loadeddata','durationchange','volumechange','seeking','seeked','timeupdate',
          'visibilitychange']) document.addEventListener(type, record, true);
    })()
    """

    private func sample(_ web: WKWebView, window: NSWindow, phase: String) async throws -> [String: Any] {
        let began = ProcessInfo.processInfo.systemUptime
        guard let dom = try await javascript(web, snapshotJS) as? [String: Any] else {
            throw ControlError(description: "DOM snapshot was not an object")
        }
        let record: [String: Any] = [
            "phase": phase, "dom": dom, "native": try await native(web),
            "appActive": NSApp.isActive, "windowKey": window.isKeyWindow,
            "windowVisible": window.isVisible, "webHasWindow": web.window != nil,
            "webInControlWindow": web.window === window, "webHasSuperview": web.superview != nil,
            "sampleSpanSeconds": ProcessInfo.processInfo.systemUptime - began
        ]
        emit("sample", record)
        return dom
    }

    // Every interval logs actual times, including wraparound on the one-second loop.
    // "changed" means an observed clock difference, not a playback correctness verdict.
    private func clockWindow(_ web: WKWebView, window: NSWindow, phase: String,
                             intervals: Int) async throws -> Bool {
        var clocks: [Double] = []
        var identity: String?
        for index in 0...intervals {
            if index > 0 { try await Task.sleep(for: .milliseconds(220)) }
            let dom = try await sample(web, window: window, phase: "\(phase).\(index)")
            guard let time = dom["currentTime"] as? Double, time.isFinite,
                  let documentID = dom["documentID"] as? String else {
                throw ControlError(description: "Missing finite media clock or owned document identity")
            }
            if let identity, identity != documentID {
                throw ControlError(description: "Document identity changed within \(phase)")
            }
            identity = documentID
            clocks.append(time)
            guard NSApp.isActive, window.isKeyWindow, window.isVisible else {
                throw ControlError(description: "Foreground active/key/visible condition lost in \(phase)")
            }
        }
        let changed = zip(clocks, clocks.dropFirst()).contains { abs($0 - $1) > 0.025 }
        emit("clockWindow", ["phase": phase, "times": clocks, "clockChanged": changed,
                             "thresholdSeconds": 0.025, "documentID": identity ?? "missing"])
        return changed
    }

    private func exercise(address: URL, volume: Double, detach: Bool) async {
        caseID = "volume-\(volume)-\(detach ? "detach-remount" : "mounted")"
        var setupComplete = false
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        // All other stock WKWebViewConfiguration defaults are deliberately retained.
        configuration.userContentController.add(self, name: "stockAudio")
        configuration.userContentController.addUserScript(WKUserScript(source: eventJS.replacingOccurrences(of: "__CASE_ID__", with: caseID), injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 900, height: 600), configuration: configuration)
        web.autoresizingMask = [.width, .height]
        let root = NSView(frame: web.frame)
        let window = NSWindow(contentRect: NSRect(x: 70, y: 90, width: 900, height: 600),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "Stock WKWebView audio control: \(caseID)"
        window.contentView = root
        root.addSubview(web)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        defer {
            // Stop only during teardown, after every diagnostic observation.
            web.stopLoading()
            configuration.userContentController.removeScriptMessageHandler(forName: "stockAudio")
            web.removeFromSuperview()
            window.contentView = nil
            window.close()
        }
        emit("caseStart", ["volume": volume, "detach": detach, "url": address.absoluteString,
                           "dataStore": "nonPersistent", "nativePlaybackMutations": false,
                           "mediaTypesRequiringUserActionRaw": configuration.mediaTypesRequiringUserActionForPlayback.rawValue])
        do {
            try await eventually("foreground window") { NSApp.isActive && window.isKeyWindow }
            web.load(URLRequest(url: address))
            try await eventually("fresh owned page") {
                guard !web.isLoading, web.url == address, web.window === window else { return false }
                return try await self.javascript(web, "typeof window.ownedDocument === 'string' && !!document.getElementById('player')") as? Bool == true
            }
            guard let identity = try await javascript(web, "window.ownedDocument") as? String else {
                throw ControlError(description: "Owned document identity unavailable")
            }
            guard documentIDs.insert(identity).inserted else {
                throw ControlError(description: "Fresh case reused a prior document identity")
            }
            _ = try await javascript(web, "document.getElementById('player').volume=\(volume); true;")
            let play = await pagePlay(web)
            emit("initialPagePlay", play)
            guard play["settled"] as? String == "fulfilled" else {
                throw ControlError(description: "Initial page play did not fulfill")
            }
            try await eventually("decoded playing DOM") {
                try await self.javascript(web, "!document.getElementById('player').paused && document.getElementById('player').readyState >= 2") as? Bool == true
            }
            let initialDOM = try await sample(web, window: window, phase: "configuredInitialDOM")
            guard let actualVolume = initialDOM["volume"] as? Double, abs(actualVolume - volume) < 0.000000001,
                  initialDOM["muted"] as? Bool == false, initialDOM["loop"] as? Bool == true else {
                throw ControlError(description: "Requested volume, default unmuted state, or looping fixture was not established")
            }
            guard try await clockWindow(web, window: window, phase: "beforeTransition", intervals: 3) else {
                throw ControlError(description: "Actual decoded media clock did not change before transition")
            }
            setupComplete = true
            emit("setupComplete", ["documentID": identity])
            _ = try await sample(web, window: window, phase: "immediatelyBeforeTransition")
            if detach { web.removeFromSuperview() }
            emit("transition", ["action": detach ? "removeFromSuperview" : "remainMounted",
                                "webHasWindowImmediately": web.window != nil])
            _ = try await clockWindow(web, window: window, phase: "afterTransition", intervals: 14)
            guard try await javascript(web, "window.ownedDocument") as? String == identity else {
                throw ControlError(description: "Original document identity was not retained after transition")
            }
            if detach {
                root.addSubview(web)
                web.frame = root.bounds
                emit("transition", ["action": "remountOriginalView", "webHasWindowImmediately": web.window != nil])
            } else { emit("transition", ["action": "remainMountedForMatchedRemountPhase"]) }
            _ = try await clockWindow(web, window: window, phase: "afterRemountOrMatchedControl", intervals: 5)
            emit("explicitPagePlay", await pagePlay(web))
            _ = try await clockWindow(web, window: window, phase: "afterExplicitPagePlay", intervals: 5)
            guard try await javascript(web, "window.ownedDocument") as? String == identity else {
                throw ControlError(description: "Original document identity was not retained at case end")
            }
            completedCases += 1
            emit("caseComplete", ["observationsComplete": true, "playbackSemanticsVerdict": "notAssigned"])
        } catch {
            if setupComplete { observationFailures += 1 } else { setupFailures += 1 }
            emit(setupComplete ? "observationFailure" : "setupFailure", ["error": String(describing: error)])
            _ = try? await sample(web, window: window, phase: "failureSnapshot")
        }
    }

    func run() async -> Int32 {
        guard let raw = ProcessInfo.processInfo.environment["STOCK_AUDIO_CONTROL_URL"],
              let address = URL(string: raw), address.scheme == "http", address.host == "127.0.0.1",
              address.port != nil, address.path == "/", address.query == nil, address.fragment == nil else {
            emit("setupFailure", ["error": "STOCK_AUDIO_CONTROL_URL must be an owned http://127.0.0.1:PORT/ URL"])
            return 2
        }
        emit("controlStart", ["os": ProcessInfo.processInfo.operatingSystemVersionString,
                              "fixtureURL": address.absoluteString, "caseCount": 4,
                              "diagnosticOnly": true])
        for volume in [0.0, 0.001] {
            for detach in [false, true] { await exercise(address: address, volume: volume, detach: detach) }
        }
        caseID = "summary"
        let exitCode: Int32 = setupFailures > 0 ? 2 : (observationFailures > 0 || completedCases != 4 ? 3 : 0)
        emit("summary", ["completedCases": completedCases, "setupFailures": setupFailures,
                         "observationFailures": observationFailures, "exitCode": exitCode,
                         "observationsComplete": exitCode == 0, "playbackSemanticsVerdict": "notAssigned"])
        return exitCode
    }
}

@main @MainActor private struct StockAudioControl {
    static func main() {
        setbuf(stdout, nil)
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let control = Control()
        Task { @MainActor in exit(await control.run()) }
        app.run()
        fputs("NSApplication.run ended before the diagnostic summary\n", stderr)
        exit(3)
    }
}
