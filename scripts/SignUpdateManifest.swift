import CryptoKit
import Foundation

@main
struct SignUpdateManifest {
    enum InputError: LocalizedError {
        case arguments, signingKey, mismatchedPublicKey

        var errorDescription: String? {
            switch self {
            case .arguments: "Usage: sign-update-manifest.sh [--product PRODUCT_ID] TAG COMMIT RAW_PRIVATE_KEY NEW_OUTPUT_DIRECTORY INSTALLER [INSTALLER]"
            case .signingKey: "The signing key must contain exactly 32 raw Ed25519 private key bytes."
            case .mismatchedPublicKey: "The signing key does not match Alcove’s pinned update public key."
            }
        }
    }

    static func main() {
        do { try run() }
        catch {
            fputs("\(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }

    private static func run() throws {
        var arguments = Array(CommandLine.arguments.dropFirst())
        var product = UpdateProduct.webKit
        if arguments.first == "--product" {
            guard arguments.count >= 2, let selected = UpdateProduct(rawValue: arguments[1]) else { throw InputError.arguments }
            product = selected; arguments.removeFirst(2)
        }
        guard (5...6).contains(arguments.count) else { throw InputError.arguments }
        let tag = arguments[0]
        let commit = arguments[1]
        let keyURL = URL(fileURLWithPath: arguments[2])
        guard try keyURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw InputError.signingKey
        }
        let keyFile = try FileHandle(forReadingFrom: keyURL)
        defer { try? keyFile.close() }
        guard let keyData = try keyFile.read(upToCount: 33), keyData.count == 32 else {
            throw InputError.signingKey
        }
        let key = try Curve25519.Signing.PrivateKey(rawRepresentation: keyData)
        if let expected = ProcessInfo.processInfo.environment["ALCOVE_EXPECTED_UPDATE_SIGNING_PUBLIC_KEY"],
           expected != key.publicKey.rawRepresentation.base64EncodedString() {
            throw InputError.mismatchedPublicKey
        }
        let output = URL(fileURLWithPath: arguments[3], isDirectory: true)
        let installers = try arguments.dropFirst(4).map {
            try UpdateReleaseManifest.Installer(contentsOf: URL(fileURLWithPath: $0))
        }
        let payload = try UpdateReleaseManifest.makePayload(tag: tag, commit: commit, installers: installers, product: product)
        let signature = try key.signature(for: payload)

        let stage = output.deletingLastPathComponent().appendingPathComponent(".alcove-signing-\(UUID())", isDirectory: true)
        let files = FileManager.default
        try files.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: stage) }
        try payload.write(to: stage.appendingPathComponent(UpdateReleaseManifest.payloadFilename(for: product)))
        try signature.write(to: stage.appendingPathComponent(UpdateReleaseManifest.signatureFilename(for: product)))
        try files.moveItem(at: stage, to: output)
        print("Signed \(tag) for \(installers.count) installer(s).")
    }
}
