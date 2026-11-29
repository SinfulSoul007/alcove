import AppKit
import BrowserCore

@MainActor final class EaselNoteTextView: NSTextView {
    private let textUndo = UndoManager()
    var didFocus: (() -> Void)?
    override var undoManager: UndoManager? { textUndo }
    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { didFocus?() }
        return accepted
    }
    override func mouseDown(with event: NSEvent) { didFocus?(); super.mouseDown(with: event) }
    private func accepts(_ input: Any, replacing range: NSRange) -> Bool {
        let replacement = (input as? NSAttributedString)?.string ?? (input as? String) ?? ""
        let target = range.location == NSNotFound ? (hasMarkedText() ? markedRange() : selectedRange()) : range
        guard let swiftRange = Range(target, in: string) else { return false }
        return string.replacingCharacters(in: swiftRange, with: replacement).utf8.count <= 16384
    }
    override func insertText(_ insertString: Any, replacementRange: NSRange) {
        guard accepts(insertString, replacing: replacementRange) else { NSSound.beep(); return }
        super.insertText(insertString, replacementRange: replacementRange)
    }
    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        guard accepts(string, replacing: replacementRange) else { NSSound.beep(); return }
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
    }
}

@MainActor final class EaselCardView: NSView, NSTextViewDelegate, EaselDraftEditing {
    let itemID: UUID
    var layerIndex = 0
    private(set) var noteView: EaselNoteTextView?
    private(set) var imageContent: EaselImageCardContent?
    private(set) var liveContent: EaselLiveCardContent?
    private(set) var liveControls: EaselLiveCaptureControls?
    private var livePageID: UUID?
    var allowsLiveInput: Bool { owner?.drawingTool == .select && isCurrent }
    private var imageSource: NSButton?
    private weak var owner: EaselCanvasView?
    private let textScroll = NSScrollView()
    private let dragHandle = EaselGestureHandle(resizing: false)
    private let resizeHandle = EaselGestureHandle(resizing: true)
    private var linkButton: NSButton?
    private var linkURL: String?
    private var drawing: EaselDrawing?
    private var savedItem: EaselItem
    private var lastSubmittedText: String?
    private var resettingDraft = false
    private var retiredEditor = false
    var accent: NSColor = .controlAccentColor { didSet { needsDisplay = true } }
    var isSelected = false { didSet { updateDrawingHandles(); needsDisplay = true } }
    private var draftKey: EaselDraftKey?
    override var isFlipped: Bool { true }
    init(item: EaselItem, owner: EaselCanvasView) {
        itemID = item.id; self.owner = owner; savedItem = item
        super.init(frame: item.frame.rect)
        setAccessibilityRole(.group)
        dragHandle.card = self; resizeHandle.card = self
        addSubview(dragHandle); addSubview(resizeHandle)
        switch item.content {
        case .note:
            let text = EaselNoteTextView(frame: NSRect(x: 0, y: 0, width: max(1, frame.width - 28), height: 1))
            text.isRichText = false; text.isAutomaticQuoteSubstitutionEnabled = false
            text.isAutomaticDashSubstitutionEnabled = false; text.allowsUndo = true
            text.font = .systemFont(ofSize: 14); text.textColor = .labelColor; text.drawsBackground = false
            text.isVerticallyResizable = true; text.isHorizontallyResizable = false
            text.autoresizingMask = [.width]; text.textContainer?.widthTracksTextView = true
            text.textContainerInset = NSSize(width: 2, height: 5); text.delegate = self
            text.didFocus = { [weak self] in
                guard let self, self.isCurrentScope else { return }
                self.owner?.activate(); self.owner?.select(self.itemID)
            }
            text.setAccessibilityLabel("Canvas note")
            textScroll.documentView = text; textScroll.drawsBackground = false
            textScroll.hasVerticalScroller = true; textScroll.autohidesScrollers = true; textScroll.borderType = .noBorder
            noteView = text; addSubview(textScroll)
        case .link:
            let button = NSButton(title: "", target: self, action: #selector(openLink))
            button.bezelStyle = .inline; button.isBordered = false; button.alignment = .left; button.lineBreakMode = .byTruncatingTail
            button.font = .systemFont(ofSize: 15, weight: .medium); linkButton = button; addSubview(button)
        case .image, .liveCapture:
            let content = EaselImageCardContent(frame: .zero); imageContent = content; addSubview(content)
            let source = NSButton(title: "", target: self, action: #selector(openImageSource))
            source.isBordered = false; source.alignment = .left; source.lineBreakMode = .byTruncatingTail
            source.font = .systemFont(ofSize: 11); imageSource = source; addSubview(source)
        case .drawing(let value): drawing = value; updateDrawingHandles()
        }
        update(item, updateFrame: true)
    }
    required init?(coder: NSCoder) { nil }
    func matches(_ item: EaselItem) -> Bool {
        switch item.content {
        case .note: return noteView != nil
        case .link: return linkButton != nil
        case .image, .liveCapture: return imageContent != nil
        case .drawing: return drawing != nil
        }
    }
    private var isCurrentScope: Bool {
        guard !retiredEditor, let draftKey, let context = owner?.context,
              context.profileID == draftKey.profileID, context.easel.id == draftKey.easelID else { return false }
        return true
    }
    private var isCurrent: Bool {
        guard isCurrentScope, let item = owner?.context?.easel.items.first(where: { $0.id == itemID }) else { return false }
        return matches(item)
    }
    func update(_ item: EaselItem, updateFrame: Bool) {
        if updateFrame { frame = item.frame.rect }
        guard let owner, let store = owner.store, let context = owner.context else { return }
        draftKey = EaselDraftKey(profileID: context.profileID, easelID: context.easel.id, tabID: owner.tabID, itemID: itemID)
        switch item.content {
        case .note(let saved):
            let text = draftKey.flatMap { store.easelDrafts.state(for: $0)?.text } ?? saved
            if let noteView, noteView.string != text, !noteView.hasMarkedText() {
                let range = noteView.selectedRange(); noteView.string = text
                noteView.undoManager?.removeAllActions()
                let start = min(range.location, (text as NSString).length)
                noteView.setSelectedRange(NSRange(location: start, length: min(range.length, (text as NSString).length - start)))
            }
            if noteView?.string == saved { savedItem = item }
            if let draftKey { store.easelDrafts.attach(self, for: draftKey) }
            setAccessibilityLabel("Note card")
        case .link(let title, let url): linkButton?.title = "↗  " + title; linkURL = url; linkButton?.toolTip = url; setAccessibilityLabel(title)
        case .image, .liveCapture:
            guard let preview = item.content.imagePreview else { return }
            let asset = preview.assetID, url = preview.sourceURL, title = preview.sourceTitle
            savedItem = item
            imageContent?.configure(store: store, profile: context.profileID, asset: asset, isCurrent: { [weak self] in
                guard let self, self.isCurrent, let actual = self.owner?.context?.easel.items.first(where: { $0.id == self.itemID }) else { return false }
                return actual.content.previewAssetID == asset
            })
            imageSource?.title = "↗  " + (title ?? url ?? "")
            imageSource?.toolTip = url; imageSource?.isHidden = url == nil
            imageSource?.setAccessibilityLabel(title ?? "Open image source")
            setAccessibilityLabel(title.map { "Image from " + $0 } ?? "Image card")
            if case .liveCapture = item.content {
                if liveControls == nil {
                    let controls = EaselLiveCaptureControls(card: self, canvas: owner, store: store, context: context)
                    liveControls = controls; addSubview(controls, positioned: .above, relativeTo: nil)
                }
                setAccessibilityLabel(title.map { "Live capture from " + $0 } ?? "Live capture")
                imageSource?.setAccessibilityLabel("Open saved source")
                liveControls?.refresh()
            } else {
                liveControls?.removeFromSuperview(); liveControls = nil
                liveContent?.isHidden = true; imageContent?.isHidden = false
            }
            if case .liveCapture = item.content,
               let record = store.liveCapturePage(for: EaselLivePageKey(tabID: owner.tabID, itemID: itemID)), !record.isRetiring,
               record.host == nil || record.host === liveContent {
                mountLivePage(record, store: store)
            }
        case .drawing(let value):
            drawing = value; savedItem = item; updateDrawingHandles()
            setAccessibilityLabel(value.kind.rawValue.capitalized + " drawing")
        }
        needsLayout = true; needsDisplay = true
    }
    override func layout() {
        super.layout()
        liveControls?.frame = bounds
        refreshLivePresentation(invalidateLayout: false)
        let dragX: CGFloat = liveControls != nil && bounds.width < 60 ? 3 : 8
        let dragWidth = liveControls.map { max(8, bounds.width - $0.headerReservedWidth - dragX - 8) } ?? max(0, bounds.width - 28)
        dragHandle.frame = NSRect(x: dragX, y: 3, width: dragWidth, height: 25)
        let resizeSize: CGFloat = liveControls != nil && bounds.height < 60 ? 12 : 20
        resizeHandle.frame = NSRect(x: bounds.width - resizeSize, y: bounds.height - resizeSize, width: resizeSize, height: resizeSize)
        textScroll.frame = NSRect(x: 12, y: 30, width: max(1, bounds.width - 24), height: max(1, bounds.height - 42))
        linkButton?.frame = NSRect(x: 16, y: 38, width: max(1, bounds.width - 32), height: max(1, bounds.height - 54))
        let footer = liveControls.map { $0.footerHeight + 42 } ?? (imageSource?.isHidden == false ? 60 : 42)
        imageContent?.frame = NSRect(x: 12, y: 30, width: max(1, bounds.width - 24), height: max(1, bounds.height - footer))
        liveContent?.frame = imageContent?.frame ?? .zero
        let footerHeight = liveControls?.footerHeight ?? 18
        imageSource?.frame = NSRect(x: 12, y: bounds.height - footerHeight - 9, width: max(1, bounds.width - 36), height: footerHeight)
        liveControls?.layoutSubtreeIfNeeded()
        if let noteView { noteView.setFrameSize(NSSize(width: max(1, textScroll.contentSize.width), height: max(noteView.frame.height, textScroll.contentSize.height))) }
    }
    override func draw(_ dirtyRect: NSRect) {
        if let drawing {
            if let context = NSGraphicsContext.current?.cgContext { EaselDrawingRenderer.draw(drawing, in: bounds, context: context) }
            if isSelected {
                accent.setStroke(); let outline = NSBezierPath(rect: bounds.insetBy(dx: 1, dy: 1))
                outline.lineWidth = 1; outline.setLineDash([4, 4], count: 2, phase: 0); outline.stroke()
            }
            return
        }
        NSColor.controlBackgroundColor.withAlphaComponent(0.96).setFill()
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 1.5, dy: 1.5), xRadius: 12, yRadius: 12); shape.fill()
        (isSelected ? accent : NSColor.separatorColor).setStroke(); shape.lineWidth = isSelected ? 2 : 1; shape.stroke()
    }
    func mountLivePage(_ record: EaselLivePageRecord, store: BrowserStore) {
        guard record.key.itemID == itemID, record.key.tabID == owner?.tabID else { return }
        if let old = record.host, old !== liveContent {
            guard record.web?.fullscreenState == .notInFullscreen,
                  (record.web as? SplitDropWebView)?.websiteFullscreen?.isBorrowed != true else { return }
            old.detach(pageID: record.id)
        }
        let host = liveContent ?? EaselLiveCardContent(card: self)
        liveContent = host; livePageID = record.id
        if host.superview !== self { addSubview(host, positioned: .above, relativeTo: imageContent) }
        imageContent?.isHidden = true
        host.frame = imageContent?.frame ?? .zero
        host.mount(record, store: store)
        liveControls?.refresh()
        needsLayout = true; layoutSubtreeIfNeeded()
    }
    func livePageStopped(_ pageID: UUID) {
        guard livePageID == pageID else { return }
        liveContent?.removeFromSuperview(); liveContent = nil; livePageID = nil
        imageContent?.isHidden = false
        liveControls?.refresh()
    }
    func refreshLivePresentation(invalidateLayout: Bool = true) {
        guard let controls = liveControls else { return }
        let visible = controls.bodyCanShow
        liveContent?.isHidden = !visible
        imageContent?.isHidden = livePageID != nil || !visible
        imageSource?.isHidden = livePageID != nil || !visible || savedItem.content.imagePreview?.sourceURL == nil
        let fontSize = 11 * CGFloat(owner?.store?.appearance.normalized.textScale ?? 1)
        if imageSource?.font?.pointSize != fontSize { imageSource?.font = .systemFont(ofSize: fontSize) }
        if invalidateLayout { needsLayout = true }
    }
    private func updateDrawingHandles() {
        guard drawing != nil else { return }
        dragHandle.isHidden = !isSelected; resizeHandle.isHidden = !isSelected
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        guard let drawing else { return hit }
        let local = convert(point, from: superview)
        if isSelected && (dragHandle.frame.contains(local) || resizeHandle.frame.contains(local)) { return hit }
        let tolerance = 6 / max(0.25, owner?.magnification ?? 1)
        return EaselDrawingRenderer.contains(drawing, point: local, in: bounds, tolerance: tolerance) ? self : nil
    }
    override func mouseDown(with event: NSEvent) { owner?.activate(); owner?.select(itemID, extending: event.modifierFlags.contains(.shift)); window?.makeFirstResponder(owner?.canvas) }
    func textDidBeginEditing(_ notification: Notification) { if isCurrent { owner?.select(itemID) } }
    func textDidChange(_ notification: Notification) {
        guard !resettingDraft, isCurrentScope, let owner, let store = owner.store, let noteView else { return }
        do {
            var original = savedItem
            if let current = owner.context?.easel.items.first(where: { $0.id == itemID }),
               case .note(let text) = current.content, text == lastSubmittedText { original = current }
            try store.easelDrafts.update(noteView.string, tabID: owner.tabID, itemID: itemID, from: store, original: original)
            lastSubmittedText = noteView.string
            if let draftKey { store.easelDrafts.attach(self, for: draftKey) }
        } catch { store.message = error.localizedDescription }
    }
    func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?) -> Bool {
        guard let replacementString, let range = Range(affectedCharRange, in: textView.string) else { return replacementString == nil }
        return textView.string.replacingCharacters(in: range, with: replacementString).utf8.count <= 16384
    }
    func finishEaselDraftEditing() { noteView?.unmarkText() }
    var hasMarkedEaselText: Bool { noteView?.hasMarkedText() == true }
    func discardEaselDraft(restoring item: EaselItem?) {
        guard let noteView else { return }
        resettingDraft = true
        defer { resettingDraft = false }
        noteView.unmarkText()
        noteView.undoManager?.removeAllActions()
        guard let item, case .note(let saved) = item.content else {
            retiredEditor = true; noteView.isEditable = false
            window?.makeFirstResponder(owner?.canvas)
            return
        }
        savedItem = item; lastSubmittedText = saved
        noteView.string = saved
        noteView.setSelectedRange(NSRange(location: (saved as NSString).length, length: 0))
    }
    @objc private func openLink() { if isCurrent, owner?.activate() == true, let linkURL, let url = URL(string: linkURL) { _ = owner?.store?.newTab(url: url) } }
    @objc private func openImageSource() {
        guard isCurrent, owner?.activate() == true, let source = savedItem.content.imagePreview?.sourceURL,
              let url = URL(string: source) else { return }
        _ = owner?.store?.newTab(url: url)
    }
    func beginDrag(resizing: Bool) -> Bool { isCurrent && (owner?.beginGesture(itemID: itemID, resizing: resizing) ?? false) }
    func previewDrag(dx: Double, dy: Double) { owner?.previewGesture(dx: dx, dy: dy) }
    func endDrag() { _ = owner?.endGesture() }
}

