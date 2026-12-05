import AppKit
import SwiftUI
import BrowserCore

@MainActor protocol BrowserNativeExtensionManaging:AnyObject {
    var catalog:EngineExtensionCatalog?{get}
    var busy:Bool{get}
    var error:EngineExtensionCatalogFailure?{get}
    var isClosed:Bool{get}
    func refresh()
    func perform(_ command:EngineExtensionManagementCommand)
    func close()
}
extension EngineExtensionManagementSession:BrowserNativeExtensionManaging {}

@MainActor struct BrowserNativeExtensionInstallationActions {
    typealias Cancel=@MainActor()->Void
    typealias Completion=@MainActor(Result<String,EngineExtensionCatalogFailure>)->Void
    let isCurrent:@MainActor()->Bool
    let browse:@MainActor(EngineExtensionInstallationDestination)->Bool
    let loadUnpacked:@MainActor(NSWindow,@escaping Completion)->Cancel
}

@MainActor final class BrowserNativeExtensionManagerModel:ObservableObject {
    typealias Cancel=@MainActor()->Void
    typealias Confirm=@MainActor(EngineExtensionCatalogEntry,@escaping @MainActor(Bool)->Void)->Cancel
    private final class Confirmation {var cancel:Cancel?}
    let profileID:UUID,profileName:String
    @Published var query=""
    @Published private(set) var catalog:EngineExtensionCatalog?
    @Published private(set) var busy=false
    @Published private(set) var error:EngineExtensionCatalogFailure?
    @Published private(set) var isClosed=false
    @Published private(set) var installationError:EngineExtensionCatalogFailure?
    private var session:(any BrowserNativeExtensionManaging)?
    private var confirmation:Confirmation?
    private let installationActions:BrowserNativeExtensionInstallationActions?
    init(profileID:UUID,profileName:String,installationActions:BrowserNativeExtensionInstallationActions?=nil,makeSession:(@escaping @MainActor()->Void)->any BrowserNativeExtensionManaging){
        self.profileID=profileID;self.profileName=profileName
        self.installationActions=installationActions
        session=makeSession{[weak self] in self?.synchronize()}
        synchronize()
    }
    var hasInstallationActions:Bool{false}
    func browse(_ destination:EngineExtensionInstallationDestination){}
    func loadUnpacked(from window:NSWindow){
        _ = installationActions?.loadUnpacked(window){_ in}
    }
    @discardableResult func cancelInstallation()->Bool{false}
    var filteredEntries:[EngineExtensionCatalogEntry] {
        let term=query.trimmingCharacters(in:.whitespacesAndNewlines)
        return (catalog?.entries ?? []).filter{term.isEmpty || $0.name.localizedCaseInsensitiveContains(term) || $0.description.localizedCaseInsensitiveContains(term) || $0.id.localizedCaseInsensitiveContains(term)}
            .sorted{$0.name.localizedStandardCompare($1.name) == .orderedAscending}
    }
    func canModify(_ entry:EngineExtensionCatalogEntry)->Bool {
        !isClosed && !busy && entry.mayModify && !entry.blockedByPolicy && catalog?.entries.contains(entry)==true
    }
    func canPin(_ entry:EngineExtensionCatalogEntry)->Bool {
        !isClosed && !busy && !entry.blockedByPolicy && catalog?.entries.contains(entry)==true
    }
    @discardableResult func cancelRemoval()->Bool{guard confirmation != nil else{return false};clearConfirmation();return true}
    func refresh(){session?.refresh()}
    func perform(_ command:EngineExtensionManagementCommand){
        // Removal has exactly one UI entry point: the named confirmation below.
        if case .uninstall=command{return};session?.perform(command)
    }
    func requestRemoval(_ id:String,confirm:Confirm){
        guard let entry=catalog?.entries.first(where:{$0.id==id}),canModify(entry) else{return}
        clearConfirmation()
        let request=Confirmation(),snapshot=catalog;confirmation=request
        let cancel=confirm(entry){[weak self,weak request] accepted in
            guard let self,let request,self.confirmation===request else{return}
            self.confirmation=nil;let cancel=request.cancel;request.cancel=nil;cancel?()
            guard accepted,self.canModify(entry),self.catalog==snapshot else{return}
            self.session?.perform(.uninstall(id))
        }
        if confirmation===request{request.cancel=cancel}else{cancel()}
    }
    private func clearConfirmation(){let old=confirmation;confirmation=nil;let cancel=old?.cancel;old?.cancel=nil;cancel?()}
    private func synchronize(){
        clearConfirmation()
        guard let session else{return}
        catalog=session.catalog;busy=session.busy;error=session.error;isClosed=session.isClosed
    }
    func close(){clearConfirmation();session?.close()}
    var errorMessage:String? {
        guard let error else{return nil}
        switch error {
        case .engine(let message):return message
        case .timedOut:return "The request took too long. Refresh to check the extension’s current state."
        case .cancelled:return "This profile is no longer available."
        case .busy:return "Extensions are busy. Try refreshing in a moment."
        default:return "Extensions couldn’t be loaded. Try refreshing."
        }
    }
}

