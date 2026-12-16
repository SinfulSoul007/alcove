#if canImport(ArdiaCore)
import AppKit
import ArdiaCore
import ArdiaEngineServices
import BrowserCore
import Darwin
import UniformTypeIdentifiers

private func chromiumExtensionInstallationReply(_ context:UnsafeMutableRawPointer?,_ json:UnsafePointer<CChar>?) {
    guard let context else{return}
    EngineServiceReplyTokens.shared.receive(UInt(bitPattern:context),bytes:json)
}

/// Native chooser and ordinary native installation. Web Store links are opened
/// by the owning window's normal Chromium tab route, never the WK marketplace.
@MainActor final class ChromiumExtensionInstallation {
    typealias Session=EngineExtensionInstallationSession<ArdiaCoreProfile>
    typealias Scope=Session.Scope
    typealias Cancel=Session.Cancel
    typealias Completion=Session.Completion
    @MainActor private final class Selection {
        let id=UUID(),lifetime:EngineExtensionManagementLifetime,scope:Scope,panel:NSOpenPanel?,complete:Completion
        weak var window:NSWindow?
        var session:Session?,cancelObservation:Cancel?,closing:NSObjectProtocol?,finished=false
        var download: Task<Void, Never>?, cancelReview: Cancel?, cancelCatalog: Cancel?
        init(window:NSWindow,original:Scope,panel:NSOpenPanel?,cachedCurrent:@escaping @MainActor()->Bool,complete:@escaping Completion){
            self.window=window;self.panel=panel;self.complete=complete
            let lifetime=EngineExtensionManagementLifetime(cachedCurrent:cachedCurrent);self.lifetime=lifetime
            scope=Scope(profile:original.profile,directory:original.directory,isCurrent:{[weak lifetime] in lifetime?.isCurrent(original.isCurrent)==true})!
        }
        func finish(_ result:Result<String,EngineExtensionCatalogFailure>){
            guard !finished else{return};finished=true;lifetime.invalidate()
            let observation=cancelObservation;cancelObservation=nil;observation?()
            if let closing{NotificationCenter.default.removeObserver(closing)};closing=nil
            session?.cancel();session=nil
            download?.cancel();download=nil
            cancelReview?();cancelReview=nil
            cancelCatalog?();cancelCatalog=nil
            if let panel,let parent=panel.sheetParent{parent.endSheet(panel,returnCode:.abort)}
            complete(result)
        }
    }
    private weak var runtime:ChromiumApplicationRuntime?
    private var selections:[UUID:Selection]=[:]
    private var stopped=false
    private var originalUBlock:ChromiumOriginalUBlockInstallation?
    init(runtime:ChromiumApplicationRuntime){self.runtime=runtime;originalUBlock=ChromiumOriginalUBlockInstallation(runtime:runtime,installer:self)}
    deinit{let selections=Array(selections.values);Task{@MainActor in for selection in selections{selection.finish(.failure(.cancelled))}}}

    @discardableResult func chooseLocalPackage(kind:EngineExtensionInstallationCommand.Kind,from window:NSWindow,profileName:String,scope:Scope,
        cachedCurrent:@escaping @MainActor()->Bool,observe:@escaping @MainActor(@escaping @MainActor()->Void)->Cancel,complete:@escaping Completion)->Cancel {
        guard !stopped,!EngineNativeEvents.isDelivering,runtime?.application.engineIsReady==true,
              !scope.profile.destroyed,!scope.profile.offTheRecord,scope.profile.path==scope.directory,
              window.isVisible,window.attachedSheet==nil,!profileName.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
              profileName.utf8.count<=1024,cachedCurrent(),scope.isCurrent() else{complete(.failure(.unavailable));return {}}
        guard selections.count<8,!selections.values.contains(where:{$0.window === window}) else{complete(.failure(.busy));return {}}
        let panel=NSOpenPanel();panel.allowsMultipleSelection=false;panel.canCreateDirectories=false
        panel.canChooseDirectories=kind == .unpacked;panel.canChooseFiles=kind == .crx
        panel.title=kind == .unpacked ? "Load Unpacked Extension":"Install CRX Extension"
        panel.prompt=kind == .unpacked ? "Load Extension":"Review Extension"
        panel.message=kind == .unpacked
            ? "Load an extension you trust into \(profileName). This enables developer mode. Keep its selected folder in place; Chromium uses those files."
            : "Review an extension package for \(profileName). Chromium will verify the CRX and request any required permission confirmation."
        if kind == .crx,let type=UTType(filenameExtension:"crx"){panel.allowedContentTypes=[type]}
        let selection=Selection(window:window,original:scope,panel:panel,cachedCurrent:cachedCurrent,complete:complete)
        guard watch(selection, window: window, observe: observe) else { return {} }
        panel.beginSheetModal(for:window){[weak self,weak selection] response in
            guard let self,let selection,self.selections[selection.id]===selection else{return}
            guard response == .OK else{self.finish(selection,.failure(.cancelled));return}
            guard selection.scope.isCurrent(),let url=panel.url,
                  let values=try? url.resourceValues(forKeys:[.isDirectoryKey,.isRegularFileKey]),
                  (kind == .unpacked ? values.isDirectory==true:values.isRegularFile==true),
                  let command=EngineExtensionInstallationCommand(kind:kind,url:url) else{self.finish(selection,.failure(.unavailable));return}
            guard let target=self.consentTarget(selection,profileName:profileName,observe:observe) else{self.finish(selection,.failure(.cancelled));return}
            let session=self.makeSession(scope:selection.scope,consentTarget:target);selection.session=session
            _ = session.install(command){[weak self,weak selection] result in guard let self,let selection else{return};self.finish(selection,result)}
        }
        return{[weak self,weak selection] in guard let self,let selection else{return};self.finish(selection,.failure(.cancelled))}
    }

