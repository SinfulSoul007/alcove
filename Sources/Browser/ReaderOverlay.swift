import SwiftUI
import WebKit
import BrowserCore

enum ReaderTheme: String, CaseIterable, Identifiable {
    case light = "Light", sepia = "Sepia", dark = "Dark"
    var id: String { rawValue }
    // Set the Reader host's appearance, never the browser window's. A SwiftUI
    // color scheme alone can leave AppKit text fields and labels in Space colors.
    var controlAppearance: NSAppearance? {
        NSAppearance(named: self == .dark ? .darkAqua : .aqua)
    }
    var colors: (String, String, String, String) {
        switch self {
        case .light: return ("#faf9f6", "#242424", "#56524d", "#245ba7")
        case .sepia: return ("#f3ead7", "#352d23", "#5c4e3c", "#79501c")
        case .dark: return ("#202225", "#e1dfda", "#aaa8a3", "#9abef5")
        }
    }
    private func swatch(_ hex: String) -> Color {
        let rgb = UInt32(hex.dropFirst(), radix: 16) ?? 0
        return Color(.sRGB, red: Double(rgb >> 16) / 255, green: Double((rgb >> 8) & 255) / 255,
                     blue: Double(rgb & 255) / 255, opacity: 1)
    }
    var paper: Color { swatch(colors.0) }
    var ink: Color { swatch(colors.1) }
    var muted: Color { swatch(colors.2) }
}

/// The enclosing Space supplies its own foreground style. Replace both levels
/// with the exact article palette, including inside the appearance popover.
struct ReaderPaperStyle: ViewModifier {
    let theme: ReaderTheme
    func body(content: Content) -> some View {
        content.foregroundStyle(theme.ink, theme.muted).background(theme.paper)
    }
}

@MainActor protocol ReaderViewSession: ObservableObject {
    var state: ReaderLoadState.Phase { get }
    var reader: WKWebView { get }
    var appearanceVisible: Bool { get set }
    var searchVisible: Bool { get }
    var searchFocusRequest: Int { get }
    var searchResult: Bool? { get }
    var searchText: String { get set }
    var theme: ReaderTheme { get set }
    var sansSerif: Bool { get set }
    var textSize: Double { get set }
    var lineWidth: Double { get set }
    func dismiss(restoringFocus: Bool)
    func dismissFind()
    func find(backwards: Bool)
}

extension ReaderViewSession {
    // The browser's key monitor sees Escape before the SwiftUI popover.
    // Only dismiss the topmost layer of this window's Reader.
    func handleReaderEscape() {
        if appearanceVisible { appearanceVisible = false }
        else if searchVisible { dismissFind() }
        else { dismiss(restoringFocus: true) }
    }
}

