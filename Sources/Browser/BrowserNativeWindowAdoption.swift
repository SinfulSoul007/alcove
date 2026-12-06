import AppKit
import BrowserCore

/// SDK-independent handoff to Alcove's real owner/writer/window controller.
/// The Chromium adapter supplies the exact already-created native window.
@MainActor struct BrowserNativeWindowAdoptionRequest {
    let window: NSWindow
    let key: EngineProfileKey
    let compact: Bool
    let isCurrent: @MainActor () -> Bool
    let prepare: @MainActor (BrowserStore, EngineWindowBinding) throws -> Void
}

@MainActor final class BrowserNativeWindowAdoption {
    private weak var host: AppDelegate?
    init(host: AppDelegate) { self.host = host }
    // Inert RED interface. The qualified fixture proves the missing controller
    // behavior before this body is implemented; it makes no adoption claim.
    func adopt(_ request: BrowserNativeWindowAdoptionRequest) throws -> NSWindow {
        throw BrowserPrimaryWindowError.unavailable
    }
}

extension BrowserStore {
    @discardableResult func importNativeWindowPage(_ value: BrowserCore.Tab, profileID: UUID,
        source: any BrowserPageSource, ownerID: UUID, selected: Bool,
        bind: @MainActor (UUID) throws -> StoredPageBinding) throws -> StoredPageBinding {
        throw BrowserPrimaryWindowError.unavailable
    }
}