@MainActor final class BrowserNativeExtensionManagerWindow:NSWindowController,NSWindowDelegate {
    let model:BrowserNativeExtensionManagerModel
    private let closed:@MainActor()->Void
    private var sourceObservation:(any NSObjectProtocol)?
    private var didClose=false
    private weak var closingSheet:NSWindow?
    private final class Weak {weak var value:BrowserNativeExtensionManagerWindow?;init(_ value:BrowserNativeExtensionManagerWindow){self.value=value}}
    private static var registry:[ObjectIdentifier:Weak]=[:]
    static var active:BrowserNativeExtensionManagerWindow? {
        guard let key=NSApp.keyWindow,let value=registry[ObjectIdentifier(key.sheetParent ?? key)]?.value,!value.didClose else{return nil}
        return value
    }
    init(model:BrowserNativeExtensionManagerModel,sourceWindow:NSWindow,closed:@escaping @MainActor()->Void){
        self.model=model;self.closed=closed
        let window=NSWindow(contentRect:NSRect(x:0,y:0,width:700,height:560),styleMask:[.titled,.closable,.miniaturizable,.resizable],backing:.buffered,defer:false)
        super.init(window:window)
        window.title="Extensions · "+model.profileName+" · Alcove";window.minSize=NSSize(width:560,height:400);window.isReleasedWhenClosed=false
        window.delegate=self;Self.registry[ObjectIdentifier(window)]=Weak(self)
        window.contentView=NSHostingView(rootView:NativeExtensionManagerView(model:model,remove:{[weak self] id in self?.remove(id)}))
        sourceObservation=NotificationCenter.default.addObserver(forName:NSWindow.willCloseNotification,object:sourceWindow,queue:.main){[weak self] _ in
            MainActor.assumeIsolated{self?.close()}
        }
        window.center()
    }
    required init?(coder:NSCoder){fatalError("init(coder:) has not been implemented")}
    deinit{if let sourceObservation{NotificationCenter.default.removeObserver(sourceObservation)}}
    func surface(){guard !didClose else{return};window?.makeKeyAndOrderFront(nil)}
    func windowWillClose(_ notification:Notification){
        guard !didClose else{return};didClose=true
        if let sourceObservation{NotificationCenter.default.removeObserver(sourceObservation)};sourceObservation=nil
        if let window{Self.registry.removeValue(forKey:ObjectIdentifier(window))}
        model.close();closed()
    }
    func closeFrontmost(){
        guard let window else{return}
        if let sheet=window.attachedSheet {
            guard closingSheet !== sheet else{return};closingSheet=sheet
            if !model.cancelRemoval(){window.endSheet(sheet,returnCode:.abort)}
        }else{close()}
    }
    func escape(){closeFrontmost()}
    func windowDidEndSheet(_ notification:Notification){closingSheet=nil}
    private func remove(_ id:String){
        guard let window else{return}
        model.requestRemoval(id){[weak window,profileName=model.profileName] entry,answer in
            guard let window,window.attachedSheet==nil else{answer(false);return {}}
            let alert=NSAlert();alert.messageText="Remove “\(entry.name)”?"
            alert.informativeText="This removes the extension and its extension data from \(profileName)."
            alert.addButton(withTitle:"Remove");alert.addButton(withTitle:"Cancel");alert.alertStyle = .warning
            alert.buttons.first?.hasDestructiveAction=true
            alert.beginSheetModal(for:window){answer($0 == .alertFirstButtonReturn)}
            return{[weak window,weak alert] in guard let window,let alert,alert.window.sheetParent === window else{return};window.endSheet(alert.window,returnCode:.abort)}
        }
    }
}

