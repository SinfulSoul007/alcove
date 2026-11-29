import AppKit
import WebKit
import BrowserCore

private enum LiveInputFixtureError: Error { case timeout, target }

@MainActor private final class NativeInputControl: NSObject {
    var clicks = 0
    @objc func clicked() { clicks += 1 }
}

/// Observes the DOM only. Clicks and text enter through real window event
/// dispatch, hit testing, WebKit focus and its native text input path.
@main struct EaselLiveInputChecks {
    @MainActor static func main() {
        setbuf(stdout, nil)
        let app = NSApplication.shared; app.setActivationPolicy(.regular)
        print("OWNED_LIVE_INPUT_ENTRY")
        Task { @MainActor in
            do { exit(try await run()) }
            catch { print("FAIL: Owned native input fixture: \(error)"); exit(1) }
        }
        app.run()
    }
    @MainActor static func run() async throws -> Int32 {
        let app = NSApplication.shared
        let mainMenu = NSMenu(), applicationMenu = NSMenu(), editMenu = NSMenu()
        let applicationItem = NSMenuItem(), editItem = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
        mainMenu.addItem(applicationItem); applicationItem.submenu = applicationMenu
        mainMenu.addItem(editItem); editItem.submenu = editMenu
        editMenu.addItem(NSMenuItem(title: "Select All", action: NSSelectorFromString("selectAll:"), keyEquivalent: "a"))
        app.mainMenu = mainMenu
        guard let value = ProcessInfo.processInfo.environment["ALCOVE_LIVE_INPUT_URL"], let address = URL(string: value) else { throw LiveInputFixtureError.target }
        var checks = 0, failures = 0
        func check(_ value: Bool, _ name: String) { checks += 1; print("\(value ? "PASS" : "FAIL"): \(name)"); if !value { failures += 1 } }
        func eventually(_ condition: () async -> Bool) async -> Bool {
            let deadline = ContinuousClock.now.advanced(by: .seconds(10))
            while ContinuousClock.now < deadline { if await condition() { return true }; try? await Task.sleep(for: .milliseconds(10)) }
            return false
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Alcove.LiveInput." + UUID().uuidString)
        let store = BrowserStore(isPrivate: true, dataRoot: root, keyProvider: { _ in fatalError("Private input requested a normal key") })
        store.onboardingVisible = false
        let window = NSWindow(contentRect: NSRect(x: 40, y: 40, width: 1000, height: 700), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.title = "Alcove Owned Live Input"
        defer { window.contentView = nil; window.close(); store.shutdown(); try? FileManager.default.removeItem(at: root) }
        let raster = try EaselRaster(data: Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGPQyAv4DwADjgHmDCzF+wAAAABJRU5ErkJggg==")!)
        let geometry = EaselCaptureGeometry(viewport: try EaselCaptureViewport(width: 800, height: 600, scrollX: 0, scrollY: 0, pageZoom: 1),
            crop: try EaselCaptureCrop(x: 0.15, y: 0.1, width: 0.7, height: 0.7))
        let tab = try store.createEasel(), added = try store.addEaselImage(raster, to: store.easelImageDestination(for: tab), sourceURL: address.absoluteString, sourceTitle: "Owned native input", liveGeometry: geometry)
        let item = try EaselItem(id: added.id, frame: EaselFrame(x: 60, y: 60, width: 600, height: 500), content: added.content)
        _ = try store.editEasel(in: tab, expectedRevision: store.easelContext(for: tab)!.easel.revision, edits: [.replace(item)])
        let canvas = EaselCanvasView(store: store, tabID: tab); canvas.frame = window.contentLayoutRect
        window.contentView = canvas; window.makeKeyAndOrderFront(nil); app.activate()
        guard await eventually({ app.isActive && window.isKeyWindow }) else {
            print("FAIL: Native input requires an actually active application and key window", app.isActive, window.isKeyWindow)
            return 1
        }
        print("OWNED_LIVE_INPUT_ACTIVE_KEY_WINDOW")
        canvas.layoutSubtreeIfNeeded()
        guard let controls = canvas.cards[item.id]?.liveControls else { throw LiveInputFixtureError.target }
        controls.refresh(); canvas.layoutSubtreeIfNeeded()
        func press(_ button: NSButton) async {
            guard app.isActive, window.isKeyWindow, button.window === window, button.isEnabled, !button.isHidden else { return }
            let location = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
            for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(with: kind, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 31, clickCount: 1, pressure: kind == .leftMouseUp ? 0 : 1)!
                app.postEvent(event, atStart: false)
            }
            try? await Task.sleep(for: .milliseconds(30))
        }
        let captureKey = EaselLivePageKey(tabID: tab, itemID: item.id)
        await press(controls.playStopButton)
        guard await eventually({ store.liveCapturePage(for: captureKey)?.web.map { !$0.isLoading && $0.url == address } == true }),
              let web = store.liveCapturePage(for: captureKey)?.web else { throw LiveInputFixtureError.timeout }
        let pageID = store.liveCaptureID(for: web)!
        check(store.views[pageID] === web && controls.playStopButton.accessibilityLabel()?.lowercased().contains("close") == true,
              "Posted native mouse input presses visible Play and mounts the real webpage")
        print("OWNED_LIVE_INPUT_PAGE_READY", window.windowNumber, web.bounds)
        func click(css point: CGPoint) async {
            print("INPUT_STATE", app.isActive, window.isKeyWindow, window.occlusionState.rawValue, web.isFlipped, web.visibleRect, String(describing: window.firstResponder))
            let native = CGPoint(x: point.x * web.pageZoom, y: web.isFlipped ? point.y * web.pageZoom : web.bounds.height - point.y * web.pageZoom)
            let location = web.convert(native, to: nil)
            let target = window.contentView?.hitTest(window.contentView!.superview!.convert(location, from: nil))
            var tree: [String] = []; var ancestor = target
            while let view = ancestor, tree.count < 10 { tree.append(String(describing: type(of: view))); ancestor = view.superview }
            print("INPUT_LOCATION", point, native, location, tree)
            let down = NSEvent.mouseEvent(with: .leftMouseDown, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
            let up = NSEvent.mouseEvent(with: .leftMouseUp, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime + 0.02, windowNumber: window.windowNumber, context: nil, eventNumber: 2, clickCount: 1, pressure: 0)!
            app.postEvent(down, atStart: false); app.postEvent(up, atStart: false); try? await Task.sleep(for: .milliseconds(25))
        }
        func key(_ text: String, modifiers: NSEvent.ModifierFlags = [], code: UInt16 = 0) async {
            guard app.keyWindow === window else { return }
            let units = Array(text.utf16)
            for down in [true, false] {
                guard let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down) else { return }
                var flags: CGEventFlags = []
                if modifiers.contains(.command) { flags.insert(.maskCommand) }
                if modifiers.contains(.shift) { flags.insert(.maskShift) }
                if modifiers.contains(.option) { flags.insert(.maskAlternate) }
                if modifiers.contains(.control) { flags.insert(.maskControl) }
                event.flags = flags
                units.withUnsafeBufferPointer { event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: $0.baseAddress!) }
                let native: NSEvent
                if modifiers.contains(.command) {
                    guard let shortcut = NSEvent.keyEvent(with: down ? .keyDown : .keyUp, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code) else { return }
                    native = shortcut
                } else {
                    guard let unicode = NSEvent(cgEvent: event) else { return }
                    native = unicode
                }
                // Test-generated shortcuts go through AppKit's public menu
                // key-equivalent handler, then its actual responder action.
                // Unicode text and mouse events remain queued native input.
                if down, modifiers.contains(.command) {
                    let handled = app.mainMenu?.performKeyEquivalent(with: native) == true
                    print("INPUT_NATIVE_KEY_EQUIVALENT", text, handled, native.windowNumber, window.windowNumber, native.modifierFlags.rawValue)
                    if handled { continue }
                }
                app.postEvent(native, atStart: false)
            }
            try? await Task.sleep(for: .milliseconds(25))
        }
        let control = NativeInputControl()
        let button = NSButton(title: "Native control", target: control, action: #selector(NativeInputControl.clicked))
        button.frame = NSRect(x: 10, y: 10, width: 110, height: 24)
        canvas.addSubview(button)
        let controlPoint = button.convert(NSPoint(x: 55, y: 12), to: nil)
        for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = NSEvent.mouseEvent(with: kind, location: controlPoint, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 99, clickCount: 1, pressure: kind == .leftMouseUp ? 0 : 1)!
            app.postEvent(event, atStart: false)
        }
        try? await Task.sleep(for: .milliseconds(25))
        print("INPUT_NATIVE_CONTROL", control.clicks, controlPoint)
        button.removeFromSuperview()
        let textControl = NSTextField(frame: NSRect(x: 130, y: 10, width: 360, height: 24))
        canvas.addSubview(textControl); window.makeFirstResponder(textControl)
        for character in "Native 🌲 مرحبا" { await key(String(character)); try? await Task.sleep(for: .milliseconds(5)) }
        check(await eventually { textControl.stringValue == "Native 🌲 مرحبا" }, "The identical native keyboard fixture preserves emoji and Arabic in a standard AppKit text field")
        await key("a", modifiers: .command)
        for character in "Replaced 🌲" { await key(String(character)); try? await Task.sleep(for: .milliseconds(5)) }
        check(await eventually { textControl.stringValue == "Replaced 🌲" }, "The native keyboard fixture routes standard Select All before replacement typing")
        print("INPUT_NATIVE_TEXT_CONTROL", textControl.stringValue)
        textControl.removeFromSuperview()
        var expectedClicks = 0
        for zoom in [CGFloat(0.25), 0.5, 1, 2] {
            canvas.setZoom(zoom); canvas.contentView.scroll(to: .zero); canvas.reflectScrolledClipView(canvas.contentView); canvas.layoutSubtreeIfNeeded()
            await click(css: CGPoint(x: 280, y: 140)); expectedClicks += 1
            let clicked = await eventually { (try? await web.evaluateJavaScript("window.clicks")) as? Int == expectedClicks }
            print("INPUT_CLICK_OBSERVATION", String(describing: try? await web.evaluateJavaScript("JSON.stringify({clicks:window.clicks, active:document.activeElement.tagName,focus:document.hasFocus(),width:innerWidth,height:innerHeight,scrollX,scrollY,button:document.querySelector('#counter').getBoundingClientRect().toJSON()})")))
            let clickTrusted = (try? await web.evaluateJavaScript("window.clickTrusted")) as? Bool
            check(clicked && clickTrusted == true,
                  "Native mouse reaches the cropped webpage button at canvas zoom \(zoom)")
            await click(css: CGPoint(x: 340, y: 250))
            await key("a", modifiers: .command)
            let text = "Alcove \(zoom) 🌲 مرحبا"
            for character in text { await key(String(character)); try? await Task.sleep(for: .milliseconds(5)) }
            let typed = await eventually { (try? await web.evaluateJavaScript("document.querySelector('#draft').value")) as? String == text }
            print("INPUT_TEXT_OBSERVATION", String(describing: try? await web.evaluateJavaScript("JSON.stringify({value:document.querySelector('#draft').value,active:document.activeElement.tagName,focus:document.hasFocus()})")))
            let undoReady = await eventually { web.undoManager?.canUndo == true }
            check(undoReady && web.undoManager !== canvas.undoManager && web.undoManager?.groupsByEvent == true && canvas.undoManager?.canUndo == false,
                  "Webpage text has independent automatic Undo history at canvas zoom \(zoom)")
            let inputTrusted = (try? await web.evaluateJavaScript("window.inputTrusted")) as? Bool
            check(typed && inputTrusted == true,
                  "Native text input preserves Unicode inside the cropped page at canvas zoom \(zoom)")
            check(store.liveCaptureID(for: web) != nil && web.bounds.size == CGSize(width: 800, height: 600),
                  "Zoom \(zoom) keeps the same page and captured native viewport")
        }
        canvas.setZoom(1); canvas.contentView.scroll(to: .zero); canvas.reflectScrolledClipView(canvas.contentView); canvas.layoutSubtreeIfNeeded()
        controls.refresh(); canvas.layoutSubtreeIfNeeded()
        await press(controls.playStopButton)
        let stopped = await eventually { store.liveCapturePage(for: captureKey) == nil }
        check(stopped && store.views[pageID] == nil && canvas.cards[item.id]?.liveContent == nil && canvas.cards[item.id]?.imageContent?.isHidden == false,
              "Posted native mouse input presses visible Stop and returns to the saved fallback")
        check(!FileManager.default.fileExists(atPath: root.path), "Actual private webpage interaction creates no normal metadata directory")
        print("Easel live input checks: \(checks) checked, \(failures) failed")
        return failures == 0 ? 0 : 1
    }
}
