import AppKit
import BrowserCore

enum BrowserPageEngine: Equatable { case webKit, chromium }

@MainActor protocol BrowserPageBackend: PageNavigationBackend {
    var engine: BrowserPageEngine { get }
    var nativeView: NSView? { get }
}

extension BrowserPageBackend {
    @discardableResult func navigate(_ command: PageNavigationCommand) -> Bool {
        PageNavigation.perform(command, on: self)
    }
}

struct BrowserPageMetadata {
    var title: String
    var committedURL: String?
    var favicon: NSImage?
    var progress: Double
}
struct BrowserBoundPage {
    let binding: StoredPageBinding
    let backend: any BrowserPageBackend
    let metadata: BrowserPageMetadata
}
struct BrowserPageFields: OptionSet, Sendable {
    let rawValue: UInt8
    static let title = Self(rawValue: 1 << 0)
    static let address = Self(rawValue: 1 << 1)
    static let favicon = Self(rawValue: 1 << 2)
    static let state = Self(rawValue: 1 << 3)
}
@MainActor protocol BrowserPageSource: AnyObject {
    var engine: BrowserPageEngine { get }
    var isPrivate: Bool { get }
    func hasOwner(_ ownerID: UUID) -> Bool
    func resolve(tabID: UUID, profileID: UUID, ownerID: UUID) -> BrowserBoundPage?
    func isCurrent(_ binding: StoredPageBinding) -> Bool
    func observe(_ callback: @escaping @MainActor (StoredPageBinding,BrowserPageFields) -> Void) -> UUID
    func removeObserver(_ token: UUID)
    func refresh()
}
