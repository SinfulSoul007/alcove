import AppKit
import BrowserCore

/// The original stored wrapper retains its binding checks across Find field
/// focus. Never resolve a different page while applying an asynchronous reply.
@MainActor final class BrowserNativeFindTarget {
    let backend: any BrowserPageBackend
    let tabID: UUID
    let selection: UUID
    let context: PageContext
    let document: UUID
    var started = false
    init(backend: any BrowserPageBackend, tabID: UUID, selection: UUID, context: PageContext, document: UUID) {
        self.backend = backend; self.tabID = tabID; self.selection = selection
        self.context = context; self.document = document
    }
    func matches(_ store: BrowserStore) -> Bool {
        func model() -> Bool {
            store.findVisible && store.pageEngine == .chromium && store.acceptsNewRuntimeWork &&
                store.nativeProfileAuthorityValid && store.focusedID == tabID &&
                store.tabSelectionGeneration == selection && !store.profileUnavailable(context.profileID)
        }
        guard model(), backend.navigationSnapshot?.context == context,
              backend.findDocumentID == document else { return false }
        return model()
    }
    func stop() { _ = backend.stopFinding(expectedDocument: document, expectedContext: context) }
}

extension BrowserStore {
    func stopNativePageFind() {
        nativeFindRequest = UUID()
        let original = nativeFindTarget; nativeFindTarget = nil
        findResult = ""
        if EngineNativeEvents.isDelivering {
            EngineNativeEvents.scheduleAfterDelivery { [weak self] in
                guard let self, let original else { return }
                if let newer = self.nativeFindTarget, newer.context == original.context,
                   newer.document == original.document { return }
                original.stop()
            }
        } else { original?.stop() }
    }
    func reconcileNativePageFind() {
        if EngineNativeEvents.isDelivering {
            EngineNativeEvents.scheduleAfterDelivery { [weak self] in self?.reconcileNativePageFind() }
            return
        }
        guard let target = nativeFindTarget, !target.matches(self), nativeFindTarget === target else { return }
        stopNativePageFind()
    }
    func findNativePage(backwards: Bool = false) {
        if EngineNativeEvents.isDelivering {
            let query = findText, selection = tabSelectionGeneration, tabID = focusedID, request = nativeFindRequest
            EngineNativeEvents.scheduleAfterDelivery { [weak self] in
                guard let self, self.findVisible, self.findText == query, self.tabSelectionGeneration == selection,
                      self.focusedID == tabID, self.nativeFindRequest == request else { return }
                self.findNativePage(backwards: backwards)
            }
            return
        }
        guard findVisible, !findText.isEmpty else { stopNativePageFind(); return }
        reconcileNativePageFind()
        if nativeFindTarget == nil {
            let selection = tabSelectionGeneration
            guard let tabID = focusedID, let backend = primaryPageBackend,
                  let context = backend.navigationSnapshot?.context,
                  let document = backend.findDocumentID else { findResult = ""; return }
            let target = BrowserNativeFindTarget(backend: backend, tabID: tabID, selection: selection,
                                                 context: context, document: document)
            guard target.matches(self) else { findResult = ""; return }
            nativeFindTarget = target
        }
        guard let target = nativeFindTarget, target.matches(self) else { stopNativePageFind(); return }
        // A reopened bar starts a new native session even for identical text.
        // Reset before issuing; any queued old dismissal cannot stop this one.
        if !target.started {
            guard target.backend.stopFinding(expectedDocument: target.document, expectedContext: target.context),
                  target.matches(self), nativeFindTarget === target else { stopNativePageFind(); return }
            target.started = true
        }
        let request = UUID(), query = findText
        nativeFindRequest = request; findResult = ""
        let issued = target.backend.find(query, backwards: backwards, expectedDocument: target.document,
                                         expectedContext: target.context) { [weak self, weak target] count, active, final in
            guard let self, let target, self.nativeFindTarget === target, self.nativeFindRequest == request,
                  self.findVisible, self.findText == query, target.matches(self),
                  self.nativeFindTarget === target, self.nativeFindRequest == request,
                  self.findVisible, self.findText == query,
                  let label = PageFindSession.label(count: count, active: active, final: final) else { return }
            self.findResult = label
        }
        if !issued, nativeFindTarget === target, nativeFindRequest == request { stopNativePageFind() }
    }
}
