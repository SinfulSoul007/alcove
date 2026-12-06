import AppKit
import BrowserCore
import WebKit

/// Original native document authority plus the exact presentation the user saw.
/// A ready Reader may supply its inert renderer; it never grants live-page Play.
@MainActor final class BrowserNativeEaselCaptureTarget {
    let backend: any BrowserPageBackend
    let binding: StoredPageBinding
    let document: UUID
    weak var store: BrowserStore?
    weak var window: NSWindow?
    weak var renderedReader: WKWebView?
    let url: URL, title: String
    let spaceID: UUID?
    let canDispatch: @MainActor () -> Bool
    private let validate: @MainActor () -> Bool
    private var invalidated = false
    private var mountObservation: NSObjectProtocol?
    var isCurrent: Bool { !invalidated && validate() }

    init(backend: any BrowserPageBackend, binding: StoredPageBinding, document: UUID,
         store: BrowserStore, window: NSWindow, renderedReader: WKWebView?, url: URL,
         title: String, spaceID: UUID?, isCurrent: @escaping @MainActor () -> Bool,
         canDispatch: @escaping @MainActor () -> Bool, nativeParent: NSView,
         mountIsCurrent: @escaping @MainActor () -> Bool) {
        self.backend = backend; self.binding = binding; self.document = document
        self.store = store; self.window = window; self.renderedReader = renderedReader
        self.url = url; self.title = title; self.spaceID = spaceID
        validate = isCurrent; self.canDispatch = canDispatch
        mountObservation = NotificationCenter.default.addObserver(forName: NativePageHost.permissionPresentationChanged,
            object: nativeParent, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    // Observe a transient unmount before another mount can put
                    // the same view back. This fence reads no engine state.
                    if !mountIsCurrent() { self?.invalidated = true; return }
                    EngineNativeEvents.scheduleAfterDelivery { [weak self] in
                        guard let self else { return }
                        if !self.validate() { self.invalidated = true }
                    }
                }
            }
    }
    deinit { if let mountObservation { NotificationCenter.default.removeObserver(mountObservation) } }
}

