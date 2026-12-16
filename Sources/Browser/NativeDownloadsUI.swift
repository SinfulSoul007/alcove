import AppKit
import SwiftUI
import BrowserCore

/// The view that actually received a row click identifies its presentation
/// window, including the Library's SwiftUI sheet. It never follows a key window.
@MainActor final class NativeDownloadPresentationAnchor: ObservableObject {
    fileprivate weak var view:NSView?
    var window:NSWindow? {view?.window}
}
private struct NativeDownloadPresentationReader:NSViewRepresentable {
    let anchor:NativeDownloadPresentationAnchor
    func makeNSView(context:Context)->NSView {let view=NSView();anchor.view=view;return view}
    func updateNSView(_ view:NSView,context:Context){anchor.view=view}
}

/// One actual confirmation sheet, bound to its original window and row token.
/// Cancellation is the default and can latch immediately during native delivery.
@MainActor final class NativeDownloadDangerConfirmation {
    let approval:EngineDangerousDownloadApproval
    private weak var window:NSWindow?,presentationWindow:NSWindow?
    private let isCurrent:@MainActor()->Bool
    private let complete:@MainActor(Bool)->Void
    private var alert:NSAlert?
    private var ended=false
    init(approval:EngineDangerousDownloadApproval,window:NSWindow,presentationWindow:NSWindow?=nil,isCurrent:@escaping @MainActor()->Bool,complete:@escaping @MainActor(Bool)->Void) {
        self.approval=approval;self.window=window;self.presentationWindow=presentationWindow ?? window;self.isCurrent=isCurrent;self.complete=complete
    }
    @discardableResult func present()->Bool {
        guard !ended,alert == nil,!EngineNativeEvents.isDelivering,let window,
              presentationIsCurrent(beforePresentation:true),isCurrent(),!ended,
              presentationIsCurrent(beforePresentation:true) else{return false}
        // NSAlert's documented critical-sheet mode overlays an existing Library
        // sheet without dismissing it or queueing behind it indefinitely.
        let alert=NSAlert();alert.alertStyle = .critical
        alert.messageText="Keep unsafe download?"
        let filename=approval.entry.filename.isEmpty ? "this download":approval.entry.filename
        alert.informativeText="Chromium marked “"+filename+"” as unsafe or insecure. Keep it only if you trust its source. Keeping it does not open the file."
        alert.addButton(withTitle:"Cancel").keyEquivalent="\r"
        let keep=alert.addButton(withTitle:"Keep Download");keep.keyEquivalent="";keep.hasDestructiveAction=true
        self.alert=alert
        alert.beginSheetModal(for:window){[weak self] response in
            MainActor.assumeIsolated {self?.finish(response == .alertSecondButtonReturn)}
        }
        return true
    }
    private func presentationIsCurrent(beforePresentation:Bool)->Bool {
        guard let window,let presentationWindow,window.isVisible,!window.isMiniaturized,
              presentationWindow.isVisible,!presentationWindow.isMiniaturized else{return false}
        if presentationWindow === window {return !beforePresentation || window.attachedSheet == nil}
        guard presentationWindow.sheetParent === window,window.sheets.contains(where:{$0 === presentationWindow}) else{return false}
        return !beforePresentation || (window.attachedSheet === presentationWindow && presentationWindow.attachedSheet == nil)
    }
    private func finish(_ requested:Bool) {
        guard !ended else{return};ended=true;alert=nil
        let accepted:Bool
        if requested,!EngineNativeEvents.isDelivering,presentationIsCurrent(beforePresentation:false) {
            accepted=isCurrent() && presentationIsCurrent(beforePresentation:false)
        } else {accepted=false}
        complete(accepted)
    }
    func cancel() {
        guard !ended else{return}
        let sheet=alert?.window,window=window
        finish(false)
        EngineNativeEvents.scheduleAfterDelivery{[weak window] in
            guard let window,let sheet,sheet.sheetParent === window else{return}
            window.endSheet(sheet,returnCode:.abort);sheet.orderOut(nil)
        }
    }
}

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
    let perform:(EngineDownloadCommand,EngineDownloadEntry,NativeDownloadPresentationAnchor)->Void
    @StateObject private var presentation=NativeDownloadPresentationAnchor()
    let reveal:(EngineDownloadEntry)->Void
    let open:(EngineDownloadEntry)->Void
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
                if item.allows(.pause) {Button("Pause"){perform(.pause,item,presentation)}.accessibilityIdentifier("native-download-pause-"+item.id)}
                if item.allows(.resume) {Button("Resume"){perform(.resume,item,presentation)}.accessibilityIdentifier("native-download-resume-"+item.id)}
                if item.allows(.cancel) {Button("Cancel"){perform(.cancel,item,presentation)}.accessibilityIdentifier("native-download-cancel-"+item.id)}
                if item.allows(.keep) {Button("Keep…"){perform(.keep,item,presentation)}.accessibilityIdentifier("native-download-keep-"+item.id)}
                if item.canReveal {Button("Open"){open(item)}.accessibilityIdentifier("native-download-open-"+item.id)}
                if item.canReveal {Button("Show in Finder"){reveal(item)}.accessibilityIdentifier("native-download-reveal-"+item.id)}
            }.disabled(busy).buttonStyle(.borderless).padding(.vertical,5)
                .accessibilityElement(children:.contain).accessibilityIdentifier("native-download-row-"+item.id)
        }.background(NativeDownloadPresentationReader(anchor:presentation))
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
                    perform:{downloads.perform($0,item:$1,profileID:profileID,presentation:$2)},
                    reveal:{downloads.reveal($0,profileID:profileID)},
                    open:{downloads.open($0,profileID:profileID)})
            }
            Text(downloads.isPrivate
                 ? "This private window group’s download list is temporary. Files remain on disk."
                 : "Chromium keeps this profile’s download history. Files remain on disk.")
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
