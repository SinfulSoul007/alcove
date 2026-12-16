import Foundation

/// Runtime ownership only; this identity is never persisted with browser data.
public struct PageContext: Equatable, Sendable {
    public let ownerID: UUID
    public let profileID: UUID
    public let pageID: ObjectIdentifier
    public let isPrivate: Bool
    public init(ownerID: UUID, profileID: UUID, pageID: ObjectIdentifier, isPrivate: Bool) {
        self.ownerID = ownerID; self.profileID = profileID
        self.pageID = pageID; self.isPrivate = isPrivate
    }
}

public enum PageNavigationCommand: Sendable {
    case back, forward, reload, stop, reloadOrStop, reloadIgnoringCache
}
public enum PageNavigationOperation: Equatable, Sendable {
    case back, forward, reload, stop, reloadIgnoringCache
}
public struct PageNavigationState: Equatable, Sendable {
    public var canGoBack: Bool
    public var canGoForward: Bool
    public var isLoading: Bool
    public init(canGoBack: Bool, canGoForward: Bool, isLoading: Bool) {
        self.canGoBack = canGoBack; self.canGoForward = canGoForward; self.isLoading = isLoading
    }
}
public struct PageNavigationSnapshot: Equatable, Sendable {
    public let context: PageContext
    public let state: PageNavigationState
    public init(context: PageContext, state: PageNavigationState) {
        self.context = context; self.state = state
    }
}

@MainActor public protocol PageBackendOwner: AnyObject {
    var pageBackendOwnerID: UUID { get }
    func isPageContextAvailable(_ context: PageContext) -> Bool
}
@MainActor public protocol PagePresentationOwner: PageBackendOwner {
    /// Display permission for an already-owned page, without command permission.
    func isPageContextPresentable(_ context: PageContext) -> Bool
}

@MainActor public protocol PageNavigationBackend: AnyObject {
    var navigationSnapshot: PageNavigationSnapshot? { get }
    /// Revalidate the exact context and engine lifetime before performing an operation.
    @discardableResult func performNavigation(_ operation: PageNavigationOperation, expectedContext: PageContext) -> Bool
}

@MainActor public enum PageNavigation {
    @discardableResult public static func perform(_ command: PageNavigationCommand, on backend: any PageNavigationBackend) -> Bool {
        guard let resolved = backend.navigationSnapshot,
              let current = backend.navigationSnapshot, current.context == resolved.context else { return false }
        let operation: PageNavigationOperation
        switch command {
        case .back:
            guard current.state.canGoBack else { return false }; operation = .back
        case .forward:
            guard current.state.canGoForward else { return false }; operation = .forward
        case .reload: operation = .reload
        case .stop: operation = .stop
        case .reloadOrStop: operation = current.state.isLoading ? .stop : .reload
        case .reloadIgnoringCache: operation = .reloadIgnoringCache
        }
        return backend.performNavigation(operation, expectedContext: current.context)
    }
}
