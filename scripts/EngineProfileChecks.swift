import Foundation
import BrowserCore

@MainActor final class FixtureProfile: EngineProfileObject {
    var engineProfileState: EngineProfileState
    init(_ url: URL, privateMode: Bool = false) {
        engineProfileState = EngineProfileState(storageURL: url, isPrivate: privateMode, isDestroyed: false)
    }
}
@MainActor final class FixtureAuthority: EngineProfileAuthority {
    var engineIsReady = true
    var allowed: Set<EngineProfileKey> = []
    func isStorageAvailable(_ key: EngineProfileKey) -> Bool { allowed.contains(key) }
}
@MainActor final class FixtureProvider: EngineProfileProvider {
    typealias Profile = FixtureProfile
    var isAvailable = true
    var regular: [(String, @MainActor (Result<FixtureProfile, Error>) -> Void)] = []
    var privates: [(FixtureProfile, @MainActor (Result<FixtureProfile, Error>) -> Void)] = []
    var released: [ObjectIdentifier] = []
    var destroysOnRelease = true
    func loadRegular(directory: String, completion: @escaping @MainActor (Result<FixtureProfile, Error>) -> Void) { regular.append((directory,completion)) }
    func loadPrivate(parent: FixtureProfile, completion: @escaping @MainActor (Result<FixtureProfile, Error>) -> Void) { privates.append((parent,completion)) }
    func releasePrivate(_ profile: FixtureProfile) {
        released.append(ObjectIdentifier(profile))
        if destroysOnRelease { profile.engineProfileState.isDestroyed = true }
    }
}

