import AppKit
import SwiftUI
import BrowserCore

func sidebarTabPositions(_ tabs: [BrowserCore.Tab]) -> [UUID: Int] {
    Dictionary(tabs.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first })
}

private struct SidebarTabBounds<ID: Hashable>: PreferenceKey {
    static var defaultValue: [ID: Anchor<CGRect>] { [:] }
    static func reduce(value: inout [ID: Anchor<CGRect>], nextValue: () -> [ID: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { first, _ in first })
    }
}

enum SidebarRowVisibility {
    static func fraction(_ row: CGRect, in viewport: CGRect) -> Double {
        let available = min(row.height, viewport.height)
        guard available > 0 else { return 1 }
        let visible = max(0, min(row.maxY, viewport.maxY) - max(row.minY, viewport.minY))
        return min(1, visible / available)
    }

    static func opacity(_ row: CGRect, in viewport: CGRect) -> Double {
        // Fade clipped text, leaving complete rows and their controls untouched.
        let t = min(1, max(0, (fraction(row, in: viewport) - 0.32) / 0.52))
        return 0.12 + 0.88 * t * t * (3 - 2 * t)
    }
}

extension View {
    func sidebarTabScrollTarget<ID: Hashable>(_ id: ID) -> some View {
        anchorPreference(key: SidebarTabBounds<ID>.self, value: .bounds) { [id: $0] }
            .visualEffect { content, geometry in
                // Keep scroll-position changes local to painting the clipped row.
                let row = CGRect(origin: .zero, size: geometry.size)
                let viewport = geometry.bounds(of: .scrollView(axis: .vertical)) ?? row
                return content.opacity(SidebarRowVisibility.opacity(row, in: viewport))
            }
    }
}

private enum SidebarOverflowDirection {
    case above, below

    var description: String { self == .above ? "above" : "below" }
    var symbol: String { self == .above ? "chevron.up" : "chevron.down" }
    var alignment: Alignment { self == .above ? .topTrailing : .bottomTrailing }
}

struct SidebarTabScrollView<ID: Hashable, Content: View>: View {
    let positions: [ID: Int]
    let focusedTab: ID?
    let theme: AppearanceTheme
    let motion: Animation?
    var showsIndicators = true
    @ViewBuilder let content: () -> Content

    // Only the shelf that owns the selection should scroll. A change in
    // membership (pinning an active tab or collapsing its parent folder)
    // can move the target without changing the selected tab's UUID.
    private var selectedRow: ID? {
        guard let focusedTab, positions[focusedTab] != nil else { return nil }
        return focusedTab
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: showsIndicators, content: content)
                .onChange(of: selectedRow, initial: true) { previous, current in
                    guard let current else { return }
                    // No anchor means the smallest possible scroll. Watching
                    // just the row leaves manual scrolling and page updates alone.
                    withAnimation(previous == current ? nil : motion) { proxy.scrollTo(current) }
                }
                .overlayPreferenceValue(SidebarTabBounds<ID>.self) { anchors in
                    if let focusedTab, let position = positions[focusedTab] {
                        GeometryReader { geometry in
                            if let direction = direction(for: focusedTab, position: position, anchors: anchors, in: geometry) {
                                SidebarActiveTabButton(direction: direction, tint: theme.ink) {
                                    withAnimation(motion) { proxy.scrollTo(focusedTab) }
                                }
                                .frame(width: 24, height: 20)
                                .background(theme.tile, in: Capsule())
                                .background { theme.surface.clipShape(Capsule()) }
                                .overlay(Capsule().strokeBorder(theme.ink.opacity(0.2), lineWidth: 1).allowsHitTesting(false))
                                .padding(4)
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: direction.alignment)
                            }
                        }
                    }
                }
        }
    }

    private func direction(for id: ID, position: Int, anchors: [ID: Anchor<CGRect>], in geometry: GeometryProxy) -> SidebarOverflowDirection? {
        guard geometry.size.height > 0 else { return nil }
        if let anchor = anchors[id] {
            let row = geometry[anchor]
            let viewport = CGRect(origin: .zero, size: geometry.size)
            guard SidebarRowVisibility.fraction(row, in: viewport) < 0.5 else { return nil }
            return row.midY < viewport.midY ? .above : .below
        }
        // Distant lazy rows can have no geometry until SwiftUI scrolls them into view.
        let realized = anchors.keys.lazy.compactMap { positions[$0] }
        guard let first = realized.min(), let last = realized.max() else { return nil }
        if position < first { return .above }
        if position > last { return .below }
        return nil
    }
}

private struct SidebarActiveTabButton: NSViewRepresentable {
    let direction: SidebarOverflowDirection
    let tint: Color
    let action: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSButton {
        let button = NSButton()
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.toolTip = "Show active tab"
        button.target = context.coordinator
        button.action = #selector(Coordinator.activate)
        return button
    }

    func updateNSView(_ button: NSButton, context: Context) {
        let label = "Active tab \(direction.description)"
        button.image = NSImage(systemSymbolName: direction.symbol, accessibilityDescription: label)?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))
        button.contentTintColor = NSColor(tint)
        button.setAccessibilityLabel("Show active tab \(direction.description)")
        context.coordinator.action = action
    }

    final class Coordinator: NSObject {
        var action: (() -> Void)?
        @objc func activate() { action?() }
    }
}
