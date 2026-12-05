import SwiftUI
import BrowserCore

struct LocalTitleTidySettings: View {
    @ObservedObject var store: BrowserStore
    @State private var availability: LocalTitleAvailability = .unavailable("Checking the local model…")

    var body: some View {
        GroupBox("On-device Intelligence") {
            VStack(alignment: .leading, spacing: 10) {
                Toggle("Tidy new pinned tab titles", isOn: Binding(get: { store.localTitleTidyEnabled }, set: setEnabled))
                    .toggleStyle(.checkbox)
                    .accessibilityIdentifier("local-title-tidy-toggle")
                    .disabled(!store.canModifyLocalMetadata || (!store.localTitleTidyEnabled && availability != .available))
                Text("Shorten titles when you pin a tab or add it to Favorites. Your custom names stay as you set them.")
                    .font(.caption).foregroundStyle(.secondary)
                Text("Uses only the saved title and website hostname, processed on this Mac. You can restore the original title from the tab’s menu.")
                    .font(.caption).foregroundStyle(.secondary)
                Text(status).font(.caption).foregroundStyle(.secondary)
                    .accessibilityIdentifier("local-title-tidy-status")
            }.padding(8).frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear(perform: refreshAvailability)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refreshAvailability() }
    }

    private var status: String {
        switch availability {
        case .available: "Ready on this Mac."
        case .unavailable(let reason): reason
        }
    }
    private func refreshAvailability() { availability = store.localTitleGenerator.availability }
    private func setEnabled(_ enabled: Bool) {
        if enabled { refreshAvailability(); guard availability == .available else { return } }
        do { try store.setLocalTitleTidyEnabled(enabled) }
        catch { store.message = error.localizedDescription }
    }
}

struct LocalTitleRestoreAction: View {
    @ObservedObject var store: BrowserStore
    let tabID: UUID
    var body: some View {
        if let tab = store.tab(tabID), PinnedTitleTidy.restoring(tab) != nil {
            Button("Restore Original Tab Title") {
                do { try store.restoreOriginalPinnedTitle(tabID) }
                catch { store.message = error.localizedDescription }
            }
            .accessibilityIdentifier("restore-original-pinned-title")
            .disabled(!store.canModifyLocalMetadata || store.metadataWriter.localTitleTabContext(tabID) == nil)
        }
    }
}
