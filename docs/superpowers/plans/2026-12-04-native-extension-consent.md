# Native Extension Consent Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans inline. Steps use checkbox (`- [x]`) syntax.

**Goal:** Connect Chrome extension-install review to exact normal-profile native pages through the real SDK.

**Architecture:** Extract the proven coordinator into a shared consent broker, preserve permission APIs, add a typed install facade and native sheet, then consume actual SDK callbacks with the existing page/profile/metadata/mount fences.

**Tech Stack:** Swift, Foundation, AppKit, BrowserCore, authenticated pinned ArdiaCore.

**Spec:** `docs/superpowers/specs/2026-12-04-native-extension-consent.md`

## Global Constraints

- macOS14; host Foundation-only runtime and compile-only; AppKit VM/CI, no host app/vendor-engine execution.
- Actual Ardia pin4a1798f6c0b6fed46834c88ca51e9c8c278074c2, actual resolveExtensionInstallPrompt:accepted:; no invented APIs or install bypass.
-64 pending/4096 terminal IDs; exact normal profile/page/document/attachment/writer/held lease/window/visible mount; leave native callbacks for native queries/UI/replies.
- Preserve original84 permission tests and remember semantics; all warning fields retained or cancel, parser bounds copied exactly from spec.
- The callback tab is a current presentation anchor for profile-wide approval, not request-creation document provenance. A same-profile manager anchor is permitted; missing/private/unbound target cancels; no focused/default fallback. Public main WebKit, no security/signing/Keychain/policy changes or new DMG.

## Review Focus

- The callback profile is GetOriginalProfile of an OTR page, so its normal-looking profile alone must never permit private installation.
- Permission and install requests target one window while another sheet opens/ends during presentation teardown.
- The install resolver synchronously creates/closes a window or submits another prompt after its reply token is consumed.
- A manager/CRX prompt has no tab or a replaced page while its original profile remains alive.
- A warning list contains localized multiline text, empty entries or excessive input; no capability warning may silently disappear.

### Task 1: Shared broker and typed extension requests

**Files:** Create Sources/BrowserCore/EngineConsentRequests.swift, EngineExtensionConsent.swift and scripts/EngineExtensionConsentChecks.swift; modify EnginePermissions.swift and scripts/build.sh.

**Interfaces:**
- `EngineConsentRequests<Choice: Equatable, Surface: AnyObject>` with `Target = EnginePermissionTarget<Surface>`, `Cancel = @MainActor () -> Void`, `Presentation = @MainActor (Target, @escaping @MainActor (Choice) -> Void) -> Cancel?`.
- Init consumes cancellation choice, isReady/isAlive/schedule, resolver `(String, Choice, Bool /*isPrivate*/) -> Void`. `receive(id:String,presentation:Presentation?,locate:@MainActor () -> Target?)`, dismiss/reconcile/stop/pendingCount. Presentation nil cancels malformed valid-ID input.
- Existing EnginePermissionRequests remains its exact public facade and maps private flag to remember; existing request parsing unchanged; the reviewed target gains optional profileName with a nil default so existing website callers remain valid.
- `EngineExtensionConsentRequest(dictionary:)`: requestID, extensionID, name, version, kind, warnings; requestID(in:) separately extracts valid request identity. `EngineExtensionConsentKind` install/reEnable/permissions/remote/repair. `EngineExtensionConsentChoice` install/cancel.
- `EngineExtensionConsentRequests<Surface>` receives dictionary plus deferred locate, presents typed request, resolves `(String,Bool accepted)`, refuses private targets. Same lifecycle methods as permission facade.

- [x] Write Foundation checks for new public interfaces and observe compile RED with `bash scripts/build.sh extension-consent-test`.
- [x] Extract the existing coordinator without changing its lifetime/queue semantics; add parser/facade. Test every decoder bound/type, distinguish both IDs, preserve all warnings/order and allow warning-free installs without inventing trust claims. Run the original permission84 checks unchanged.
- [x] Exercise default/cancel/private/unknown/unbound, FIFO/multiple windows, unrelated sheets, duplicates/stale scope, callback delivery, teardown/final-query cancellation, overflow, terminal drain before retired cleanup, shutdown and resolver reentrancy. Run `bash scripts/build.sh extension-consent-test` and `permission-test`, expected0 failures. Commit.

### Task 2: Native UI, exact profile and SDK composition

**Files:** Create BrowserExtensionConsentPrompt.swift, ChromiumExtensionConsent.swift and scripts/BrowserExtensionConsentChecks.swift. Modify ChromiumPrimaryWindows.swift, ChromiumApplicationUIEvents.swift, source runner/build, actual SDK probe/verifier and verification doc.

**Interfaces:**
- Native prompt `makeAlert(request,profileName:)` is normal-only through valid targets, showing the exact bound profile name, extension name/id/version and complete localized warnings. Cancel/Escape safe default; action labels match kind, no publisher/store verification claim or icon decoding.
- `ChromiumPrimaryWindows.extensionConsentLocator(for tab:ArdiaCoreTab?,profile:ArdiaCoreProfile) -> ChromiumPermissionRequests.Locator?`. Share existing page-consent target implementation and add exact required normal profile, with final cache-only fences preserved. Existing permissionLocator API remains unchanged.
- `ChromiumExtensionConsent` consumes actual callback and calls real resolveExtensionInstallPrompt(id,accepted:), outside delivery. Application events own/stop service, consume install prompt once; retain install-failure forwarding to existing services.

- [x] Write native alert/scope checks and actual SDK compile probe; observe compile RED on new APIs. Reproduce any existing-API wrong-profile authorization behavior before its fix if reachable through production shared helpers.
- [x] Implement exact normal profile route and UI; reject private/nil/unbound/moved/replaced/closed scope and lost lease/document. Preserve warning order and every entry in a selectable scroll area. Refuse unrelated sheets and cancel only the owned sheet. Observe all existing revocation sources; no untagged-failure cancellation of another install.
- [x] Run host full source compile-only and actual pinned SDK compile/link; run native source checks and directly inspect UI in the VM. Expected exits0, original and new checks0 failures, frozen inputs and real resolver/service symbols. No vendor-engine runtime claim.
- [x] One fresh whole-change review (before final hosted qualification so fixes enter final source); one material RED-to-GREEN fix pass, explicitly defer minors. Run affected macOS15/26 qualification, authenticate every selected exit/assertion/original archive/input, restore production CI and compare final product bytes to qualified commit. Commit/push/sync clean VM; archive evidence and only then remove this plan workspace. Full browser/marketplace/release goal stays active.