@main struct EngineProfileChecks {
    @MainActor static func main() async throws {
        var failures = 0, checks = 0
        func check(_ value: Bool, _ name: String) { checks += 1; if !value { failures += 1 }; print(value ? "PASS: \(name)" : "FAIL: \(name)") }
        func wait(_ condition: @MainActor () -> Bool) async {
            for _ in 0..<500 { if condition() { return }; try? await Task.sleep(for: .milliseconds(1)) }
        }
        let root = URL(fileURLWithPath: "/tmp/alcove-profile-model", isDirectory: true)
        let policy = try EngineProfileDirectories(root: root)
        let a = EngineProfileKey(storageID: UUID(), isPrivate: false), b = EngineProfileKey(storageID: UUID(), isPrivate: false)
        let ap = EngineProfileKey(storageID: a.storageID, isPrivate: true)
        let provider = FixtureProvider(), authority = FixtureAuthority(); authority.allowed = [a,b,ap]
        let pool = try EngineProfilePool(provider: provider, authority: authority, root: root)
        defer { pool.shutdown() }
        check(try policy.directory(for: a) == "Alcove-"+a.storageID.uuidString.lowercased(), "Storage directories derive only from canonical UUIDs")
        check(try policy.url(for: a) == policy.url(for: ap), "Private storage verifies the same physical parent directory")
        check(EngineProfileDirectories.storageID(for: try policy.directory(for: a)) == a.storageID,
              "The native boundary decodes only the canonical storage directory")
        let invalidDirectories = ["Default", "../Alcove-"+a.storageID.uuidString.lowercased(),
            "Alcove-"+a.storageID.uuidString.uppercased(), "Alcove-00000000-0000-0000-0000-000000000000",
            "Alcove-"+a.storageID.uuidString.lowercased()+"/child"]
        check(invalidDirectories.allSatisfy { EngineProfileDirectories.storageID(for: $0) == nil },
              "Display names, traversal, noncanonical UUIDs and empty storage cannot become engine directories")
        let validState = EngineProfileState(storageURL: try policy.url(for: a), isPrivate: false, isDestroyed: false)
        check(policy.matches(validState, for: a) && !policy.matches(validState, for: ap),
              "The native boundary validates the actual regular or private scope")
        var destroyedState = validState; destroyedState.isDestroyed = true
        check(!policy.matches(destroyedState, for: a), "The native boundary rejects destroyed profile descriptors")
        var invalidRoot = false
        do { _ = try EngineProfileDirectories(root: URL(string: "https://example.com")!) } catch { invalidRoot = true }
        check(invalidRoot, "A non-file profile root is rejected")
        authority.engineIsReady = false
        do { _ = try await pool.acquire(a); check(false,"No acquisition before engine readiness") } catch { check(provider.regular.isEmpty,"No acquisition before engine readiness") }
        authority.engineIsReady = true
        let unknown = EngineProfileKey(storageID: UUID(), isPrivate: false)
        do { _ = try await pool.acquire(unknown); check(false,"Unregistered storage is rejected") } catch { check(provider.regular.isEmpty,"Unregistered storage is rejected") }

        let first = Task { @MainActor in try await pool.acquire(a) }
        let second = Task { @MainActor in try await pool.acquire(a) }
        await wait { provider.regular.count == 1 }
        check(provider.regular.count == 1, "Concurrent requests share one actual profile load")
        first.cancel()
        do { _ = try await first.value; check(false,"Canceling one caller resumes it with cancellation") } catch is CancellationError { check(true,"Canceling one caller resumes it with cancellation") } catch { check(false,"Canceling one caller resumes it with cancellation") }
        let physicalA = FixtureProfile(try policy.url(for: a))
        provider.regular[0].1(.success(physicalA))
        let leaseA = try await second.value
        check(leaseA.profile === physicalA, "Another caller survives individual cancellation and receives the exact physical profile")
        provider.regular[0].1(.success(physicalA))
        check(leaseA.profile === physicalA, "Duplicate completion does not replace an active lease or resume twice")
        let cached = try await pool.acquire(a)
        check(cached.profile === physicalA && provider.regular.count == 1, "A validated regular cache reuses its original profile")
        cached.close()

        let wrong = Task { @MainActor in try await pool.acquire(b) }
        await wait { provider.regular.count == 2 }
        provider.regular[1].1(.success(physicalA))
        do { _ = try await wrong.value; check(false,"A profile returned for another storage directory is rejected") } catch { check(true,"A profile returned for another storage directory is rejected") }
        let old = Task { @MainActor in try await pool.acquire(b) }
        await wait { provider.regular.count == 3 }; old.cancel()
        do { _ = try await old.value } catch {}
        var replacementDelivered = false
        let replacement = Task { @MainActor in let result = try await pool.acquire(b); replacementDelivered = true; return result }
        await wait { provider.regular.count == 4 }
        let staleB = FixtureProfile(try policy.url(for: b)); provider.regular[2].1(.success(staleB))
        try await Task.sleep(for: .milliseconds(10))
        check(!replacementDelivered, "An old canceled load cannot satisfy a newer request for the same storage")
        let physicalB = FixtureProfile(try policy.url(for: b)); provider.regular[3].1(.success(physicalB))
        let leaseB = try await replacement.value
        check(leaseB.profile === physicalB, "The replacement request binds only its own completion")

        let privateRequest = Task { @MainActor in try await pool.acquire(ap) }
        await wait { provider.privates.count == 1 }
        check(provider.privates[0].0 === physicalA, "Private acquisition uses the exact verified parent")
        let privateA = FixtureProfile(try policy.url(for: ap), privateMode: true)
        provider.privates[0].1(.success(privateA))
        let privateLease = try await privateRequest.value
        let privateLease2 = try await pool.acquire(ap)
        check(privateLease.profile === privateA && provider.privates.count == 1, "Private callers share the current off-the-record profile")
        var busy = false
        do { _ = try pool.evictStorage(a.storageID) } catch { busy = true }
        check(busy, "Regular or private ownership prevents storage eviction")
        privateLease.close()
        check(provider.released.isEmpty && privateLease.profile == nil, "Closing one private lease revokes only its authority")
        privateLease2.close()
        check(provider.released == [ObjectIdentifier(privateA)], "The final private lease releases its native private profile once")

        let expected = try policy.url(for: a)
        var query = URLComponents(url: expected, resolvingAgainstBaseURL: false)!; query.query = "scope=other"
        var fragment = URLComponents(url: expected, resolvingAgainstBaseURL: false)!; fragment.fragment = "other"
        let remote = URL(string: "file://elsewhere.invalid" + expected.path)!
        let traversed = URL(string: root.absoluteString + "middle/../" + (try policy.directory(for: a)) + "/")!
        for (label, url, privateMode, destroyed) in [("query",query.url!,false,false),("fragment",fragment.url!,false,false),
                ("remote file host",remote,false,false),("noncanonical path",traversed,false,false),
                ("wrong private mode",expected,true,false),("already destroyed",expected,false,true)] {
            let scopedProvider = FixtureProvider(), scopedAuthority = FixtureAuthority(); scopedAuthority.allowed = [a]
            let scopedPool = try EngineProfilePool(provider: scopedProvider, authority: scopedAuthority, root: root)
            let request = Task { @MainActor in try await scopedPool.acquire(a) }
            await wait { scopedProvider.regular.count == 1 }
            let returned = FixtureProfile(url, privateMode: privateMode); returned.engineProfileState.isDestroyed = destroyed
            scopedProvider.regular[0].1(.success(returned))
            do { let value = try await request.value; value.close(); check(false,"Reject a profile descriptor with \(label)") }
            catch { check(true,"Reject a profile descriptor with \(label)") }
            scopedPool.shutdown()
        }
        do {
            let deferredProvider = FixtureProvider(), deferredAuthority = FixtureAuthority(); deferredAuthority.allowed = [a,ap]
            deferredProvider.destroysOnRelease = false
            let deferredPool = try EngineProfilePool(provider: deferredProvider, authority: deferredAuthority, root: root)
            let request = Task { @MainActor in try await deferredPool.acquire(ap) }
            await wait { deferredProvider.regular.count == 1 }
            deferredProvider.regular[0].1(.success(FixtureProfile(try policy.url(for: a))))
            await wait { deferredProvider.privates.count == 1 }
            let oldPrivate = FixtureProfile(try policy.url(for: ap), privateMode: true)
            deferredProvider.privates[0].1(.success(oldPrivate))
            let lease = try await request.value; lease.close()
            let renewed = Task { @MainActor in try await deferredPool.acquire(ap) }
            await wait { deferredProvider.privates.count == 2 }
            deferredProvider.privates[1].1(.success(oldPrivate))
            do { let value = try await renewed.value; value.close(); check(false,"A release request without destruction cannot revive the previous private session") }
            catch { check(true,"A release request without destruction cannot revive the previous private session") }
            var deferredBusy = false
            do { _ = try deferredPool.evictStorage(a.storageID) } catch { deferredBusy = true }
            check(deferredBusy, "Incomplete native private destruction prevents regular storage eviction")
            deferredProvider.destroysOnRelease = true
            deferredPool.reconcileRetiredProfiles()
            check(oldPrivate.engineProfileState.isDestroyed && deferredProvider.released.count == 2,
                  "Native window closure retries incomplete private cleanup")
            deferredPool.reconcileRetiredProfiles()
            check(deferredProvider.released.count == 2, "Completed private destruction is not requested again")
            let freshRequest = Task { @MainActor in try await deferredPool.acquire(ap) }
            await wait { deferredProvider.privates.count == 3 }
            let freshPrivate = FixtureProfile(try policy.url(for: ap), privateMode: true)
            deferredProvider.privates[2].1(.success(freshPrivate))
            let freshLease = try await freshRequest.value
            check(freshLease.profile === freshPrivate, "A genuinely new private profile can start after old-session destruction")
            freshLease.close()
            deferredPool.shutdown()
        }
        do {
            let duplicateProvider = FixtureProvider(), duplicateAuthority = FixtureAuthority(); duplicateAuthority.allowed = [a,ap]
            let duplicatePool = try EngineProfilePool(provider: duplicateProvider, authority: duplicateAuthority, root: root)
            let request = Task { @MainActor in try await duplicatePool.acquire(ap) }
            await wait { duplicateProvider.regular.count == 1 }
            duplicateProvider.regular[0].1(.success(FixtureProfile(try policy.url(for: a))))
            await wait { duplicateProvider.privates.count == 1 }
            let current = FixtureProfile(try policy.url(for: ap), privateMode: true)
            duplicateProvider.privates[0].1(.success(current))
            let lease = try await request.value
            let distinct = FixtureProfile(try policy.url(for: ap), privateMode: true)
            duplicateProvider.privates[0].1(.success(distinct))
            check(distinct.engineProfileState.isDestroyed && lease.profile === current && !current.engineProfileState.isDestroyed,
                  "A duplicate success retires only its unowned private result")
            lease.close()
            let failed = Task { @MainActor in try await duplicatePool.acquire(ap) }
            await wait { duplicateProvider.privates.count == 2 }
            duplicateProvider.privates[1].1(.failure(EngineProfileError.unavailable))
            do { _ = try await failed.value } catch {}
            let late = FixtureProfile(try policy.url(for: ap), privateMode: true)
            duplicateProvider.privates[1].1(.success(late))
            check(late.engineProfileState.isDestroyed, "A success after a failed callback still retires its private result")
            duplicatePool.shutdown()
        }
        do {
            let orphanProvider = FixtureProvider(), orphanAuthority = FixtureAuthority(); orphanAuthority.allowed = [a,ap]
            let orphanPool = try EngineProfilePool(provider: orphanProvider, authority: orphanAuthority, root: root)
            let oldPrivate = Task { @MainActor in try await orphanPool.acquire(ap) }
            await wait { orphanProvider.regular.count == 1 }
            orphanProvider.regular[0].1(.success(FixtureProfile(try policy.url(for: a))))
            await wait { orphanProvider.privates.count == 1 }; oldPrivate.cancel()
            do { _ = try await oldPrivate.value } catch {}
            let newPrivate = Task { @MainActor in try await orphanPool.acquire(ap) }
            await wait { orphanProvider.privates.count == 2 }
            var orphan: FixtureProfile? = FixtureProfile(try policy.url(for: ap), privateMode: true)
            weak var releasedOrphan: FixtureProfile?
            releasedOrphan = orphan
            orphanProvider.privates[0].1(.success(orphan!))
            check(orphanProvider.released.isEmpty, "A stale private result is protected while a replacement may use it")
            orphan!.engineProfileState.isDestroyed = true; orphan = nil
            let cleanupTrigger = try await orphanPool.acquire(a); cleanupTrigger.close()
            check(releasedOrphan == nil, "A destroyed quarantined profile is released from the pool")
            newPrivate.cancel(); do { _ = try await newPrivate.value } catch {}
            orphanPool.shutdown()
        }
        for available in [true, false] {
            let lateProvider = FixtureProvider(), lateAuthority = FixtureAuthority(); lateAuthority.allowed = [a,ap]
            lateProvider.destroysOnRelease = false
            let latePool = try EngineProfilePool(provider: lateProvider, authority: lateAuthority, root: root)
            let request = Task { @MainActor in try await latePool.acquire(ap) }
            await wait { lateProvider.regular.count == 1 }
            lateProvider.regular[0].1(.success(FixtureProfile(try policy.url(for: a))))
            await wait { lateProvider.privates.count == 1 }
            latePool.shutdown()
            do { _ = try await request.value } catch {}
            lateProvider.isAvailable = available
            var late: FixtureProfile? = FixtureProfile(try policy.url(for: ap), privateMode: true)
            weak var releasedLate: FixtureProfile?
            releasedLate = late
            lateProvider.privates[0].1(.success(late!)); late = nil
            check(releasedLate == nil && lateProvider.released.count == (available ? 1 : 0),
                  "Shutdown relinquishes a late private result with provider available=\(available)")
        }
        authority.allowed.remove(a)
        check(leaseA.profile == nil, "Authority loss revokes an existing regular lease")
        authority.allowed.insert(a)
        physicalA.engineProfileState.isDestroyed = true
        check(leaseA.profile == nil, "Destroyed engine profiles cannot remain usable through a lease")
        leaseA.close(); leaseB.close()
        _ = try pool.evictStorage(b.storageID)
        let pending = Task { @MainActor in try await pool.acquire(b) }
        await wait { provider.regular.count == 5 }
        pool.shutdown()
        do { _ = try await pending.value; check(false,"Shutdown resumes pending callers and closes the pool") } catch { check(true,"Shutdown resumes pending callers and closes the pool") }
        provider.regular[4].1(.success(FixtureProfile(try policy.url(for: b))))
        do { _ = try await pool.acquire(b); check(false,"A late shutdown callback cannot reopen profile access") } catch { check(true,"A late shutdown callback cannot reopen profile access") }
        check(provider.released.count == 1, "Regular profiles are never passed to private-release teardown")
        print("\(checks) profile checks, \(failures) failures")
        exit(failures == 0 ? 0 : 1)
    }
}
