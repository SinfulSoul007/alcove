#if canImport(ArdiaCore)
import Foundation
import ArdiaCore
import ArdiaEngineServices
import BrowserCore

private func chromiumExtensionManagementReply(_ context:UnsafeMutableRawPointer?,_ json:UnsafePointer<CChar>?) {
    guard let context else{return}
    EngineServiceReplyTokens.shared.receive(UInt(bitPattern:context),bytes:json)
}

@MainActor final class ChromiumExtensionManagement {
    typealias Session=EngineExtensionManagementSession<ArdiaCoreProfile>
    private weak var runtime:ChromiumApplicationRuntime?
    private let catalog:ChromiumExtensionCatalog
    init(runtime:ChromiumApplicationRuntime){self.runtime=runtime;catalog=ChromiumExtensionCatalog(runtime:runtime,locate:{_ in nil})}
    func makeSession(scope:Session.Scope,changed:@escaping @MainActor()->Void)->Session {
        Session(scope:scope,isReady:{[weak runtime] in runtime?.application.engineIsReady==true},schedule:EngineNativeEvents.scheduleAfterDelivery,
            startTimeout:{expired in let task=Task{@MainActor in do{try await Task.sleep(for:.seconds(15));expired()}catch{}};return{task.cancel()}},
            load:{[self] scope,gate,answer in
                let target=ChromiumExtensionCatalog.Requests.Target(surface:scope,isPrivate:false,isCurrent:scope.isCurrent,observe:{_ in {}})
                return catalog.load(target:target,isCurrent:gate,complete:answer)
            },mutate:{[self] scope,command,gate,answer in invoke(scope:scope,command:command,isCurrent:gate,answer:answer)},changed:changed)
    }
    private func invoke(scope:Session.Scope,command:EngineExtensionManagementCommand,isCurrent:@escaping @MainActor()->Bool,answer:@escaping Session.MutationCompletion)->Session.Cancel {
        guard !EngineNativeEvents.isDelivering,let runtime,runtime.application.engineIsReady,
              !scope.profile.destroyed,!scope.profile.offTheRecord,scope.profile.path==scope.directory,
              let json=command.argumentsJSON else{answer(.failure(.unavailable));return {}}
        let function:ac_engine_call_t?
        switch command {
        case .setEnabled:function=alcove_extension_set_enabled_function()
        case .setPinned,.setUserScripts,.revokePermission:function=alcove_extension_configure_function()
        case .reload:function=alcove_extension_reload_function()
        case .uninstall:function=alcove_extension_uninstall_function()
        }
        guard let function else{answer(.failure(.unavailable));return {}}
        let tokens=EngineServiceReplyTokens.shared
        guard let token=tokens.register({result in
            Task{@MainActor in
                do {
                    let data=try result.get()
                    try EngineExtensionManagementCommand.validateAcknowledgement(data)
                    answer(.success(()))
                }catch{answer(.failure(error as? EngineExtensionCatalogFailure ?? .invalidReply))}
            }
        }) else{answer(.failure(.busy));return {}}
        let cancel:Session.Cancel={tokens.cancel(token)}
        scope.directory.withCString{directory in json.withCString{arguments in
            guard scope.isCurrent(),isCurrent(),runtime.application.engineIsReady,!EngineNativeEvents.isDelivering else{cancel();answer(.failure(.cancelled));return}
            function(directory,arguments,chromiumExtensionManagementReply,UnsafeMutableRawPointer(bitPattern:token))
        }}
        return cancel
    }
}
#endif

#if canImport(ArdiaCore)
import AppKit

