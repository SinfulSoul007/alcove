import SwiftUI
import BrowserCore

struct AlcovePortal: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path(); let w = rect.width; let h = rect.height
        p.move(to: CGPoint(x: w * 0.2, y: h * 0.88)); p.addLine(to: CGPoint(x: w * 0.2, y: h * 0.42))
        p.addCurve(to: CGPoint(x: w * 0.8, y: h * 0.42), control1: CGPoint(x: w * 0.2, y: -h * 0.02), control2: CGPoint(x: w * 0.8, y: -h * 0.02))
        p.addLine(to: CGPoint(x: w * 0.8, y: h * 0.88))
        return p.offsetBy(dx: rect.minX, dy: rect.minY)
    }
}
struct OnboardingView: View {
    @ObservedObject var store: BrowserStore
    let updates: UpdateController
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var step = 0
    @State private var automaticChecks = false
    @State private var introDismissed = false

    private var animates: Bool { !reduceMotion && store.appearance.animationsEnabled }
    private var showsIntro: Bool { animates && !introDismissed }
    private var motion: Animation? { animates ? .spring(response: 0.5, dampingFraction: 0.86) : nil }
    var body: some View {
        GeometryReader { geometry in
            let compact = geometry.size.height < 560
            ZStack {
                store.activeTheme.surface
                    .overlay {
                        Circle().fill(store.activeTheme.accent.opacity(0.1)).frame(width: 520, height: 520)
                            .blur(radius: 90).offset(x: 240, y: -140).accessibilityHidden(true)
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
                        Button("Skip setup") { finish(saveUpdateChoice: step == 2) }
                            .buttonStyle(.plain).font(.system(size: 12)).opacity(0.65)
                            .accessibilityHint("Start browsing with your current choices").accessibilityIdentifier("welcome-skip")
                    }.padding(.bottom, compact ? 12 : 24)
                    ScrollView {
                        VStack(spacing: 24) {
                            if step == 0 { introduction(compact: compact) }
                            else if step == 1 { styleStep(compact: compact) }
                            else { setupStep }
                        }.frame(maxWidth: .infinity).padding(.vertical, compact ? 8 : 4)
                    }.scrollIndicators(.hidden)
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
                            if step == 2 { finish(saveUpdateChoice: true) }
                            else { withAnimation(motion) { step += 1 } }
                        } label: {
                            Text(step == 2 ? "Start browsing" : "Continue")
                                .foregroundStyle(ThemeColor.readableForeground(over: [store.activeTheme.palette.resolvedForDisplay.accent]).color)
                        }.buttonStyle(.borderedProminent).tint(store.activeTheme.accent).controlSize(.large).keyboardShortcut(.defaultAction).accessibilityIdentifier("welcome-continue")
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
                .onAppear {
                    automaticChecks = store.preferences.automaticUpdateChecks ?? false
                }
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
        VStack(spacing: compact ? 16 : 20) {
            VStack(spacing: 8) {
                Text("Find your atmosphere.")
                    .font(.system(size: compact ? 26 : 32, weight: .medium, design: .rounded))
                    .accessibilityAddTraits(.isHeader)
                Text("Choose a starting point for this Space.")
                    .font(.system(size: 13)).multilineTextAlignment(.center).opacity(0.65)
            }
            AppearancePreview(theme: store.activeTheme, settings: store.appearance)
                .frame(maxWidth: compact ? 420 : 520).frame(height: compact ? 170 : 220)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 6), spacing: 12) {
                ForEach(SidebarTheme.allCases) { preset in
                    let selected = (store.space.theme ?? SidebarTheme.midnight.rawValue) == preset.rawValue && store.space.customTheme == nil
                    Button { withAnimation(motion) { store.setTheme(preset) } } label: {
                        VStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: 10).fill(AppearanceTheme(palette: preset.palette).gradient)
                                .frame(height: 38)
                                .overlay {
                                    if selected { Image(systemName: "checkmark").font(.system(size: 12, weight: .semibold)).foregroundStyle(preset.ink) }
                                }
                            Text(preset.name).font(.system(size: 10, weight: selected ? .semibold : .regular))
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain).help(preset.name).accessibilityLabel(preset.name)
                        .accessibilityAddTraits(selected ? .isSelected : []).accessibilityIdentifier("welcome-theme-\(preset.rawValue)")
                }
            }.frame(maxWidth: 540)
            Text("Every color and detail can be changed later.").font(.system(size: 11)).opacity(0.55)
        }.frame(maxWidth: .infinity).transition(.opacity.combined(with: .offset(x: animates ? 18 : 0)))
    }
    private var setupStep: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Make yourself at home.").font(.system(size: 30, weight: .medium, design: .rounded))
            TextField("Name this Space", text: Binding(get: { store.space.name }, set: { store.session.spaces[store.spaceIndex].name = String($0.prefix(60)); store.save() })).textFieldStyle(.roundedBorder)
            Picker("Tab density", selection: Binding(get: { store.appearance.density }, set: { var settings = store.appearance; settings.density = $0; store.appearance = settings })) { ForEach(SidebarDensity.allCases) { Text($0.rawValue.capitalized).tag($0) } }.pickerStyle(.segmented)
            if updates.updatesEnabled {
                Toggle("Check for new versions automatically", isOn: $automaticChecks)
                Text("Alcove checks GitHub at most once a day when this is enabled. Your browsing history is never included. Downloads are installed only when you choose.").font(.caption).opacity(0.6)
            } else {
                Text(updates.unavailableReason).font(.caption).opacity(0.6)
            }
            DefaultBrowserControl()
            HStack(alignment: .top, spacing: 10) {
                let peekTip = store.pageEngine == .webKit ? " Shift-click a link to Peek." : ""
                Image(systemName: "keyboard")
                Text("⌘T opens the command bar.\(peekTip) Drag the sidebar edge to resize it.")
                    .font(.system(size: 12)).lineSpacing(4)
            }.padding(16).frame(maxWidth: .infinity, alignment: .leading).background(store.activeTheme.tile, in: RoundedRectangle(cornerRadius: 12))
            Text("This build is an unsigned preview. macOS may restrict downloads until trusted signing is available.").font(.caption).opacity(0.5)
        }.frame(maxWidth: 480).transition(.opacity.combined(with: .offset(x: animates ? 18 : 0)))
    }
    private func finish(saveUpdateChoice: Bool) {
        if saveUpdateChoice && updates.updatesEnabled { store.preferences.automaticUpdateChecks = automaticChecks }
        withAnimation(motion) { store.finishOnboarding() }
    }
}
