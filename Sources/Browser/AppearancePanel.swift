import SwiftUI
import BrowserCore

struct AppearancePanel: View {
    @ObservedObject var store: BrowserStore
    var availableHeight: Double = 640
    let onResetSidebarWidth: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var nameDraft = ""
    @State private var editedSpaceID: UUID?
    private var hasUnsavedName: Bool { editedSpaceID == store.space.id && nameDraft != store.space.name }
    private func loadName() { nameDraft = store.space.name; editedSpaceID = store.space.id }
    private func saveName() {
        guard editedSpaceID == store.space.id,let id = editedSpaceID else { return }
        do { try store.renameSpace(id,name:nameDraft); nameDraft = store.space.name } catch { store.message = error.localizedDescription }
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Make it yours").font(.title2.bold())
                    Text(store.isPrivate ? "Changes stay in this private window" : "Customize \(store.space.name)")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Button("Done") { store.appearanceVisible = false }.keyboardShortcut(.cancelAction)
            }.padding(.horizontal, 24).padding(.vertical, 20)
            Divider()
            HStack(alignment: .top, spacing: 20) {
                VStack(alignment: .leading, spacing: 14) {
                    AppearancePreview(theme: store.activeTheme, settings: store.appearance)
                        .frame(height: availableHeight < 500 ? 126 : 174)
                    HStack {
                        Text(store.savedThemes.first { $0.palette == store.activeTheme.palette }?.name ??
                             (store.space.customTheme == nil ? (SidebarTheme(rawValue: store.space.theme ?? "midnight") ?? .midnight).name : "Custom palette"))
                            .font(.system(size: 12, weight: .medium)).lineLimit(1)
                        Spacer(minLength: 4)
                        Text("Live preview").font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                    Divider()
                    ScrollView { spaceControls.padding(.bottom, 8) }
                }.frame(width: 232)
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        themeControls
                        Divider()
                        layoutControls
                        Divider()
                        behaviorControls
                    }.padding(.trailing, 3).padding(.bottom, 8)
                }
            }.padding(20)
        }.frame(width: 720, height: min(640, max(360, availableHeight)))
            .onAppear(perform: loadName).onChange(of: store.space.id) { _, _ in loadName() }
            .background(BrowserSheetQuitPolicy(preventsTermination: hasUnsavedName))
    }

    private func heading(_ title: String) -> some View {
        Text(title).font(.system(size: 10, weight: .semibold)).tracking(1).foregroundStyle(.secondary)
    }
    private var spaceControls: some View {
        VStack(alignment: .leading, spacing: 12) {
            heading("THIS SPACE")
            HStack {
                TextField("Space name", text: $nameDraft).textFieldStyle(.roundedBorder).onSubmit(saveName)
                Button("Save", action: saveName)
                    .disabled(nameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || nameDraft == store.space.name)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 5), spacing: 8) {
                ForEach(SpaceSymbol.allCases) { icon in
                    let selected = store.space.icon == icon.rawValue
                    Button {
                        do { try store.setSpaceIcon(store.space.id, icon: icon.rawValue) }
                        catch { store.message = error.localizedDescription }
                    } label: {
                        Image(systemName: icon.rawValue).frame(width: 32, height: 30)
                            .background(selected ? store.activeTheme.accent.opacity(0.25) : .primary.opacity(0.04),
                                        in: RoundedRectangle(cornerRadius: 7))
                    }.buttonStyle(.plain).help(icon.name).accessibilityLabel("Space icon: \(icon.name)")
                        .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
    }
    private var themeControls: some View {
        VStack(alignment: .leading, spacing: 12) {
            SavedThemePicker(store: store, spaceID: store.space.id, motion: motion)
                .id(store.space.id)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 9), count: 4), spacing: 12) {
                ForEach(SidebarTheme.allCases) { preset in
                    let selected = (store.space.theme ?? SidebarTheme.midnight.rawValue) == preset.rawValue && store.space.customTheme == nil &&
                        !store.savedThemes.contains { $0.palette == preset.palette }
                    Button { withAnimation(motion) { store.setTheme(preset) } } label: {
                        VStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: 10).fill(AppearanceTheme(palette: preset.palette).gradient)
                                .frame(height: 40)
                                .overlay {
                                    if selected { Image(systemName: "checkmark").font(.system(size: 12, weight: .semibold)).foregroundStyle(preset.ink) }
                                }
                            Text(preset.name).font(.system(size: 10, weight: selected ? .semibold : .regular)).foregroundStyle(.primary)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel(preset.name)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            HStack {
                ColorPicker("Start", selection: customColor(\.background), supportsOpacity: false)
                ColorPicker("End", selection: customColor(\.secondary), supportsOpacity: false)
                ColorPicker("Accent", selection: customColor(\.accent), supportsOpacity: false)
            }.font(.system(size: 11))
            Toggle("Use a gradient", isOn: paletteBinding(\.useGradient))
            if store.activeTheme.palette.useGradient {
                Picker("Gradient direction", selection: paletteBinding(\.gradientDirection)) {
                    ForEach(ThemeGradientDirection.allCases, id: \.self) { direction in
                        let name = direction.rawValue.replacingOccurrences(of: ".", with: " ").capitalized
                        Image(systemName: "arrow." + direction.rawValue)
                            .accessibilityLabel(name).help(name).tag(direction)
                    }
                }.pickerStyle(.segmented)
            }
            VStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack { Text("Color intensity"); Spacer(); Text("\(Int(store.activeTheme.palette.intensityValue * 100))%").monospacedDigit().foregroundStyle(.secondary) }
                    Slider(value: themeEffect(\.intensity, reading: \.intensityValue, defaultValue: 1), in: 0...1.5, step: 0.05)
                        .accessibilityLabel("Color intensity")
                }
                VStack(alignment: .leading, spacing: 5) {
                    HStack { Text("Grain"); Spacer(); Text("\(Int(store.activeTheme.palette.grainValue * 100))%").monospacedDigit().foregroundStyle(.secondary) }
                    Slider(value: themeEffect(\.grain, reading: \.grainValue, defaultValue: 0), in: 0...1, step: 0.05)
                        .accessibilityLabel("Grain")
                }
            }
            Text("Colors adapt to keep tab text and accents readable.").font(.caption).foregroundStyle(.secondary)
        }.font(.system(size: 12))
    }
    private var layoutControls: some View {
        VStack(alignment: .leading, spacing: 14) {
            heading("BROWSER LAYOUT & TYPE")
            Picker("Density", selection: appearanceBinding(\.density)) {
                ForEach(SidebarDensity.allCases) { Text($0.rawValue.capitalized).tag($0) }
            }.pickerStyle(.segmented)
            VStack(alignment: .leading, spacing: 5) {
                HStack { Text("Text size"); Spacer(); Text("\(Int(store.appearance.textScale * 100))%").monospacedDigit().foregroundStyle(.secondary) }
                Slider(value: appearanceBinding(\.textScale), in: 0.85...1.35, step: 0.05).accessibilityLabel("Text size")
            }
            VStack(alignment: .leading, spacing: 5) {
                HStack { Text("Corner rounding"); Spacer(); Text("\(Int(store.appearance.cornerRadius))").monospacedDigit().foregroundStyle(.secondary) }
                Slider(value: appearanceBinding(\.cornerRadius), in: 4...18, step: 1).accessibilityLabel("Corner rounding")
            }
            Stepper("Favorites columns: \(store.appearance.favoriteColumns)", value: appearanceBinding(\.favoriteColumns), in: 2...6)
            Text("The grid adapts to narrower sidebars automatically.").font(.caption).foregroundStyle(.secondary)
        }.font(.system(size: 12))
    }
    private var behaviorControls: some View {
        VStack(alignment: .leading, spacing: 14) {
            heading("BROWSER BEHAVIOR")
            Toggle("Show website icons", isOn: appearanceBinding(\.showFavicons))
            Toggle("Always show tab close buttons", isOn: appearanceBinding(\.alwaysShowCloseButtons))
            Toggle("Animate the interface", isOn: appearanceBinding(\.animationsEnabled))
            Text("Alcove also respects macOS Reduce Motion.").font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("Reset sidebar width", action: onResetSidebarWidth)
                Button("Reset appearance") {
                    store.appearance = AppearanceSettings(); store.setTheme(.midnight); onResetSidebarWidth()
                }
            }
            Button("Replay the welcome experience") { store.appearanceVisible = false; store.onboardingVisible = true }
                .disabled(store.isPrivate)
        }.font(.system(size: 12))
    }
    private var motion: Animation? { store.appearance.animationsEnabled && !reduceMotion ? .easeInOut(duration: 0.2) : nil }
    private func appearanceBinding<Value>(_ path: WritableKeyPath<AppearanceSettings, Value>) -> Binding<Value> {
        Binding(get: { store.appearance[keyPath: path] }, set: { var settings = store.appearance; settings[keyPath: path] = $0; store.appearance = settings })
    }
    private func paletteBinding<Value: Equatable>(_ path: WritableKeyPath<CustomTheme, Value>) -> Binding<Value> {
        let spaceID = store.space.id
        return Binding(get: { store.activeTheme.palette[keyPath: path] }, set: { value in
            guard store.space.id == spaceID, store.canManageSpace(spaceID) else { return }
            var palette = store.activeTheme.palette
            guard palette[keyPath: path] != value else { return }
            palette[keyPath: path] = value
            store.setCustomTheme(palette)
        })
    }
    private func customColor(_ path: WritableKeyPath<CustomTheme, ThemeColor>) -> Binding<Color> {
        let value = paletteBinding(path)
        return Binding(get: { value.wrappedValue.color }, set: { value.wrappedValue = ThemeColor($0) })
    }

    private func themeEffect(_ path: WritableKeyPath<CustomTheme, Double?>,
                             reading normalized: KeyPath<CustomTheme, Double>, defaultValue: Double) -> Binding<Double> {
        let spaceID = store.space.id
        return Binding(get: { store.activeTheme.palette[keyPath: normalized] }, set: { value in
            guard store.space.id == spaceID, store.canManageSpace(spaceID) else { return }
            var palette = store.activeTheme.palette
            guard value != palette[keyPath: normalized] else { return }
            palette[keyPath: path] = value == defaultValue ? nil : value
            store.setCustomTheme(palette)
        })
    }
}