@MainActor final class ReaderOverlay: NSHostingView<ReaderPresentation<ReaderSession>> {
    convenience init(session: ReaderSession) { self.init(rootView: ReaderPresentation(session: session)) }
    required init(rootView: ReaderPresentation<ReaderSession>) {
        super.init(rootView: rootView)
        identifier = NSUserInterfaceItemIdentifier("AlcoveReader")
        appearance = rootView.session.theme.controlAppearance
        rootView.session.overlay = self
    }
    @MainActor required dynamic init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

struct ReaderPresentation<Session: ReaderViewSession>: View {
    @ObservedObject var session: Session
    @FocusState private var searchFocused: Bool
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button { session.dismiss(restoringFocus: true) } label: {
                    ViewThatFits(in: .horizontal) {
                        Label("Back to Page", systemImage: "chevron.left").fixedSize()
                        Image(systemName: "chevron.left").frame(width: 28)
                    }
                    .frame(height: 30).contentShape(Rectangle())
                }.accessibilityLabel("Back to Page").help("Exit Reader and return to the original page")
                Spacer(minLength: 0)
                Button { session.appearanceVisible.toggle() } label: {
                    Image(systemName: "textformat.size").frame(width: 30, height: 30).contentShape(Rectangle())
                }.accessibilityLabel("Reading appearance").help("Reading appearance")
                    .popover(isPresented: $session.appearanceVisible, arrowEdge: .bottom) {
                        appearance.modifier(ReaderPaperStyle(theme: session.theme))
                            .preferredColorScheme(session.theme == .dark ? .dark : .light)
                    }
            }.buttonStyle(.plain).padding(.horizontal, 16).frame(height: 44)
                .overlay {
                    ViewThatFits(in: .horizontal) {
                        Text("Reader").font(.system(size: 12, weight: .semibold))
                            .fixedSize().padding(.horizontal, 120).accessibilityAddTraits(.isHeader)
                        Color.clear.accessibilityHidden(true)
                    }.allowsHitTesting(false)
                }
            Divider()
            if session.searchVisible {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Find in article", text: $session.searchText,
                              prompt: Text("Find in article").foregroundColor(session.theme.muted))
                        .textFieldStyle(.plain).foregroundColor(session.theme.ink)
                        .focused($searchFocused).onSubmit { session.find(backwards: false) }
                        .accessibilityLabel("Find in article")
                    if session.searchResult == false { Text("No matches").font(.caption).foregroundStyle(.secondary) }
                    Button { session.find(backwards: true) } label: { Image(systemName: "chevron.up") }.accessibilityLabel("Previous match")
                    Button { session.find(backwards: false) } label: { Image(systemName: "chevron.down") }.accessibilityLabel("Next match")
                    Button { session.dismissFind() } label: { Image(systemName: "xmark") }.accessibilityLabel("Close article search")
                }.buttonStyle(.plain).padding(.horizontal, 16).frame(height: 38)
                Divider()
            }
            ZStack {
                ReaderWebSurface(web: session.reader).accessibilityHidden(session.state != .ready)
                    .allowsHitTesting(session.state == .ready)
                switch session.state {
                case .loading:
                    VStack(spacing: 14) { ProgressView(); Text("Preparing article…").font(.body) }
                        .frame(maxWidth: .infinity, maxHeight: .infinity).background(session.theme.paper)
                case .failed(let message):
                    VStack(spacing: 16) {
                        Image(systemName: "doc.text.magnifyingglass").font(.system(size: 30)).foregroundStyle(.secondary)
                        Text("Reader Unavailable").font(.title3.bold())
                        Text(message).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 360)
                        Button("Back to Page") { session.dismiss(restoringFocus: true) }
                    }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity).background(session.theme.paper)
                case .ready, .closed: EmptyView()
                }
            }
        }.onChange(of: session.searchFocusRequest) { _, _ in searchFocused = true }
            .modifier(ReaderPaperStyle(theme: session.theme))
    }
    private var appearance: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Reading Appearance").font(.headline)
            Picker("Theme", selection: $session.theme) { ForEach(ReaderTheme.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented)
            Picker("Typeface", selection: $session.sansSerif) { Text("Serif").tag(false); Text("Sans Serif").tag(true) }.pickerStyle(.segmented)
            HStack {
                Text("Text Size")
                Spacer()
                sizeButton("textformat.size.smaller", "Smaller text", enabled: session.textSize > 14) {
                    session.textSize = max(14, session.textSize - 2)
                }
                Text("\(Int(session.textSize))").monospacedDigit().frame(width: 24)
                sizeButton("textformat.size.larger", "Larger text", enabled: session.textSize < 30) {
                    session.textSize = min(30, session.textSize + 2)
                }
            }
            Slider(value: $session.lineWidth, in: 480...960, step: 40) { Text("Content Width") }
                .accessibilityLabel("Content width")
            Text("Text is processed locally. Images and interactive content stay on the original page.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }.padding(20).frame(width: 300)
    }

    private func sizeButton(_ icon: String, _ label: String, enabled: Bool,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).foregroundStyle(session.theme.ink)
                .frame(width: 32, height: 26)
                .background(session.theme.ink.opacity(0.09), in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(!enabled).accessibilityLabel(label)
    }
}

private struct ReaderWebSurface: NSViewRepresentable {
    let web: WKWebView
    func makeNSView(context: Context) -> WKWebView { web }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}

struct ReaderControl: View {
    @ObservedObject var store: BrowserStore
    let web: WKWebView?
    var body: some View {
        Button {
            if store.pageEngine == .chromium { store.nativeReaderRequested?() }
            else if let web { store.toggleReader(web) }
        } label: {
            Image(systemName: active ? "doc.plaintext.fill" : "doc.plaintext").frame(width: 24, height: 26)
                .contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(!available)
            .help(active ? "Exit Reader" : "Show Reader")
            .accessibilityLabel(active ? "Exit Reader" : "Show Reader")
    }
    private var active: Bool {
        if store.pageEngine == .chromium { return store.nativeReaderVisible }
        return web.map { store.readerSession(for: $0) != nil } ?? false
    }
    private var available: Bool {
        if store.pageEngine == .chromium { return active || store.nativeReaderAvailable?() == true }
        return web.map { store.canToggleReader(for: $0) } ?? false
    }
}
