import Foundation
import BrowserCore
var failures = 0
func check(_ value: @autoclosure () -> Bool, _ name: String) { if value() { print("PASS: \(name)") } else { print("FAIL: \(name)"); failures += 1 } }
var settings = AppearanceSettings()
settings.textScale = 9; settings.cornerRadius = -3; settings.favoriteColumns = 200
let safe = settings.normalized
check(safe.textScale == 1.35 && safe.cornerRadius == 4 && safe.favoriteColumns == 6, "Customization bounds prevent unusable text, shapes and grids")
settings = AppearanceSettings(); settings.favoriteColumns = 6
check(settings.columns(for: 196) == 4, "Favorites grid reduces columns in a narrow sidebar")
settings.textScale = 1.35
check(settings.columns(for: 196) == 3, "Larger type reserves enough width for Favorite icons")
settings.density = .compact
check(settings.normalized.rowHeight >= 28, "Compact sidebar retains a usable row hit target")
check(ThemeColor.readableForeground(over: [.white]) == .black, "Light themes choose dark readable text")
check(ThemeColor.readableForeground(over: [.black]) == .white, "Dark themes choose light readable text")
let color = ThemeColor(-1, .infinity, 3)
check(color.red == 0 && color.green == 0.5 && color.blue == 1, "Malformed custom colors normalize safely")
let extremes = CustomTheme(background: .black, secondary: .white, accent: .black)
let displayed = extremes.resolvedForDisplay
let foreground = ThemeColor.readableForeground(over: [extremes.background, extremes.secondary])
let gradientSamples = (0...100).map { displayed.background.mixed(with: displayed.secondary, fraction: Double($0) / 100) }
check(gradientSamples.allSatisfy { foreground.contrast(with: $0) >= 7 }, "Opposite-brightness custom gradient stays readable across its full width")
check(gradientSamples.allSatisfy { displayed.accent.contrast(with: $0) >= 3 }, "Matching accent and background cannot hide folder icons")
check(extremes.background == .black && extremes.secondary == .white, "Display contrast adjustment preserves the chosen colors")
let legacyData = Data("""
    {"background":{"red":0.9,"green":0.36,"blue":0.18},"secondary":{"red":0.2,"green":0.75,"blue":0.34},
     "accent":{"red":0.75,"green":0.2,"blue":0.4},"useGradient":true}
    """.utf8)
let originalTheme = try JSONDecoder().decode(CustomTheme.self, from: legacyData)
check(originalTheme.gradientDirection == .downRight, "Legacy Space palettes retain their original gradient direction")
var rotated = originalTheme
for direction in ThemeGradientDirection.allCases {
    rotated.gradientDirection = direction
    let encoded = try JSONEncoder().encode(rotated)
    let restored = try JSONDecoder().decode(CustomTheme.self, from: encoded)
    check(restored.gradientDirection == direction && restored.resolvedForDisplay.gradientDirection == direction,
          "Saved and displayed gradient preserves the \(direction.rawValue) direction")
}
rotated.gradientDirection = .downRight
check(rotated == originalTheme, "Returning to the default angle restores the original palette")
check(originalTheme.intensityValue == 1 && originalTheme.grainValue == 0,
      "Older custom themes keep full color and render without grain")
let legacyDisplay = originalTheme.resolvedForDisplay
func sameColor(_ actual: ThemeColor, _ expected: ThemeColor) -> Bool {
    abs(actual.red - expected.red) < 1e-12 && abs(actual.green - expected.green) < 1e-12 &&
      abs(actual.blue - expected.blue) < 1e-12
}
check(sameColor(legacyDisplay.background, ThemeColor(0.915, 0.456, 0.303)) &&
      sameColor(legacyDisplay.secondary, ThemeColor(0.32, 0.7875, 0.439)) &&
      sameColor(legacyDisplay.accent, ThemeColor(0.4875, 0.13, 0.26)) &&
      ThemeColor.readableForeground(over: [legacyDisplay.background, legacyDisplay.secondary]) == .black,
      "Older custom gradients retain the same resolved colors and foreground")
var muted = originalTheme
muted.intensity = 0
muted.grain = 1
let mutedDisplay = muted.resolvedForDisplay
check(mutedDisplay.background.red == mutedDisplay.background.green &&
      mutedDisplay.background.green == mutedDisplay.background.blue &&
      mutedDisplay.secondary.red == mutedDisplay.secondary.blue && muted.background == originalTheme.background,
      "Zero intensity desaturates both stops without overwriting the chosen colors")
let foregroundWithGrain = ThemeColor.readableForeground(over: [mutedDisplay.background, mutedDisplay.secondary])
let surfaceSamples = (0...100).flatMap { step in
    let color = mutedDisplay.background.mixed(with: mutedDisplay.secondary, fraction: Double(step) / 100)
    return [color.mixed(with: .black, fraction: muted.grainOpacity),
            color.mixed(with: .white, fraction: muted.grainOpacity)]
}
check(surfaceSamples.allSatisfy { foregroundWithGrain.contrast(with: $0) >= 7 &&
      mutedDisplay.accent.contrast(with: $0) >= 3 },
      "Text and folder accents stay readable between stops with the strongest grain")
