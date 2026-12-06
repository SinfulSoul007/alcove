#if canImport(ArdiaCore)
import Foundation
import ArdiaCore
import BrowserCore

// BrowserCore is Alcove's own protocol module. ArdiaCore has no dependency on
// it; this conformance supplies the pinned engine's actual immutable scope.
#if compiler(>=6.0)
extension ArdiaCoreProfile: @retroactive EngineProfileObject {}
#else
extension ArdiaCoreProfile: EngineProfileObject {}
#endif
extension ArdiaCoreProfile {
    @MainActor public var engineProfileState: EngineProfileState {
        EngineProfileState(storageURL: URL(fileURLWithPath: path, isDirectory: true),
                           isPrivate: offTheRecord, isDestroyed: destroyed)
    }
}

/// Created after engineDidStart. The coordinator keeps one provider/pool per
/// engine lifetime and shuts the pool down from the real shutdown callback.
@MainActor final class ChromiumProfileProvider: EngineProfileProvider {
    typealias Profile = ArdiaCoreProfile
    private weak var engine: ArdiaCoreEngine?
    private weak var authority: (any EngineProfileAuthority)?
    private let directories: EngineProfileDirectories
    private init(engine: ArdiaCoreEngine, authority: any EngineProfileAuthority, directories: EngineProfileDirectories) {
        self.engine = engine; self.authority = authority; self.directories = directories
    }
    static func makePool(engine: ArdiaCoreEngine, authority: any EngineProfileAuthority, root: URL) throws -> EngineProfilePool<ChromiumProfileProvider> {
        let directories = try EngineProfileDirectories(root: root)
        let provider = ChromiumProfileProvider(engine: engine, authority: authority, directories: directories)
        return try EngineProfilePool(provider: provider, authority: authority, root: directories.root)
    }
    var isAvailable: Bool {
        guard let engine else { return false }
        return authority?.engineIsReady == true && ArdiaCoreEngine.shared === engine
    }
    var isPresentationAvailable: Bool {
        guard authority?.engineIsAlive == true, let engine else { return false }
        return ArdiaCoreEngine.shared === engine
    }
    func loadRegular(directory: String, completion: @escaping @MainActor (Result<ArdiaCoreProfile, Error>) -> Void) {
        guard isAvailable, let engine else { completion(.failure(EngineProfileError.unavailable)); return }
        guard let storageID = EngineProfileDirectories.storageID(for: directory) else {
            completion(.failure(EngineProfileError.invalidStorage)); return
        }
        let key = EngineProfileKey(storageID: storageID, isPrivate: false)
        guard authority?.isStorageAvailable(key) == true else { completion(.failure(EngineProfileError.unregistered)); return }
        let directories = directories
        engine.loadProfile(directory) { [self] profile in
            // The pinned ProfileManager callback runs on Chromium's UI thread.
            MainActor.assumeIsolated {
                guard isPresentationAvailable else { completion(.failure(EngineProfileError.unavailable)); return }
                if let profile, directories.matches(profile.engineProfileState, for: key) { completion(.success(profile)) }
                else if profile != nil { completion(.failure(EngineProfileError.wrongScope)) }
                else { completion(.failure(EngineProfileError.unavailable)) }
            }
        }
    }
    func loadPrivate(parent: ArdiaCoreProfile, completion: @escaping @MainActor (Result<ArdiaCoreProfile, Error>) -> Void) {
        guard isAvailable, let engine, !parent.destroyed, !parent.offTheRecord else {
            completion(.failure(EngineProfileError.unavailable)); return
        }
        let state = parent.engineProfileState
        guard let storageID = EngineProfileDirectories.storageID(for: state.storageURL.lastPathComponent) else {
            completion(.failure(EngineProfileError.wrongScope)); return
        }
        let regularKey = EngineProfileKey(storageID: storageID, isPrivate: false)
        let privateKey = EngineProfileKey(storageID: storageID, isPrivate: true)
        guard directories.matches(state, for: regularKey), authority?.isStorageAvailable(regularKey) == true,
              authority?.isStorageAvailable(privateKey) == true else {
            completion(.failure(EngineProfileError.wrongScope)); return
        }
        let directories = directories
        engine.offTheRecordProfile(for: parent) { [self] profile, error in
            MainActor.assumeIsolated {
                guard isPresentationAvailable else { completion(.failure(EngineProfileError.unavailable)); return }
                if let profile, error == nil, directories.matches(profile.engineProfileState, for: privateKey) { completion(.success(profile)) }
                else if profile != nil { completion(.failure(EngineProfileError.wrongScope)) }
                else { completion(.failure(EngineProfileError.unavailable)) }
            }
        }
    }
    func releasePrivate(_ profile: ArdiaCoreProfile) {
        guard isAvailable, let engine, profile.offTheRecord, !profile.destroyed else { return }
        let state = profile.engineProfileState
        guard let storageID = EngineProfileDirectories.storageID(for: state.storageURL.lastPathComponent),
              directories.matches(state, for: EngineProfileKey(storageID: storageID, isPrivate: true)) else { return }
        engine.release(profile)
    }
}
#endif
