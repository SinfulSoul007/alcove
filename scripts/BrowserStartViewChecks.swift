import Foundation
import BrowserCore

/// Pure geometry and color checks. No application, windows or browsing data.
@main struct BrowserStartViewChecks {
    static func main() {
        var failures = 0
        func check(_ result: Bool, _ label: String) {
            if !result { failures += 1 }
            print("\(result ? "PASS" : "FAIL") \(label)")
        }

        let scales = [0.85, 1.0, 1.35]
        let layouts = [96, 160, 196, 260, 360, 540, 800, 1600].flatMap { width in
            [64, 112, 180, 245, 380, 620, 1024].flatMap { height in
                let size = CGSize(width: width, height: height)
                return scales.map { (CGRect(origin: .zero, size: size), BrowserStartLayout(size: size, textScale: $0)) }
            }
        }
        check(layouts.allSatisfy { bounds, layout in
            bounds.contains(layout.field) && layout.field.midX == bounds.midX &&
                layout.field.width <= 500 && layout.field.height >= 48 &&
                layout.field.width - 2 * layout.inset >= 44
        }, "The whole search target stays centered and inside wide, stacked and narrow panes")
        check(layouts.allSatisfy { bounds, layout in
            guard let mark = layout.mark else { return true }
            return bounds.contains(mark) && mark.midX == bounds.midX && mark.maxY + 10 <= layout.field.minY
        }, "The onboarding arch never crowds the search action")
        let stacked = BrowserStartLayout(size: CGSize(width: 600, height: 112), textScale: 1.35)
        let narrow = BrowserStartLayout(size: CGSize(width: 160, height: 600), textScale: 1.35)
        check(stacked.mark == nil && narrow.mark == nil && narrow.field.width - 2 * narrow.inset >= 110,
              "At the native split limits the decoration yields to a usable enlarged search control")
        let normal = BrowserStartLayout(size: CGSize(width: 800, height: 600), textScale: 1)
        check(normal.mark != nil && normal.field.width == 500 && normal.field.midY < 300,
              "The standard pane retains the arch and a bounded address action")
        let zero = BrowserStartLayout(size: .zero, textScale: 1)
        check(zero.mark == nil && zero.field == .zero, "A temporarily collapsed pane has no negative dimensions")

        var palettes = SidebarTheme.allCases.map(\.palette)
        let extremes: [ThemeColor] = [.black, .white, .init(0.5, 0.5, 0.5), .init(1, 0, 1), .init(0, 1, 0)]
        for background in extremes {
            for accent in extremes {
                var custom = CustomTheme(background: background, secondary: accent, accent: accent)
                custom.grain = 1
                palettes.append(custom)
                custom.useGradient = false
                palettes.append(custom)
            }
        }
        let themes = palettes.map(AppearanceTheme.init)
        for increased in [false, true] {
            let surfaces = themes.map { BrowserStartColors(theme: $0, increasedContrast: increased) }
            check(surfaces.allSatisfy { $0.label.contrast(with: $0.fill) >= 7 },
                  "Prompt contrast reaches 7:1 for presets and custom extremes with increased contrast \(increased)")
            check(surfaces.allSatisfy { $0.hint.contrast(with: $0.keycap) >= (increased ? 7 : 4.5) },
                  "The shortcut stays readable against its own tinted keycap with increased contrast \(increased)")
        }
        if failures > 0 { exit(1) }
    }
}
