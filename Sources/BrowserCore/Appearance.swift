import Foundation

public enum SidebarDensity: String, Codable, CaseIterable, Identifiable {
    case compact, comfortable, spacious
    public var id: String { rawValue }
    public var rowHeight: Double { self == .compact ? 30 : (self == .spacious ? 40 : 34) }
}
public struct ThemeColor: Codable, Equatable, Hashable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double
    private static func bounded(_ value: Double) -> Double { value.isFinite ? min(1, max(0, value)) : 0.5 }
    public init(_ red: Double, _ green: Double, _ blue: Double) { self.red = Self.bounded(red); self.green = Self.bounded(green); self.blue = Self.bounded(blue) }
    enum CodingKeys: CodingKey { case red, green, blue }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(try values.decodeIfPresent(Double.self, forKey: .red) ?? 0.5, try values.decodeIfPresent(Double.self, forKey: .green) ?? 0.5, try values.decodeIfPresent(Double.self, forKey: .blue) ?? 0.5)
    }
    public static let white = ThemeColor(1, 1, 1)
    public static let black = ThemeColor(0, 0, 0)
    public func mixed(with other: ThemeColor, fraction: Double) -> ThemeColor {
        let amount = min(1, max(0, fraction))
        return ThemeColor(red + (other.red - red) * amount, green + (other.green - green) * amount, blue + (other.blue - blue) * amount)
    }
    fileprivate func withSaturation(_ amount: Double) -> ThemeColor {
        guard amount != 1 else { return self }
        let gray = 0.2126 * red + 0.7152 * green + 0.0722 * blue
        return ThemeColor(gray + (red - gray) * amount, gray + (green - gray) * amount,
                          gray + (blue - gray) * amount)
    }
    public func contrast(with other: ThemeColor) -> Double {
        Self.contrast(luminance, other.luminance)
    }
    fileprivate static func contrast(_ a: Double, _ b: Double) -> Double {
        (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }
    public var luminance: Double {
        func linear(_ value: Double) -> Double { value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }
    public static func readableForeground(over colors: [ThemeColor]) -> ThemeColor {
        guard !colors.isEmpty else { return .white }
        var whiteContrast = Double.infinity
        var blackContrast = Double.infinity
        for color in colors {
            let value = color.luminance + 0.05
            whiteContrast = min(whiteContrast, 1.05 / value)
            blackContrast = min(blackContrast, value / 0.05)
        }
        return whiteContrast >= blackContrast ? .white : .black
    }
}
public enum ThemeGradientDirection: String, CaseIterable, Sendable {
    case right, downRight = "down.right", down, downLeft = "down.left"
    case left, upLeft = "up.left", up, upRight = "up.right"
}

public struct CustomTheme: Codable, Equatable, Sendable {
    public var background: ThemeColor
    public var secondary: ThemeColor
    public var accent: ThemeColor
    public var useGradient: Bool
    public var intensity: Double?
    public var grain: Double?
    // Older palettes have no direction. Keep the original diagonal and omit
    // its key when saving so switching back restores the original palette.
    private var direction: String?
    public var gradientDirection: ThemeGradientDirection {
        get { direction.flatMap(ThemeGradientDirection.init(rawValue:)) ?? .downRight }
        set { direction = newValue == .downRight ? nil : newValue.rawValue }
    }
    public init(background: ThemeColor, secondary: ThemeColor, accent: ThemeColor, useGradient: Bool = true) { self.background = background; self.secondary = secondary; self.accent = accent; self.useGradient = useGradient }
    public var intensityValue: Double {
        guard let intensity, intensity.isFinite else { return 1 }
        return min(1.5, max(0, intensity))
    }
    public var grainValue: Double {
        guard let grain, grain.isFinite else { return 0 }
        return min(1, max(0, grain))
    }
    public var grainOpacity: Double { grainValue * 0.08 }

    // Stop sampling a rejected shade as soon as it fails. Flat backgrounds
    // have a single stop, but still need both extremes of any grain.
    private func surfaceMatches(_ test: (ThemeColor) -> Bool) -> Bool {
        let grain = grainOpacity
        let end = useGradient ? secondary : background
        let last = background == end ? 0 : 16
        for step in 0...last {
            let stop = background.mixed(with: end, fraction: Double(step) / 16)
            if grain > 0 {
                guard test(stop.mixed(with: .black, fraction: grain)),
                      test(stop.mixed(with: .white, fraction: grain)) else { return false }
            } else if !test(stop) { return false }
        }
        return true
    }

    /// Use on the resolved palette. Measure the composited label rather than
    /// the opaque foreground, including both extremes of the texture.
    public func secondaryLabelOpacity(for foreground: ThemeColor) -> Double {
        for step in 12..<20 {
            let opacity = Double(step) / 20
            if surfaceMatches({ $0.contrast(with: $0.mixed(with: foreground, fraction: opacity)) >= 4.6 }) {
                return opacity
            }
        }
        return 1
    }

    /// Retain the user's colors in storage while keeping text and accents legible on screen.
    public var resolvedForDisplay: CustomTheme {
        let start = background.withSaturation(intensityValue)
        let end = secondary.withSaturation(intensityValue)
        var resolved = self
        let foreground = ThemeColor.readableForeground(over: useGradient ? [start, end] : [start])
        let shade: ThemeColor = foreground == .white ? .black : .white
        let textLuminance = foreground.luminance
        var backgrounds = [Double]()
        backgrounds.reserveCapacity(useGradient ? (grainOpacity > 0 ? 34 : 17) : 2)
        for step in 0...20 {
            backgrounds.removeAll(keepingCapacity: true)
            let amount = Double(step) / 20
            resolved.background = start.mixed(with: shade, fraction: amount)
            resolved.secondary = end.mixed(with: shade, fraction: amount)
            if resolved.surfaceMatches({ stop in
                let value = stop.luminance
                guard ThemeColor.contrast(textLuminance, value) >= 7 else { return false }
                backgrounds.append(value)
                return true
            }) { break }
        }
        // Reuse the accepted surface luminances across accent candidates.
        for step in 0...20 {
            resolved.accent = accent.mixed(with: foreground, fraction: Double(step) / 20)
            let value = resolved.accent.luminance
            if backgrounds.allSatisfy({ ThemeColor.contrast(value, $0) >= 3 }) { break }
        }
        return resolved
    }
}
public struct AppearanceSettings: Codable, Equatable {
    public var density = SidebarDensity.comfortable
    public var textScale = 1.0
    public var cornerRadius = 8.0
    public var favoriteColumns = 3
    public var showFavicons = true
    public var alwaysShowCloseButtons = false
    public var animationsEnabled = true
    public init() {}
    enum CodingKeys: CodingKey { case density, textScale, cornerRadius, favoriteColumns, showFavicons, alwaysShowCloseButtons, animationsEnabled }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        density = try values.decodeIfPresent(SidebarDensity.self, forKey: .density) ?? .comfortable
        textScale = try values.decodeIfPresent(Double.self, forKey: .textScale) ?? 1
        cornerRadius = try values.decodeIfPresent(Double.self, forKey: .cornerRadius) ?? 8
        favoriteColumns = try values.decodeIfPresent(Int.self, forKey: .favoriteColumns) ?? 3
        showFavicons = try values.decodeIfPresent(Bool.self, forKey: .showFavicons) ?? true
        alwaysShowCloseButtons = try values.decodeIfPresent(Bool.self, forKey: .alwaysShowCloseButtons) ?? false
        animationsEnabled = try values.decodeIfPresent(Bool.self, forKey: .animationsEnabled) ?? true
        self = normalized
    }
    public var normalized: AppearanceSettings {
        var copy = self
        copy.textScale = textScale.isFinite ? min(1.35, max(0.85, textScale)) : 1
        copy.cornerRadius = cornerRadius.isFinite ? min(18, max(4, cornerRadius)) : 8
        copy.favoriteColumns = min(6, max(2, favoriteColumns))
        return copy
    }
    public var rowHeight: Double { max(28, density.rowHeight * normalized.textScale) }
    public func columns(for width: Double) -> Int {
        let available = max(100, width - 16)
        let possible = Int(floor(available / (32 * normalized.textScale + 7)))
        return min(normalized.favoriteColumns, max(2, possible))
    }
}
public enum OnboardingPolicy {
    public static func shouldPresent(isPrivate: Bool, savingEnabled: Bool, completed: Bool?, hasSavedDocument: Bool) -> Bool {
        guard !isPrivate, savingEnabled, completed != true else { return false }
        return completed == false || !hasSavedDocument
    }
}