    private func watch(_ selection: Selection, window: NSWindow,
                       observe: @escaping @MainActor (@escaping @MainActor () -> Void) -> Cancel) -> Bool {
        selections[selection.id]=selection
        let cancel=observe{[weak self,weak selection] in
            guard let self,let selection,self.selections[selection.id]===selection else{return}
            selection.lifetime.authorityChanged()
            EngineNativeEvents.scheduleAfterDelivery{[weak self,weak selection] in
                guard let self,let selection,self.selections[selection.id]===selection else{return}
                if !selection.scope.isCurrent(){self.finish(selection,.failure(.cancelled))}
            }
        }
        guard selections[selection.id]===selection else{cancel();return false}
        selection.cancelObservation=cancel
        selection.closing=NotificationCenter.default.addObserver(forName:NSWindow.willCloseNotification,object:window,queue:.main){[weak self,weak selection] _ in
            MainActor.assumeIsolated{guard let self,let selection else{return};self.finish(selection,.failure(.cancelled))}
        }
        guard selection.scope.isCurrent(),selections[selection.id]===selection else{finish(selection,.failure(.cancelled));return false}
        return true
    }

    /// The listing toolbar and Discover use the same package and permission review.
    /// Each caller supplies its own window and live authority for this listing.
    @discardableResult
    func reviewStoreListing(_ listing: ExtensionStoreLocation, window: NSWindow, profileName: String,
                            target: ChromiumExtensionCatalog.Requests.Target,
                            cachedCurrent: @escaping @MainActor () -> Bool,
                            isCurrent: @escaping @MainActor () -> Bool, complete: @escaping Completion) -> Cancel {
        guard !stopped, !EngineNativeEvents.isDelivering, let runtime, runtime.application.engineIsReady,
              !target.isPrivate, !target.surface.profile.offTheRecord,
              EngineExtensionStoreListing.permitsPackage(listing), cachedCurrent(), isCurrent(),
              window.isKeyWindow, window.attachedSheet == nil, cachedCurrent(),
              let scope = Scope(profile: target.surface.profile, directory: target.surface.directory, isCurrent: isCurrent)
        else { complete(.failure(.unavailable)); return {} }
        guard selections.count < 8, !selections.values.contains(where: {
            $0.window === window || $0.scope.profile === scope.profile
        }) else { complete(.failure(.busy)); return {} }
        let selection = Selection(window: window, original: scope, panel: nil, cachedCurrent: cachedCurrent, complete: complete)
        guard watch(selection, window: window, observe: target.observe) else { return {} }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("AlcoveStoreReviews", isDirectory: true)
        selection.download = Task { @MainActor [weak self, weak selection] in
            do {
                let version = try ExtensionStoreDownload.bundledChromiumVersion()
                let package = try await ExtensionStoreDownload.fetchNative(listing: listing, stagingRoot: root, chromiumVersion: version)
                guard let self, let selection, self.selections[selection.id] === selection else { return }
                selection.download = nil
                self.presentStoreReview(package, selection: selection, profileName: profileName, target: target)
            } catch {
                guard let self, let selection else { return }
                let message = (error as? ExtensionCRX.UnsupportedRSAKeySize)?.localizedDescription
                    ?? "Couldn’t verify this store package. Try Add to Chrome on the listing."
                self.finish(selection, .failure(.engine(message)))
            }
        }
        return { [weak self, weak selection] in
            guard let self, let selection, self.selections[selection.id] === selection else { return }
            self.finish(selection, .failure(.cancelled))
        }
    }