/// Registry of manager windows, independent of active tabs and popup ownership.
@MainActor final class ChromiumExtensionManagers {
    private struct Key:Hashable {let window:ObjectIdentifier,profile:UUID}
    @MainActor private final class Entry {
        let key:Key,scope:ChromiumExtensionManagement.Session.Scope
        let lifetime:EngineExtensionManagementLifetime
        var controller:BrowserNativeExtensionManagerWindow?,installer:ChromiumExtensionInstallation?,cancel:(@MainActor()->Void)?
        init(key:Key,original:ChromiumExtensionManagement.Session.Scope,cachedCurrent:@escaping @MainActor()->Bool){
            self.key=key;let lifetime=EngineExtensionManagementLifetime(cachedCurrent:cachedCurrent);self.lifetime=lifetime
            scope=ChromiumExtensionManagement.Session.Scope(profile:original.profile,directory:original.directory,isCurrent:{[weak lifetime] in lifetime?.isCurrent(original.isCurrent)==true})!
        }
    }
    private weak var runtime:ChromiumApplicationRuntime?
    private var entries:[Key:Entry]=[:]
    private var stopped=false
    init(runtime:ChromiumApplicationRuntime){self.runtime=runtime}
    func open(source:NSWindow,profileID:UUID,profileName:String,scope:ChromiumExtensionManagement.Session.Scope,cachedCurrent:@escaping @MainActor()->Bool,
              browse:@escaping @MainActor(EngineExtensionInstallationDestination)->Bool,
              openOptionsPage:@escaping @MainActor(URL)->Bool,
              observe:@escaping @MainActor(@escaping @MainActor()->Void)->(@MainActor()->Void))->Bool {
        guard !stopped,!EngineNativeEvents.isDelivering,let runtime,runtime.application.engineIsReady,scope.isCurrent() else{return false}
        let key=Key(window:ObjectIdentifier(source),profile:profileID)
        if let existing=entries[key] {
            if existing.scope.isCurrent(),existing.controller?.model.isClosed==false{existing.controller?.surface();return true}
            remove(existing)
        }
        guard !stopped,entries.count<8,scope.isCurrent() else{return false}
        let entry=Entry(key:key,original:scope,cachedCurrent:cachedCurrent),transport=ChromiumExtensionManagement(runtime:runtime)
        let installer=ChromiumExtensionInstallation(runtime:runtime);entry.installer=installer
        let available:@MainActor()->Bool = {[weak self,weak entry] in
            guard let self,let entry,!self.stopped,self.entries[entry.key]===entry else{return false}
            return entry.scope.isCurrent()
        }
        let choose:@MainActor(EngineExtensionInstallationCommand.Kind,NSWindow,@escaping BrowserNativeExtensionInstallationActions.Completion)->BrowserNativeExtensionInstallationActions.Cancel = {[weak self,weak entry,weak installer] kind,window,complete in
            guard let self,let entry,let installer,entry.controller?.window === window,available() else{complete(.failure(.unavailable));return {}}
            return installer.chooseLocalPackage(kind:kind,from:window,profileName:profileName,scope:entry.scope,
                cachedCurrent:{[weak self,weak entry] in
                    guard let self,let entry else{return false}
                    return !self.stopped && self.entries[entry.key]===entry && cachedCurrent()
                },observe:observe,complete:complete)
        }
        let actions=BrowserNativeExtensionInstallationActions(isCurrent:available,browse:{destination in
            guard available() else{return false};return browse(destination)
        },loadUnpacked:{window,complete in choose(.unpacked,window,complete)},installCRX:{window,complete in choose(.crx,window,complete)},installOriginalUBlock:{[weak installer,weak entry] window,complete in
            guard let installer,let entry,entry.controller?.window === window,available() else{complete(.failure(.unavailable));return{}}
            return installer.installOriginalUBlock(from:window,profileID:profileID,profileName:profileName,scope:entry.scope,cachedCurrent:cachedCurrent,observe:observe,complete:complete)
        }, originalUBlockProfileDirectory: URL(fileURLWithPath: scope.directory, isDirectory: true),
           reviewStore: { [weak self, weak entry, weak installer] selection, window, complete in
            let listing = selection.listing
            guard let entry, let installer, entry.controller?.window === window, available(),
                  !entry.scope.profile.offTheRecord, EngineExtensionStoreListing.permitsPackage(listing) else {
                complete(.failure(.unavailable)); return {}
            }
            let cached: @MainActor () -> Bool = { [weak self, weak entry] in
                guard let self, let entry, !self.stopped, self.entries[entry.key] === entry,
                      let model = entry.controller?.model, !model.isClosed, model.section == .discover,
                      selection.isVisible(in: model.storeInput, category: model.category) else { return false }
                return cachedCurrent()
            }
            let current: @MainActor () -> Bool = { [weak window, weak entry] in
                guard let window, !EngineNativeEvents.isDelivering, cached(), available(),
                      entry?.controller?.window === window else { return false }
                return cached()
            }
            let target = ChromiumExtensionCatalog.Requests.Target(surface: entry.scope, isPrivate: false,
                profileName: profileName, isCurrent: current, observe: observe)
            return installer.reviewStoreListing(listing, window: window, profileName: profileName,
                target: target, cachedCurrent: cached, isCurrent: current, complete: complete)
        })
        let model=BrowserNativeExtensionManagerModel(profileID:profileID,profileName:profileName,installationActions:actions,
            openOptionsPage:{url in guard available() else{return false};return openOptionsPage(url)},
            makeSession:{changed in transport.makeSession(scope:entry.scope,changed:changed)})
        let controller=BrowserNativeExtensionManagerWindow(model:model,sourceWindow:source,closed:{[weak self,weak entry] in guard let self,let entry else{return};self.remove(entry)})
        entry.controller=controller;entries[key]=entry
        let cancel=observe{[weak self,weak entry] in
            guard let self,let entry,self.entries[entry.key]===entry else{return}
            entry.lifetime.authorityChanged()
            EngineNativeEvents.scheduleAfterDelivery{
                guard self.entries[entry.key]===entry else{return}
                if !entry.scope.isCurrent(){self.remove(entry)}
            }
        }
        guard !stopped,entries[key]===entry,entry.scope.isCurrent() else{cancel();remove(entry);return false}
        entry.cancel=cancel;controller.surface()
        guard entries[key]===entry,entry.scope.isCurrent() else{remove(entry);return false}
        model.refresh();return entries[key]===entry
    }
    private func remove(_ entry:Entry){
        guard entries[entry.key]===entry else{return};entry.lifetime.invalidate();entries.removeValue(forKey:entry.key)
        let cancel=entry.cancel;entry.cancel=nil;cancel?()
        entry.installer?.stop();entry.installer=nil
        let controller=entry.controller;entry.controller=nil;controller?.model.close();controller?.close()
    }
    func retire(window:NSWindow){for entry in Array(entries.values) where entry.key.window==ObjectIdentifier(window){remove(entry)}}
    func stop(){guard !stopped else{return};stopped=true;for entry in Array(entries.values){remove(entry)}}
}
#endif
