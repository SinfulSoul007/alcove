import Foundation
import Darwin

@main struct EngineDerivedIdentityChecks {
    static func main() throws {
        setbuf(stdout, nil)
        let files = FileManager.default
        guard let scratchParent = ProcessInfo.processInfo.environment["ALCOVE_IDENTITY_TEST_SCRATCH"],
              let physicalTemporaryPath = realpath(scratchParent, nil) else { throw CocoaError(.fileNoSuchFile) }
        let temporaryDirectory = URL(fileURLWithPath: String(cString: physicalTemporaryPath), isDirectory: true)
        free(physicalTemporaryPath)
        let scratch = temporaryDirectory.appendingPathComponent("alcove-identity-" + UUID().uuidString)
        try files.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: scratch) }
        var checks = 0, failures = 0
        func check(_ passed: Bool, _ name: String) {
            checks += 1
            if !passed { failures += 1 }
            print("\(passed ? "PASS" : "FAIL"): \(name)")
        }
        let valid: [UInt32] = [24, 1, 0x414C4356, 0x4D4B5331, 1, 0]
        func read(_ words: [UInt32] = valid, status: Int32 = 0) throws -> EngineDerivedIdentity {
            try EngineDerivedIdentity.read { buffer, count in
                guard count == 24 else { return 1 }
                words.withUnsafeBytes { wordBytes in
                    buffer.copyMemory(from: wordBytes.baseAddress!, byteCount: wordBytes.count)
                }
                return status
            }
        }
        func support(_ name: String) throws -> URL {
            let url = scratch.appendingPathComponent(name, isDirectory: true)
            try files.createDirectory(at: url, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            return url
        }
        func root(_ support: URL) -> URL {
            support.appendingPathComponent(EngineDerivedIdentity.productDirectory, isDirectory: true)
                .appendingPathComponent(EngineDerivedIdentity.namespaceDirectory, isDirectory: true)
                .appendingPathComponent("Chromium", isDirectory: true)
        }
        func createDirectory(_ directory: URL) throws {
            try files.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        func put(_ data: Data, _ url: URL, permissions: Int = 0o600) throws {
            try data.write(to: url)
            try files.setAttributes([.posixPermissions: permissions], ofItemAtPath: url.path)
        }
        func marker(_ root: URL) -> URL { root.appendingPathComponent(".alcove-engine-identity") }
        func pending(_ root: URL) -> URL { root.appendingPathComponent(".alcove-engine-identity.pending") }
        let initialRoot = root(try support("launch"))
        let oldRoot = initialRoot.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Alcove Chromium Preview/Chromium")
        try createDirectory(oldRoot)
        let oldProfile = oldRoot.appendingPathComponent("Local State")
        let oldBytes = Data("original retained preview".utf8)
        try put(oldBytes, oldProfile)
        func model(_ args: [String], verify: () throws -> EngineDerivedIdentity,
                   claim: (URL, EngineDerivedIdentity) throws -> Void) throws -> [String] {
            let launch = try EngineLaunchPlan(arguments: args, dataRoot: initialRoot)
            _ = try EngineDerivedStartupGate.prepare(launch: launch, verifyIdentity: verify, claimDirectory: claim)
            return launch.arguments
        }

        var rejectedEffects: [String] = []
        let invalid: [(String, () throws -> EngineDerivedIdentity)] = [
            ("unloaded framework", { throw EngineDerivedIdentityError.missingFramework }),
            ("missing export", { throw EngineDerivedIdentityError.missingExport }),
            ("foreign image", { throw EngineDerivedIdentityError.foreignImage }),
            ("failed read", { try read(status: 2) }),
            ("short result", { try read([16, 1, 0x414C4356, 0x4D4B5331]) }),
            ("unknown ABI", { try read([24, 2, 0x414C4356, 0x4D4B5331, 1, 0]) }),
            ("reserved bits", { try read([24, 1, 0x414C4356, 0x4D4B5331, 1, 1]) }),
            ("foreign product", { try read([24, 1, 1, 0x4D4B5331, 1, 0]) }),
            ("wrong namespace", { try read([24, 1, 0x414C4356, 99, 1, 0]) }),
            ("wrong schema", { try read([24, 1, 0x414C4356, 0x4D4B5331, 99, 0]) }),
        ]
        for (name, verify) in invalid {
            do {
                _ = try model(["browser", "https://example.test"], verify: verify) { _, _ in rejectedEffects.append("directory") }
                rejectedEffects.append(contentsOf: ["application begin", "UI", "engine run"])
                check(false, "\(name) rejected before every launch effect")
            } catch {
                check(rejectedEffects.isEmpty && !files.fileExists(atPath: initialRoot.path),
                      "\(name) rejected before every launch effect")
            }
        }
        let helperRoutes = [
            ["helper", "--type=renderer", "--lang=en"],
            ["helper", "--type=gpu-process", "--user-data-dir=" + initialRoot.path],
            ["helper", "--type=utility", "--lang=en", "--", "position"],
        ]
        for args in helperRoutes {
            let output = try model(args, verify: { rejectedEffects.append("query"); return try read() }) { _, _ in
                rejectedEffects.append("directory")
            }
            check(output == args && rejectedEffects.isEmpty && !files.fileExists(atPath: initialRoot.path),
                  "Unambiguous \(args[1]) bypasses browser-only effects with exact argv")
        }
        for args in [["--type="], ["--", "--type=renderer"], [" -- ", "--type=renderer"],
                     ["--type=renderer", "-type="], ["--type=renderer", "--type=utility"], ["--type=unreviewed"],
                     ["--type=utility", "--user-data-dir=" + oldRoot.path], ["--type=renderer", "--user-data-dir", initialRoot.path]] {
            do {
                _ = try model(["helper"] + args, verify: { rejectedEffects.append("query"); return try read() }) { _, _ in
                    rejectedEffects.append("directory")
                }
                check(false, "Ambiguous or foreign helper request refused")
            } catch {
                check(rejectedEffects.isEmpty && !files.fileExists(atPath: initialRoot.path), "Ambiguous or foreign helper request refused")
            }
        }
        let identity = try read()
        let library = try support("Library")
        let missing = library.appendingPathComponent("Application Support", isDirectory: true)
        let freshRoot = root(missing)
        let browser = try EngineLaunchPlan(arguments: ["browser"], dataRoot: freshRoot)
        let helper = try EngineLaunchPlan(arguments: ["helper", "--type=renderer"], dataRoot: freshRoot)
        let helperLease = try EngineDerivedStartupGate.prepare(launch: helper, verifyIdentity: { identity },
                                                               claimDirectory: EngineDerivedProfileDirectory.claim)
        check(helperLease == nil && !files.fileExists(atPath: missing.path),
              "An engine helper never creates Application Support on a fresh account")
        do {
            _ = try EngineDerivedStartupGate.prepare(launch: browser, verifyIdentity: { throw EngineDerivedIdentityError.missingFramework },
                                                      claimDirectory: EngineDerivedProfileDirectory.claim)
            check(false, "An unverified engine cannot initialize a fresh account")
        } catch EngineDerivedIdentityError.missingFramework {
            check(!files.fileExists(atPath: missing.path), "An unverified engine cannot initialize a fresh account")
        }
        do {
            let fresh = try EngineDerivedStartupGate.prepare(launch: browser, verifyIdentity: { identity },
                                                              claimDirectory: EngineDerivedProfileDirectory.claim)
            try fresh?.verifyCurrentPath()
            check(fresh != nil && (try? Data(contentsOf: marker(freshRoot))) == identity.markerBytes,
                  "The verified browser can start when Library exists but Application Support does not")
        } catch {
            check(false, "A fresh account should accept the verified browser (\(error))")
        }
        var lifecycle: [String] = []
        let launch = try EngineLaunchPlan(arguments: ["browser", "--user-data-dir=" + oldRoot.path], dataRoot: initialRoot)
        var lease = try EngineDerivedStartupGate.prepare(launch: launch, verifyIdentity: {
            lifecycle.append("identity"); return identity
        }, claimDirectory: { root, identity in
            lifecycle.append("directory"); return try EngineDerivedProfileDirectory.claim(root, identity: identity)
        })
        lifecycle.append(contentsOf: ["application begin", "UI", "engine run"])
        check(lifecycle == ["identity", "directory", "application begin", "UI", "engine run"] &&
              launch.arguments == ["browser", "--user-data-dir=" + initialRoot.path] &&
              (try? Data(contentsOf: oldProfile)) == oldBytes, "Compatible startup uses only the fresh namespace")
        try lease?.verifyCurrentPath()
        check(lease != nil && (try? Data(contentsOf: marker(initialRoot))) == identity.markerBytes,
              "Fresh private directory publishes exact ownership metadata")
        do {
            _ = try EngineDerivedProfileDirectory.claim(initialRoot, identity: identity)
            check(false, "Concurrent launch cannot claim a held profile root")
        } catch EngineDerivedIdentityError.profileRootBusy {
            check(true, "Concurrent launch cannot claim a held profile root")
        }
        lease = nil
        let payload = initialRoot.appendingPathComponent("Preferences")
        let preserved = Data("keep profile bytes".utf8)
        try put(preserved, payload)
        let reopened = try EngineDerivedProfileDirectory.claim(initialRoot, identity: identity)
        try reopened.verifyCurrentPath()
        check((try? Data(contentsOf: payload)) == preserved, "Matching ownership opens after release without replacing existing profile data")

        let recoveredRoot = root(try support("interrupted"))
        try createDirectory(recoveredRoot)
        try put(identity.markerBytes.prefix(14), pending(recoveredRoot))
        _ = try EngineDerivedProfileDirectory.claim(recoveredRoot, identity: identity)
        check(!files.fileExists(atPath: pending(recoveredRoot).path) &&
              (try? Data(contentsOf: marker(recoveredRoot))) == identity.markerBytes, "An isolated interrupted publication recovers atomically")

        func refuse(_ target: URL, _ name: String) {
            do { _ = try EngineDerivedProfileDirectory.claim(target, identity: identity); check(false, name) }
            catch { check(true, name) }
        }
        let existingSupport = try support("existing-user").appendingPathComponent("Library/Application Support", isDirectory: true)
        try createDirectory(existingSupport)
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: existingSupport.path)
        let sibling = existingSupport.appendingPathComponent("Existing app")
        try put(preserved, sibling)
        let existing = try EngineDerivedProfileDirectory.claim(root(existingSupport), identity: identity)
        try existing.verifyCurrentPath()
        let mode = try files.attributesOfItem(atPath: existingSupport.path)[.posixPermissions] as? NSNumber
        check(mode?.intValue == 0o755 && (try? Data(contentsOf: sibling)) == preserved,
              "Existing Application Support permissions and unrelated app data are unchanged")
        let conflict = try support("file-conflict").appendingPathComponent("Library/Application Support")
        try createDirectory(conflict.deletingLastPathComponent())
        try put(preserved, conflict)
        refuse(root(conflict), "An existing file at the Application Support path is never replaced")
        check((try? Data(contentsOf: conflict)) == preserved, "A failed launch preserves conflicting file contents")
        let unmarkedRoot = root(try support("unmarked"))
        try createDirectory(unmarkedRoot)
        let hidden = unmarkedRoot.appendingPathComponent(".untouched")
        try put(preserved, hidden)
        refuse(unmarkedRoot, "A nonempty unmarked directory is refused")
        check((try? Data(contentsOf: hidden)) == preserved && !files.fileExists(atPath: marker(unmarkedRoot).path),
              "Rejected existing data and absent marker are preserved")
        try put(identity.markerBytes.prefix(8), pending(unmarkedRoot))
        refuse(unmarkedRoot, "An interruption marker cannot authorize any other existing entry")
        let wrongRoot = root(try support("foreign"))
        try createDirectory(wrongRoot)
        try put(Data("foreign ownership".utf8), marker(wrongRoot))
        refuse(wrongRoot, "A foreign marker cannot be replaced")
        let partialRoot = root(try support("malformed-pending"))
        try createDirectory(partialRoot)
        try put(Data("not our marker".utf8), pending(partialRoot))
        refuse(partialRoot, "An unrecognized interrupted marker is preserved")
        let publicRoot = root(try support("wide-permissions"))
        try createDirectory(publicRoot)
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: publicRoot.path)
        refuse(publicRoot, "A nonprivate directory is refused without permission repair")
        let symlinkRoot = root(try support("linked-root"))
        try createDirectory(symlinkRoot.deletingLastPathComponent())
        try files.createSymbolicLink(at: symlinkRoot, withDestinationURL: oldRoot)
        refuse(symlinkRoot, "A symlink cannot route the new root into old data")
        let linkedMarkerRoot = root(try support("linked-marker"))
        try createDirectory(linkedMarkerRoot)
        try files.createSymbolicLink(at: marker(linkedMarkerRoot), withDestinationURL: oldProfile)
        refuse(linkedMarkerRoot, "A symlink cannot stand in for a marker")
        let wideMarkerRoot = root(try support("wide-marker"))
        try createDirectory(wideMarkerRoot)
        try put(identity.markerBytes, marker(wideMarkerRoot), permissions: 0o644)
        refuse(wideMarkerRoot, "A public marker is refused even when its bytes match")
        let fifoRoot = root(try support("fifo-marker"))
        try createDirectory(fifoRoot)
        guard mkfifo(marker(fifoRoot).path, 0o600) == 0 else { throw CocoaError(.fileWriteUnknown) }
        refuse(fifoRoot, "A nonregular marker is refused without blocking")
        let hardlinkRoot = root(try support("hardlink-marker"))
        try createDirectory(hardlinkRoot)
        let markerSource = scratch.appendingPathComponent("marker-in-other-root")
        try put(identity.markerBytes, markerSource)
        guard link(markerSource.path, marker(hardlinkRoot).path) == 0 else { throw CocoaError(.fileWriteUnknown) }
        refuse(hardlinkRoot, "An exact marker hardlinked across roots has no ownership authority")
        let outsideSupport = try support("real-ancestor")
        let supportLink = try support("linked-support").appendingPathComponent("Library/Application Support")
        try createDirectory(supportLink.deletingLastPathComponent())
        try files.createSymbolicLink(at: supportLink, withDestinationURL: outsideSupport)
        refuse(root(supportLink), "The Application Support directory itself cannot be a link")
        let absentParent = scratch.appendingPathComponent("Missing/Library/Application Support", isDirectory: true)
        refuse(root(absentParent), "First launch cannot manufacture missing Library ancestors")
        check(!files.fileExists(atPath: scratch.appendingPathComponent("Missing").path), "Missing ancestors remain untouched")
        let other = library.appendingPathComponent("Other", isDirectory: true)
        refuse(root(other), "A missing directory with a different name is not an Application Support directory")
        let aliasedHome = try support("aliased-home")
        let libraryLink = aliasedHome.appendingPathComponent("Library")
        try files.createSymbolicLink(at: libraryLink, withDestinationURL: outsideSupport)
        refuse(root(libraryLink.appendingPathComponent("Application Support")), "First launch refuses a redirected Library")
        check(!files.fileExists(atPath: outsideSupport.appendingPathComponent("Application Support").path),
              "No support directory appears through a redirected Library")
        let ancestorAlias = scratch.appendingPathComponent("symlink-ancestor")
        try files.createSymbolicLink(at: ancestorAlias, withDestinationURL: outsideSupport)
        refuse(root(ancestorAlias), "A symlink above the derived product root is refused")
        check(!files.fileExists(atPath: root(outsideSupport).path), "Rejected ancestor aliases do not initialize their target")
        let wrongParent = try support("not-profile-layout").appendingPathComponent("Chromium")
        refuse(wrongParent, "A root outside the dedicated product and namespace is refused")
        let movedRoot = root(try support("replacement"))
        let held = try EngineDerivedProfileDirectory.claim(movedRoot, identity: identity)
        try files.moveItem(at: movedRoot, to: movedRoot.deletingLastPathComponent().appendingPathComponent("before-replacement"))
        try createDirectory(movedRoot)
        try put(identity.markerBytes, marker(movedRoot))
        do { try held.verifyCurrentPath(); check(false, "Matching bytes cannot conceal a replaced directory inode") }
        catch { check(true, "Matching bytes cannot conceal a replaced directory inode") }
        let markerSwapRoot = root(try support("marker-replacement"))
        let markerLease = try EngineDerivedProfileDirectory.claim(markerSwapRoot, identity: identity)
        let existingMarker = marker(markerSwapRoot)
        try files.moveItem(at: existingMarker, to: markerSwapRoot.appendingPathComponent("before-marker-replacement"))
        try put(identity.markerBytes, existingMarker)
        do { try markerLease.verifyCurrentPath(); check(false, "Matching bytes cannot conceal a replaced marker inode") }
        catch { check(true, "Matching bytes cannot conceal a replaced marker inode") }
        check((try? Data(contentsOf: oldProfile)) == oldBytes, "Older preview profile bytes remain unchanged")
        print("Derived engine identity: \(checks) checks, \(failures) failures")
        if failures != 0 { exit(1) }
    }
}
