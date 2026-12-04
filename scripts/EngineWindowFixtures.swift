import Foundation
import BrowserCore

@MainActor final class WindowProfile: EngineProfileObject {
    private var state: EngineProfileState
    private(set) var engineProfileReadCount = 0
    var engineProfileState: EngineProfileState {
        get { engineProfileReadCount += 1; return state }
        set { state = newValue }
    }
    init(_ url: URL, privateMode: Bool = false) {
        state = EngineProfileState(storageURL: url, isPrivate: privateMode, isDestroyed: false)
    }
}
@MainActor final class WindowAuthority: EngineProfileAuthority {
    var engineIsReady = true
    var allowed: Set<EngineProfileKey> = []
    func isStorageAvailable(_ key: EngineProfileKey) -> Bool { allowed.contains(key) }
}
@MainActor final class WindowProfiles: EngineProfileProvider {
    typealias Profile = WindowProfile
    var available = true
    weak var authority: (any EngineProfileAuthority)?
    var isAvailable: Bool { available && (authority?.engineIsReady ?? true) }
    var isPresentationAvailable: Bool { available && (authority?.engineIsAlive ?? true) }
    let root: URL
    var regular: [String: WindowProfile] = [:]
    var privates: [String: WindowProfile] = [:]
    var delayedPrivate = false
    var pendingPrivate: [(WindowProfile, @MainActor (Result<WindowProfile, Error>) -> Void)] = []
    var delayed = false
    var pending: [(String, @MainActor (Result<WindowProfile, Error>) -> Void)] = []
    var released: [ObjectIdentifier] = []
    var preservesPrivateProfile = false
    var onRelease: (@MainActor () -> Void)?
    init(_ root: URL) { self.root = root }
    func loadRegular(directory: String, completion: @escaping @MainActor (Result<WindowProfile, Error>) -> Void) {
        if delayed { pending.append((directory,completion)); return }
        let value = regular[directory] ?? WindowProfile(root.appendingPathComponent(directory, isDirectory: true))
        regular[directory] = value; completion(.success(value))
    }
    func loadPrivate(parent: WindowProfile, completion: @escaping @MainActor (Result<WindowProfile, Error>) -> Void) {
        if delayedPrivate { pendingPrivate.append((parent, completion)); return }
        let path = parent.engineProfileState.storageURL
        let old = privates[path.path]
        let value = old?.engineProfileState.isDestroyed == false ? old! : WindowProfile(path, privateMode: true)
        privates[path.path] = value; completion(.success(value))
    }
    func releasePrivate(_ profile: WindowProfile) {
        onRelease?(); released.append(ObjectIdentifier(profile))
        if !preservesPrivateProfile { profile.engineProfileState.isDestroyed = true }
    }
}
@MainActor final class WindowPage: EnginePageObject {
    typealias Profile = WindowProfile
    weak var enginePageProfile: WindowProfile?
    private var closed = false
    private(set) var enginePageReadCount = 0
    var enginePageIsClosed: Bool {
        get { enginePageReadCount += 1; return closed }
        set { closed = newValue }
    }
    init(_ profile: WindowProfile) { enginePageProfile = profile }
}
@MainActor private enum WindowFixtureNotifications { static var depth = 0 }
@MainActor final class WindowSurface: EngineWindowSurface {
    typealias Profile = WindowProfile
    typealias Page = WindowPage
    var isAvailable = true
    var isClosed = false
    var eventHandler: (@MainActor (EngineWindowEvent<WindowPage>) -> Void)?
    var nativePages: [WindowPage] = []
    var onPagesRead: (@MainActor () -> Void)?
    var activeProfile: WindowProfile?
    var lastActivated: WindowPage?
    var reusedBlank: WindowPage?
    var defersNativeActivation = false
    var deferredNativeActivations: [WindowPage] = []
    var closeRequests = 0
    var cancelsCloseSynchronously = false
    var tabCloseRequests: [ObjectIdentifier] = []
    func pages(for profile: WindowProfile) -> [WindowPage] { onPagesRead?(); return nativePages.filter { $0.enginePageProfile === profile } }
    func createBlank(profile: WindowProfile, foreground: Bool) -> WindowPage? {
        if let reusedBlank { return reusedBlank }
        let firstInProfile = pages(for: profile).isEmpty
        if activeProfile == nil { activeProfile = profile }
        let page = WindowPage(profile); nativePages.append(page)
        emit(.inserted(page, opener: nil))
        // A Browser's first background tab becomes that Browser's active tab,
        // even while a different profile is active in the physical window.
        if foreground || firstInProfile { emit(.activated(page)) }
        return page
    }
    func activate(_ page: WindowPage) {
        if defersNativeActivation && WindowFixtureNotifications.depth > 0 { deferredNativeActivations.append(page); return }
        activeProfile = page.enginePageProfile; lastActivated = page; emit(.activated(page))
    }
    private func emit(_ event: EngineWindowEvent<WindowPage>) {
        WindowFixtureNotifications.depth += 1; defer { WindowFixtureNotifications.depth -= 1 }; eventHandler?(event)
    }
    func flushNativeActivations() {
        let requests = deferredNativeActivations; deferredNativeActivations.removeAll()
        for page in requests { activate(page) }
    }
    func close(_ page: WindowPage) { tabCloseRequests.append(ObjectIdentifier(page)) }
    func requestClose() {
        closeRequests += 1; eventHandler?(.closeRequested)
        if cancelsCloseSynchronously { eventHandler?(.closeCancelled) }
    }
    func remove(_ page: WindowPage) {
        nativePages.removeAll { $0 === page }; eventHandler?(.removed(page))
    }
    func confirmClose() {
        isClosed = true; nativePages.removeAll(); eventHandler?(.closed)
    }
}
