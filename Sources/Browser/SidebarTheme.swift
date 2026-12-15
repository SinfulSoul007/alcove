import SwiftUI
import BrowserCore

extension ThemeColor {
    var color: Color { Color(.sRGB, red: red, green: green, blue: blue, opacity: 1) }
    init(_ color: Color) {
        let value = NSColor(color).usingColorSpace(.sRGB) ?? .gray
        self.init(value.redComponent, value.greenComponent, value.blueComponent)
    }
}
enum SidebarTheme: String, CaseIterable, Identifiable {
    case midnight, lavender, sage, sand, ocean, rose, forest, ember, slate, iris, cloud, graphite
    var id: String { rawValue }
    var name: String { rawValue.capitalized }
    var palette: CustomTheme {
        switch self {
        case .midnight: return .init(background: .init(0.065, 0.055, 0.12), secondary: .init(0.14, 0.08, 0.20), accent: .init(0.73, 0.64, 1))
        case .lavender: return .init(background: .init(0.84, 0.81, 0.92), secondary: .init(0.93, 0.84, 0.92), accent: .init(0.38, 0.25, 0.62))
        case .sage: return .init(background: .init(0.79, 0.86, 0.82), secondary: .init(0.89, 0.91, 0.78), accent: .init(0.18, 0.40, 0.31))
        case .sand: return .init(background: .init(0.89, 0.85, 0.79), secondary: .init(0.95, 0.84, 0.75), accent: .init(0.55, 0.30, 0.15))
        case .ocean: return .init(background: .init(0.06, 0.15, 0.23), secondary: .init(0.07, 0.27, 0.30), accent: .init(0.36, 0.84, 0.88))
        case .rose: return .init(background: .init(0.91, 0.78, 0.80), secondary: .init(0.96, 0.87, 0.81), accent: .init(0.59, 0.20, 0.35))
        case .forest: return .init(background: .init(0.06, 0.17, 0.13), secondary: .init(0.14, 0.23, 0.17), accent: .init(0.59, 0.86, 0.58))
        case .ember: return .init(background: .init(0.22, 0.10, 0.10), secondary: .init(0.31, 0.18, 0.11), accent: .init(1, 0.65, 0.39))
        case .slate: return .init(background: .init(0.19, 0.23, 0.30), secondary: .init(0.27, 0.28, 0.36), accent: .init(0.66, 0.76, 1))
        case .iris: return .init(background: .init(0.22, 0.12, 0.36), secondary: .init(0.34, 0.17, 0.38), accent: .init(0.92, 0.66, 1))
        case .cloud: return .init(background: .init(0.92, 0.94, 0.96), secondary: .init(0.84, 0.89, 0.95), accent: .init(0.22, 0.39, 0.67))
        case .graphite: return .init(background: .init(0.10, 0.11, 0.12), secondary: .init(0.17, 0.18, 0.20), accent: .init(0.78, 0.84, 0.94))
        }
    }
    var background: Color { palette.background.color }
    var secondary: Color { palette.secondary.color }
    var isDark: Bool { AppearanceTheme(palette: palette).isDark }
    var ink: Color { AppearanceTheme(palette: palette).ink }
    var tile: Color { AppearanceTheme(palette: palette).tile }
    var selected: Color { AppearanceTheme(palette: palette).selected }
}
private extension ThemeGradientDirection {
    var end: UnitPoint {
        switch self {
        case .right: .trailing
        case .downRight: .bottomTrailing
        case .down: .bottom
        case .downLeft: .bottomLeading
        case .left: .leading
        case .upLeft: .topLeading
        case .up: .top
        case .upRight: .topTrailing
        }
    }
}
struct AppearanceTheme {
    let palette: CustomTheme
    let foreground: ThemeColor
    let secondaryInk: Color
    let ink: Color
    let background: Color
    let accent: Color
    let gradient: LinearGradient
    let tile: Color
    let selected: Color
    var isDark: Bool { foreground == .white }

    // BrowserStore holds this value until the palette changes. Build the
    // SwiftUI paints once instead of rebuilding them for each row and resize.
    init(palette: CustomTheme) {
        self.palette = palette
        let resolved = palette.resolvedForDisplay
        foreground = ThemeColor.readableForeground(over: palette.useGradient ? [resolved.background, resolved.secondary] : [resolved.background])
        let dark = foreground == .white
        let text = foreground.color
        secondaryInk = text.opacity(resolved.secondaryLabelOpacity(for: foreground))
        ink = text.opacity(dark ? 0.90 : 0.88)
        tile = .white.opacity(dark ? 0.08 : 0.28)
        selected = .white.opacity(dark ? 0.13 : 0.56)
        accent = resolved.accent.color
        background = resolved.background.color
        let end = palette.gradientDirection.end
        gradient = LinearGradient(colors: [background, palette.useGradient ? resolved.secondary.color : background],
                                  startPoint: UnitPoint(x: 1 - end.x, y: 1 - end.y), endPoint: end)
    }

    var surface: some View {
        let opacity = palette.grainOpacity
        return gradient.overlay {
            if opacity > 0, let texture = Self.grainTexture {
                texture.opacity(opacity)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }

    private static let grainTexture: Image? = {
        let side = 97
        var seed: UInt32 = 73
        let pixels = Data((0..<(side * side)).map { _ in
            seed = 1_664_525 &* seed &+ 1_013_904_223
            return UInt8(truncatingIfNeeded: seed >> 24)
        })
        guard let provider = CGDataProvider(data: pixels as CFData),
              let image = CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 8,
                                  bytesPerRow: side, space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false,
                                  intent: .defaultIntent) else { return nil }
        return Image(decorative: image, scale: 1).resizable(resizingMode: .tile).interpolation(.none)
    }()
}
