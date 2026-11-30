import AppKit
import SwiftUI

/// Native buttons keep their keyboard/accessibility behavior while the small
/// observed shelf changes independently of the website and the root store.
struct SidebarMiniPlayerControls: NSViewRepresentable {
    let player: SidebarMiniPlayerController
    let target: SidebarMiniPlayerTarget
    let title: String
    let paused: Bool
    let busy: Bool
    let enabled: Bool
    let textScale: Double
    let color: NSColor
    let focusChanged: (Bool, Controls) -> Void

    func makeNSView(context: Context) -> Controls { Controls() }
    func updateNSView(_ view: Controls, context: Context) {
        view.configure(title: title, paused: paused, busy: busy, enabled: enabled,
                       scale: textScale, color: color)
        view.toggle = { [weak controller = player, target] in controller?.toggle(target) }
        view.show = { [weak controller = player, target] in controller?.show(target) }
        view.close = { [weak controller = player, target] in controller?.close(target) }
        view.focusChanged = focusChanged
    }
    static func dismantleNSView(_ view: Controls, coordinator: ()) {
        view.focusChanged?(false, view)
        view.retire()
        view.toggle = nil; view.show = nil; view.close = nil; view.focusChanged = nil
    }

    final class Controls: NSView {
        private let title = NSTextField(labelWithString: "")
        private let play = FocusButton(), showTab = FocusButton(), stop = FocusButton()
        var toggle: (() -> Void)?
        var show: (() -> Void)?
        var close: (() -> Void)?
        var focusChanged: ((Bool, Controls) -> Void)?
        override var isFlipped: Bool { true }
        override init(frame: NSRect) {
            super.init(frame: frame)
            title.lineBreakMode = .byTruncatingTail; title.usesSingleLineMode = true
            title.isSelectable = false
            addSubview(title)
            for button in [play, showTab, stop] {
                button.isBordered = false; button.bezelStyle = .inline
                button.focusRingType = .exterior; button.target = self
                button.focusChanged = { [weak self] value in
                    guard let self else { return }; self.focusChanged?(value, self)
                }
                addSubview(button)
            }
            play.imagePosition = .imageOnly; play.action = #selector(toggleAudio)
            showTab.title = "Show Tab"; showTab.action = #selector(showAudioTab)
            showTab.setAccessibilityLabel("Show Audio Tab"); showTab.toolTip = "Return to the playing tab"
            stop.imagePosition = .imageOnly; stop.action = #selector(closeAudio)
            stop.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: nil)
            stop.setAccessibilityLabel("Close Audio Player"); stop.toolTip = "Stop audio and close the Mini Player"
        }
        required init?(coder: NSCoder) { fatalError("Use init(frame:)") }

        func retire() {
            title.stringValue = ""; title.toolTip = nil
            for button in [play, showTab, stop] {
                button.isEnabled = false; button.setAccessibilityLabel(nil); button.toolTip = nil
            }
        }

        func configure(title text: String, paused: Bool, busy: Bool, enabled: Bool, scale: Double, color: NSColor) {
            if title.stringValue != text { title.stringValue = text; title.toolTip = text }
            title.font = .systemFont(ofSize: 12 * scale, weight: .medium); title.textColor = color
            play.image = NSImage(systemSymbolName: paused ? "play.fill" : "pause.fill", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 12 * scale, weight: .semibold))
            play.setAccessibilityLabel(paused ? "Play Audio" : "Pause Audio")
            play.toolTip = busy ? "Updating playback" : (paused ? "Play audio" : "Pause audio")
            play.isEnabled = enabled && !busy; showTab.isEnabled = enabled; stop.isEnabled = enabled
            showTab.font = .systemFont(ofSize: 11 * scale)
            for button in [play, showTab, stop] { button.contentTintColor = color }
            needsLayout = true
        }
        override func layout() {
            super.layout()
            let width = bounds.width
            title.frame = NSRect(x: 8, y: 5, width: max(0, width - 16), height: 20)
            play.frame = NSRect(x: 8, y: 29, width: 24, height: 22)
            showTab.frame = NSRect(x: 40, y: 29, width: max(0, width - 76), height: 22)
            stop.frame = NSRect(x: max(0, width - 28), y: 29, width: 20, height: 22)
        }
        @objc private func toggleAudio() { toggle?() }
        @objc private func showAudioTab() { show?() }
        @objc private func closeAudio() { close?() }
    }

    final class FocusButton: NSButton {
        var focusChanged: ((Bool) -> Void)?
        override func becomeFirstResponder() -> Bool {
            let accepted = super.becomeFirstResponder()
            if accepted { focusChanged?(true) }
            return accepted
        }
        override func resignFirstResponder() -> Bool {
            let accepted = super.resignFirstResponder()
            if accepted { focusChanged?(false) }
            return accepted
        }
    }
}
