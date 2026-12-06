#if canImport(ArdiaCore)
import AppKit
import ArdiaCore
import BrowserCore

@MainActor final class ChromiumOriginalUBlockInstallation {
    typealias Session=EngineOriginalUBlockInstallationSession<ArdiaCoreProfile>
    typealias Cancel=Session.Cancel
    @MainActor private final class Operation {
        let id=UUID(),scope:Session.Scope,lifetime:EngineExtensionManagementLifetime,complete:Session.Completion
        weak var window:NSWindow?
        var session:Session?,observation:Cancel?,notifications:[NSObjectProtocol]=[]
        init(window:NSWindow,scope:Session.Scope,cachedCurrent:@escaping @MainActor()->Bool,complete:@escaping Session.Completion){
            self.window=window;self.complete=complete;let lifetime=EngineExtensionManagementLifetime(cachedCurrent:cachedCurrent);self.lifetime=lifetime
            self.scope=Session.Scope(profile:scope.profile,directory:scope.directory,isCurrent:{[weak lifetime] in lifetime?.isCurrent(scope.isCurrent)==true})!
        }
        func stop(){lifetime.invalidate();let cancel=observation;observation=nil;cancel?();notifications.forEach(NotificationCenter.default.removeObserver);notifications=[];session?.cancel();session=nil}
    }
    private weak var runtime:ChromiumApplicationRuntime?,installer:ChromiumExtensionInstallation?
    private var operations:[UUID:Operation]=[:],stopped=false
    init(runtime:ChromiumApplicationRuntime,installer:ChromiumExtensionInstallation){self.runtime=runtime;self.installer=installer}
    deinit{let operations=Array(operations.values);Task{@MainActor in operations.forEach{$0.stop()}}}
    @discardableResult func install(from window:NSWindow,profileID:UUID,profileName:String,scope:Session.Scope,
        cachedCurrent:@escaping @MainActor()->Bool,observe:@escaping @MainActor(@escaping @MainActor()->Void)->Cancel,complete:@escaping Session.Completion)->Cancel {
        guard !stopped,!EngineNativeEvents.isDelivering,runtime?.application.engineIsReady==true,
              !scope.profile.destroyed,!scope.profile.offTheRecord,scope.profile.path==scope.directory,
              profileID != BrowserProfile.zeroID,!profileName.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
              profileName.utf8.count<=1024,window.isVisible,!window.isMiniaturized,window.attachedSheet==nil,cachedCurrent(),scope.isCurrent() else{complete(.failure(.unavailable));return{}}
        guard operations.count<8,!operations.values.contains(where:{$0.window === window}) else{complete(.failure(.busy));return{}}
        let operation=Operation(window:window,scope:scope,cachedCurrent:cachedCurrent,complete:complete);operations[operation.id]=operation
        let current:@MainActor()->Bool = {[weak self,weak operation,weak window] in
            guard let self,let operation,let window,!EngineNativeEvents.isDelivering,!self.stopped,
                  self.operations[operation.id]===operation,self.runtime?.application.engineIsReady==true,
                  window.isVisible,!window.isMiniaturized else{return false}
            return operation.scope.isCurrent() && self.operations[operation.id]===operation && !self.stopped
        }
        let target=EnginePermissionTarget(surface:window,isPrivate:false,profileName:profileName,isCurrent:current,observe:observe)
        let directory=URL(fileURLWithPath:scope.directory,isDirectory:true)
        operation.session=Session(scope:operation.scope,isReady:current,schedule:EngineNativeEvents.scheduleAfterDelivery,startTimeout:{expired in
            let task=Task{@MainActor in do{try await Task.sleep(for:.seconds(600));expired()}catch{}};return{task.cancel()}
        },prepare:{answer in
            let task=Task{@MainActor in
                do{
                    let bytes=try await OriginalUBlockDownload.fetch()
                    let worker=Task.detached(priority:.userInitiated){try EngineOriginalUBlockRelease.prepare(bytes,stagingRoot:EngineOriginalUBlockRelease.stagingRoot(profileDirectory:directory))}
                    let package=try await withTaskCancellationHandler(operation:{try await worker.value},onCancel:{worker.cancel()})
                    try Task.checkCancellation();answer(.success(package))
                }catch{answer(.failure(error is CancellationError ? .cancelled:.engine(error.localizedDescription)))}
            };return{task.cancel()}
        },review:{package,answer in
            guard current(),window.attachedSheet==nil else{return nil}
            let alert=Self.reviewAlert(package:package,profileName:profileName)
            guard current(),window.attachedSheet==nil else{return nil}
            alert.beginSheetModal(for:window){answer($0 == .alertSecondButtonReturn)}
            return{[weak window] in guard let window,alert.window.sheetParent === window else{return};window.endSheet(alert.window,returnCode:.cancel)}
        },publish:{package,answer in
            let task=Task{@MainActor in
                let worker=Task.detached(priority:.userInitiated){try Task.checkCancellation();return try EngineOriginalUBlockRelease.publish(package,profileID:profileID,profileDirectory:directory)}
                do{let published=try await withTaskCancellationHandler(operation:{try await worker.value},onCancel:{worker.cancel()});try Task.checkCancellation();answer(.success(published.url))}
                catch{answer(.failure(error is CancellationError ? .cancelled:.engine(error.localizedDescription)))}
            };return{task.cancel()}
        },install:{[weak self,weak operation] command,answer in
            guard let self,let operation,let installer=self.installer,current() else{answer(.failure(.cancelled));return{}}
            return installer.invoke(scope:operation.scope,command:command,consentTarget:target,isCurrent:current,complete:answer)
        })
        let observation=observe{[weak self,weak operation] in
            guard let self,let operation,self.operations[operation.id]===operation else{return};operation.lifetime.authorityChanged()
            EngineNativeEvents.scheduleAfterDelivery{[weak self,weak operation] in guard let self,let operation,self.operations[operation.id]===operation else{return};if !current(){self.finish(operation,.failure(.cancelled))}}
        }
        guard operations[operation.id]===operation else{observation();return{}}
        operation.observation=observation
        operation.notifications=[NSWindow.willCloseNotification,NSWindow.didMiniaturizeNotification].map{name in
            NotificationCenter.default.addObserver(forName:name,object:window,queue:.main){[weak self,weak operation] _ in
                MainActor.assumeIsolated{guard let self,let operation else{return};self.finish(operation,.failure(.cancelled))}
            }
        }
        guard current() else{finish(operation,.failure(.cancelled));return{}}
        _ = operation.session?.begin{[weak self,weak operation] result in guard let self,let operation else{return};self.finish(operation,result)}
        return{[weak self,weak operation] in guard let self,let operation else{return};self.finish(operation,.failure(.cancelled))}
    }
    static func reviewAlert(package:PreparedExtensionPackage,profileName:String)->NSAlert {
        let alert=NSAlert();alert.messageText="Install uBlock Origin?"
        alert.informativeText="Install the original uBlock Origin \(package.manifest.version) from gorhill/uBlock in \(profileName). This enables developer mode. Private access stays off. Extension updates are manual."
        alert.addButton(withTitle:"Cancel").keyEquivalent="\u{1b}";alert.addButton(withTitle:"Install uBlock Origin").keyEquivalent=""
        let scroll=NSScrollView(frame:NSRect(x:0,y:0,width:460,height:220));scroll.hasVerticalScroller=true;scroll.borderType = .bezelBorder
        let text=NSTextView(frame:scroll.bounds);text.isEditable=false;text.isSelectable=true;text.isRichText=false;text.font = .systemFont(ofSize:13)
        text.textContainerInset=NSSize(width:10,height:10);text.autoresizingMask=[.width];text.textContainer?.widthTracksTextView=true
        let declarations=Array(Set(package.manifest.requestedPermissions+package.manifest.hostPermissions)).sorted().joined(separator:"\n")
        text.string="Profile: \u{2068}\(profileName)\u{2069}\n\nThis extension can:\n• Read and change your data on all websites\n• Read your browsing history\n• Change privacy-related settings\n\nRequested permissions and website access:\n\(declarations)\n\nOfficial release: \(EngineOriginalUBlockRelease.url.absoluteString)\nSHA-256: \(EngineOriginalUBlockRelease.sha256)"
        text.setAccessibilityLabel("Original uBlock Origin profile, permissions, and verified release")
        scroll.documentView=text;alert.accessoryView=scroll;return alert
    }
    private func finish(_ operation:Operation,_ result:Result<String,EngineExtensionCatalogFailure>){
        guard operations[operation.id]===operation else{return};operations.removeValue(forKey:operation.id);operation.stop();operation.complete(result)
    }
    func retire(window:NSWindow){for operation in Array(operations.values) where operation.window === window{finish(operation,.failure(.cancelled))}}
    func stop(){guard !stopped else{return};stopped=true;for operation in Array(operations.values){finish(operation,.failure(.cancelled))}}
}
#endif
