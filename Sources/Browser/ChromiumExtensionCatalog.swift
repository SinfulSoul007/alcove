#if canImport(ArdiaCore)
import Foundation
import ArdiaCore
import ArdiaEngineServices
import BrowserCore

/// C contexts are opaque integer tokens, never retained-object addresses.
/// Copy while the native buffer is valid; the registered handler hops to MainActor.
private func chromiumExtensionCatalogReply(_ context:UnsafeMutableRawPointer?,_ json:UnsafePointer<CChar>?) {
    guard let context else {return}
    EngineServiceReplyTokens.shared.receive(UInt(bitPattern:context),bytes:json)
}

@MainActor final class ChromiumExtensionCatalog {
    typealias Requests=EngineExtensionCatalogRequests<ArdiaCoreProfile>
    typealias Locator=@MainActor()->Requests.Target?
    typealias Cancel=Requests.Cancel
    private weak var runtime:ChromiumApplicationRuntime?
    private let locate:@MainActor(ArdiaCoreTab)->Locator?
    private var client:Requests?
    private var stopped=false
    init(runtime:ChromiumApplicationRuntime,locate:@escaping @MainActor(ArdiaCoreTab)->Locator?) {
        self.runtime=runtime;self.locate=locate
    }
    @discardableResult func load(for page:ArdiaCoreTab,complete:@escaping Requests.Completion) -> Cancel {
        guard !stopped else {EngineNativeEvents.scheduleAfterDelivery{complete(.failure(.unavailable))};return {}}
        // Only cached page identities are captured here. Actual profile/window
        // queries occur in this locator after the native delivery stack unwinds.
        let locator=locate(page)
        return requests().load(locate:{locator?()},complete:complete)
    }
    @discardableResult func load(target:Requests.Target,isCurrent:@escaping @MainActor()->Bool,complete:@escaping Requests.Completion)->Cancel {
        guard !stopped else {EngineNativeEvents.scheduleAfterDelivery{complete(.failure(.unavailable))};return {}}
        return requests().load(target:target,isCurrent:isCurrent,complete:complete)
    }
    private func requests()->Requests {
        if client == nil {
            client=Requests(isReady:{[weak runtime] in runtime?.application.engineIsReady == true},
                schedule:EngineNativeEvents.scheduleAfterDelivery,startTimeout:{expired in
                    let task=Task{@MainActor in
                        do {try await Task.sleep(for:.seconds(15));expired()} catch {}
                    }
                    return{task.cancel()}
                },invoke:{[weak self] scope,answer in
                    guard let self else {answer(.failure(.unavailable));return {}}
                    return self.invoke(scope,answer:answer)
                })
        }
        return client!
    }
    private func invoke(_ scope:EngineExtensionCatalogScope<ArdiaCoreProfile>,answer:@escaping @MainActor(EngineExtensionCatalogReply)->Void) -> Cancel {
        guard !EngineNativeEvents.isDelivering,let runtime,runtime.application.engineIsReady,
              !scope.profile.destroyed,!scope.profile.offTheRecord,scope.profile.path == scope.directory,
              let function=alcove_extension_catalog_function() else {answer(.failure(.unavailable));return {}}
        let tokens=EngineServiceReplyTokens.shared
        guard let token=tokens.register({result in
            Task{@MainActor in
                switch result {case .success(let data):answer(.data(data));case .failure(let error):answer(.failure(error))}
            }
        }) else {answer(.failure(.busy));return {}}
        let cancel:Cancel={tokens.cancel(token)}
        scope.directory.withCString{directory in
            "{}".withCString{arguments in
                // All native getters and argument preparation are above. The
                // per-query capability ends with cached host identity/readiness
                // checks and also notices reentrant caller cancellation/stop.
                guard scope.isCurrent(),runtime.application.engineIsReady,!EngineNativeEvents.isDelivering else {
                    cancel();answer(.failure(.cancelled));return
                }
                function(directory,arguments,chromiumExtensionCatalogReply,UnsafeMutableRawPointer(bitPattern:token))
            }
        }
        return cancel
    }
    func stop(){guard !stopped else {return};stopped=true;client?.stop()}
}
#endif
