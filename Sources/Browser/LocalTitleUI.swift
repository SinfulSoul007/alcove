import SwiftUI
import BrowserCore

struct PinnedTitleSettings: View {
    @ObservedObject var store: BrowserStore
    @State private var modelState: LocalTitleAvailability = .unavailable("Checking availability…")

    var body: some View {
        GroupBox("On-device intelligence") {
            VStack(alignment: .leading, spacing: 10) {
                Toggle("Tidy new pinned tab titles", isOn: Binding(get: { store.localTitleTidyEnabled }, set: changeSetting))
                    .toggleStyle(.checkbox)
                    .accessibilityIdentifier("local-title-tidy-toggle")
                    .disabled(!store.canModifyLocalMetadata || (!store.localTitleTidyEnabled && modelState != .available))
                Text("Shorten saved titles when you pin a tab or add it to Favorites. Your custom names stay as you set them.")
                    .font(.caption).foregroundStyle(.secondary)
                Text("Only the saved title and website hostname are processed, on this Mac. Restore the original title from the tab’s menu.")
                    .font(.caption).foregroundStyle(.secondary)
                Text(modelStatus).font(.caption).foregroundStyle(.secondary)
                    .accessibilityIdentifier("local-title-tidy-status")
            }.padding(8).frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear(perform: refreshModelState)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refreshModelState() }
    }
    private var modelStatus: String {
        switch modelState {
        case .available: "Ready on this Mac."
        case .unavailable(let explanation): explanation
        }
    }
    private func refreshModelState() { modelState = store.localTitleGenerator.availability }
    private func changeSetting(_ enabled: Bool) {
        if enabled {
            refreshModelState()
            guard modelState == .available else { return }
        }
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
