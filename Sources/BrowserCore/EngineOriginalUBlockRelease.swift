import Foundation
import CryptoKit

/// The official, unmodified Chromium release. A version change requires a new
/// archive size/hash and permission review; no mutable “latest” download runs.
public enum EngineOriginalUBlockRelease {
    public static let version="1.77.0"
    public static let archiveBytes=6_225_338
    public static let sha256="914f33995161f6c931a07390cd8d5985bf23f10299369c642a8bfb8e298ec8ab"
    public static let url=URL(string:"https://github.com/gorhill/uBlock/releases/download/1.77.0/uBlock0_1.77.0.chromium.zip")!
    private static let packageID=UUID(uuidString:"E385A5F7-7B15-4AA7-96DC-F7CA1C6423CD")!
    // ExtensionPackage's fingerprint of the extracted resources in the pinned
    // ZIP. Check both pins when updating the release and its permission review.
    private static let resourceDigest = "ea3a7030a6b513cf99a673fd13f8cd89ece91dcb00ba44fd80d3db92f0a5ad51"

    /// This lookup is only for choosing which local management row to show.
    /// Chromium assigns unpacked IDs. Never guess one from store metadata or
    /// follow a path supplied by an extension. Compare the opaque bytes instead.
    public static func installedEntry(in catalog: EngineExtensionCatalog, profileID: UUID,
                                      profileDirectory: URL) -> EngineExtensionCatalogEntry? {
        guard profileID != BrowserProfile.zeroID, profileDirectory.isFileURL else { return nil }
        let expected = profileDirectory.appendingPathComponent("AlcoveExtensions", isDirectory: true)
            .appendingPathComponent(profileID.uuidString, isDirectory: true)
            .appendingPathComponent(packageID.uuidString, isDirectory: true)
            .appendingPathComponent(resourceDigest, isDirectory: true).path
        let matches = catalog.entries.filter { $0.path?.utf8.elementsEqual(expected.utf8) == true }
        return matches.count == 1 ? matches.first : nil
    }
    public static func allowsDownload(_ candidate:URL)->Bool {
        guard candidate.scheme=="https",candidate.user==nil,candidate.password==nil,candidate.port==nil,
              candidate.fragment==nil,candidate.absoluteString.utf8.count<=8192 else{return false}
        if candidate==url{return true}
        return candidate.host=="release-assets.githubusercontent.com" && candidate.path.hasPrefix("/github-production-release-asset/")
    }
    public static func stagingRoot(profileDirectory:URL)->URL {profileDirectory.appendingPathComponent("AlcoveExtensionStaging",isDirectory:true)}
    public static func prepare(_ bytes:Data,stagingRoot:URL)throws->PreparedExtensionPackage {
        try Task.checkCancellation()
        guard bytes.count==archiveBytes,SHA256.hash(data:bytes).map({String(format:"%02x",$0)}).joined()==sha256 else{
            throw ExtensionValidationError.invalidArchive("The original uBlock Origin release did not match its pinned SHA-256.")
        }
        let limits=ExtensionPackageLimits(inputBytes:archiveBytes,expandedBytes:40*1024*1024,fileBytes:16*1024*1024,entries:1200)
        let entries=try ExtensionZIP.read(bytes,limits:limits),prefix="uBlock0.chromium/"
        var resources:[String:Data]=[:]
        for entry in entries {
            try Task.checkCancellation()
            if entry.isDirectory && entry.path=="uBlock0.chromium"{continue}
            guard entry.path.hasPrefix(prefix) else{throw ExtensionValidationError.invalidResourcePath}
            if !entry.isDirectory{resources[String(entry.path.dropFirst(prefix.count))]=entry.data}
        }
        let package=try ExtensionPackage.prepareGeneratedResources(resources,stagingRoot:stagingRoot)
        guard package.digest == resourceDigest,
              package.manifest.name=="uBlock Origin",package.manifest.version==version,package.manifest.manifestVersion==2,
              package.manifest.requestedPermissions.contains("webRequestBlocking") else{
            try? package.discard();throw ExtensionValidationError.invalidManifest("Unexpected original uBlock Origin identity or permissions.")
        }
        return package
    }
    /// Chromium keeps using an unpacked extension's folder across restarts.
    /// This separate native-profile root is never reconciled as a WK package.
    public static func publish(_ package:PreparedExtensionPackage,profileID:UUID,profileDirectory:URL)throws->InstalledExtensionPackage {
        try ExtensionPackage.publish(package,profileID:profileID,extensionID:packageID,
            packagesRoot:profileDirectory.appendingPathComponent("AlcoveExtensions",isDirectory:true))
    }
}