let light = CustomTheme(background: .init(0.79, 0.86, 0.82), secondary: .init(0.89, 0.91, 0.78), accent: .black)
let dark = CustomTheme(background: .init(0.06, 0.15, 0.23), secondary: .init(0.07, 0.27, 0.30), accent: .white)
func minimumLabelContrast(_ palette: CustomTheme, fixedOpacity: Double? = nil) -> Double {
    let resolved = palette.resolvedForDisplay
    let end = resolved.useGradient ? resolved.secondary : resolved.background
    let text = ThemeColor.readableForeground(over: [resolved.background, end])
    let alpha = fixedOpacity ?? resolved.secondaryLabelOpacity(for: text)
    var minimum = 21.0
    for step in 0...100 {
        let stop = resolved.background.mixed(with: end, fraction: Double(step) / 100)
        for grain in [ThemeColor.black, ThemeColor.white] {
            let surface = stop.mixed(with: grain, fraction: resolved.grainOpacity)
            minimum = min(minimum, surface.contrast(with: surface.mixed(with: text, fraction: alpha)))
        }
    }
    return minimum
}
check(minimumLabelContrast(light, fixedOpacity: 0.88 * 0.35) < 4.5,
      "The previous nested opacities expose a low-contrast empty Pinned shelf on Sage")
check([light, dark, extremes, originalTheme, muted].allSatisfy { minimumLabelContrast($0) >= 4.5 },
      "Composited section headers and folder hints stay readable on both light and dark textured gradients")
check(light.resolvedForDisplay.secondaryLabelOpacity(for: .black) < 0.88 &&
      dark.resolvedForDisplay.secondaryLabelOpacity(for: .white) < 0.90,
      "Muted labels preserve hierarchy when the surface has enough contrast")
let gray = ThemeColor(0.39, 0.39, 0.39)
var solid = CustomTheme(background: gray, secondary: .white, accent: gray, useGradient: false)
solid.grain = 1
let textured = solid.resolvedForDisplay
check(sameColor(textured.background, ThemeColor(0.2925, 0.2925, 0.2925)) &&
      sameColor(textured.accent, ThemeColor(0.695, 0.695, 0.695)) &&
      textured.secondaryLabelOpacity(for: .white) == 0.75 && minimumLabelContrast(solid) >= 4.5,
      "Solid themes ignore the unused stop and preserve contrast through the brightest grain")
solid.grain = 0
let flat = solid.resolvedForDisplay
check(sameColor(flat.background, ThemeColor(0.3315, 0.3315, 0.3315)) &&
      sameColor(flat.accent, ThemeColor(0.6645, 0.6645, 0.6645)) &&
      flat.secondaryLabelOpacity(for: .white) == 0.7,
      "Removing grain recomputes the solid background, accent and muted text")
var malformed = muted
malformed.intensity = -.infinity
malformed.grain = 2
check(malformed.intensityValue == 1 && malformed.grainValue == 1,
      "Non-finite or out-of-range theme controls normalize before rendering")
var workspace = Space(name: "Owned appearance test")
workspace.customTheme = muted
let restoredSpace = try JSONDecoder().decode(Space.self, from: JSONEncoder().encode(workspace))
check(restoredSpace.customTheme == muted && restoredSpace.customTheme?.grainValue == 1,
      "Intensity and grain round-trip with the Space palette")
var savedThemes = SavedThemes()
try savedThemes.save(muted, name: "  Blue hour  ")
let saved = savedThemes.items[0]
check(saved.name == "Blue hour" && saved.palette == muted, "Saved themes preserve original effects and trim names")
check((try? savedThemes.save(originalTheme, name: "BLUE HOUR")) == nil &&
      (try? savedThemes.save(muted, name: "Copy")) == nil, "Duplicate names and duplicate colors are rejected")