extension AppDelegate {
    func nativeEaselCaptureTarget(in candidate: NSWindow?, allowCommandPalette: Bool = false) -> BrowserNativeEaselCaptureTarget? {
        guard !EngineNativeEvents.isDelivering, let window = candidate,
              let store = browserStore(in: window), store.pageEngine == .chromium,
              let tabID = store.focusedID, let source = store.pageSource,
              let attachment = store.pageSourceAttachmentID, let owner = store.pageSourceOwnerID,
              case let .prepared(binding) = source.pageLocation(tabID: tabID, profileID: store.activeProfileID),
              let generation = source.documentGeneration(for: binding) else { return nil }
        let selection = store.tabSelectionGeneration, profile = store.activeProfileID
        let version = source.presentationVersion
        let reader = nativeReaderSession(in: window)
        let capturesReader = reader != nil
        if let reader, reader.state != .ready { return nil }
        let current: @MainActor () -> Bool = { [weak self, weak window, weak store, weak source, weak reader] in
            guard let self, let window, let store, let source,
                  !EngineNativeEvents.isDelivering, !self.terminalCleanupComplete,
                  self.windows[window] === store, window.isVisible, store.acceptsNewRuntimeWork,
                  store.nativeProfileAuthorityValid, !store.awaitingInitialMetadata, !store.profileInUse,
                  store.canModifyLocalMetadata, store.pageEngine == .chromium,
                  store.focusedID == tabID, store.tabSelectionGeneration == selection,
                  store.primaryPeekView == nil, store.quickPeekView(tabID) == nil,
                  store.activeProfileID == profile, store.profileID(for: tabID) == profile,
                  !store.profileUnavailable(profile), store.pageSource === source,
                  store.pageSourceAttachmentID == attachment, store.pageSourceOwnerID == owner,
                  binding.context.ownerID == owner,
                  binding.context.profileID == profile, binding.context.isPrivate == store.isPrivate,
                  source.pageLocation(tabID: tabID, profileID: profile) == .prepared(binding),
                  source.documentGeneration(for: binding) == generation,
                  (store.windowGroup?.presentation(tabID: tabID, in: store) ?? .owned) == .owned else { return false }
            if capturesReader {
                guard let reader else { return false }
                return self.nativeReaderSessions[ObjectIdentifier(window)] === reader && reader.isCurrent && reader.state == .ready && reader.reader.window === window
            }
            return self.nativeReaderSessions[ObjectIdentifier(window)] == nil
        }
        let available: @MainActor (Bool) -> Bool = { [weak self, weak window, weak store] includePalette in
            guard current(), let self, let window, let store,
                  self.activeBrowserWindow === window, window.attachedSheet == nil,
                  NSApp.keyWindow?.sheetParent == nil, !self.pageOutput.isBusy(in: window),
                  !store.onboardingVisible, store.presentedPanel == nil,
                  includePalette || !store.commandVisible else { return false }
            return true
        }
        guard available(allowCommandPalette), !easelCapture.isBusy(in: window),
              !nativePDFExports.isBusy(in: window),
              let page = source.resolve(tabID: tabID, profileID: profile, ownerID: owner), page.binding == binding,
              let address = page.metadata.committedURL, let url = URL(string: address),
              BrowserPageCaptureURLPolicy.permitsCommitted(url),
              let backend = store.pageBackend(forTabID: tabID),
              let snapshot = backend.navigationSnapshot, snapshot.context == binding.context, !snapshot.state.isLoading,
              let document = backend.outputDocumentID, let view = backend.nativeView,
              view.window === window, let parent = view.superview,
              reader != nil || !view.isHiddenOrHasHiddenAncestor,
              available(allowCommandPalette) else { return nil }
        let rendered = reader?.reader, renderedParent = rendered?.superview
        let nativeBounds = view.bounds, readerBounds = rendered?.bounds
        let backingScale = window.backingScaleFactor
        let mounted: @MainActor () -> Bool = { [weak view, weak parent, weak window, weak rendered, weak renderedParent] in
            guard let view, let parent, let window, view.window === window, view.superview === parent,
                  view.bounds == nativeBounds, window.backingScaleFactor == backingScale else { return false }
            if capturesReader {
                guard let rendered, let renderedParent, rendered.window === window,
                      rendered.superview === renderedParent, rendered.bounds == readerBounds else { return false }
            }
            return true
        }
        let presentation: @MainActor () -> Bool = { [weak view, weak parent, weak window, weak rendered, weak renderedParent] in
            guard current(), mounted(), let view, let parent, let window,
                  view.window === window, view.superview === parent else { return false }
            if capturesReader {
                guard let rendered, let renderedParent, rendered.window === window,
                      rendered.superview === renderedParent, !rendered.isHiddenOrHasHiddenAncestor else { return false }
            } else if view.isHiddenOrHasHiddenAncestor { return false }
            return true
        }
        guard presentation(), source.presentationVersion == version else { return nil }
        return BrowserNativeEaselCaptureTarget(backend: backend, binding: binding, document: document,
            store: store, window: window, renderedReader: rendered, url: url, title: page.metadata.title,
            spaceID: store.session.spaces.first(where: { $0.tabs.contains(where: { $0.id == tabID }) })?.id,
            isCurrent: presentation, canDispatch: { available(false) && presentation() },
            nativeParent: parent, mountIsCurrent: mounted)
    }

    @discardableResult func performNativeEaselCapture(in window: NSWindow?) -> Bool {
        guard let window, let store = browserStore(in: window), store.pageEngine == .chromium else { return false }
        guard let target = nativeEaselCaptureTarget(in: window) else {
            if let reader = nativeReaderSession(in: window), reader.state != .ready {
                store.message = "Wait for Reader to finish before capturing this page."
            }
            return true
        }
        easelCapture.capture(native: target)
        return true
    }
}
