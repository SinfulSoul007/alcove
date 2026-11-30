import AppKit
import WebKit

private struct InventoryError: Error, CustomStringConvertible { let description: String }

@MainActor private final class InventoryReply<T: Sendable> {
    var continuation: CheckedContinuation<T, Error>?
    var timer: Task<Void, Never>?
    init(_ continuation: CheckedContinuation<T, Error>) { self.continuation = continuation }
    func finish(_ result: Result<T, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        timer?.cancel(); timer = nil
        continuation.resume(with: result)
    }
}

@MainActor private final class InventoryControl {
    private let store = WKWebsiteDataStore.nonPersistent()
    private var views: [(id: String, web: WKWebView)] = []
    private var documentIDs: [String: String] = [:]
    private let root = NSView(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
    private let window = NSWindow(contentRect: NSRect(x: 70, y: 90, width: 900, height: 600),
                                  styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    private let started = ProcessInfo.processInfo.systemUptime
    private var sequence = 0
    private var phasesCompleted = 0
    private var setupComplete = false

    private func emit(_ kind: String, _ fields: [String: Any] = [:]) {
        sequence += 1
        var record = fields
        record["kind"] = kind
        record["sequence"] = sequence
        record["pid"] = ProcessInfo.processInfo.processIdentifier
        record["elapsedSeconds"] = ProcessInfo.processInfo.systemUptime - started
        guard let data = try? JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else { exit(3) }
        print(text)
    }

    private func bounded<T: Sendable>(_ label: String, seconds: Double = 3,
                                     _ start: (@escaping (Result<T, Error>) -> Void) -> Void) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            let reply = InventoryReply(continuation)
            reply.timer = Task { @MainActor in
                do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
                reply.finish(.failure(InventoryError(description: "\(label) exceeded \(seconds)s")))
            }
            start { reply.finish($0) }
        }
    }

    private func js(_ web: WKWebView, _ script: String) async throws -> Any {
        let data: Data = try await bounded("JavaScript callback") { reply in
            web.evaluateJavaScript(script) { value, error in
                if let error { reply(.failure(error)); return }
                do { reply(.success(try JSONSerialization.data(withJSONObject: value ?? NSNull(), options: [.fragmentsAllowed]))) }
                catch { reply(.failure(error)) }
            }
        }
        return try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
    }

    private func native(_ web: WKWebView) async throws -> [String: Any] {
        let state: WKMediaPlaybackState = try await bounded("native playback callback") { reply in
            web.requestMediaPlaybackState { reply(.success($0)) }
        }
        let name: String
        switch state {
        case .none: name = "none"
        case .playing: name = "playing"
        case .paused: name = "paused"
        case .suspended: name = "suspended"
        @unknown default: name = "unknown"
        }
        return ["raw": state.rawValue, "name": name]
    }

    private func eventually(_ label: String, _ condition: () async throws -> Bool) async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + 12
        while ProcessInfo.processInfo.systemUptime < deadline {
            if try await condition() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw InventoryError(description: "\(label) not established within 12s")
    }

    private let eventsJS = """
    window.__inventoryCounts = {};
    window.__inventoryEvents = [];
    for (const type of ['play','playing','pause','timeupdate','ended','error','visibilitychange']) {
      document.addEventListener(type, e => {
        if (e.type !== 'visibilitychange' && !(e.target instanceof HTMLMediaElement)) return;
        window.__inventoryCounts[type] = (window.__inventoryCounts[type] ?? 0) + 1;
        window.__inventoryEvents.push({type,timeMS:performance.now(),trusted:e.isTrusted,
          paused:e.target?.paused ?? null,currentTime:e.target?.currentTime ?? null,
          visibility:document.visibilityState});
      },true);
    }
    """

    private let snapshotJS = """
    (() => {
      let audioSessionState;
      try { audioSessionState = navigator.audioSession?.state ?? 'unsupported'; }
      catch (error) { audioSessionState = 'read-error: ' + String(error); }
      return {documentID:window.ownedDocument ?? null,href:location.href,
        visibility:document.visibilityState,hidden:document.hidden,
        pageTimeMS:performance.now(),audioSessionState,
        eventCounts:window.__inventoryCounts ?? {},events:window.__inventoryEvents ?? [],
        webAudio:window.ownedGraph ? {state:window.ownedGraph.context.state,time:window.ownedGraph.context.currentTime} : null,
        media:[...document.querySelectorAll('audio,video')].map(a => ({id:a.id,
          paused:a.paused,currentTime:a.currentTime,readyState:a.readyState,ended:a.ended,
          volume:a.volume,muted:a.muted,loop:a.loop,duration:Number.isFinite(a.duration)?a.duration:null,
          playedRanges:[...Array(a.played.length)].map((_,i)=>[a.played.start(i),a.played.end(i)]),
          errorCode:a.error?.code ?? null}))};
    })()
    """