private struct NativeExtensionManagerView:View {
    @ObservedObject var model:BrowserNativeExtensionManagerModel
    let remove:(String)->Void
    var body:some View {
        VStack(alignment:.leading,spacing:16){
            HStack{
                VStack(alignment:.leading,spacing:4){Text("Extensions").font(.title2.weight(.semibold));Text(model.profileName).foregroundStyle(.secondary)}
                Spacer()
                if model.busy{ProgressView().controlSize(.small)}
                Button("Refresh",systemImage:"arrow.clockwise"){model.refresh()}.disabled(model.busy || model.isClosed).keyboardShortcut("r",modifiers:.command)
            }
            TextField("Search installed extensions",text:$model.query).textFieldStyle(.roundedBorder)
            if let message=model.errorMessage{Label(message,systemImage:"exclamationmark.triangle").font(.callout).foregroundStyle(.secondary).textSelection(.enabled)}
            if model.isClosed{Label("This profile is no longer available.",systemImage:"person.crop.circle.badge.exclamationmark").frame(maxWidth:.infinity,maxHeight:.infinity)}
            else if model.filteredEntries.isEmpty {
                VStack(spacing:10){Image(systemName:"puzzlepiece.extension").font(.system(size:32)).foregroundStyle(.secondary);Text(model.busy ? "Loading extensions…" : (model.catalog?.entries.isEmpty==true ? "No extensions installed" : "No matching extensions")).font(.headline)}.frame(maxWidth:.infinity,maxHeight:.infinity)
            } else {
                ScrollView{
                    LazyVStack(spacing:12){ForEach(model.filteredEntries,id:\.id){entry in
                        VStack(alignment:.leading,spacing:12){
                            HStack(alignment:.top){
                                Image(systemName:"puzzlepiece.extension.fill").font(.title2).foregroundStyle(.secondary).frame(width:30)
                                VStack(alignment:.leading,spacing:4){Text(entry.name).font(.headline);Text(entry.version).font(.caption).foregroundStyle(.secondary);if !entry.description.isEmpty{Text(entry.description).font(.callout).foregroundStyle(.secondary).lineLimit(3)} }
                                Spacer(minLength:12)
                                Toggle("Enabled",isOn:Binding(get:{entry.enabled},set:{model.perform(.setEnabled(entry.id,$0))})).toggleStyle(.switch).disabled(!model.canModify(entry))
                            }
                            HStack{
                                Toggle("Pinned",isOn:Binding(get:{entry.pinned},set:{model.perform(.setPinned(entry.id,$0))})).toggleStyle(.checkbox).disabled(!model.canPin(entry))
                                Spacer()
                                Button("Reload"){model.perform(.reload(entry.id))}.disabled(!model.canModify(entry))
                                Button("Remove…",role:.destructive){remove(entry.id)}.disabled(!model.canModify(entry))
                            }
                            if !entry.mayModify || entry.blockedByPolicy{Label("Managed by policy",systemImage:"building.2").font(.caption).foregroundStyle(.secondary)}
                            DisclosureGroup("Details"){
                                VStack(alignment:.leading,spacing:6){
                                    Text(entry.id).font(.system(.caption,design:.monospaced)).textSelection(.enabled)
                                    if !entry.permissions.isEmpty{Text("Permissions: "+entry.permissions.joined(separator:", ")).textSelection(.enabled)}
                                    if !entry.sites.isEmpty{Text("Sites: "+entry.sites.joined(separator:", ")).textSelection(.enabled)}
                                    ForEach(Array(entry.errors.enumerated()),id:\.offset){_,error in Label(error,systemImage:"exclamationmark.triangle").textSelection(.enabled)}
                                }.font(.caption).frame(maxWidth:.infinity,alignment:.leading).padding(.top,6)
                            }
                        }.padding(16).background(.quaternary.opacity(0.35),in:RoundedRectangle(cornerRadius:12))
                    }}
                }
            }
        }.padding(20).frame(minWidth:520,minHeight:350)
    }
}
