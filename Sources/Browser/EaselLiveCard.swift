import AppKit
import WebKit
import BrowserCore

/// The child keeps its captured native viewport. AppKit converts input through
/// the fitted host's frame/bounds transform and the canvas's magnification.
@MainActor final class EaselLiveCardContent: NSView {
    private let viewport = EdgeToEdgeWebHost()
    private weak var store: BrowserStore?
    private weak var record: EaselLivePageRecord?
    private weak var card: EaselCardView?
    private var visibleRegion = CGRect.zero
    override var isFlipped: Bool { true }
    var isCurrentMount: Bool {
        guard let record, let store, let card else { return false }
        return record.host === self && store.ownsLiveCapture(record) && card.liveContent === self && superview === card
    }
    init(card: EaselCardView) {
        self.card = card
        super.init(frame: .zero)
        wantsLayer = true; layer?.masksToBounds = true
        addSubview(viewport)
        setAccessibilityLabel("Live captured webpage")
    }
    required init?(coder: NSCoder) { nil }
    func mount(_ record: EaselLivePageRecord, store: BrowserStore) {
        self.store = store; self.record = record; record.host = self
        guard let web = record.web else { return }
        WebPane(webView: web, store: store).mount(in: viewport)
        needsLayout = true; layoutSubtreeIfNeeded()
    }
    func detach(pageID: UUID) {
        guard record?.id == pageID else { return }
        if let web = record?.web { viewport.removeContent(web) }
        record = nil; store = nil
        card?.livePageStopped(pageID)
    }
    override func layout() {
        super.layout()
        guard let definition = record?.definition else { return }
        let size = definition.viewport, crop = definition.crop
        let width = size.width * crop.width, height = size.height * crop.height
        let fit = max(0, min(bounds.width / width, bounds.height / height))
        let x = (bounds.width - width * fit) / 2, y = (bounds.height - height * fit) / 2
        visibleRegion = CGRect(x: x, y: y, width: width * fit, height: height * fit)
        viewport.frame = CGRect(x: x - crop.x * size.width * fit, y: y - crop.y * size.height * fit,
            width: size.width * fit, height: size.height * fit)
        viewport.setBoundsSize(CGSize(width: size.width, height: size.height))
        viewport.layoutSubtreeIfNeeded()
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard isCurrentMount, card?.allowsLiveInput == true, visibleRegion.contains(convert(point, from: superview)) else { return nil }
        return super.hitTest(point)
    }
}
