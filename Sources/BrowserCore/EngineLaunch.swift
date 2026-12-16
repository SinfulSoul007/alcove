import Foundation
import Darwin

public enum EngineProcessRole: Sendable { case browser, helper }
public enum EngineLaunchError: Error { case invalidArguments, unsafeDirectory }

public struct EngineLaunchPlan: Sendable {
    public let role: EngineProcessRole
    public let dataRoot: URL
    public let arguments: [String]
    public let deferredArguments: [String]
    public init(arguments: [String], dataRoot: URL) throws {
        let root = try EngineProfileDirectories(root: dataRoot).root
        guard !arguments.isEmpty, !arguments[0].isEmpty, arguments.count <= Int(Int32.max),
              !arguments.contains(where: { $0.utf8.contains(0) }), !root.path.utf8.contains(0) else { throw EngineLaunchError.invalidArguments }
        self.dataRoot = root
        if arguments.dropFirst().contains(where: { $0.hasPrefix("--type=") }) {
            role = .helper; self.arguments = arguments; deferredArguments = []
        } else {
            role = .browser; self.arguments = [arguments[0], "--user-data-dir=" + root.path]
            deferredArguments = Array(arguments.dropFirst())
        }
    }
    /// Pointers are valid only during body, including the entire blocking run.
    public func withCStringArguments<T>(_ body: (Int32, UnsafeMutablePointer<UnsafePointer<CChar>?>) throws -> T) rethrows -> T {
        let buffers = arguments.map { value -> UnsafeMutableBufferPointer<CChar> in
            let bytes = Array(value.utf8CString)
            let buffer = UnsafeMutableBufferPointer<CChar>.allocate(capacity: bytes.count)
            _ = buffer.initialize(from: bytes)
            return buffer
        }
        defer { for buffer in buffers { buffer.baseAddress!.deinitialize(count: buffer.count); buffer.deallocate() } }
        var pointers: [UnsafePointer<CChar>?] = buffers.map { UnsafePointer($0.baseAddress!) } + [nil]
        return try pointers.withUnsafeMutableBufferPointer { try body(Int32(arguments.count), $0.baseAddress!) }
    }
}

public enum EngineDataDirectory {
    /// Never repairs permissions on an existing directory or follows a symlink.
    @discardableResult public static func prepare(_ proposed: URL) throws -> URL {
        let root = try EngineProfileDirectories(root: proposed).root
        guard root.lastPathComponent == "Chromium", root.deletingLastPathComponent().path != "/",
              !root.path.utf8.contains(0), root.resolvingSymlinksInPath().path == root.path else { throw EngineLaunchError.unsafeDirectory }
        let files = FileManager.default
        if !files.fileExists(atPath: root.path) {
            try files.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        try requirePrivateDirectory(root)
        guard root.resolvingSymlinksInPath().path == root.path else { throw EngineLaunchError.unsafeDirectory }
        return root
    }
    static func requirePrivateDirectory(_ root: URL) throws {
        let descriptor = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw EngineLaunchError.unsafeDirectory }
        defer { close(descriptor) }
        try requirePrivateDescriptor(descriptor, permissions: 0o700)
    }
    static func requirePrivateDescriptor(_ descriptor: Int32, permissions: mode_t) throws {
        guard let security = filesec_init() else { throw EngineLaunchError.unsafeDirectory }
        defer { filesec_free(security) }
        var metadata = stat()
        guard fstatx_np(descriptor, &metadata, security) == 0,
              metadata.st_uid == geteuid(), metadata.st_mode & 0o777 == permissions else { throw EngineLaunchError.unsafeDirectory }
        // Querying the successful stat distinguishes an absent ACL from a
        // failed path/ACL read. acl_get_file returns ENOENT for both cases.
        var hasACL: Int32 = 0
        guard filesec_query_property(security, FILESEC_ACL, &hasACL) == 0 else { throw EngineLaunchError.unsafeDirectory }
        if hasACL == 0 { return }
        var value: acl_t?
        guard filesec_get_property(security, FILESEC_ACL, &value) == 0, let acl = value else { throw EngineLaunchError.unsafeDirectory }
        defer { acl_free(UnsafeMutableRawPointer(acl)) }
        guard acl_valid(acl) == 0 else { throw EngineLaunchError.unsafeDirectory }
        var entry: acl_entry_t?
        var next = Int32(ACL_FIRST_ENTRY.rawValue)
        while true {
            errno = 0
            guard acl_get_entry(acl, next, &entry) == 0 else {
                // Darwin returns EINVAL at the end of a validated ACL.
                guard errno == EINVAL else { throw EngineLaunchError.unsafeDirectory }
                return
            }
            var tag = ACL_UNDEFINED_TAG
            guard let entry, acl_get_tag_type(entry, &tag) == 0, tag == ACL_EXTENDED_DENY else {
                throw EngineLaunchError.unsafeDirectory
            }
            next = Int32(ACL_NEXT_ENTRY.rawValue)
        }
    }
}
