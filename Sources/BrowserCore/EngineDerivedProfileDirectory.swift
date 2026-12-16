import Foundation
import Darwin

/// Holds an exclusive descriptor lock on the claimed root while its engine is
/// running. A path check at handoff cannot constrain unrelated same-user tools
/// after a path-based engine startup.
public final class EngineDerivedProfileLease {
    private let root: URL
    private let directory: EngineDirectoryDescriptor
    private let identity: EngineDerivedIdentity
    private let markerFile: EngineDirectoryDescriptor

    fileprivate init(root: URL, directory: EngineDirectoryDescriptor,
                     identity: EngineDerivedIdentity, markerFile: EngineDirectoryDescriptor) {
        self.root = root; self.directory = directory; self.identity = identity; self.markerFile = markerFile
    }

    public func verifyCurrentPath() throws {
        try EngineDerivedProfileDirectory.verifyPath(root, matches: directory)
        try EngineDerivedProfileDirectory.verifyMarker(in: directory, expected: identity.markerBytes,
                                                       matches: markerFile)
    }
}

private final class EngineDirectoryDescriptor {
    let fd: Int32
    init(_ fd: Int32) { self.fd = fd }
    deinit { close(fd) }
}

public enum EngineDerivedProfileDirectory {
    static let markerName = ".alcove-engine-identity"
    private static let pendingName = ".alcove-engine-identity.pending"
    private static let directoryFlags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
    private static let markerFlags = O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK

    public static func claim(_ proposed: URL, identity: EngineDerivedIdentity) throws -> EngineDerivedProfileLease {
        let root = try EngineProfileDirectories(root: proposed).root
        let namespace = root.deletingLastPathComponent(), product = namespace.deletingLastPathComponent()
        let support = product.deletingLastPathComponent()
        guard root.lastPathComponent == "Chromium",
              namespace.lastPathComponent == EngineDerivedIdentity.namespaceDirectory,
              product.lastPathComponent == EngineDerivedIdentity.productDirectory,
              support.path != "/", !root.path.utf8.contains(0) else { throw EngineDerivedIdentityError.unsafeProfileRoot }

        let supportDirectory = try applicationSupportDirectory(support)
        let productDirectory = try privateChild(product.lastPathComponent, of: supportDirectory)
        let namespaceDirectory = try privateChild(namespace.lastPathComponent, of: productDirectory)
        let rootDirectory = try privateChild(root.lastPathComponent, of: namespaceDirectory)
        if flock(rootDirectory.fd, LOCK_EX | LOCK_NB) != 0 {
            throw errno == EWOULDBLOCK ? EngineDerivedIdentityError.profileRootBusy : EngineDerivedIdentityError.unsafeProfileRoot
        }

        try verifyPath(root, matches: rootDirectory)
        let marker: EngineDirectoryDescriptor
        if let existing = try markerFile(markerName, in: rootDirectory) {
            marker = existing
        } else {
            marker = try publishMarker(in: rootDirectory, expected: identity.markerBytes)
        }
        let lease = EngineDerivedProfileLease(root: root, directory: rootDirectory, identity: identity, markerFile: marker)
        try lease.verifyCurrentPath()
        return lease
    }

    private static func applicationSupportDirectory(_ support: URL) throws -> EngineDirectoryDescriptor {
        let library = support.deletingLastPathComponent()
        guard support.lastPathComponent == "Application Support", library.lastPathComponent == "Library" else {
            return try openAbsoluteDirectory(support)
        }
        // FileManager can return the expected URL before this folder exists.
        // Only a browser with a verified identity reaches this claim. Keep
        // existing shared support directories and their permissions unchanged.
        let parent = try openAbsoluteDirectory(library)
        let name = support.lastPathComponent
        let fd = openat(parent.fd, name, directoryFlags)
        if fd >= 0 { return EngineDirectoryDescriptor(fd) }
        var metadata = stat()
        guard errno == ENOENT, fstat(parent.fd, &metadata) == 0, metadata.st_uid == geteuid() else {
            throw EngineDerivedIdentityError.unsafeProfileRoot
        }
        return try privateChild(name, of: parent)
    }

    private static func openAbsoluteDirectory(_ path: URL) throws -> EngineDirectoryDescriptor {
        var currentFD = open("/", directoryFlags)
        guard currentFD >= 0 else { throw EngineDerivedIdentityError.unsafeProfileRoot }
        defer { if currentFD >= 0 { close(currentFD) } }
        for component in path.pathComponents.dropFirst() {
            let childFD = openat(currentFD, component, directoryFlags)
            guard childFD >= 0 else { throw EngineDerivedIdentityError.unsafeProfileRoot }
            close(currentFD)
            currentFD = childFD
        }
        let result = EngineDirectoryDescriptor(currentFD)
        currentFD = -1
        return result
    }

    private static func privateChild(_ name: String, of directory: EngineDirectoryDescriptor) throws -> EngineDirectoryDescriptor {
        var fd = openat(directory.fd, name, directoryFlags)
        if fd < 0 && errno == ENOENT {
            let created = mkdirat(directory.fd, name, 0o700) == 0
            guard created || errno == EEXIST else { throw EngineDerivedIdentityError.unsafeProfileRoot }
            fd = openat(directory.fd, name, directoryFlags)
        }
        guard fd >= 0 else { throw EngineDerivedIdentityError.unsafeProfileRoot }
        let child = EngineDirectoryDescriptor(fd)
        try EngineDataDirectory.requirePrivateDescriptor(fd, permissions: 0o700)
        return child
    }

