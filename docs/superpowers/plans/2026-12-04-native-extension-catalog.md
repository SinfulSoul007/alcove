# Native Extension Catalog Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans inline. Steps use checkbox (`- [x]`) syntax.

**Goal:** Query the actual native installed-extension catalog through a verified C service export and exact normal-profile authority.

**Architecture:** Decode the real SDK reply into typed metadata. Reuse the existing scoped consent broker for query lifetime, add bounded thread-safe opaque reply tokens, then connect the actual published C ABI to a native page-bound owner.

**Tech Stack:** Swift/Foundation/AppKit, BrowserCore, actual pinned ArdiaCore and public C service ABI.

**Spec:** docs/superpowers/specs/2026-12-04-native-extension-catalog.md

## Global Constraints

- macOS14; host Foundation-only execution/compile-only; AppKit/engine VM or disposable CI, no host vendor execution.
- Ardia4a1798f6c0b6fed46834c88ca51e9c8c278074c2; published C typedef only, hard-coded ac_extensions_list and literal {}. Missing general dispatcher must not be called. No arbitrary command/symbol, event-sink replacement, mutation, WK registry or install bypass.
- Exact normal non-OTR bound profile/page/path with current mount/metadata writer/held lease/document epoch/owner/window, before native invocation and final UI delivery. No focused/default/private-parent fallback.
-32MiB reply,4096 entries,64 client queries/64 global raw tokens,15s timeout, monotonic nonzero unrecycled context tokens. Decoder bounds/types are exactly the spec; preserve complete represented metadata or reject the whole reply, ignore icon bytes.
- Original84 permission/94 consent checks unchanged. Full browser goal active, public main WebKit, no signing/Keychain/protection changes/new DMG or installed-engine claim.

## Review Focus

- Published header and actual prebuilt exports differ: the general dispatcher is absent; an arbitrary dlsym string must not become a command interface.
- C replies can be synchronous/off-thread/duplicated or arrive after timeout, cancellation, broker/owner teardown or engine exit.
- Native profile/path getters or metadata lease validation synchronously replace the original page/profile/model before the call or UI completion.
- One existing extension contains malformed/huge metadata, false-valued JSON numbers, duplicate identity/pin index or an unknown native state; no partial registry may be shown.
- Ready state/observer teardown/deadline callbacks reenter another query while the original result is retiring; no stale data or duplicate UI callback may escape.

### Task 1: Typed catalog and scoped query/reply lifetime

**Files:** Create Sources/BrowserCore/EngineExtensionCatalog.swift, EngineExtensionCatalogRequests.swift, EngineServiceReplyTokens.swift and scripts/EngineExtensionCatalogChecks.swift; modify scripts/build.sh. Extract only shared display-name validation from EngineExtensionConsent.swift if needed, keeping its tests unchanged.

**Interfaces:**
- EngineExtensionCatalogFailure: Error, Equatable, Sendable: cancelled, unavailable, invalidReply, tooLarge, busy, timedOut, engine(String).
- EngineExtensionCatalogReply: Equatable, Sendable: data(Data), failure(EngineExtensionCatalogFailure).
- EngineExtensionCatalog(data:Data) throws; entries:[EngineExtensionCatalogEntry]. Entry fields exactly mirror the spec, id/name/version/description/state/location:String, booleans as named, pinnedIndex:Int?, permissions/sites/errors:[String], siteAccess/optionsURL/homepageURL/path:String?.
- EngineExtensionCatalogScope<Profile:AnyObject>: failable init(profile:Profile,directory:String,isCurrent:@escaping @MainActor()->Bool), immutable profile/directory and an isCurrent closure. The per-query capability also checks its original host callback identity/stop/readiness after all source validators.
- EngineExtensionCatalogRequests<Profile:AnyObject>: Target=EnginePermissionTarget<EngineExtensionCatalogScope<Profile>>, Cancel=@MainActor()->Void. Init isReady, schedule, startTimeout(@escaping @MainActor()->Void)->Cancel, invoke(Scope,@escaping @MainActor(EngineExtensionCatalogReply)->Void)->Cancel?. Optional injected Decode(Data,@escaping Completion)->Cancel; production uses EngineExtensionCatalogDecoder2 workers/16 queued-or-running-or-ready records. load(locate:@escaping @MainActor()->Target?,complete:@escaping @MainActor(Result<EngineExtensionCatalog,EngineExtensionCatalogFailure>)->Void)->Cancel; stop/reconcile/pendingCount.
- EngineServiceReplyTokens.shared: register(@Sendable(Result<Data,EngineExtensionCatalogFailure>)->Void)->UInt?, take(UInt)->Handler?, cancel(UInt), receive(UInt,bytes:UnsafePointer<CChar>?), pendingCount. Handler is the same Sendable result closure. Shared global table max64; take atomically consumes; receive consumes before bounded copy; no pointer dereference of the token.

