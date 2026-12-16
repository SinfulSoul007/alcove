# Native Extension Keyboard Actions Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans inline. Steps use checkbox (`- [ ]`) syntax.

**Goal:** Run actual native extension keyboard actions through the original source's validated action and owned popup path.

**Architecture:** Add a distinct deferred shortcut request to the existing production coordinator; reuse original-target catalog/action/resource ownership and keep programmatic global pending semantics separate. Actual Ardia facade/primary-window/delegate composition handles accepted callbacks before the required real-service fallback.

**Tech Stack:** Swift/Foundation/AppKit,BrowserCore,actual pinned ArdiaCore.

**Spec:** docs/superpowers/specs/2026-12-04-native-extension-shortcuts.md

## Global Constraints

- macOS14; host Foundation CLI/compile-only; AppKit runtime VM/CI only. Pin4a1798f6c0b6fed46834c88ca51e9c8c278074c2 unchanged. No host vendor execution/signing/security change/public native activation/new DMG.
- Exact original normal source/page/window/profile/anchor/attachment/selection/writer/lease/mount; no later-focus/default/private/WK fallback. Existing64 queued bound and32-character a–p native IDs. Absolute8-second eligibility deadline from callback receipt; shown popup independent lifetime.
- Reuse production orchestration,actual published selectors and Core resource session. Programmatic popup executes0 actions; accepted shortcut executes1 after successful validation. Native pending promise supersession remains programmatic-only.
- Original4 regression files unchanged; preserve existing20 production request assertions. Full marketplace/uBlock/Arc UI/regular-release goal stays active.

## Review Focus

- A shortcut callback reenters another native callback while executing/creating: exact entry identity and independent orphan cleanup prevent stale show or duplicate action (Task1).
- Native getter/argument preparation revokes anchor/key/source after earlier checks: actual adapter's final live gate prevents activeTab/action dispatch (Tasks1/2).
- Programmatic global pending promise interacts with a shortcut in another window: neither route clears or globally revokes unrelated ownership (Task1).
- Deadline expires before deferred delivery or catalog completion but timer has not run: no late native action,lookup or popup (Task1).
- An accepted callback reaches the service fallback or a rejected one is swallowed: actual delegate route/selector probe must preserve single ownership and browser key reservation (Task2).

### Task 1: Deferred source-bound shortcut actions

**Files:** Modify Sources/Browser/BrowserNativeExtensionRequests.swift,scripts/NativeExtensionRequestChecks.swift,scripts/build.sh. Create scripts/NativeExtensionRequestFixtures.swift,scripts/NativeExtensionShortcutChecks.swift.

**Interfaces:**
- BrowserNativeExtensionRequests.receiveShortcut(_ payload:[String:Any],page:AnyObject)->Bool and registerShortcut(anchor:NSView,store:BrowserStore). Separate weak store/window-anchor registrations from toolbar registrations; cached source may match only its exact original current registered anchor. Native callbacks prefer owned window anchor,menu clicks keep their toolbar source.
- Add optional `now:@escaping @MainActor()->ContinuousClock.Instant={.now}` init parameter; all receipt/deadline eligibility/markPresented uses that same clock value. Existing initializers remain source-compatible.
- Distinct private Request.shortcut(String,ContinuousClock.Instant); same8s deadline lifetime as queued popup,only Request.popup populates pendingPopup. In loaded(catalog),enabled shortcut calls existing perform(id,entry:),which retains actual user action/popup validation.
- Shared RequestFixture moved without removing original20 assertions. Extra fixture controls live clock,delivery/source/catalog/action/outcome/preparation hooks and captures actual external action/resource gates. This is injected native boundary behavior,not a duplicate production coordinator or fake Ardia module.

- [x] Write native-extension-shortcut-test mode and tests before product behavior. Compile-only to observe missing receiveShortcut/clock APIs; write temporary API baseline only if needed to observe real behavioral failures in VM. Never execute AppKit on host.
- [x] Observe failures for accepted cached-only receipt and enabled/none/popup action; no execution for disabled/blocked/absent/unregistered/private/stale/hidden/expired sources; execute once,repeat replacement,preparation reentrancy,A–B–A,exact8s expiry,changed popup,shown lifetime and all programmatic-slot interactions. Expected missing/old behavior RED; original20 run unchanged.
- [x] Implement distinct shortcut receipt/deadline/loaded action routing using existing source and ownership gates. Run shortcut/request fixtures in VM to GREEN; host compile-only and relevant Core clock checks. Expected all new+original20 assertions0; no native callbacks perform getters or UI before deferred queue drains. Include keyboard/programmatic actions with hidden/unregistered sidebar toolbar,old window anchor replacement/cancellation and independent toolbar teardown. Commit/task-done.

### Task 2: Actual engine route and lasting qualification

**Files:** Modify Sources/Browser/ChromiumExtensionControls.swift,ChromiumPrimaryWindows.swift,ChromiumApplicationUIEvents.swift,BrowserNativeWindowHost.swift;scripts/ChromiumProfileBindingCompileChecks.swift,verify-chromium-page-backend.py;.github/workflows/native-extensions.yml. Create scripts/NativeExtensionWindowAnchorChecks.swift,docs/verification/2026-12-04-native-extension-shortcuts.md.

**Interfaces:**
- BrowserNativeWindowHost.extensionShortcutAnchor:NSView? is a stored original root-owned1x1 transparent hitTest-nil/non-accessibility view,top/right inset24,position follows layout; unmount synchronously cancels exact provider registration before removing only owned content. Native owner registers it after mount; cached getter performs no native SDK or UI queries.
- ChromiumExtensionControls.registerShortcut(anchor:NSView,store:BrowserStore) forwards the window-owned registration. Actual cached native source factory accepts that exact anchor. Native callback source prefers window anchor; toolbar fallback preserved for older unmounted-source fixture contexts.
- ChromiumExtensionControls.receiveShortcut(_ payload:[String:Any],page:ArdiaCoreTab)->Bool delegates to production requests.
- ChromiumPrimaryWindows.receiveExtensionShortcut(_ payload:[String:Any],page:ArdiaCoreTab)->Bool routes only while owner active.
- ChromiumApplicationUIEvents.engine(_:extensionActionShortcut:tab:)->Bool first returns true for accepted original native owner,else exactly the existing required services delegate result. No new fake/default service.
- Actual composition probe calls concrete new facade/primary method; actual verifier checks receiveShortcut/receiveExtensionShortcut symbols and engine:extensionActionShortcut:tab: selector and records nativeExtensionShortcutSymbolsPresent=true. Existing183 consumer/253 input freeze stays complete,not weakened.

- [ ] Add actual SDK route probe before implementation and run real verifier. Expected missing concrete methods RED; no engine execution.
- [ ] Implement facade/owner/delegate route,persistent new test mode,verification doc. Run actual SDK all3 compile/link stages; require current source hash freeze and selectors GREEN. Preserve browser key reservation/named-command behavior and original callback fallback when unaccepted. Commit/task-done.
- [ ] Final new/old request,source361 plus actual host-anchor checks within shortcut mode,presenter22,routing18,menu11,action73,Core authority5,original catalog138/consent94/permission84/WK40 plus other affected UI/output/quick lifecycle modes in VM/hosted macOS15/26. One whole-change fresh review and one material TDD fix pass; record all declined behaviors/deferred minors/rulings. Authenticate original artifact digests/full per-worker source before/after/each exit/actual SDK inputs; restore exact normal ci.yml. Commit/push/remoteverify/clean VM sync and archive only this plan workspace. Full original goal remains active.