    private func presentStoreReview(_ package: ExtensionPackage.NativeStoreCRX, selection: Selection,
                                    profileName: String, target: ChromiumExtensionCatalog.Requests.Target) {
        guard let window = selection.window, let runtime,
              let consent = consentTarget(selection, profileName: profileName, observe: target.observe),
              package.checkedCommand() != nil, window.isKeyWindow, window.attachedSheet == nil else {
            finish(selection, .failure(.cancelled)); return
        }
        let alert = BrowserExtensionConsentPrompt.storeReview(package, profileName: profileName)
        guard consent.isCurrent(), window.isKeyWindow, window.attachedSheet == nil else {
            finish(selection, .failure(.cancelled)); return
        }
        selection.cancelReview = { [weak window] in
            if let window, alert.window.sheetParent === window { window.endSheet(alert.window, returnCode: .cancel) }
        }
        alert.beginSheetModal(for: window) { [weak self, weak selection, weak runtime] response in
            guard let self, let selection, self.selections[selection.id] === selection else { return }
            selection.cancelReview = nil
            guard response == .alertSecondButtonReturn, let runtime, consent.isCurrent() else {
                self.finish(selection, .failure(.cancelled)); return
            }
            // Chromium treats an existing ID as an update and may skip the
            // installation prompt. Recheck the registry after the review.
            let registry = ChromiumExtensionCatalog(runtime: runtime, locate: { _ in nil })
            let cancel = registry.load(target: target, isCurrent: consent.isCurrent) { [weak self, weak selection] result in
                guard let self, let selection, self.selections[selection.id] === selection else { return }
                guard case .success(let catalog) = result else { self.finish(selection, .failure(.unavailable)); return }
                guard !catalog.entries.contains(where: { $0.id == package.listing.id }) else {
                    self.finish(selection, .failure(.engine("This extension is already installed. Open Manage Extensions to view it."))); return
                }
                guard consent.isCurrent(), let command = package.checkedCommand() else {
                    self.finish(selection, .failure(.cancelled)); return
                }
                let session = self.makeSession(scope: selection.scope, consentTarget: consent, package: package)
                selection.session = session
                _ = session.install(command) { [weak self, weak selection] result in
                    guard let self, let selection else { return }
                    self.finish(selection, result)
                }
            }
            if selection.finished { cancel(); registry.stop() }
            else { selection.cancelCatalog = { cancel(); registry.stop() } }
        }
    }

