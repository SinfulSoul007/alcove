# Native Profile Binding Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans inline. Steps use checkbox (`- [x]`) syntax.

**Goal:** Bind persisted normal and independent private profile scopes to the existing native windows and stored-page source.

**Architecture:** Metadata state observers drive one coordinator; a required runtime interface supplies authority, window binding and source ownership. The actual adapter uses the qualified application/profile pool and creates no guessed profile or second engine.

**Tech Stack:** Swift, Foundation/Darwin, AppKit, BrowserCore, pinned ArdiaCore.

**Spec:** `docs/superpowers/specs/2026-12-04-native-profile-binding.md`

## Global Constraints

- macOS14 minimum; actual adapter under canImport(ArdiaCore); publicmainWK.
- No host GUI/app/engine execution; Foundation/compile-only host, AppKit CI/VM.
- One pool/runtime; exact persisted UUIDs; no metadata format change or cookie migration.
- Fresh private IDs exclude zero and all known normal IDs; fresh-directory allocation tries at most64 UUIDs.
- All acquisition/source/UI mutation outside EngineNativeEvents; immediate cache revocation.
- Never reuse a private parent while leases, requests or undestroyed retired contexts remain.
- Native navigation/profile erasure/transfer/services/extension/runtime/paint/package gates remain explicit.

## Review Focus

- Metadata unlock/save failure or pending-operation changes during a delayed profile load.
- A shared normal writer outliving its original physical window and being replaced after its last lease.
- Engine/window quit cancellation racing profile completion and a newer Space selection.
- Private parent directory/UUID collision or reuse while native destruction is delayed.
- Reentrant source attachment/ownership queries and stop without a native shutdown callback.

### Task 1: Authority state and safe transient parent primitives

**Files:** Create `Sources/Browser/BrowserProfileState.swift`, `Sources/BrowserCore/EngineTransientProfiles.swift`, `scripts/BrowserProfileStateChecks.swift`, `scripts/EngineTransientProfileChecks.swift`; modify BrowserStore, BrowserProfiles, BrowserNativeTabs, BrowserStoredPages, EngineApplication and build/check runners.

**Interfaces:**
- `BrowserStore.observeProfileState(_ callback: @escaping @MainActor () -> Void) -> UUID`, `removeProfileStateObserver(_:)`; callbacks see updated session/profile/writer state.
- `ProfileDataOperations.observe(_ callback: @escaping @MainActor () -> Void) -> UUID`, `removeObserver(_:)` after activeIDs mutation.
- `BrowserStore.nativeProfileBindingReady: Bool`, `nativeProfileAuthorityValid: Bool`, `suspendNativePagePreparation()` cancels preparation without dropping accepted retirement requests; defaulttrue preserves manual/legacy source consumers.
- `EngineApplication.evictStorage(_ storageID: UUID) throws -> Provider.Profile?` consumes the existing pool's retirement proof only while ready/outside delivery.
- `EngineTransientProfileDirectories.init(root: URL) throws`, `claim(excluding: Set<UUID>, makeID: () -> UUID = UUID.init) throws -> UUID`, `contains(_ id: UUID) -> Bool`, `validate(_ id: UUID) throws`; owns only freshly claimed canonical private parent directories and refuses root/replacement/symlink collisions. No recursive user-data deletion.

- [x] Write Foundation and AppKit checks before implementation; compile RED for new APIs. Existing API regression, if discovered, must fail as behavior first.
- [x] Implement atomic directory claim and the application eviction bridge, with64-attempt collision bound. Tests exercise existing directory, zero/collision, permissions, root/child replacement, live normal/private/pending/retired leases, no post-stop calls.
- [x] Implement post-value metadata/operation observers and preparation suspension. Test synchronous updated values, durable publication order, metadata loss/shutdown and preserved retirement requests.
- [x] Run `bash scripts/build.sh engine-transient-profile-test` on the host (Foundation only), expected all new assertions0 failures. Run `bash scripts/build.sh stored-page-source-test --compile-only` locally, expected exit0; actual AppKit state checks run in CI/VM. Preserve existing assertions and commit qualified task inputs.

### Task 2: Model/window profile coordinator

**Files:** Create `Sources/Browser/BrowserProfileBindings.swift`, `scripts/BrowserProfileBindingChecks.swift`; update source check runner/build.

**Interfaces:**
- `BrowserProfileWindowState`: open, closing, closed, unavailable.
- MainActor `BrowserProfileBindingRuntime: AnyObject`: `isReady`, `isAlive`; `observe(_:) -> UUID`, `removeObserver(_:)`; `publishStorage(_ ids: Set<UUID>) throws`; `windowState(ownerID: UUID, isPrivate: Bool) -> BrowserProfileWindowState`; `bind(_ binding: EngineWindowBinding, ownerID: UUID) async throws`; `source(ownerID: UUID, modelID: ObjectIdentifier, isPrivate: Bool) throws -> any BrowserPageSource`, `releaseSource(ownerID: UUID)`; `reservePrivateStorage(excluding: Set<UUID>) throws -> UUID`; `retirePrivateStorage(_ id: UUID)`; `reservedPrivateStorage: Set<UUID>`; `stop()`.
- `BrowserProfileBindings.init(runtime: any BrowserProfileBindingRuntime)`, `register(store: BrowserStore, ownerID: UUID) throws`, `retire(store: BrowserStore, ownerID: UUID)`, `stop()`; one entry per exact store/physical owner, normal domain frozen once.

- [x] Write controlled-timing tests using actual BrowserStore metadata and the production application/profile/window sessions. New coordinator missing API compile RED first.
- [x] Implement atomic account authority, writer-domain checks, independent transient private assignment, lazy target bindings and generation validation; consume Task1 observers/eviction.
- [x] Attach only the exact source/owner and resume preparation after valid binding. Preserve existing source through cancellable closes; confirmed closure/replacement invalidates only that entry. Stop removes observers and issues no dead-engine calls.
- [x] Prove delayed/failed unlock, save failures, pending clear/delete, multiple normal projections, private without normal key, swapped owner/source, out-of-order loads, native delivery deferral, close/quit cancellation and terminal cleanup. Expect all old213 plus new source assertions0 failures in disposable Macs/VM.

### Task 3: Actual Chromium binding adapter and provider wiring

**Files:** Create `Sources/Browser/ChromiumProfileBindings.swift`; modify ChromiumPrimaryWindows, ChromiumApplicationRuntime, native compiler verifier and documentation.

**Interfaces:**
- `ChromiumProfileBindingsRuntime.init(runtime: ChromiumApplicationRuntime)` conforms to Task2 runtime protocol; one source per normal writer model, separate private sources, transient parent reservations/retired slots.
- Actual PrimaryWindows owns one `BrowserProfileBindings`; registers only after physical registration and mounted root, retires exact entries after confirmed closure, stops at existing provider shutdown.

- [x] Implement actual application registration/bind/source forwarding and safe private slot reuse after Task1 eviction succeeds; no defaultProfile or opaque substitute APIs.
- [x] Compile/link the actual complete consumer with pinned framework:3 exits0, all new sources/input hashes unchanged, no engine execution.
- [ ] Run focused macOS15/26 profile/state/source/WK/fullscreen/Quick/extension/output regressions; authenticate source/artifacts/exits.
- [ ] One fresh whole-change review. Regrade findings by user effect; one observedRED-to-GREEN fix pass for material issues, defer minors explicitly.
- [ ] Commit/push a qualified development checkpoint, preserve productionCI/publicWK and full goal; retain evidence and exact remaining native runtime/release gates.
