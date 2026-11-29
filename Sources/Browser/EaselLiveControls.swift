import AppKit
import Combine
import WebKit
import BrowserCore

/// Native chrome remains outside the clipped page. Empty overlay space never
/// consumes webpage input, and retained controls stay bound to their exact card.
@MainActor final class EaselLiveCaptureControls: NSView, NSMenuDelegate {
    let playStopButton = NSButton()
    let actionsButton = NSPopUpButton(frame: .zero, pullsDown: true)
    let currentOriginLabel = NSTextField(labelWithString: "")
    private weak var card: EaselCardView?, canvas: EaselCanvasView?, store: BrowserStore?
    private let key: EaselLivePageKey, profileID: UUID, easelID: UUID, generation: UUID
    private var changes: AnyCancellable?
    private var windowChanges: [AnyCancellable] = []
    private var stopping = false
    private var items: [String: NSMenuItem] = [:]
    override var isFlipped: Bool { true }
    var bodyCanShow: Bool { (card?.bounds.width ?? 0) >= 100 && (card?.bounds.height ?? 0) >= 80 }
    var headerReservedWidth: CGFloat { (card?.bounds.width ?? 0) >= 120 ? 60 : 32 }
    var footerHeight: CGFloat { max(18, ceil(11 * CGFloat(store?.appearance.normalized.textScale ?? 1) * 1.35)) }
    private var capture: EaselLiveCapture? {
        guard let store, let canvas, let card, !store.isShuttingDown,
              !store.onboardingVisible, !store.commandVisible, store.presentedPanel == nil, store.primaryPeekView == nil,
              canvas.store === store, canvas.isCurrentPresentation, canvas.cards[key.itemID] === card,
              store.visiblePaneIDs.contains(key.tabID), !canvas.isHiddenOrHasHiddenAncestor, !card.isHiddenOrHasHiddenAncestor,
              card.liveControls === self, let context = canvas.context,
              context.profileID == profileID, context.easel.id == easelID,
              store.easelImageGeneration(for: profileID) == generation,
              let window = canvas.window, card.window === window, window.isVisible, !window.isMiniaturized,
              case .liveCapture(let value) = context.easel.items.first(where: { $0.id == key.itemID })?.content else { return nil }
        return value
    }
    private var page: EaselLivePageRecord? { store?.liveCapturePage(for: key) }
    init(card: EaselCardView, canvas: EaselCanvasView, store: BrowserStore, context: EaselTabContext) {
        self.card = card; self.canvas = canvas; self.store = store
        key = EaselLivePageKey(tabID: canvas.tabID, itemID: card.itemID)
        profileID = context.profileID; easelID = context.easel.id; generation = store.easelImageGeneration(for: profileID)
        super.init(frame: card.bounds)
        playStopButton.target = self; playStopButton.action = #selector(playback(_:))
        playStopButton.imagePosition = .imageOnly; playStopButton.isBordered = false
        playStopButton.imageScaling = .scaleProportionallyDown; playStopButton.setButtonType(.momentaryPushIn)
        playStopButton.identifier = NSUserInterfaceItemIdentifier("alcove.capture.playback")
        addSubview(playStopButton)
        actionsButton.isBordered = false; actionsButton.imagePosition = .imageOnly
        (actionsButton.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
        actionsButton.setAccessibilityLabel("Capture actions"); actionsButton.toolTip = "Capture actions"
        let menu = NSMenu(title: "Capture actions"); menu.autoenablesItems = false; menu.delegate = self
        let header = NSMenuItem(title: "Capture actions", action: nil, keyEquivalent: "")
        header.image = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: "Capture actions"); menu.addItem(header)
        func add(_ title: String, id: String, action: Selector) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self; item.identifier = NSUserInterfaceItemIdentifier("alcove.capture." + id)
            items[id] = item; menu.addItem(item)
        }
        add("Play Captured Webpage", id: "playback", action: #selector(playback(_:)))
        menu.addItem(.separator())
        add("Open Saved Source", id: "open-source", action: #selector(openSource(_:)))
        add("Update Preview", id: "update-preview", action: #selector(updatePreview(_:)))
        add("Replace Source…", id: "replace-source", action: #selector(replaceSource(_:)))
        actionsButton.menu = menu; addSubview(actionsButton)
        currentOriginLabel.lineBreakMode = .byTruncatingMiddle; currentOriginLabel.textColor = .secondaryLabelColor
        addSubview(currentOriginLabel)
        changes = Publishers.Merge(store.objectWillChange, canvas.objectWillChange).sink { [weak self] _ in
            Task { @MainActor [weak self] in self?.refresh() }
        }
    }
    required init?(coder: NSCoder) { nil }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow(); windowChanges.removeAll()
        if let window {
            for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification, NSWindow.didMiniaturizeNotification,
                         NSWindow.didDeminiaturizeNotification, NSWindow.willCloseNotification] {
                windowChanges.append(NotificationCenter.default.publisher(for: name, object: window).sink { [weak self] _ in
                    Task { @MainActor [weak self] in self?.refresh() }
                })
            }
        }
        refresh()
    }
    func menuNeedsUpdate(_ menu: NSMenu) { refresh() }
    func refresh() {
        let valid = capture != nil, record = page
        if valid, let store, let card, let record, !record.isRetiring, store.ownsLiveCapture(record),
           record.host == nil || (record.host !== card.liveContent &&
               (record.host?.window?.isVisible != true || record.host?.isHiddenOrHasHiddenAncestor == true)) {
            card.mountLivePage(record, store: store)
        }
        let closing = stopping || record?.isRetiring == true
        let canPlay = valid && canvas?.drawingTool == .select
        playStopButton.isEnabled = valid && !closing && (record != nil || canPlay)
        let label = record == nil ? "Play captured webpage" : (closing ? "Closing live page" : "Stop and close live page")
        playStopButton.setAccessibilityLabel(label)
        playStopButton.toolTip = record == nil ? "Play this webpage inside the capture" : "Stop and close this live page. The saved preview stays available."
        playStopButton.image = NSImage(systemSymbolName: record == nil ? "play.fill" : "stop.fill", accessibilityDescription: label)
        actionsButton.isEnabled = valid
        items["playback"]?.title = record == nil ? "Play Captured Webpage" : (closing ? "Closing Live Page…" : "Stop and Close Live Page")
        items["playback"]?.isEnabled = playStopButton.isEnabled
        items["open-source"]?.isEnabled = valid
        items["update-preview"]?.isEnabled = canPreview(replacing: false)
        items["replace-source"]?.isEnabled = canPreview(replacing: true)
        let origin = record?.web?.url.flatMap(WebOrigin.init).map(Self.originText) ?? "Live page"
        currentOriginLabel.stringValue = "Live · " + origin
        currentOriginLabel.toolTip = origin; currentOriginLabel.setAccessibilityLabel("Current live site: " + origin)
        currentOriginLabel.font = .systemFont(ofSize: 11 * CGFloat(store?.appearance.normalized.textScale ?? 1))
        currentOriginLabel.isHidden = !valid || record == nil || !bodyCanShow
        card?.refreshLivePresentation(); needsLayout = true
    }
    private static func originText(_ origin: WebOrigin) -> String {
        let host = origin.host.contains(":") && !origin.host.hasPrefix("[") ? "[" + origin.host + "]" : origin.host
        let standard = origin.scheme == "https" ? 443 : 80
        return origin.scheme + "://" + host + (origin.port == standard ? "" : ":\(origin.port)")
    }
    private func canPreview(replacing: Bool) -> Bool {
        guard let saved = capture, let store, let canvas, canvas.drawingTool == .select, store.canModifyLocalMetadata,
              store.liveCapturePreviewRequested != nil, let record = page, !record.isRetiring, !stopping,
              let web = record.web, let window = web.window, window.attachedSheet == nil,
              store.liveCapturePreviewIsBusy?(window) != true, store.isCurrentLiveCapture(web, focused: false),
              web.fullscreenState == .notInFullscreen, (web as? SplitDropWebView)?.websiteFullscreen?.isBorrowed != true,
              store.readerSession(for: web) == nil, let url = web.url, WebOrigin(url) != nil else { return false }
        return replacing || url.absoluteString == saved.sourceURL
    }
    @objc private func playback(_ sender: Any?) {
        guard capture != nil, let canvas, let store, canvas.activate(), !stopping else { return }
        if let record = page {
            guard !record.isRetiring else { return }
            let expected = record.id; stopping = true; refresh()
            Task { @MainActor [weak self, weak store] in
                guard let self else { return }
                defer { self.stopping = false; self.refresh() }
                guard self.capture != nil, let store, store.liveCapturePage(for: self.key)?.id == expected else { return }
                self.window?.makeFirstResponder(self.canvas?.canvas)
                _ = await store.stopEaselCapture(self.key)
            }
        } else {
            guard canvas.drawingTool == .select else { return }
            do {
                let web = try store.playEaselCapture(key, in: canvas)
                if web.window === window { window?.makeFirstResponder(web) }
            } catch { store.message = error.localizedDescription }
            refresh()
        }
    }
    @objc private func openSource(_ sender: Any?) {
        guard let saved = capture, let canvas, let store, canvas.activate(), let url = URL(string: saved.sourceURL) else { return }
        _ = store.newTab(url: url)
    }
    @objc private func updatePreview(_ sender: Any?) { requestPreview(replacing: false) }
    @objc private func replaceSource(_ sender: Any?) { requestPreview(replacing: true) }
    private func requestPreview(replacing: Bool) {
        guard canPreview(replacing: replacing), canvas?.activate() == true else { return }
        store?.liveCapturePreviewRequested?(key, replacing); refresh()
    }
    override func layout() {
        super.layout()
        let full = bounds.width >= 120
        actionsButton.frame = NSRect(x: max(0, bounds.width - 28), y: 3, width: min(24, bounds.width), height: 24)
        playStopButton.frame = NSRect(x: max(0, bounds.width - 58), y: 3, width: 24, height: 24)
        playStopButton.isHidden = !full
        currentOriginLabel.frame = NSRect(x: 12, y: max(0, bounds.height - footerHeight - 9), width: max(0, bounds.width - 36), height: footerHeight)
        currentOriginLabel.isHidden = capture == nil || page == nil || !bodyCanShow
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point), hit !== self else { return nil }
        return hit
    }
}