    private func consentTarget(_ selection:Selection,profileName:String,observe:@escaping @MainActor(@escaping @MainActor()->Void)->Cancel)->EnginePermissionTarget<NSWindow>? {
        guard let window=selection.window else{return nil}
        let current:@MainActor()->Bool = {[weak self,weak selection,weak window] in
            guard let self,let selection,let window,!EngineNativeEvents.isDelivering,
                  !self.stopped,self.selections[selection.id]===selection,!selection.finished,
                  selection.scope.isCurrent(),window.isVisible,!window.isMiniaturized else{return false}
            return !self.stopped && self.selections[selection.id]===selection && !selection.finished
        }
        guard current() else{return nil}
        return EnginePermissionTarget(surface:window,isPrivate:false,profileName:profileName,isCurrent:current,
            canPresent:{[weak window] in window?.attachedSheet==nil},observe:{[weak window] changed in
                guard let window else{changed();return {}}
                let cancel=observe(changed)
                let names:[Notification.Name]=[NSWindow.willCloseNotification,NSWindow.didMiniaturizeNotification,NSWindow.didEndSheetNotification,NSWindow.didChangeOcclusionStateNotification]
                let notifications=names.map{name in
                    NotificationCenter.default.addObserver(forName:name,object:window,queue:.main){_ in MainActor.assumeIsolated{changed()}}
                }
                return{cancel();notifications.forEach(NotificationCenter.default.removeObserver)}
            })
    }
    private func makeSession(scope:Scope,consentTarget:EnginePermissionTarget<NSWindow>,package:ExtensionPackage.NativeStoreCRX?=nil)->Session {
        Session(scope:scope,isReady:{[weak self] in self?.stopped==false && self?.runtime?.application.engineIsReady==true},schedule:EngineNativeEvents.scheduleAfterDelivery,
            startTimeout:{expired in
                let task=Task{@MainActor in do{try await Task.sleep(for:.seconds(120));expired()}catch{}}
                return{task.cancel()}
            },invoke:{[weak self] scope,command,current,answer in
                guard let self else{answer(.failure(.unavailable));return {}}
                return self.invoke(scope:scope,command:command,consentTarget:consentTarget,isCurrent:current,package:package,complete:answer)
            })
    }
    func invoke(scope:Scope,command:EngineExtensionInstallationCommand,consentTarget:EnginePermissionTarget<NSWindow>,isCurrent:@escaping @MainActor()->Bool,package:ExtensionPackage.NativeStoreCRX?=nil,complete:@escaping Completion)->Cancel {
        guard !stopped,!EngineNativeEvents.isDelivering,let runtime,runtime.application.engineIsReady,
              !scope.profile.destroyed,!scope.profile.offTheRecord,scope.profile.path==scope.directory else{complete(.failure(.unavailable));return {}}
        // Individual public service exports are fixed in the authenticated pin.
        // The generic ac_engine_call dispatcher is absent from that image.
        let name=command.kind == .unpacked ? "ac_extensions_install":"ac_extensions_install_crx"
        guard let address=dlsym(UnsafeMutableRawPointer(bitPattern:-2),name) else{complete(.failure(.unavailable));return {}}
        let function=unsafeBitCast(address,to:ac_engine_call_t.self),tokens=EngineServiceReplyTokens.shared
        let expectedID = package?.listing.id
        let revokeConsent:Cancel?
        if command.kind == .crx {
            guard isCurrent(),scope.isCurrent(),
                  let revoke=runtime.extensionConsentOwners.register(profile:scope.profile,target:consentTarget,kind:.install,extensionID:expectedID) else{complete(.failure(.busy));return {}}
            revokeConsent=revoke
        }else{revokeConsent=nil}
        guard let token=tokens.register({result in
            Task{@MainActor in
                do {
                    let id = try EngineExtensionInstallationCommand.installedID(from: result.get())
                    guard expectedID == nil || id == expectedID else { throw EngineExtensionCatalogFailure.invalidReply }
                    complete(.success(id))
                }
                catch{complete(.failure(error as? EngineExtensionCatalogFailure ?? .invalidReply))}
            }
        }) else{revokeConsent?();complete(.failure(.busy));return {}}
        let cancel:Cancel={tokens.cancel(token);revokeConsent?()}
        scope.directory.withCString{directory in command.argumentsJSON.withCString{arguments in
            guard !stopped,!EngineNativeEvents.isDelivering,runtime.application.engineIsReady,scope.isCurrent(),isCurrent(),
                  package == nil || package?.checkedCommand() == command else{cancel();complete(.failure(.cancelled));return}
            function(directory,arguments,chromiumExtensionInstallationReply,UnsafeMutableRawPointer(bitPattern:token))
        }}
        return cancel
    }
    private func finish(_ selection:Selection,_ result:Result<String,EngineExtensionCatalogFailure>){
        guard selections[selection.id]===selection else{return}
        selections.removeValue(forKey:selection.id);selection.finish(result)
    }
    @discardableResult func installOriginalUBlock(from window:NSWindow,profileID:UUID,profileName:String,scope:Scope,cachedCurrent:@escaping @MainActor()->Bool,observe:@escaping @MainActor(@escaping @MainActor()->Void)->Cancel,complete:@escaping Completion)->Cancel {
        guard !stopped,let originalUBlock else{complete(.failure(.unavailable));return{}}
        return originalUBlock.install(from:window,profileID:profileID,profileName:profileName,scope:scope,cachedCurrent:cachedCurrent,observe:observe,complete:complete)
    }
    func retire(window:NSWindow){originalUBlock?.retire(window:window);for selection in Array(selections.values) where selection.window === window{finish(selection,.failure(.cancelled))}}
    func stop(){guard !stopped else{return};stopped=true;originalUBlock?.stop();for selection in Array(selections.values){finish(selection,.failure(.cancelled))}}
}
#endif
