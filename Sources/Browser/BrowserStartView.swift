import SwiftUI
import BrowserCore

/// An empty pane opens Alcove's existing address bar. No second input, suggestions
/// or history are needed until the person browsing explicitly asks for them.
struct BrowserStartView: View {
    let theme: AppearanceTheme
    let textScale: Double
    let isPrivate: Bool
    let showCommand: () -> Void

    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var hovering = false

    var body: some View {
        GeometryReader { geometry in
            let layout = BrowserStartLayout(size: geometry.size, textScale: textScale)
            let colors = BrowserStartColors(theme: theme, increasedContrast: contrast == .increased)
            ZStack {
                theme.surface
                    .overlay((theme.isDark ? Color.black : Color.white).opacity(theme.isDark ? 0.22 : 0.34))
                    .overlay {
                        if theme.palette.useGradient && !reduceTransparency && contrast != .increased {
                            RadialGradient(colors: [theme.accent.opacity(0.10), .clear],
                                           center: UnitPoint(x: 0.5, y: 0.37), startRadius: 0,
                                           endRadius: max(1, min(450, geometry.size.width * 0.6)))
                        }
                    }
                    .allowsHitTesting(false).accessibilityHidden(true)
                if let mark = layout.mark {
                    portal(size: mark.width)
                        .position(x: mark.midX, y: mark.midY)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
                searchButton(layout, colors: colors)
                    .position(x: layout.field.midX, y: layout.field.midY)
            }
        }
        .clipped()
    }

    private func portal(size: CGFloat) -> some View {
        ZStack {
            AlcovePortal().stroke(theme.accent, style: StrokeStyle(lineWidth: size * 0.073, lineCap: .round))
            Circle().fill(theme.accent).frame(width: size * 0.09, height: size * 0.09)
                .offset(x: size * 0.37, y: -size * 0.33)
        }.frame(width: size, height: size)
    }

    private func searchButton(_ layout: BrowserStartLayout, colors: BrowserStartColors) -> some View {
        let shape = RoundedRectangle(cornerRadius: min(17, layout.field.height * 0.30), style: .continuous)
        let symbol = Image(systemName: isPrivate ? "lock.fill" : "magnifyingglass")
        let prompt = Text("Search or enter a URL").fixedSize()
        return Button(action: showCommand) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    symbol
                    prompt
                    Spacer(minLength: 8)
                    Text("⌘ L").font(.system(size: 12 * textScale, weight: .medium, design: .rounded))
                        .foregroundStyle(colors.hint.color).fixedSize()
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(colors.keycap.color, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                HStack(spacing: 10) { symbol; prompt }
                HStack(spacing: 8) { symbol; Text("Search").fixedSize() }
                symbol
            }
            .font(.system(size: 16 * textScale, weight: .medium))
            .foregroundStyle(colors.label.color)
            .padding(.horizontal, layout.inset)
            .frame(width: layout.field.width, height: layout.field.height)
            .background(shape.fill(colors.fill.color)
                .shadow(color: .black.opacity(theme.isDark ? 0.17 : 0.08), radius: 12, y: 5))
            .overlay(shape.strokeBorder(hovering ? theme.accent : theme.foreground.color.opacity(contrast == .increased ? 0.7 : 0.13),
                                        lineWidth: hovering || contrast == .increased ? 2 : 1))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityIdentifier("browser-start-search")
        .accessibilityLabel(isPrivate ? "Search or enter a URL in this private window" : "Search or enter a URL")
        .help("Open the address bar (⌘L)")
    }
}

/// Place the control just above the visual midpoint. In stacked panes the
/// decoration disappears before it can crowd the address action.
struct BrowserStartLayout {
    let field: CGRect
    let inset: CGFloat
    let mark: CGRect?

    init(size: CGSize, textScale: Double) {
        let width = max(0, size.width), height = max(0, size.height)
        let fieldWidth = min(500, width - min(72, width * 0.15))
        let fieldHeight = min(height, max(48, 54 * textScale))
        let top = (height - fieldHeight) * 0.46
        field = CGRect(x: (width - fieldWidth) / 2, y: top, width: fieldWidth, height: fieldHeight)
        inset = min(18, fieldWidth * 0.075)
        let side = min(72, width * 0.23, top * 0.55)
        mark = side >= 42 ? CGRect(x: (width - side) / 2, y: top - side * 1.28, width: side, height: side) : nil
    }
}

/// An opaque, Space-tinted field keeps text independent of the gradient,
/// optional grain and accent brightness behind it.
struct BrowserStartColors {
    let fill: ThemeColor
    let label: ThemeColor
    let keycap: ThemeColor
    let hint: ThemeColor

    init(theme: AppearanceTheme, increasedContrast: Bool) {
        let base = theme.isDark ? ThemeColor(0.13, 0.13, 0.15) : .white
        fill = base.mixed(with: theme.palette.accent, fraction: theme.isDark ? 0.075 : 0.025)
        let ink = theme.foreground
        label = fill.mixed(with: ink, fraction: increasedContrast ? 1 : 0.85)
        keycap = fill.mixed(with: ink, fraction: 0.08)
        hint = keycap.mixed(with: ink, fraction: increasedContrast ? 1 : 0.72)
    }
}
