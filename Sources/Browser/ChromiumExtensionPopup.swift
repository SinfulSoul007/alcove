#if canImport(ArdiaCore)
import AppKit
import ArdiaCore
import BrowserCore

/// Owns a newly created ExtensionViewHost tab, never a stored website tab.
@MainActor final class ChromiumExtensionPopup:NSObject,@preconcurrency ArdiaCoreTabDelegate {
    let page:ArdiaCoreTab,profile:ArdiaCoreProfile
    private weak var runtime:ChromiumApplicationRuntime?
    private let extensionID:String,isCurrent:@MainActor()->Bool,closed:@MainActor()->Void
    private var nativeClosed=false,retired=false
    private var presenter:BrowserExtensionPopup?
    init(page:ArdiaCoreTab,profile:ArdiaCoreProfile,runtime:ChromiumApplicationRuntime,extensionID:String,
         isCurrent:@escaping @MainActor()->Bool,closed:@escaping @MainActor()->Void){
        self.page=page;self.profile=profile;self.runtime=runtime;self.extensionID=extensionID;self.isCurrent=isCurrent;self.closed=closed
        super.init()
    }
    func attach()->Bool {
        guard valid,!page.closed,valid,page.profile === profile,valid,page.delegate==nil,valid else{return false}
        page.delegate=self
        return valid && page.delegate === self && valid
    }
    private var valid:Bool {
        guard !retired,!nativeClosed,!EngineNativeEvents.isDelivering,runtime?.application.engineIsReady==true else{return false}
        return isCurrent() && !retired && !nativeClosed && runtime?.application.engineIsReady==true
    }
    func show(anchor:NSView,canPresent:@MainActor()->Bool)->Bool {
        guard valid else{return false}
        let view=page.view
        guard valid else{return false}
        let size=page.preferredSize
        guard valid,let presenter=BrowserExtensionPopup(anchor:anchor,content:view,preferredSize:size,onClose:{[weak self] in self?.closed()}) else{return false}
        self.presenter=presenter
        guard presenter.show(canPresent:canPresent),valid else{presenter.close();return false}
        return true
    }
    func dismiss(){presenter?.close();presenter=nil}
    func retire(){
        guard !retired else{return};retired=true
        EngineNativeEvents.scheduleAfterDelivery{[self] in
            dismiss()
            guard !nativeClosed,let runtime else{return}
            Self.closeNative(page:page,profile:profile,runtime:runtime,delegate:self)
        }
    }
    private static func closeNative(page:ArdiaCoreTab,profile:ArdiaCoreProfile,runtime:ChromiumApplicationRuntime,delegate:ChromiumExtensionPopup?) {
        guard !EngineNativeEvents.isDelivering,runtime.application.engineIsAlive else{return}
        let destroyed=profile.destroyed
        guard runtime.application.engineIsAlive,!EngineNativeEvents.isDelivering,!destroyed,delegate?.nativeClosed != true else{return}
        let closed=page.closed
        guard runtime.application.engineIsAlive,!EngineNativeEvents.isDelivering,!closed,delegate?.nativeClosed != true else{return}
        if let delegate,page.delegate === delegate {
            guard runtime.application.engineIsAlive,!EngineNativeEvents.isDelivering,!delegate.nativeClosed else{return}
            page.delegate=nil
        }
        guard runtime.application.engineIsAlive,!EngineNativeEvents.isDelivering,delegate?.nativeClosed != true else{return}
        page.closeNow()
    }
    func tab(_ tab:ArdiaCoreTab,preferredSizeDidChange size:NSSize){
        guard tab === page else{return}
        EngineNativeEvents.perform {EngineNativeEvents.scheduleAfterDelivery{[weak self] in
            guard let self,self.valid else{return};self.presenter?.resize(size)
        }}
    }
    func tabWillClose(_ tab:ArdiaCoreTab){
        guard tab === page else{return}
        EngineNativeEvents.perform{nativeClosed=true;closed()}
    }
    func tab(_ tab:ArdiaCoreTab,rendererGone status:String,code:Int32){
        guard tab === page else{return}
        EngineNativeEvents.perform{nativeClosed=true;closed()}
    }
    func tabDidCommitDocument(_ tab:ArdiaCoreTab){
        guard tab === page else{return}
        EngineNativeEvents.perform{EngineNativeEvents.scheduleAfterDelivery{[weak self] in
            guard let self,self.valid else{return}
            let url=self.page.url
            guard self.valid else{return}
            if EngineExtensionActionState.popupURL(url,extensionID:self.extensionID)==nil{self.closed()}
        }}
    }
    deinit {
        guard !retired else{return}
        let page=page,profile=profile,runtime=runtime
        Task{@MainActor in EngineNativeEvents.scheduleAfterDelivery{
            guard let runtime else{return};Self.closeNative(page:page,profile:profile,runtime:runtime,delegate:nil)
        }}
    }
}
#endif
