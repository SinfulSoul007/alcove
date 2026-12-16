import SwiftUI

struct MetadataStartupView: View {
    @ObservedObject var store: BrowserStore
    @State private var showsStatus = false
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let preparing = store.preparingFirstLaunch && store.unlocking
        Group {
            if preparing && !showsStatus {
                Canvas { context, size in
                    LaunchIntroduction.drawGreeting(in: context, size: size, elapsed: 0)
                }
                .accessibilityRepresentation { Text("Opening Alcove") }
            } else {
                statusPanel
            }
        }
        .task(id: preparing) {
            guard preparing else { return }
            do { try await Task.sleep(for: .seconds(2)) }
            catch { return }
            showsStatus = true
        }
        .accessibilityIdentifier("metadata-startup")
    }

    private var title: String {
        if store.profileInUse { return "This profile is already open" }
        if store.unlocking { return "Opening Alcove" }
        return "Your saved data is locked"
    }

    private var explanation: String {
        if store.profileInUse { return "Close the other copy of Alcove, then try again." }
        if store.unlocking { return "Checking access to encrypted storage in macOS Keychain." }
        return store.metadataLoadError ?? "Unlock local data to open your saved tabs and profiles."
    }

    private var statusPanel: some View {
        ViewThatFits(in: .vertical) {
            recovery.fixedSize(horizontal: false, vertical: true)
            ScrollView { recovery.frame(maxWidth: .infinity) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            Color(nsColor: .windowBackgroundColor)
            if contrast != .increased {
                LinearGradient(colors: [.indigo.opacity(0.16), .purple.opacity(0.06), .orange.opacity(0.09)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            }
        }
    }

    private var recovery: some View {
        VStack(spacing: 16) {
            Image(systemName: store.profileInUse ? "macwindow.on.rectangle" : "lock.shield")
                .font(.system(size: 37, weight: .medium, design: .rounded))
                .foregroundStyle(.tint).accessibilityHidden(true)
            VStack(spacing: 8) {
                Text(title).font(.system(.title, design: .rounded, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
                Text(explanation).textSelection(.enabled).lineSpacing(2)
                if let message = store.message {
                    Text(message).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
            if store.unlocking {
                ProgressView().controlSize(.small).accessibilityLabel("Opening Alcove")
            } else {
                Button(store.profileInUse ? "Try Again" : "Unlock Local Data…") { store.unlockLocalData() }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                    .accessibilityIdentifier("startup-unlock")
            }
            Divider()
            VStack(spacing: 8) {
                Button("Open Private Window") { store.privateWindowRequested?() }
                    .controlSize(.large).accessibilityIdentifier("startup-private-window")
                Text("Browse without unlocking. Private tabs disappear when you close the window. Downloads stay on disk.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 370).padding(26)
        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 24))
        .overlay(RoundedRectangle(cornerRadius: 24).strokeBorder(.primary.opacity(contrast == .increased ? 0.55 : 0.09)))
        .shadow(color: .black.opacity(0.07), radius: 22, y: 8)
        .padding(14)
    }
}
