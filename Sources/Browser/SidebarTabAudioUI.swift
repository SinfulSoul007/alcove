import SwiftUI

struct SidebarTabAudioMenu: View {
    @ObservedObject var store: BrowserStore
    let tabID: UUID
    var body: some View {
        if let audio = store.cachedTabAudio(for:tabID) {
            Button(audio.muted ? "Unmute Tab" : "Mute Tab") {
                _ = store.toggleTabMuted(tabID,expecting:audio)
            }
        }
    }
}

struct SidebarTabAudioButton: View {
    @ObservedObject var store: BrowserStore
    let tabID: UUID
    var body: some View {
        if let audio = store.cachedTabAudio(for:tabID), audio.audible || audio.muted {
            Button { _ = store.toggleTabMuted(tabID,expecting:audio) } label: {
                Image(systemName:audio.muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .font(.system(size:10)).frame(width:18,height:22)
            }.buttonStyle(.plain).opacity(0.7)
                .help(audio.muted ? "Unmute Tab" : "Mute Tab")
                .accessibilityLabel(audio.muted ? "Unmute Tab" : "Mute Tab")
        }
    }
}