for name in ["  ", "Two\nlines", String(repeating: "a", count: 41)] {
    check((try? savedThemes.rename(saved, to: name)) == nil, "Invalid names keep the existing saved theme intact")
}
let savedRow = try JSONSerialization.jsonObject(with: JSONEncoder().encode(saved))
try savedThemes.save(originalTheme, name: "Daylight")
let nextRow = try JSONSerialization.jsonObject(with: JSONEncoder().encode(savedThemes.items[0]))
let damaged = try JSONSerialization.data(withJSONObject: ["suspendTabs": false, "archiveAfterDays": 0, "savedThemes": [NSNull(), savedRow, savedRow, ["name": 7], nextRow]])
let recovered = try JSONDecoder().decode(Preferences.self, from: damaged)
check(recovered.savedThemes?.items == Array(savedThemes.items.reversed()), "Unreadable and duplicate swatches leave valid themes in order")
let legacyPreferences = try JSONDecoder().decode(Preferences.self, from: Data(#"{"suspendTabs":false,"archiveAfterDays":0}"#.utf8))
check(legacyPreferences.savedThemes == nil, "Existing preferences load without a theme library")
for i in 2..<SavedThemes.limit {
    var variant = originalTheme
    variant.grain = Double(i) / Double(SavedThemes.limit)
    try savedThemes.save(variant, name: "Grain \(i)")
}
check((try? savedThemes.save(extremes, name: "One more")) == nil && savedThemes.items.count == SavedThemes.limit,
      "A full library keeps the oldest saved theme")
check(OnboardingPolicy.shouldPresent(isPrivate: false, savingEnabled: true, completed: false, hasSavedDocument: false), "A fresh install receives the welcome experience")
check(!OnboardingPolicy.shouldPresent(isPrivate: true, savingEnabled: true, completed: false, hasSavedDocument: false), "Private windows never run or persist onboarding")
check(!OnboardingPolicy.shouldPresent(isPrivate: false, savingEnabled: true, completed: nil, hasSavedDocument: true), "Upgrading an existing session does not replay first-launch setup")
check(OnboardingPolicy.shouldPresent(isPrivate: false, savingEnabled: true, completed: false, hasSavedDocument: true), "Interrupted setup can resume after relaunch")
check(!OnboardingPolicy.shouldPresent(isPrivate: false, savingEnabled: false, completed: false, hasSavedDocument: false), "Locked existing data never masquerades as a fresh install")
let sparse = try? JSONDecoder().decode(AppearanceSettings.self, from: Data("{\"textScale\":999,\"favoriteColumns\":50}".utf8))
check(sparse?.textScale == 1.35 && sparse?.density == .comfortable && sparse?.favoriteColumns == 6, "Appearance decoding supplies defaults and normalizes bounds")
var resize = SidebarResizeState()
resize.begin(at: 236); resize.drag(by: 1000, windowWidth: 1000)
check(resize.temporaryWidth == 360, "Live sidebar drag stays bounded without committing preferences")
check(resize.finish() == 360 && resize.temporaryWidth == nil, "Sidebar width commits only when the resize finishes")
resize.begin(at: 300); resize.drag(by: -40, windowWidth: 1000); resize.cancel()
check(resize.finish() == nil, "Cancelled resize produces no persisted width")
resize.drag(by: 90, windowWidth: 1000)
check(resize.temporaryWidth == nil, "A late drag cannot revive a cancelled sidebar resize")
resize.begin(at: 236); _ = resize.finish(); resize.drag(by: 50, windowWidth: 1000)
check(resize.temporaryWidth == nil, "A late drag cannot revive a finished sidebar resize")
var hover = SidebarHoverState()
let reveal = hover.schedule(); hover.completeReveal(reveal)
let staleHide = hover.schedule(); hover.cancelPending(); hover.completeHide(staleHide)
check(hover.revealed, "Reentering the floating sidebar cancels stale delayed hides")
let staleReveal = hover.schedule(); hover.reset(); hover.completeReveal(staleReveal)
check(!hover.revealed, "Pinning or resetting cancels a pending sidebar reveal")
do {
    let original = Space(name: "Personal")
    var draft = WelcomeSpaceDraft(original, index: 1)
    check(draft.symbol == .moon, "Welcome reflects the same default icon as the sidebar")
    draft.name = " \n "
    let blank = try draft.applying(to: original)
    check(blank == original && draft.displayName == original.name, "Clearing a name keeps the existing Space intact")
    draft.name = "  Design  "
    draft.symbol = .code
    var current = original
    current.theme = "iris"
    let result = try draft.applying(to: current)
    check(result.name == "Design" && result.icon == SpaceSymbol.code.rawValue && result.theme == "iris" &&
          result.id == original.id && result.tabs == original.tabs, "Welcome changes only the edited fields of the original Space")
    draft.name = String(repeating: "🌕", count: 64)
    check(draft.displayName.count == 60, "Welcome respects the Space name limit without splitting a grapheme")
    let other = Space(name: "Personal")
    check((try? draft.applying(to: other)) == nil, "A late welcome action cannot rename a different Space")
    current.name = "Renamed elsewhere"
    check((try? draft.applying(to: current)) == nil, "A simultaneous rename cannot be silently overwritten")
    draft.name = ""
    let merged = try draft.applying(to: current)
    check(merged.name == current.name && merged.icon == SpaceSymbol.code.rawValue, "An icon-only edit preserves a concurrent rename")
    current.icon = SpaceSymbol.star.rawValue
    check((try? draft.applying(to: current)) == nil, "An edited icon cannot overwrite a newer selection")
    current = original
    current.profileID = UUID()
    check((try? draft.applying(to: current)) == nil, "A draft cannot follow a Space to a different profile")
    let legacy = Space(name: " ")
    let repaired = try WelcomeSpaceDraft(legacy, index: 0).applying(to: legacy)
    check(repaired.name == "Personal", "Setup can repair an older blank Space name")
} catch {
    check(false, "Welcome Space draft checks failed \(error)")
}
exit(failures == 0 ? 0 : 1)