private struct SavedThemePicker: View {
    @ObservedObject var store: BrowserStore
    let spaceID: UUID
    let motion: Animation?
    @State private var editing = false
    @State private var original: SavedTheme?
    @State private var draft = ""
    @State private var problem: String?
    @State private var removing: SavedTheme?
    @FocusState private var nameFocused: Bool

    private var match: SavedTheme? { store.savedThemes.first { $0.palette == store.activeTheme.palette } }
    private var hasName: Bool { !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(store.savedThemes.isEmpty ? "SPACE THEME" : "MY THEMES")
                    .font(.system(size: 10, weight: .semibold)).tracking(1).foregroundStyle(.secondary)
                Spacer()
                if !editing {
                    if let match {
                        Label("Saved", systemImage: "checkmark").font(.caption).foregroundStyle(.secondary)
                            .help(match.name)
                    } else {
                        Button(store.isPrivate ? "Save for Session…" : "Save Theme…", systemImage: "plus") { begin(nil) }
                            .controlSize(.small)
                    }
                }
            }
            if editing {
                HStack {
                    TextField("Theme name", text: $draft)
                        .focused($nameFocused).onSubmit(save).onAppear { nameFocused = true }
                        .onChange(of: draft) { _, _ in problem = nil }
                        .textFieldStyle(.roundedBorder)
                    Button("Cancel", action: cancel)
                    Button(original == nil ? "Save" : "Rename", action: save)
                        .disabled(!hasName).buttonStyle(.borderedProminent)
                }
                .onExitCommand(perform: cancel)
                .background(BrowserSheetQuitPolicy(preventsTermination: hasName && draft != original?.name))
            }
            if let problem {
                Text(problem).foregroundStyle(.secondary).font(.caption).fixedSize(horizontal: false, vertical: true)
            }
            if !store.savedThemes.isEmpty {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                    ForEach(store.savedThemes) { theme in
                        swatch(theme, selected: match?.id == theme.id)
                    }
                }
                Text("PRESETS").font(.system(size: 10, weight: .semibold)).tracking(1)
                    .foregroundStyle(.secondary).padding(.top, 5)
            }
        }
        .disabled(!store.canManageSpace(spaceID))
        .alert("Remove “\(removing?.name ?? "")”?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing
        ) { theme in
            Button("Remove", role: .destructive) {
                do { try store.removeTheme(theme, in: spaceID); problem = nil }
                catch { problem = error.localizedDescription }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in Text("Spaces using this theme will keep their colors.") }
    }

    private func swatch(_ item: SavedTheme, selected: Bool) -> some View {
        let colors = AppearanceTheme(palette: item.palette)
        return HStack(spacing: 4) {
            Button {
                do { try withAnimation(motion) { try store.applyTheme(item, to: spaceID) }; problem = nil }
                catch { problem = error.localizedDescription }
            } label: {
                HStack(spacing: 8) {
                    colors.surface.frame(width: 38, height: 30)
                        .clipShape(RoundedRectangle(cornerRadius: 7))
                        .overlay {
                            if selected {
                                Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(colors.ink)
                            } else {
                                Circle().fill(colors.accent).frame(width: 10, height: 10)
                            }
                        }
                    Text(item.name).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).help(item.name)
                .accessibilityLabel("Apply \(item.name)").accessibilityAddTraits(selected ? .isSelected : [])
            Menu {
                Button("Rename…") { begin(item) }
                Button("Remove…", role: .destructive) { removing = item }
            } label: { Image(systemName: "ellipsis").frame(width: 22, height: 24) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("Manage \(item.name)").disabled(editing)
        }
        .padding(4)
        .background(.primary.opacity(selected ? 0.10 : 0.045), in: RoundedRectangle(cornerRadius: 10))
    }

    private func begin(_ theme: SavedTheme?) {
        original = theme
        draft = theme?.name ?? ""
        problem = nil
        editing = true
    }
    private func cancel() {
        editing = false
        original = nil
        draft = ""
        problem = nil
    }
    private func save() {
        guard hasName else { return }
        do {
            if let original { try store.renameTheme(original, in: spaceID, to: draft) }
            else { try store.saveCurrentTheme(in: spaceID, name: draft) }
            cancel()
        } catch { problem = error.localizedDescription }
    }
}

struct AppearancePreview: View {
    let theme: AppearanceTheme
    let settings: AppearanceSettings

    private let favoriteSymbols = ["paintbrush.pointed.fill", "book.closed.fill", "leaf.fill", "paperplane.fill", "music.note", "bolt.fill"]
    private let favoriteLetters = ["D", "R", "G", "M", "L", "I"]
    private let rowTitles = ["A little room to explore", "Weekend reading"]
    private var normalized: AppearanceSettings { settings.normalized }
    private var summary: String {
        "\(settings.density.rawValue.capitalized) tabs, \(Int(normalized.textScale * 100)) percent text, \(normalized.columns(for: 236)) Favorites columns, website icons \(settings.showFavicons ? "shown" : "hidden"), close buttons \(settings.alwaysShowCloseButtons ? "always shown" : "on hover")"
    }
    var body: some View {
        GeometryReader { geometry in
            let scale = geometry.size.width / 600
            HStack(spacing: 0) {
                sidebar
                    .frame(width: 236, height: geometry.size.height / max(0.01, scale), alignment: .top).clipped()
                page
                    .padding([.trailing, .vertical], 9)
            }
            .frame(width: 600, height: geometry.size.height / max(0.01, scale))
            .background { theme.surface }
            .foregroundStyle(theme.ink)
            .scaleEffect(scale, anchor: .topLeading)
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
        }
        .clipShape(RoundedRectangle(cornerRadius: 13))
        .overlay(RoundedRectangle(cornerRadius: 13).stroke(.primary.opacity(0.08)))
        .accessibilityElement(children: .ignore).accessibilityLabel("Appearance preview").accessibilityValue(summary)
    }
    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                ForEach(0..<3) { _ in Circle().fill(theme.ink.opacity(0.25)).frame(width: 7, height: 7) }
                Spacer()
                Image(systemName: "sidebar.left").font(.system(size: 12))
            }.padding(.horizontal, 13).frame(height: 26)
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").font(.system(size: 10))
                Text("Search or enter URL").font(.system(size: 10))
                Spacer(minLength: 0)
            }.opacity(0.65).padding(.horizontal, 10).frame(height: 28)
                .background(theme.tile, in: RoundedRectangle(cornerRadius: 9)).padding(.horizontal, 8)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 7), count: normalized.columns(for: 236)), spacing: 7) {
                ForEach(0..<6) { index in
                    Group {
                        if settings.showFavicons { Image(systemName: favoriteSymbols[index]).font(.system(size: 15, weight: .medium)) }
                        else { Text(favoriteLetters[index]).font(.system(size: 15, weight: .bold, design: .rounded)) }
                    }.foregroundStyle(theme.accent).frame(maxWidth: .infinity).frame(height: 30)
                        .background(theme.tile, in: RoundedRectangle(cornerRadius: 10))
                }
            }.padding(.horizontal, 8).padding(.top, 8)
            HStack(spacing: 7) {
                Circle().fill(theme.accent).frame(width: 7, height: 7)
                Text("Your Space").font(.system(size: 10, weight: .medium))
                Spacer()
                Image(systemName: "ellipsis").font(.system(size: 11))
            }.opacity(0.65).padding(.horizontal, 13).frame(height: 24)
            HStack(spacing: 8) {
                Image(systemName: "folder.fill").foregroundStyle(theme.accent)
                Text("Projects")
            }.font(.system(size: 11 * normalized.textScale)).padding(.horizontal, 13).frame(height: 22)
            VStack(spacing: 3) {
                ForEach(rowTitles.indices, id: \.self) { index in
                    HStack(spacing: 8) {
                        Group {
                            if settings.showFavicons {
                                Image(systemName: ["globe", "book.closed", "paintpalette"][index])
                            } else {
                                Text(["E", "R", "D"][index]).fontWeight(.bold)
                            }
                        }.font(.system(size: 11)).frame(width: 18)
                        Text(rowTitles[index]).font(.system(size: 12 * normalized.textScale, weight: index == 0 ? .semibold : .medium))
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        if settings.alwaysShowCloseButtons {
                            Image(systemName: "xmark").font(.system(size: 9)).opacity(0.65).frame(width: 18, height: 22)
                        }
                    }.padding(.horizontal, 10).frame(height: normalized.rowHeight)
                        .background(index == 0 ? theme.selected : .clear, in: RoundedRectangle(cornerRadius: normalized.cornerRadius))
                }
            }.padding(.horizontal, 8)
            Spacer(minLength: 6)
        }.padding(.top, 2).clipped()
    }
    private var page: some View {
        RoundedRectangle(cornerRadius: normalized.cornerRadius)
            .fill(theme.isDark ? Color(red: 0.09, green: 0.10, blue: 0.12) : Color(red: 0.99, green: 0.98, blue: 0.96))
            .overlay {
                VStack(spacing: 14) {
                    Image(systemName: "sun.horizon").font(.system(size: 38, weight: .ultraLight))
                        .foregroundStyle(theme.accent.opacity(0.75))
                    Text("A little room to explore.").font(.system(size: 14, weight: .medium, design: .rounded))
                        .foregroundStyle(theme.isDark ? Color.white.opacity(0.65) : Color.black.opacity(0.55))
                    HStack(spacing: 6) {
                        ForEach(0..<3) { _ in Capsule().fill(theme.accent.opacity(0.14)).frame(width: 27, height: 4) }
                    }
                }
            }
    }
}
