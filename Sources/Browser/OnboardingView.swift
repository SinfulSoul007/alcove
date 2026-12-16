import SwiftUI
import BrowserCore

struct OnboardingView: View {
    @ObservedObject var store: BrowserStore
    let updates: UpdateController
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var step = 0
    @State private var automaticChecks = false
    @State private var introDismissed = false
    @State private var draft: WelcomeSpaceDraft
    @State private var density: SidebarDensity?
    @State private var setupError: String?

    init(store: BrowserStore, updates: UpdateController) {
        self.store = store
        self.updates = updates
        _draft = State(initialValue: WelcomeSpaceDraft(store.space, index: store.spaceIndex))
    }

    private var animates: Bool { !reduceMotion && store.appearance.animationsEnabled }
    private var showsIntro: Bool { animates && !introDismissed }
    private var motion: Animation? { animates ? .spring(response: 0.5, dampingFraction: 0.86) : nil }
    var body: some View {
        GeometryReader { geometry in
            let compact = geometry.size.height < 560
            ZStack {
                store.activeTheme.surface
                    .overlay {
                        RadialGradient(colors: [store.activeTheme.accent.opacity(0.12), store.activeTheme.accent.opacity(0)],
                                       center: UnitPoint(x: 0.8, y: 0.16), startRadius: 0, endRadius: 430)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                    .ignoresSafeArea()
                VStack(spacing: 0) {
                    HStack {
                        HStack(spacing: 9) {
                            AlcovePortal().stroke(store.activeTheme.accent, style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
                                .frame(width: 20, height: 21).accessibilityHidden(true)
                            Text("ALCOVE").font(.system(size: 11, weight: .semibold)).tracking(3)
                        }.opacity(0.8)
                        Spacer()
                        Button("Skip setup") { withAnimation(motion) { store.finishOnboarding() } }
                            .buttonStyle(.plain).font(.system(size: 12)).opacity(0.65)
                            .accessibilityHint("Start browsing without saving the final setup form").accessibilityIdentifier("welcome-skip")
                    }.padding(.bottom, compact ? 12 : 24)
                    ScrollView {
                        VStack(spacing: 24) {
                            if step == 0 { introduction(compact: compact) }
                            else if step == 1 { styleStep(compact: geometry.size.height < 680) }
                            else { setupStep(sideBySide: geometry.size.width >= 740 && geometry.size.height < 700,
                                             short: geometry.size.height < 465) }
                        }.frame(maxWidth: .infinity).padding(.vertical, compact && step != 2 ? 8 : 4)
                    }.id(step)
                    if let setupError, step == 2 {
                        HStack {
                            Label(setupError, systemImage: "exclamationmark.circle")
                                .fixedSize(horizontal: false, vertical: true)
                            Button("Reload", action: reloadSpace)
                        }.font(.callout).padding(.top, 8)
                    }
                    HStack {
                        VStack(alignment: .leading, spacing: 7) {
                            Text(["Welcome", "Your atmosphere", "Make it yours"][step])
                                .font(.system(size: 11, weight: .medium)).opacity(0.65)
                            HStack(spacing: 6) {
                                ForEach(0..<3) { index in
                                    Capsule().fill(store.activeTheme.ink.opacity(index == step ? 0.8 : 0.18))
                                        .frame(width: index == step ? 23 : 7, height: 4)
                                }
                            }
                        }.accessibilityElement(children: .ignore).accessibilityLabel("Setup step \(step + 1) of 3")
                        Spacer()
                        if step > 0 { Button("Back") { withAnimation(motion) { step -= 1 } }.buttonStyle(.plain).padding(.trailing, 12).accessibilityIdentifier("welcome-back") }
                        Button {
                            if step == 2 { finish() }
                            else { withAnimation(motion) { step += 1 } }
                        } label: {
                            Text(step == 2 ? "Start browsing" : "Continue")
                                .foregroundStyle(ThemeColor.readableForeground(over: [store.activeTheme.palette.resolvedForDisplay.accent]).color)
                                .font(.system(size: 13, weight: .medium)).padding(.horizontal, 16).frame(minHeight: 30)
                                .background(store.activeTheme.accent, in: Capsule()).contentShape(Capsule())
                        }.buttonStyle(.plain).keyboardShortcut(.defaultAction).accessibilityIdentifier("welcome-continue")
                    }.padding(.top, compact ? 12 : 20)
                }
                .padding(compact ? 24 : 32).frame(width: min(900, geometry.size.width - 48), height: geometry.size.height - 48)
                .allowsHitTesting(!showsIntro).accessibilityHidden(showsIntro).disabled(showsIntro)
                if showsIntro {
                    LaunchIntroduction {
                        withAnimation(.easeInOut(duration: 0.28)) { introDismissed = true }
                    }.transition(.opacity).zIndex(1)
                }
            }.foregroundStyle(store.activeTheme.ink)
                .environment(\.colorScheme, store.activeTheme.isDark ? .dark : .light)
                .onAppear {
                    automaticChecks = store.preferences.automaticUpdateChecks ?? false
                }
                .onChange(of: store.space.id) { _, _ in reloadSpace() }
                .onChange(of: store.space.effectiveProfileID) { _, _ in reloadSpace() }
                .onChange(of: animates, initial: true) { _, enabled in
                    if !enabled { introDismissed = true }
                }
        }
    }
    private func introduction(compact: Bool) -> some View {
        VStack(spacing: compact ? 16 : 22) {
            if !compact {
                ZStack {
                    RoundedRectangle(cornerRadius: 36).fill(store.activeTheme.tile)
                        .frame(width: 150, height: 150).rotationEffect(.degrees(-6))
                    AlcovePortal().stroke(store.activeTheme.accent, style: StrokeStyle(lineWidth: 9, lineCap: .round, lineJoin: .round))
                        .frame(width: 105, height: 114)
                    Circle().fill(store.activeTheme.accent).frame(width: 7, height: 7).offset(x: 70, y: -55)
                }.frame(height: 180).accessibilityHidden(true)
            }
            Text("A little more room\nfor the internet.")
                .font(.system(size: compact ? 32 : 46, weight: .medium, design: .rounded))
                .multilineTextAlignment(.center).accessibilityAddTraits(.isHeader)
            Text("Keep your favorites close. Give every project its own Space.\nMake the internet feel a little more like home.")
                .font(.system(size: compact ? 13 : 15)).multilineTextAlignment(.center).lineSpacing(5).opacity(0.65)
            if !compact {
                HStack(spacing: 24) {
                    Label("Spaces", systemImage: "rectangle.stack")
                    Label("Favorites", systemImage: "star")
                    Label("Your style", systemImage: "paintpalette")
                }.font(.system(size: 11, weight: .medium)).opacity(0.55).padding(.top, 4)
            }
        }.transition(.opacity.combined(with: .offset(x: animates ? 18 : 0)))
    }
    private func styleStep(compact: Bool) -> some View {
        VStack(spacing: compact ? 10 : 20) {
            VStack(spacing: 8) {
                Text("Find your atmosphere.")
                    .font(.system(size: compact ? 23 : 32, weight: .medium, design: .rounded))
                    .accessibilityAddTraits(.isHeader)
                if !compact {
                    Text("Choose a starting point for this Space.")
                        .font(.system(size: 13)).multilineTextAlignment(.center).opacity(0.65)
                }
            }
            if compact {
                HStack(spacing: 20) {
                    AppearancePreview(theme: store.activeTheme, settings: store.appearance)
                        .frame(maxWidth: 340).frame(height: 152)
                    themeChoices(compact: true).frame(minWidth: 240, maxWidth: 320)
                }.frame(maxWidth: 680)
            } else {
                AppearancePreview(theme: store.activeTheme, settings: store.appearance)
                    .frame(maxWidth: 520).frame(height: 220)
                themeChoices(compact: false).frame(maxWidth: 540)
                Text("Every color and detail can be changed later.").font(.system(size: 11)).opacity(0.55)
            }
        }.frame(maxWidth: .infinity).transition(.opacity.combined(with: .offset(x: animates ? 18 : 0)))
    }

    private func themeChoices(compact: Bool) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: compact ? 8 : 10), count: compact ? 4 : 6),
                  spacing: compact ? 8 : 12) {
            ForEach(SidebarTheme.allCases) { preset in
                let selected = (store.space.theme ?? SidebarTheme.midnight.rawValue) == preset.rawValue && store.space.customTheme == nil
                Button { withAnimation(motion) { store.setTheme(preset) } } label: {
                    VStack(spacing: compact ? 4 : 6) {
                        RoundedRectangle(cornerRadius: compact ? 8 : 10).fill(AppearanceTheme(palette: preset.palette).gradient)
                            .frame(height: compact ? 29 : 38)
                            .overlay {
                                RoundedRectangle(cornerRadius: compact ? 8 : 10)
                                    .strokeBorder(store.activeTheme.ink.opacity(selected ? 0.8 : 0.18), lineWidth: selected ? 1.5 : 1)
                            }
                            .overlay {
                                if selected { Image(systemName: "checkmark").font(.system(size: 12, weight: .semibold)).foregroundStyle(preset.ink) }
                            }
                        Text(preset.name).font(.system(size: compact ? 11 : 10, weight: selected ? .semibold : .regular))
                            .lineLimit(1).minimumScaleFactor(0.85)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).help(preset.name).accessibilityLabel(preset.name)
                    .accessibilityAddTraits(selected ? .isSelected : []).accessibilityIdentifier("welcome-theme-\(preset.rawValue)")
            }
        }
    }
    private func setupStep(sideBySide: Bool, short: Bool) -> some View {
        // A short window still has room beside the Space editor. Keep the same
        // controls mounted across a resize so it doesn't reset text focus.
        let columns = sideBySide ? AnyLayout(HStackLayout(alignment: .top, spacing: 24))
                                 : AnyLayout(VStackLayout(alignment: .leading, spacing: 20))
        return VStack(alignment: .leading, spacing: short ? 8 : (sideBySide ? 12 : 20)) {
            Text("Make yourself at home.")
                .font(.system(size: sideBySide ? 23 : 30, weight: .medium, design: .rounded))
                .accessibilityAddTraits(.isHeader)
            columns {
                VStack(alignment: .leading, spacing: sideBySide ? 10 : 20) {
                    WelcomeSpaceEditor(draft: $draft, theme: store.activeTheme, motion: motion, compact: sideBySide)
                    Picker("Tab density", selection: Binding(get: { density ?? store.appearance.density }, set: { density = $0 })) {
                        ForEach(SidebarDensity.allCases) { Text($0.rawValue.capitalized).tag($0) }
                    }.pickerStyle(.segmented).controlSize(sideBySide ? .small : .regular)
                }.frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .leading, spacing: sideBySide ? 12 : 20) {
                    if updates.updatesEnabled {
                        VStack(alignment: .leading, spacing: 6) {
                            Toggle("Check for new versions automatically", isOn: $automaticChecks)
                            Text("Alcove checks GitHub at most once a day without sending your browsing history. You choose when to install.")
                                .font(.caption).foregroundStyle(store.activeTheme.secondaryInk)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    } else {
                        Text(updates.unavailableReason).font(.caption).foregroundStyle(store.activeTheme.secondaryInk)
                    }
                    DefaultBrowserControl()
                    Text("This preview isn’t notarized. macOS may block it.")
                        .font(.caption).foregroundStyle(store.activeTheme.secondaryInk)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(alignment: .top, spacing: 10) {
                let peekTip = store.pageEngine == .webKit ? " Shift-click a link to Peek." : ""
                Image(systemName: "keyboard")
                Text("⌘T opens the command bar.\(peekTip) Drag the sidebar edge to resize it.")
                    .font(.system(size: 12)).lineSpacing(4)
            }.padding(short ? 0 : 16).frame(maxWidth: .infinity, alignment: .leading)
                .background(short ? Color.clear : store.activeTheme.tile, in: RoundedRectangle(cornerRadius: 12))
        }.frame(maxWidth: sideBySide ? 740 : 480).transition(.opacity.combined(with: .offset(x: animates ? 18 : 0)))
    }
    private func reloadSpace() {
        draft = WelcomeSpaceDraft(store.space, index: store.spaceIndex)
        setupError = nil
    }
    private func finish() {
        do {
            try withAnimation(motion) {
                try store.finishOnboarding(space: draft, density: density,
                    automaticChecks: updates.updatesEnabled ? automaticChecks : nil)
            }
        } catch { setupError = error.localizedDescription }
    }
}

struct WelcomeSpaceEditor: View {
    @Binding var draft: WelcomeSpaceDraft
    let theme: AppearanceTheme
    let motion: Animation?
    var compact = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 6 : 12) {
            HStack(spacing: 12) {
                Image(systemName: draft.symbol.rawValue)
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(theme.accent)
                    .frame(width: compact ? 38 : 44, height: compact ? 38 : 44)
                    .background(theme.accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 13))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Space name").font(.caption).foregroundStyle(theme.secondaryInk)
                    TextField("Name this Space", text: $draft.name, prompt: Text(draft.displayName).foregroundStyle(theme.secondaryInk))
                        .textFieldStyle(.plain).font(.system(size: 18, weight: .semibold))
                        .focused($focused).accessibilityLabel("Space name").accessibilityIdentifier("welcome-space-name")
                        .onChange(of: draft.name) { _, name in
                            if name.count > 60 { draft.name = String(name.prefix(60)) }
                        }
                }
                if focused {
                    Text("\(draft.name.count)/60").font(.caption.monospacedDigit())
                        .foregroundStyle(theme.secondaryInk).fixedSize()
                }
            }
            ViewThatFits(in: .horizontal) {
                iconRow(SpaceSymbol.allCases[...])
                VStack(spacing: 6) {
                    let split = (SpaceSymbol.allCases.count + 1) / 2
                    iconRow(SpaceSymbol.allCases.prefix(split))
                    iconRow(SpaceSymbol.allCases.dropFirst(split))
                }
            }
        }.foregroundStyle(theme.ink).tint(theme.accent).padding(compact ? 10 : 14)
            .background(theme.tile, in: RoundedRectangle(cornerRadius: 18))
            .overlay { RoundedRectangle(cornerRadius: 18).strokeBorder(focused ? theme.accent : theme.ink.opacity(0.10), lineWidth: focused ? 1.5 : 1) }
    }
    private func iconRow(_ symbols: ArraySlice<SpaceSymbol>) -> some View {
        HStack(spacing: 4) {
            ForEach(symbols) { symbol in
                let selected = symbol == draft.symbol
                Button {
                    withAnimation(motion) { draft.symbol = symbol }
                } label: {
                    Image(systemName: symbol.rawValue)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(selected ? theme.accent : theme.ink)
                        .frame(minWidth: 30, idealWidth: 30, maxWidth: .infinity, minHeight: 30)
                        .background(selected ? theme.accent.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 8))
                        .overlay { if selected { RoundedRectangle(cornerRadius: 8).strokeBorder(theme.accent, lineWidth: 1.5) } }
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).help(symbol.name)
                    .accessibilityLabel("\(symbol.name) Space icon").accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("welcome-icon-\(symbol.rawValue)")
            }
        }
    }
}
