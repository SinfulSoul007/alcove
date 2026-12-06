#if canImport(ArdiaCore)
import AppKit
import ArdiaCore
import ArdiaEngineServices
import BrowserCore

private func chromiumDownloadsReply(_ context:UnsafeMutableRawPointer?,_ json:UnsafePointer<CChar>?) {
    guard let context else{return}
    EngineServiceReplyTokens.shared.receive(UInt(bitPattern:context),bytes:json)
}

/// One physical host window. Private calls use its exclusive, reserved regular
/// parent namespace and explicitly OTR rows, never an ordinary account path.
/// The process-global engine event sink is preserved.
@MainActor final class ChromiumDownloads: ObservableObject {
    let isPrivate:Bool
    @Published private(set) var entries:[EngineDownloadEntry]=[]
    @Published private(set) var busy=false
    @Published private(set) var notice:String?
    private weak var runtime:ChromiumApplicationRuntime?
    private weak var windowSession:ChromiumWindowRuntime.Session?
    private weak var store:BrowserStore?
    private let privateNamespace:@MainActor(UUID,UUID)->EnginePrivateDownloadsNamespace?
    private var session:EngineDownloadsSession?
    private var visible:UUID?,profileID:UUID?
    private var current:(@MainActor()->Bool)?,cachedCurrent:(@MainActor()->Bool)?
    private var cleanup:[@MainActor()->Void]=[]
    private var scopeCleanup:(@MainActor()->Void)?
    private var files:[String:EngineDownloadedFile<DownloadFileIdentity>]=[:]
    private var dangerousConfirmation:(approval:EngineDangerousDownloadApproval,presenter:NativeDownloadDangerConfirmation,session:EngineDownloadsSession)?
    private let openFile:@MainActor(URL)->Bool
    private let revealFile:@MainActor(URL)->Void
    private var stopped=false,reconcileScheduled=false
    init(runtime:ChromiumApplicationRuntime,session:ChromiumWindowRuntime.Session,store:BrowserStore,
         privateNamespace:@escaping @MainActor(UUID,UUID)->EnginePrivateDownloadsNamespace? = {_,_ in nil},
         openFile:@escaping @MainActor(URL)->Bool = {NSWorkspace.shared.open($0)},
         revealFile:@escaping @MainActor(URL)->Void = {NSWorkspace.shared.activateFileViewerSelecting([$0])}) {
        self.runtime=runtime;windowSession=session;self.store=store;isPrivate=store.isPrivate;self.privateNamespace=privateNamespace
        self.openFile=openFile;self.revealFile=revealFile
        let callback:@MainActor()->Void = {[weak self] in self?.reconcile()}
        let s=store.observeProfileState(callback),w=session.observe(callback),a=runtime.application.observe(callback)
        let op=ProfileDataOperations.shared.observe(callback)
        cleanup.append{[weak store,weak session,weak application=runtime.application] in
            store?.removeProfileStateObserver(s);session?.removeObserver(w);application?.removeObserver(a)
            ProfileDataOperations.shared.removeObserver(op)
        }
    }
    func show(profileID:UUID)->UUID {
        discardSession();let token=UUID();visible=token;self.profileID=profileID
        tick(token);return token
    }
    func hide(_ token:UUID){guard visible==token else{return};visible=nil;discardSession()}
    func tick(_ token:UUID) {
        guard !stopped,visible==token,let profileID else{return}
        if session?.isStopped == true {discardSession()}
        if session == nil {prepare(profileID:profileID,token:token)}
        session?.poll()
    }
    private func prepare(profileID:UUID,token:UUID) {
        guard !EngineNativeEvents.isDelivering,let runtime,let windowSession,let store,
              !stopped,visible==token,store.isPrivate==isPrivate,store.activeProfileID==profileID else {
            notice="Download controls aren’t ready for this profile."
            return
        }
        let namespace=isPrivate ? privateNamespace(windowSession.pageBackendOwnerID,profileID):nil
        guard !isPrivate || namespace != nil,
              let scope=windowSession.downloadsScope(profileID:profileID,privateNamespace:namespace),scope.isPrivate==isPrivate else{
            notice=isPrivate ? "Download controls aren’t ready for this private window group.":"Download controls aren’t ready for this profile."
            return
        }
        let writer=store.metadataWriter,owner=windowSession.pageBackendOwnerID,attachment=store.pageSourceAttachmentID
        let lease=writer.metadataOwnership
        guard isPrivate || lease != nil else{notice="Download controls aren’t ready for this profile.";return}
        // This fence is deliberately cache-only so observer callbacks can latch
        // revocation before a scope becomes valid again.
        let cached:@MainActor()->Bool = {[weak self,weak runtime,weak windowSession,weak store,weak writer,weak lease] in
            guard let self,let runtime,let windowSession,let store,let writer else{return false}
            guard !self.stopped && self.visible==token && self.profileID==profileID && runtime.application.engineIsReady &&
                windowSession.phase == .open && store.pageEngine == .chromium && store.isPrivate==self.isPrivate &&
                store.activeProfileID==profileID && store.acceptsNewRuntimeWork && store.metadataWriter === writer &&
                writer.acceptsNewRuntimeWork && !writer.awaitingInitialMetadata && !writer.profileInUse && !store.awaitingInitialMetadata &&
                !store.profileInUse && !store.profileUnavailable(profileID) && store.nativeProfileAuthorityValid && store.nativeProfileBindingReady &&
                store.pageSourceAttachmentID==attachment && store.pageSourceOwnerID==owner &&
                BrowserNativeWindowHost.currentOwner(for:store)==owner &&
                runtime.application.isStorageAvailable(EngineProfileKey(storageID:scope.storageID,isPrivate:self.isPrivate)) else{return false}
            if self.isPrivate {return writer.isPrivate && namespace?.isOwnerCurrent()==true}
            return lease != nil && writer.metadataOwnership === lease && writer.savingEnabled && writer.vault != nil && store.savingEnabled &&
                writer.persistedProfileIDs.contains(profileID) && writer.profiles.contains(where:{$0.id==profileID})
        }
        let current:@MainActor()->Bool = {[weak lease] in
            guard !EngineNativeEvents.isDelivering,cached() else{return false}
            if !scope.isPrivate {
                guard let lease else{return false};do{try lease.validate()}catch{return false}
            }
            guard scope.isCurrent() else{return false}
            return cached()
        }
        guard current() else{notice="Download controls aren’t ready for this profile.";return}
        self.current=current;cachedCurrent=cached
        if writer !== store {
            let observer=writer.observeProfileState{[weak self] in self?.reconcile()}
            scopeCleanup={ [weak writer] in writer?.removeProfileStateObserver(observer) }
        }
        session=EngineDownloadsSession(isPrivate:isPrivate,privateNamespace:namespace,isCurrent:current,schedule:EngineNativeEvents.scheduleAfterDelivery,
            invoke:{[weak self] request,gate,answer in self?.invoke(request,directory:scope.directory,gate:gate,answer:answer) ?? {}},
            changed:{[weak self] in self?.publish()})
        publish()
    }
    private func invoke(_ request:EngineDownloadsRequest,directory:String,gate:@escaping @MainActor()->Bool,
                        answer:@escaping EngineDownloadsSession.Answer)->EngineDownloadsSession.Cancel {
        guard !EngineNativeEvents.isDelivering,!stopped,gate() else{answer(.failure(.cancelled));return {}}
        let function:ac_engine_call_t?,arguments:String
        switch request {
        case .list:function=alcove_downloads_list_function();arguments="{}"
        case .command(let id,let command):
            function=alcove_downloads_command_function()
            guard let entry=session?.entries.first(where:{$0.id==id}),entry.isPrivate==isPrivate,
                  let value=entry.commandArguments(command) else{answer(.failure(.cancelled));return {}}
            arguments=value
        }
        guard let function else{answer(.failure(.unavailable));return {}}
        let tokens=EngineServiceReplyTokens.shared
        guard let token=tokens.register({result in
            Task{@MainActor in
                switch result {
                case .success(let data):answer(.success(data))
                case .failure(let error):
                    switch error {case .cancelled:answer(.failure(.cancelled));case .timedOut:answer(.failure(.timedOut))
                    default:answer(.failure(.invalidReply))}
                }
            }
        }) else{answer(.failure(.unavailable));return {}}
        let timeout=Task{@MainActor in
            do{try await Task.sleep(for:.seconds(15))}catch{return}
            guard tokens.take(token) != nil else{return};answer(.failure(.timedOut))
        }
        directory.withCString{directory in arguments.withCString{arguments in
            // All SDK getters, argument validation and token allocation precede
            // the original session's last revocation fence.
            guard !stopped,gate(),!EngineNativeEvents.isDelivering else{tokens.cancel(token);answer(.failure(.cancelled));return}
            function(directory,arguments,chromiumDownloadsReply,UnsafeMutableRawPointer(bitPattern:token))
        }}
        return{timeout.cancel();tokens.cancel(token)}
    }
    private func publish() {
        entries=session?.entries ?? [];busy=session?.busy ?? false
        if let failure=session?.failure {
            switch failure {
            case .engine:notice="Chromium could not complete the download request."
            case .invalidReply:notice="Chromium returned download information that could not be verified."
            case .timedOut:notice="The download request timed out."
            default:notice="Download controls aren’t ready for this profile."
            }
        } else {notice=nil}
        files=files.filter{key,value in entries.contains(where:{$0.id==key && value.matches($0)})}
        for item in entries where item.canReveal && files[item.id] == nil {
            if let identity=DownloadFileIdentity(URL(fileURLWithPath:item.path)) {files[item.id]=EngineDownloadedFile(entry:item,identity:identity)}
        }
        if let confirmation=dangerousConfirmation,session !== confirmation.session || !confirmation.session.isDangerousDownloadApprovalCurrent(confirmation.approval) {
            cancelDangerousConfirmation()
        }
    }
    func perform(_ command:EngineDownloadCommand,item:EngineDownloadEntry,profileID:UUID,presentation:NativeDownloadPresentationAnchor?=nil) {
        guard self.profileID==profileID,store?.activeProfileID==profileID,
              session?.entries.first(where:{$0.id==item.id})==item else{return}
        if command == .keep {requestKeep(item,profileID:profileID,presentation:presentation)}
        else {_ = session?.perform(command,id:item.id)}
    }
    private func requestKeep(_ item:EngineDownloadEntry,profileID:UUID,presentation:NativeDownloadPresentationAnchor?) {
        guard dangerousConfirmation == nil,current?()==true,let presentation,let presentationWindow=presentation.window,
              let session,let windowSession,
              let approval=session.requestDangerousDownloadApproval(id:item.id),approval.entry==item else{return}
        let window=windowSession.surface.nativeWindow
        guard window.isVisible,!window.isMiniaturized,
              presentationWindow === window || (presentationWindow.sheetParent === window && window.attachedSheet === presentationWindow),
              current?()==true else {
            session.cancelDangerousDownloadApproval(approval);return
        }
        let presenter=NativeDownloadDangerConfirmation(approval:approval,window:window,presentationWindow:presentationWindow,isCurrent:{[weak self,weak session,weak windowSession,weak window,weak presentation,weak presentationWindow] in
            guard let self,let session,let windowSession,let window,let presentation,let presentationWindow,
                  presentation.window === presentationWindow,
                  self.session === session,self.windowSession === windowSession,
                  windowSession.surface.nativeWindow === window,self.profileID==profileID,
                  self.store?.activeProfileID==profileID,self.current?()==true else{return false}
            return self.session === session && session.isDangerousDownloadApprovalCurrent(approval)
        },complete:{[weak self,weak session] accepted in
            guard let session else{return}
            guard let self,self.dangerousConfirmation?.approval==approval,self.session === session else {
                session.cancelDangerousDownloadApproval(approval);return
            }
            self.dangerousConfirmation=nil
            if accepted {
                if !session.confirmDangerousDownload(approval) {
                    self.notice="This download changed. Review its current status before keeping it."
                }
            } else {session.cancelDangerousDownloadApproval(approval)}
        })
        dangerousConfirmation=(approval,presenter,session)
        if !presenter.present() {cancelDangerousConfirmation()}
    }
    private func cancelDangerousConfirmation() {
        guard let confirmation=dangerousConfirmation else{return};dangerousConfirmation=nil
        confirmation.session.cancelDangerousDownloadApproval(confirmation.approval)
        confirmation.presenter.cancel()
    }
    func open(_ item:EngineDownloadEntry,profileID:UUID) {
        guard let url=completedFileURL(item,profileID:profileID) else{return}
        if !openFile(url) {notice="macOS could not open the downloaded file."}
    }
    func reveal(_ item:EngineDownloadEntry,profileID:UUID) {
        guard let url=completedFileURL(item,profileID:profileID) else{return};revealFile(url)
    }
    private func completedFileURL(_ item:EngineDownloadEntry,profileID:UUID)->URL? {
        guard !EngineNativeEvents.isDelivering,let session,let windowSession,let saved=files[item.id] else {
            notice="The downloaded file is no longer available at its saved location.";return nil
        }
        let window=windowSession.surface.nativeWindow
        let gate:@MainActor()->Bool = {[weak self,weak session,weak windowSession,weak window] in
            guard let self,let session,let windowSession,let window,
                  self.session === session,self.windowSession === windowSession,
                  self.profileID==profileID,self.store?.activeProfileID==profileID,
                  windowSession.surface.nativeWindow === window,window.isVisible,!window.isMiniaturized,
                  self.current?()==true else{return false}
            return self.session === session && self.windowSession === windowSession &&
                session.entries.first(where:{$0.id==item.id})==item && !session.busy &&
                window.isVisible && !window.isMiniaturized
        }
        guard let url=saved.validatedURL(entry:item,identityAtURL:DownloadFileIdentity.init,isCurrent:gate) else {
            notice="The original downloaded file is no longer available in this window.";return nil
        }
        return url
    }
    private func reconcile() {
        guard !stopped,session != nil else{return}
        if cachedCurrent?() != true {discardSession();return}
        guard !reconcileScheduled else{return};reconcileScheduled=true
        EngineNativeEvents.scheduleAfterDelivery{[weak self] in
            guard let self else{return};self.reconcileScheduled=false
            self.session?.reconcile()
        }
    }
    private func discardSession() {
        cancelDangerousConfirmation()
        let old=session;session=nil;current=nil;cachedCurrent=nil;files.removeAll()
        let scopeCleanup=scopeCleanup;self.scopeCleanup=nil;scopeCleanup?()
        old?.stop();entries=[];busy=false
        notice=visible == nil ? nil:"Download controls aren’t ready for this profile."
    }
    func stop(){guard !stopped else{return};stopped=true;visible=nil;discardSession();let cleanup=cleanup;self.cleanup=[];cleanup.forEach{$0()}}
}
#endif