- [x] Write parser/coordinator/token tests first. Run bash scripts/build.sh extension-catalog-test. Expected missing new APIs compile RED.
- [x] Implement actual metadata grammar, shared broker adapter and raw token table. Tests assert exact fields/order, nullable values, all bounds, unknown fields/state, malformed scalar/array/bool/index/duplicates/UTF8, full failure instead of partial registry, valid opaque scope paths, private/no target refusal, deferred invoke/result, exact once, scope changes during cleanup/final validation, budgets, timeout and stop/deinit cleanup. Token tests race take/cancel off-thread, test synchronous reentrant registration, nil/empty/oversize/exact-limit C strings and late/duplicate cancellation with no payload read. Expected0 failures.
- [x] Run extension-catalog-test, permission-test and extension-consent-test. Expected all0 failures and original84/94 assertion sources unchanged. Commit; task-done uses these same commands.

### Task 2: Actual C ABI transport and native scope composition

**Files:** Create vendor/ardia-engine-services/ac_engine.h plus module.modulemap from exact published header, Sources/Browser/ChromiumExtensionCatalog.swift; modify ChromiumPrimaryWindows.swift, actual SDK probe/verifier and docs/verification/2026-12-04-native-extension-catalog.md.

**Interfaces:**
- ChromiumExtensionCatalog(runtime:ChromiumApplicationRuntime,locate:@escaping @MainActor(ArdiaCoreTab)->Locator?) owns the Core client. load(for page:ArdiaCoreTab,complete:...)->Cancel; stop(). Resolve only ac_extensions_list through imported ac_engine_call_t. Typed callback uses global EngineServiceReplyTokens and bounded copy, then hops to main actor. No native calls at init or on callback delivery.
- ChromiumPrimaryWindows.extensionCatalogLocator(for:ArdiaCoreTab)->(@MainActor()->Target?)? captures the existing cached page-consent locator and performs deferred real profile/path reads with final current checks. loadExtensionCatalog(for:complete:)->Cancel; shutdown stops owned catalog. Retain normal exact source/profile/path/mount/writer/held lease/document fences.
- Verifier imports actual vendored public header, authenticates its blob/SHA, freezes it/modulemap and checks actual image export ac_extensions_list plus full native catalog symbols/composition. The absent generic dispatcher is an explicit recorded compatibility fact, not a fabricated link target.

- [x] Add an actual SDK probe consuming the real new service/PrimaryWindows route and public typedef. Compile against the actual pin before implementation. Expected missing API/module RED.
- [x] Implement conditional actual transport and owner locator. Require nonprivate exact loaded profile/path and current original target before call; remove raw tokens on cancellation/timeout/stop; callback never dereferences context. No missing generic dispatcher or manager mutation/event sink. Expected Core tests remain0 and actual SDK all3 compile/link exits0 with frozen inputs.
- [x] Run host full source compile-only, original native source checks in VM, and all affected Core checks. Expected existing355 native assertions unchanged/0 and actual SDK exits0; no host vendor execution or real registry-runtime claim.
- [x] One whole-change review; one material TDD fix pass. Qualify selected affected macOS15/26 suites and original artifact/input authentication, restore exact normal CI, prove product bytes unchanged from qualified source, commit/push/sync clean VM and archive only this plan workspace. Full native controls/marketplace/runtime/browser goal stays active.