    fileprivate static func verifyPath(_ path: URL, matches approved: EngineDirectoryDescriptor) throws {
        let current = try openAbsoluteDirectory(path)
        try EngineDataDirectory.requirePrivateDescriptor(current.fd, permissions: 0o700)
        guard sameFile(current, approved) else { throw EngineDerivedIdentityError.unsafeProfileRoot }
    }

    private static func sameFile(_ first: EngineDirectoryDescriptor, _ second: EngineDirectoryDescriptor) -> Bool {
        var lhs = stat(), rhs = stat()
        return fstat(first.fd, &lhs) == 0 && fstat(second.fd, &rhs) == 0 &&
            lhs.st_dev == rhs.st_dev && lhs.st_ino == rhs.st_ino
    }

    private static func markerFile(_ name: String, in directory: EngineDirectoryDescriptor) throws -> EngineDirectoryDescriptor? {
        let fd = openat(directory.fd, name, markerFlags)
        if fd < 0 && errno == ENOENT { return nil }
        guard fd >= 0 else { throw EngineDerivedIdentityError.incompatibleOwnershipMarker }
        let marker = EngineDirectoryDescriptor(fd)
        try validateMarkerDescriptor(marker)
        return marker
    }

    private static func validateMarkerDescriptor(_ marker: EngineDirectoryDescriptor) throws {
        var info = stat()
        guard fstat(marker.fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_nlink == 1, info.st_mode & 0o7777 == 0o600 else {
            throw EngineDerivedIdentityError.incompatibleOwnershipMarker
        }
        try EngineDataDirectory.requirePrivateDescriptor(marker.fd, permissions: 0o600)
    }

    fileprivate static func verifyMarker(in directory: EngineDirectoryDescriptor, expected: Data,
                                         matches: EngineDirectoryDescriptor) throws {
        guard let current = try markerFile(markerName, in: directory), sameFile(current, matches),
              try markerBytes(current, limit: expected.count) == expected else {
            throw EngineDerivedIdentityError.incompatibleOwnershipMarker
        }
    }

    private static func markerBytes(_ file: EngineDirectoryDescriptor, limit: Int) throws -> Data {
        var bytes = [UInt8](repeating: 0, count: limit + 1)
        let count = bytes.withUnsafeMutableBytes { pread(file.fd, $0.baseAddress, $0.count, 0) }
        guard count >= 0 && count <= limit else { throw EngineDerivedIdentityError.incompatibleOwnershipMarker }
        return Data(bytes.prefix(count))
    }

    /// Allow only the verified marker-in-progress entry when recovering from
    /// interruption before publication. Directory entries are never traversed.
    private static func hasOnly(_ allowed: String?, in directory: EngineDirectoryDescriptor) throws -> Bool {
        let fd = openat(directory.fd, ".", directoryFlags)
        guard fd >= 0 else { throw EngineDerivedIdentityError.unsafeProfileRoot }
        guard let stream = fdopendir(fd) else {
            close(fd); throw EngineDerivedIdentityError.unsafeProfileRoot
        }
        defer { closedir(stream) }
        while true {
            errno = 0
            guard let entry = readdir(stream) else {
                guard errno == 0 else { throw EngineDerivedIdentityError.unsafeProfileRoot }
                return true
            }
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) {
                    String(validatingCString: $0)
                }
            }
            guard let name, name == "." || name == ".." || name == allowed else { return false }
        }
    }

    private static func publishMarker(in directory: EngineDirectoryDescriptor, expected: Data) throws -> EngineDirectoryDescriptor {
        if let interrupted = try markerFile(pendingName, in: directory) {
            guard try hasOnly(pendingName, in: directory),
                  expected.starts(with: try markerBytes(interrupted, limit: expected.count)),
                  let current = try markerFile(pendingName, in: directory), sameFile(current, interrupted),
                  unlinkat(directory.fd, pendingName, 0) == 0 else {
                throw EngineDerivedIdentityError.incompatibleOwnershipMarker
            }
        }
        guard try hasOnly(nil, in: directory) else { throw EngineDerivedIdentityError.incompatibleOwnershipMarker }
        let fd = openat(directory.fd, pendingName, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw EngineDerivedIdentityError.incompatibleOwnershipMarker }
        let pending = EngineDirectoryDescriptor(fd)
        try validateMarkerDescriptor(pending)
        let written = expected.withUnsafeBytes { write(pending.fd, $0.baseAddress, $0.count) }
        guard written == expected.count, fsync(pending.fd) == 0,
              try hasOnly(pendingName, in: directory),
              let current = try markerFile(pendingName, in: directory), sameFile(current, pending),
              renameatx_np(directory.fd, pendingName, directory.fd, markerName, UInt32(RENAME_EXCL)) == 0 else {
            throw EngineDerivedIdentityError.incompatibleOwnershipMarker
        }
        return pending
    }
}
