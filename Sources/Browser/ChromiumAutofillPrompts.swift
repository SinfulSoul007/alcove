#if canImport(ArdiaCore)
import AppKit
import ArdiaCore
import BrowserCore

/// Save/update-address and local-card consent only. Chromium renders and owns
/// its autofill suggestion dropdown; this host never copies or fills credentials.
@MainActor final class ChromiumAutofillPrompts {
    typealias Locator = @MainActor () -> EnginePermissionTarget<NSWindow>?
    @MainActor private final class Request {
        let id: Int, prompt: EngineAutofillPrompt?
        weak var tab: ArdiaCoreTab?, owner: ArdiaCoreWindow?, profile: ArdiaCoreProfile?
        var target: EnginePermissionTarget<NSWindow>?
        init(id: Int, prompt: EngineAutofillPrompt?, tab: ArdiaCoreTab, owner: ArdiaCoreWindow) {
            self.id = id; self.prompt = prompt; self.tab = tab; self.owner = owner
        }
    }
    private weak var runtime: ChromiumApplicationRuntime?
    private let locate: @MainActor (ArdiaCoreTab) -> Locator?
    private lazy var prompts = EngineAutofillPrompts<NSWindow>(
        isReady: { [weak self] in self?.runtime?.application.engineIsReady == true },
        isAlive: { [weak self] in self?.runtime?.application.engineIsAlive == true },
        schedule: EngineNativeEvents.scheduleAfterDelivery, present: BrowserAutofillPrompt.present)
    init(runtime: ChromiumApplicationRuntime, locate: @escaping @MainActor (ArdiaCoreTab) -> Locator?) {
        self.runtime = runtime; self.locate = locate
    }
    func receive(_ payload: [String: Any], tab: ArdiaCoreTab, window: ArdiaCoreWindow) {
        guard let id = EngineAutofillPrompt.requestID(in: payload) else { return }
        if EngineAutofillPrompt.isClosed(payload) {
            prompts.receive(payload, locate: { nil }, resolve: { _ in }); return
        }
        // The locator factory captures the original cached page/document ticket
        // on delivery. All actual SDK reads happen in its deferred invocation.
        let locator = locate(tab)
        let request = Request(id: id, prompt: EngineAutofillPrompt(payload), tab: tab, owner: window)
        prompts.receive(payload, locate: { [weak self, request] in
            guard let self, !EngineNativeEvents.isDelivering, let prompt = request.prompt,
                  let target = locator?(), !target.isPrivate, let tab = request.tab, let owner = request.owner,
                  owner.window === target.surface, let profile = tab.profile, !profile.destroyed, !profile.offTheRecord,
                  target.isCurrent() else { return nil }
            request.profile = profile
            let profileName = target.profileName ?? profile.name
            let current: @MainActor () -> Bool = { [weak self, weak request] in
                guard let self, let request, !EngineNativeEvents.isDelivering,
                      self.runtime?.application.engineIsReady == true,
                      let tab = request.tab, let owner = request.owner, let profile = request.profile,
                      !tab.closed, !profile.destroyed, !profile.offTheRecord, tab.profile === profile,
                      owner.window === target.surface, owner.tabs(for: profile).contains(where: { $0 === tab }),
                      tab.committedOrigin == prompt.origin,
                      let live = tab.autofillPrompt, EngineAutofillPrompt(live) == prompt else { return false }
                // End after every native getter on the original cached document,
                // model, lease and mounted window identity, never focused state.
                return target.isCurrent() && self.runtime?.application.engineIsReady == true
            }
            guard current() else { return nil }
            let wrapped = EnginePermissionTarget(surface: target.surface, isPrivate: false, profileName: profileName,
                isCurrent: current, canPresent: target.canPresent, observe: target.observe)
            request.target = wrapped
            return wrapped
        }, resolve: { [weak self] choice in
            guard let self, !EngineNativeEvents.isDelivering,
                  self.runtime?.application.engineIsAlive == true, let tab = request.tab,
                  let owner = request.owner, !tab.closed, let profile = tab.profile, !profile.destroyed,
                  owner.tabs(for: profile).contains(where: { $0 === tab }),
                  let live = tab.autofillPrompt, EngineAutofillPrompt.requestID(in: live) == request.id else { return }
            var action = choice
            if action != .dismiss, request.target?.isCurrent() != true { action = .dismiss }
            guard self.runtime?.application.engineIsAlive == true else { return }
            // The engine atomically compares this exact id against its pending
            // prompt. Replacement, close, navigation or tab move cannot save a
            // different request, including a same-origin replacement.
            tab.resolveAutofillPrompt(request.id, action: action.rawValue)
        })
    }
    func stop() { prompts.stop() }
}
#endif
