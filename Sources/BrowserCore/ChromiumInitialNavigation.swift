import Foundation

/// Host restoration tracks who created a page, independently of Chromium's
/// NavigationEntry.IsInitialEntry bit. openTab("") can commit about:blank.
@MainActor public final class ChromiumInitialNavigation {
    public enum Origin { case hostPlaceholder, existingPage }
    public struct Metadata {
        public let title: String
        public let committedURL: String?
    }
    private var needsInitialNavigation: Bool
    private var awaitingDestination: Bool
    public init(origin: Origin) {
        needsInitialNavigation = origin == .hostPlaceholder
        awaitingDestination = origin == .hostPlaceholder
    }
    /// False guarantees that issue was not called. An explicit load returns
    /// true once issued, even if its callback revokes the caller's authority.
    /// Repeated initial requests also succeed without replaying navigation.
    public func load(onlyIfInitial: Bool, validating: () -> Bool, issue: () -> Void) -> Bool {
        guard validating() else { return false }
        if onlyIfInitial && !needsInitialNavigation { return true }
        // The SDK can synchronously reenter the host during issue.
        needsInitialNavigation = false
        issue()
        return true
    }
    public func metadata(title: String, committedInitial: Bool, navigationEntries: [[String: Any]]) -> Metadata {
        let committedURL = committedInitial ? nil :
            navigationEntries.first { ($0["committed"] as? Bool) == true }?["url"] as? String
        if awaitingDestination {
            guard let committedURL, committedURL != "about:blank" else {
                return Metadata(title: "", committedURL: nil)
            }
            if !needsInitialNavigation { awaitingDestination = false }
        }
        return Metadata(title: title, committedURL: committedURL)
    }
}