@MainActor private final class EaselGestureHandle: NSView {
    weak var card: EaselCardView?
    private let resizing: Bool
    private var start: NSPoint?
    init(resizing: Bool) {
        self.resizing = resizing; super.init(frame: .zero)
        setAccessibilityRole(.button); setAccessibilityLabel(resizing ? "Resize card using the Size menu or drag" : "Move card using arrow keys or drag")
    }
    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        if resizing {
            NSColor.tertiaryLabelColor.setStroke()
            let grip = NSBezierPath(); grip.lineWidth = 1
            grip.move(to: NSPoint(x: bounds.width * 0.35, y: bounds.height - 4)); grip.line(to: NSPoint(x: bounds.width - 4, y: bounds.height * 0.35))
            grip.move(to: NSPoint(x: bounds.width * 0.55, y: bounds.height - 4)); grip.line(to: NSPoint(x: bounds.width - 4, y: bounds.height * 0.55)); grip.stroke()
        } else {
            ("⠿" as NSString).draw(at: NSPoint(x: 2, y: 5), withAttributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor])
        }
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: resizing ? .crosshair : .openHand) }
    override func mouseDown(with event: NSEvent) {
        if card?.beginDrag(resizing: resizing) == true { start = card?.superview?.convert(event.locationInWindow, from: nil) }
    }
    override func mouseDragged(with event: NSEvent) {
        guard let start, let canvas = card?.superview else { return }
        let point = canvas.convert(event.locationInWindow, from: nil)
        card?.previewDrag(dx: point.x - start.x, dy: point.y - start.y)
    }
    override func mouseUp(with event: NSEvent) { if start != nil { card?.endDrag() }; start = nil }
    override func accessibilityPerformPress() -> Bool { card?.beginDrag(resizing: resizing) ?? false }
}
