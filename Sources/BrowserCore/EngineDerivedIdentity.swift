import Foundation

public enum EngineDerivedIdentityError: LocalizedError {
    case missingFramework, missingExport, foreignImage, invalidResponse, incompatibleEngine, ambiguousHelperArguments
    case unsafeProfileRoot, incompatibleOwnershipMarker, profileRootBusy

    public var errorDescription: String? {
        switch self {
        case .missingFramework: return "The bundled Alcove engine framework is unavailable."
        case .missingExport: return "The bundled engine cannot identify its storage format. A matching Alcove engine is required."
        case .foreignImage: return "The loaded engine does not match the expected app framework."
        case .invalidResponse: return "The bundled engine returned an invalid identity response."
        case .incompatibleEngine: return "The bundled engine's product, storage namespace or profile schema is incompatible."
        case .ambiguousHelperArguments: return "The derived engine helper arguments cannot be used safely."
        case .unsafeProfileRoot: return "The Alcove engine profile directory could not be verified."
        case .incompatibleOwnershipMarker: return "The Alcove engine profile directory belongs to another storage format or has no ownership marker."
        case .profileRootBusy: return "The Alcove engine profile directory is already in use."
        }
    }
}

/// This is the storage contract reported by the source-built engine. It is
/// separate from package integrity and code-signing verification.
public struct EngineDerivedIdentity {
    public static let exportName = "ac_engine_read_identity_v1"
    public static let productDirectory = "Alcove Chromium Derived"
    public static let namespaceDirectory = "alcove-safe-storage-v1"
    private static let byteCount: UInt32 = 24
    private static let productID: UInt32 = 0x414C4356
    private static let storageNamespace: UInt32 = 0x4D4B5331
    private static let profileSchema: UInt32 = 1

    private init() {}

    public static func read(using query: (UnsafeMutableRawPointer, UInt32) throws -> Int32) throws -> Self {
        var output = [UInt32](repeating: 0, count: Int(byteCount) / MemoryLayout<UInt32>.size)
        let status = try output.withUnsafeMutableBytes { try query($0.baseAddress!, byteCount) }
        guard status == 0, output[0] == byteCount, output[1] == 1, output[5] == 0 else {
            throw EngineDerivedIdentityError.invalidResponse
        }
        guard output[2] == productID, output[3] == storageNamespace, output[4] == profileSchema else {
            throw EngineDerivedIdentityError.incompatibleEngine
        }
        return Self()
    }

    var markerBytes: Data {
        Data("alcove-engine-profile\nproduct=\(Self.productID)\nnamespace=\(Self.storageNamespace)\nschema=\(Self.profileSchema)\n".utf8)
    }
}

public enum EngineDerivedStartupGate {
    /// Only a browser invokes the identity and directory dependencies. The
    /// helper keeps its exact, deliberately unambiguous native argv.
    public static func prepare<Directory>(launch: EngineLaunchPlan,
        verifyIdentity: () throws -> EngineDerivedIdentity,
        claimDirectory: (URL, EngineDerivedIdentity) throws -> Directory) throws -> Directory? {
        if launch.role == .helper {
            try validateHelperArguments(launch)
            return nil
        }
        let identity = try verifyIdentity()
        return try claimDirectory(launch.dataRoot, identity)
    }

    private static func validateHelperArguments(_ launch: EngineLaunchPlan) throws {
        let args = launch.arguments.dropFirst()
        let typeOptions = args.indices.filter { isOption(args[$0], name: "type") }
        let rootOptions = args.indices.filter { isOption(args[$0], name: "user-data-dir") }
        let optionEnd = args.firstIndex { $0.trimmingCharacters(in: .whitespacesAndNewlines) == "--" } ?? args.endIndex
        guard typeOptions.count == 1, let typeIndex = typeOptions.first, typeIndex < optionEnd,
              ["--type=renderer", "--type=gpu-process", "--type=utility"].contains(args[typeIndex]),
              rootOptions.count <= 1 else { throw EngineDerivedIdentityError.ambiguousHelperArguments }
        if let rootIndex = rootOptions.first {
            guard rootIndex < optionEnd, args[rootIndex] == "--user-data-dir=" + launch.dataRoot.path else {
                throw EngineDerivedIdentityError.ambiguousHelperArguments
            }
        }
    }

    private static func isOption(_ value: String, name: String) -> Bool {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return ["-" + name, "--" + name].contains { text == $0 || text.hasPrefix($0 + "=") }
    }
}
