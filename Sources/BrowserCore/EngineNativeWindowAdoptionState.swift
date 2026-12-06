import Foundation

/// State shared by the SDK handoff and Foundation lifetime checks.
@MainActor public final class EngineNativeWindowAdoptionState<Page: EnginePageObject> {
    public private(set) var failed = false
    private var bindings: [ObjectIdentifier: StoredPageBinding] = [:]
    public init() {}
    public func canWork(phase: EngineWindowPhase) -> Bool { !failed && phase == .open }
    @discardableResult public func fail(phase: EngineWindowPhase) -> Bool {
        guard phase == .open else { return false }; failed = true; return true
    }
    public func retry() { failed = false }
    public func binding(for page: Page, tabID: UUID, context: PageContext,
                        isCurrent: @MainActor (StoredPageBinding) -> Bool,
                        make: @MainActor () throws -> StoredPageBinding) throws -> StoredPageBinding {
        let identity = ObjectIdentifier(page)
        guard context.pageID == identity else { throw EngineWindowError.wrongScope }
        if let existing = bindings[identity], existing.tabID == tabID, existing.context == context, isCurrent(existing) { return existing }
        let value = try make()
        guard value.tabID == tabID, value.context == context, isCurrent(value) else { throw EngineWindowError.wrongScope }
        bindings[identity] = value; return value
    }
}
