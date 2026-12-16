import Foundation
import Darwin

public enum EngineTransientProfileError: Error { case unsafeDirectory, exhausted, unowned, changedDirectory }

/// Reserves only fresh private-parent directories. It never adopts an existing
/// account directory, repairs its permissions or recursively erases its data.
@MainActor public final class EngineTransientProfileDirectories {
    private struct Identity: Equatable {
        let device: dev_t, inode: ino_t
        init(_ value: stat) { device = value.st_dev; inode = value.st_ino }
    }
    private let directories: EngineProfileDirectories
    private var descriptor: Int32?
    private var rootIdentity: Identity?
    private var claims: [UUID: Identity] = [:]
    public init(root: URL) throws {
        directories = try EngineProfileDirectories(root: root)
        guard root.lastPathComponent == "Chromium", root.deletingLastPathComponent().path != "/",
              !root.path.utf8.contains(0) else { throw EngineTransientProfileError.unsafeDirectory }
    }
    deinit { if let descriptor { close(descriptor) } }
    public func contains(_ id: UUID) -> Bool { claims[id] != nil }
    public func privateDownloadsNamespace(_ id:UUID,validating:@escaping @MainActor()->Bool)->EnginePrivateDownloadsNamespace? {
        guard !EngineNativeEvents.isDelivering,validating(),(try? validate(id)) != nil,
              let directory=try? directories.url(for:EngineProfileKey(storageID:id,isPrivate:false)).path else{return nil}
        let current:@MainActor()->Bool = {[weak self] in
            guard let self,validating(),(try? self.validate(id)) != nil else{return false}
            return validating()
        }
        guard current() else{return nil}
        return EnginePrivateDownloadsNamespace(storageID:id,directory:directory,ownerCurrent:validating,validate:current)
    }
    public func privateExtensionsNamespace(_ id: UUID, validating: @escaping @MainActor () -> Bool) -> EnginePrivateExtensionsNamespace? {
        guard !EngineNativeEvents.isDelivering, contains(id),
              let directory = try? directories.url(for: EngineProfileKey(storageID: id, isPrivate: false)).path else { return nil }
        let namespace = EnginePrivateExtensionsNamespace(storageID: id, directory: directory, ownerCurrent: { [weak self] in
            self?.contains(id) == true && validating()
        }, validateDirectory: { [weak self] in
            guard let self else { return false }
            return (try? self.validate(id)) != nil
        })
        return namespace.isCurrent() ? namespace : nil
    }
    public func claim(excluding: Set<UUID>, makeID: () -> UUID = UUID.init) throws -> UUID {
        let descriptor = try currentRoot()
        for _ in 0..<64 {
            let id = makeID()
            guard !excluding.contains(id), claims[id] == nil,
                  let name = try? directories.directory(for: EngineProfileKey(storageID: id, isPrivate: false)) else { continue }
            errno = 0
            guard name.withCString({ mkdirat(descriptor, $0, 0o700) }) == 0 else {
                if errno == EEXIST { continue }
                throw EngineTransientProfileError.unsafeDirectory
            }
            let node = try readChild(name, descriptor: descriptor)
            claims[id] = Identity(node)
            do { try validate(id); return id }
            catch { claims.removeValue(forKey: id); throw error }
        }
        throw EngineTransientProfileError.exhausted
    }
    public func validate(_ id: UUID) throws {
        guard let identity = claims[id] else { throw EngineTransientProfileError.unowned }
        let descriptor = try currentRoot()
        let key = EngineProfileKey(storageID: id, isPrivate: false), name = try directories.directory(for: key)
        guard Identity(try readChild(name, descriptor: descriptor)) == identity else { throw EngineTransientProfileError.changedDirectory }
        try EngineDataDirectory.requirePrivateDirectory(try directories.url(for: key))
        try validateRoot(descriptor)
        guard Identity(try readChild(name, descriptor: descriptor)) == identity else { throw EngineTransientProfileError.changedDirectory }
    }
    private func readChild(_ name: String, descriptor: Int32) throws -> stat {
        var node = stat()
        guard name.withCString({ fstatat(descriptor, $0, &node, AT_SYMLINK_NOFOLLOW) }) == 0,
              node.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR), node.st_uid == geteuid(),
              node.st_mode & 0o777 == 0o700 else { throw EngineTransientProfileError.changedDirectory }
        return node
    }
    private func currentRoot() throws -> Int32 {
        if let descriptor { try validateRoot(descriptor); return descriptor }
        _ = try EngineDataDirectory.prepare(directories.root)
        let opened = open(directories.root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard opened >= 0 else { throw EngineTransientProfileError.unsafeDirectory }
        var node = stat()
        guard fstat(opened, &node) == 0 else { close(opened); throw EngineTransientProfileError.unsafeDirectory }
        descriptor = opened; rootIdentity = Identity(node)
        do { try validateRoot(opened); return opened }
        catch { descriptor = nil; rootIdentity = nil; close(opened); throw error }
    }
    private func validateRoot(_ descriptor: Int32) throws {
        guard let identity = rootIdentity, directories.root.resolvingSymlinksInPath().path == directories.root.path else {
            throw EngineTransientProfileError.changedDirectory
        }
        var opened = stat(), named = stat()
        guard fstat(descriptor, &opened) == 0, lstat(directories.root.path, &named) == 0,
              Identity(opened) == identity, Identity(named) == identity,
              named.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR) else { throw EngineTransientProfileError.changedDirectory }
        try EngineDataDirectory.requirePrivateDirectory(directories.root)
        guard lstat(directories.root.path, &named) == 0, Identity(named) == identity else {
            throw EngineTransientProfileError.changedDirectory
        }
    }
}
