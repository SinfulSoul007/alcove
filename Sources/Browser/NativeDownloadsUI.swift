import SwiftUI
import BrowserCore

struct NativeDownloadsUnavailable: View {
    let isPrivate:Bool
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            Text(isPrivate ? "Download controls are unavailable in this private window." : "Download controls aren’t ready for this profile.")
                .accessibilityIdentifier("native-download-capability")
            Text("Files you save stay on disk.")
                .font(.caption).foregroundStyle(.secondary)
            Spacer()
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
}

/// The actual native row projection is shared by the live adapter and the
/// controlled native fixture. Paths/source URLs are never rendered as links.
struct NativeDownloadRows: View {
    let entries:[EngineDownloadEntry]
    let busy:Bool
    let perform:(EngineDownloadCommand,EngineDownloadEntry)->Void
    let reveal:(EngineDownloadEntry)->Void
    var body:some View {
        List(entries) { item in
            HStack(spacing:12) {
                VStack(alignment:.leading,spacing:4) {
                    Text(item.filename.isEmpty ? "Download":item.filename).lineLimit(1).truncationMode(.middle)
                    if item.state == .downloading {
                        if let progress=item.progress {ProgressView(value:progress).progressViewStyle(.linear)}
                        else {ProgressView().controlSize(.small)}
                        Text(item.paused ? "Paused":byteSummary(item)).font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text(status(item)).font(.caption).foregroundStyle(.secondary)
                    }
                    if item.dangerous {Text("Chromium marked this download as unsafe.").font(.caption).foregroundStyle(.red)}
                }.frame(maxWidth:.infinity,alignment:.leading)
                if item.allows(.pause) {Button("Pause"){perform(.pause,item)}.accessibilityIdentifier("native-download-pause-"+item.id)}
                if item.allows(.resume) {Button("Resume"){perform(.resume,item)}.accessibilityIdentifier("native-download-resume-"+item.id)}
                if item.allows(.cancel) {Button("Cancel"){perform(.cancel,item)}.accessibilityIdentifier("native-download-cancel-"+item.id)}
                if item.canReveal {Button("Show in Finder"){reveal(item)}.accessibilityIdentifier("native-download-reveal-"+item.id)}
            }.disabled(busy).buttonStyle(.borderless).padding(.vertical,5)
                .accessibilityElement(children:.contain).accessibilityIdentifier("native-download-row-"+item.id)
        }
    }
    private func byteSummary(_ item:EngineDownloadEntry)->String {
        let received=ByteCountFormatter.string(fromByteCount:Int64(item.received),countStyle:.file)
        guard let total=item.total else{return received+" received"}
        return received+" of "+ByteCountFormatter.string(fromByteCount:Int64(total),countStyle:.file)
    }
    private func status(_ item:EngineDownloadEntry)->String {
        switch item.state {case .downloading:return "Downloading";case .finished:return "Finished";case .cancelled:return "Canceled";case .failed:return "Failed"}
    }
}

#if canImport(ArdiaCore)
struct ChromiumDownloadsPanel: View {
    @ObservedObject var downloads:ChromiumDownloads
    let profileID:UUID
    var body:some View {
        VStack(alignment:.leading,spacing:10) {
            if let notice=downloads.notice {Text(notice).font(.caption).accessibilityIdentifier("native-download-capability")}
            if downloads.entries.isEmpty {
                if downloads.busy {ProgressView("Loading downloads…")}
                else if downloads.notice == nil {Text("No downloads for this profile.").foregroundStyle(.secondary)}
                Spacer()
            } else {
                NativeDownloadRows(entries:downloads.entries,busy:downloads.busy,
                    perform:{downloads.perform($0,item:$1,profileID:profileID)},
                    reveal:{downloads.reveal($0,profileID:profileID)})
            }
            Text(downloads.isPrivate
                 ? "This private window group’s download list is temporary. Files remain on disk. Opening downloaded files from Alcove is unavailable in this preview."
                 : "Chromium keeps this profile’s download history. Files remain on disk. Opening downloaded files from Alcove is unavailable in this preview.")
                .font(.caption).foregroundStyle(.secondary)
        }.task(id:profileID) {
            let token=downloads.show(profileID:profileID)
            defer{downloads.hide(token)}
            while !Task.isCancelled {
                do{try await Task.sleep(for:.milliseconds(500))}catch{return}
                downloads.tick(token)
            }
        }
    }
}
#endif
