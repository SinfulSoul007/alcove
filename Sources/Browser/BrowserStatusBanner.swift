import SwiftUI

struct BrowserStatusBanner: View {
    @ObservedObject var store: BrowserStore
    let message: String
    @State private var confirmation: UUID?
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    var body: some View {
        HStack {
            if !store.savingEnabled && !store.isPrivate {
                Button(store.metadataWriter.vault != nil ? (store.unlocking ? "Retrying…" : "Retry Saving") : (store.unlocking ? "Unlocking…" : "Unlock")) { store.unlockLocalData() }.disabled(store.unlocking)
            }
            Text(message).font(.system(size:12)).textSelection(.enabled)
            if store.canUndoSpaceDeletion { Button("Undo") { store.undoSpaceDeletion() }.help("Restore the last deleted Space") }
            Button { store.message = nil } label: { Image(systemName:"xmark") }.buttonStyle(.plain).accessibilityLabel("Dismiss message")
        }.padding(12).background(.regularMaterial,in:RoundedRectangle(cornerRadius:12))
        .onReceive(store.$message) { next in
            confirmation = next == BrowserStore.pinnedBookmarkConfirmation ? UUID() : nil
        }
        .task(id: confirmation) {
            guard confirmation != nil, !voiceOver else { return }
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
            guard !Task.isCancelled, store.message == BrowserStore.pinnedBookmarkConfirmation,
                  store.savingEnabled, !store.canUndoSpaceDeletion, !voiceOver else { return }
            store.message = nil
        }
    }
}