    private func makeView(_ id: String) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = store
        configuration.userContentController.addUserScript(WKUserScript(source: eventsJS, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let web = WKWebView(frame: root.bounds, configuration: configuration)
        web.autoresizingMask = [.width, .height]
        views.append((id, web))
        emit("viewCreated", ["viewID": id, "objectID": String(describing: ObjectIdentifier(web)),
                             "sharedStore": web.configuration.websiteDataStore === store,
                             "storeID": String(describing: ObjectIdentifier(store)),
                             "userActionPolicyRaw": configuration.mediaTypesRequiringUserActionForPlayback.rawValue])
        return web
    }

    private func foreground(_ web: WKWebView, id: String) {
        for item in views { item.web.removeFromSuperview() }
        web.frame = root.bounds; root.addSubview(web)
        window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
        emit("foreground", ["viewID": id])
    }

    private func rememberDocument(_ web: WKWebView, id: String, media: Bool) async throws {
        try await eventually("loaded \(id)") {
            guard !web.isLoading else { return false }
            let predicate = media
                ? "typeof window.ownedDocument==='string' && document.getElementById('player')?.readyState >= 2"
                : "typeof window.ownedDocument==='string' && document.querySelectorAll('audio,video').length===0"
            return try await self.js(web, predicate) as? Bool == true
        }
        guard let identity = try await js(web, "window.ownedDocument") as? String,
              !documentIDs.values.contains(identity) else { throw InventoryError(description: "Missing or reused document UUID for \(id)") }
        documentIDs[id] = identity
        emit("documentReady", ["viewID": id, "documentID": identity])
    }

    private func observe(_ phase: String) async throws {
        for iteration in 0..<4 {
            if iteration > 0 { try await Task.sleep(for: .milliseconds(250)) }
            guard NSApp.isActive, window.isKeyWindow, window.isVisible else {
                throw InventoryError(description: "Foreground key/active/visible condition lost")
            }
            for item in views {
                let began = ProcessInfo.processInfo.systemUptime
                // The first native query precedes this sample's optional AudioSession getter.
                let before = try await native(item.web)
                guard let dom = try await js(item.web, snapshotJS) as? [String: Any],
                      dom["documentID"] as? String == documentIDs[item.id] else {
                    throw InventoryError(description: "Original document identity lost for \(item.id)")
                }
                let after = try await native(item.web)
                // Experimental own-view read only. This is undocumented SPI,
                // not approved product code. Its upstream getter returns a
                // cached page audio flag; capability is explicitly recorded.
                let selector = NSSelectorFromString("_isPlayingAudio")
                var audioFlag: [String: Any] = ["available": item.web.responds(to: selector)]
                if item.web.responds(to: selector) {
                    audioFlag["value"] = (item.web.value(forKey: "_isPlayingAudio") as? NSNumber)?.boolValue ?? NSNull()
                }
                emit("sample", ["phase": phase, "iteration": iteration, "viewID": item.id, "experimentalCachedAudioFlag": audioFlag,
                                "objectID": String(describing: ObjectIdentifier(item.web)),
                                "nativeBeforeDOM": before, "dom": dom, "nativeAfterDOM": after,
                                "mounted": item.web.window === window, "hasSuperview": item.web.superview != nil,
                                "appActive": NSApp.isActive, "windowKey": window.isKeyWindow,
                                "sampleSpanSeconds": ProcessInfo.processInfo.systemUptime - began])
            }
        }
        phasesCompleted += 1
        emit("phaseComplete", ["phase": phase])
    }

    private func startGraph(_ web: WKWebView) async throws {
        _ = try await web.callAsyncJavaScript("const context=new AudioContext();const oscillator=context.createOscillator();const gain=context.createGain();gain.gain.value=0.001;oscillator.connect(gain);gain.connect(context.destination);oscillator.start();window.ownedGraph={context,oscillator,gain};await context.resume();return true;", arguments: [:], in: nil, contentWorld: .page)
        guard let first = try await js(web, "window.ownedGraph.context.currentTime") as? Double else {
            throw InventoryError(description: "Missing owned Web Audio clock")
        }
        try await eventually("owned running Web Audio clock") {
            guard let time = try await self.js(web, "window.ownedGraph.context.currentTime") as? Double else { return false }
            let running = try await self.js(web, "window.ownedGraph.context.state==='running'") as? Bool == true
            return time-first > 0.05 && running
        }
    }

    func run() async -> Int32 {
        guard let raw = ProcessInfo.processInfo.environment["STOCK_INVENTORY_BASE_URL"],
              let base = URL(string: raw), base.scheme == "http", base.host == "127.0.0.1",
              base.port != nil, base.path == "/", base.query == nil, base.fragment == nil else {
            emit("setupFailure", ["error": "Set STOCK_INVENTORY_BASE_URL=http://127.0.0.1:PORT/"])
            return 2
        }
        window.isReleasedWhenClosed = false
        window.title = "Stock WKWebView playback inventory control"
        window.contentView = root
        let source = makeView("source")
        let idle = makeView("idle-never-played")
        let blank = makeView("blank-no-media")
        emit("start", ["os": ProcessInfo.processInfo.operatingSystemVersionString,
                       "webKitBundleVersion": Bundle(for: WKWebView.self).infoDictionary?["CFBundleVersion"] as? String ?? "unknown",
                       "baseURL": base.absoluteString, "nativePlaybackMutations": false,
                       "explicitProcessPoolOverride": false, "stateVerdict": "notAssigned"])
        defer {
            for item in views { item.web.stopLoading(); item.web.removeFromSuperview() }
            window.contentView = nil; window.close()
        }
        do {
            // Load blank, source, idle in order; idle is the never-played prior foreground.
            foreground(blank, id: "blank-no-media")
            blank.loadHTMLString("<!doctype html><meta charset='utf-8'><title>Owned blank inventory control</title><h1>No media</h1><script>window.ownedDocument='\(UUID().uuidString)'</script>", baseURL: nil)
            try await rememberDocument(blank, id: "blank-no-media", media: false)
            foreground(source, id: "source")
            source.load(URLRequest(url: base.appendingPathComponent("mini-player")))
            try await rememberDocument(source, id: "source", media: true)
            foreground(idle, id: "idle-never-played")
            idle.load(URLRequest(url: base.appendingPathComponent("mini-player").appendingPathComponent("idle")))
            try await rememberDocument(idle, id: "idle-never-played", media: true)
            try await eventually("foreground active window") { NSApp.isActive && self.window.isKeyWindow }
            for web in [source, idle] {
                guard try await js(web, "(()=>{const a=document.getElementById('player');return a.paused && a.currentTime===0 && a.played.length===0 && a.duration>=59 && a.duration<=61 && !(window.__inventoryCounts.play>0)})()") as? Bool == true else {
                    throw InventoryError(description: "Expected fresh never-played sustained fixture was not established")
                }
            }
            try await observe("before-any-play-idle-foreground")
            foreground(source, id: "source")
            let played: Bool = try await bounded("source page-play promise", seconds: 5) { reply in
                source.callAsyncJavaScript("const a=document.getElementById('player');a.volume=0.001;await a.play();return true;", arguments: [:], in: nil, in: .page, completionHandler: { result in
                    switch result {
                    case .success(let value): reply(.success(value as? Bool == true))
                    case .failure(let error): reply(.failure(error))
                    }
                })
            }
            guard played, let first = try await js(source, "document.getElementById('player').currentTime") as? Double else {
                throw InventoryError(description: "Source page play did not fulfill")
            }
            var last = first
            try await eventually("actual source media clock advance") {
                guard let value = try await self.js(source, "document.getElementById('player').currentTime") as? Double else { return false }
                last = value
                return last - first > 0.05
            }
            guard try await js(source, "(()=>{const a=document.getElementById('player');return !a.paused && a.readyState>=2 && !a.muted && a.volume===0.001})()") as? Bool == true else {
                throw InventoryError(description: "Actual unmuted volume0.001 source playback not established")
            }
            setupComplete = true
            emit("setupComplete", ["clockFirst": first, "clockLast": last, "clockDelta": last - first,
                                   "documentIDs": documentIDs, "idlePlayRequested": false])
            try await observe("after-real-clock-source-foreground")
            _ = try await js(source, "document.getElementById('player').volume=0.1; true;")
            try await observe("after-volume-0.1-source-foreground")
            foreground(blank, id: "blank-no-media")
            try await observe("after-source-and-idle-detach-blank-foreground")
            _ = try await js(source, "document.getElementById('player').pause(); true;")
            emit("sourceDOMPauseRequested")
            try await observe("after-explicit-source-dom-pause")
            try await startGraph(blank)
            try await observe("web-audio-only-blank-foreground")
            _ = try await blank.callAsyncJavaScript("await window.ownedGraph.context.suspend();return true;", arguments: [:], in: nil, contentWorld: .page)
            foreground(source, id: "source")
            try await startGraph(source)
            try await observe("mixed-paused-html-playing-web-audio")
            emit("summary", ["phasesCompleted": phasesCompleted, "observationsComplete": true,
                             "exitCode": 0, "stateVerdict": "notAssigned"])
            return 0
        } catch {
            let code: Int32 = setupComplete ? 3 : 2
            emit(setupComplete ? "observationFailure" : "setupFailure", ["error": String(describing: error)])
            emit("summary", ["phasesCompleted": phasesCompleted, "observationsComplete": false,
                             "exitCode": code, "stateVerdict": "notAssigned"])
            return code
        }
    }
}

@main @MainActor private struct StockInventoryMain {
    static func main() {
        setbuf(stdout, nil)
        NSApplication.shared.setActivationPolicy(.regular)
        let control = InventoryControl()
        Task { @MainActor in exit(await control.run()) }
        NSApplication.shared.run()
        exit(3)
    }
}
