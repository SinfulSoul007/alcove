# Native Extension Controls Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans inline. Steps use checkbox (`- [x]`) syntax.

**Goal:** Add an actual native extension action menu and Chromium popup presentation bound to the original page/profile/window.

**Architecture:** Foundation action-state/URL/size rules and an owned-resource lifecycle underpin an AppKit popover. Native composition reads the verified catalog and actual tab selectors, with a distinct toolbar provider and deferred engine callback route.

**Tech Stack:** Swift/Foundation/AppKit, BrowserCore, actual pinned ArdiaCore.

**Spec:** docs/superpowers/specs/2026-12-04-native-extension-controls.md

## Global Constraints

- macOS14, host Foundation-only/compile-only; AppKit and native engine VM/CI only. Existing actual SDK pin4a1798f6c0b6fed46834c88ca51e9c8c278074c2. No host vendor execution or changed signing/security boundary.
- Exact original normal profile/page/source attachment/mount/writer+held lease/document/owner/window/path. No focus/default/WK fallback. max4096 unique native IDs, title16384/badge1024/popup8192 UTF8 bytes, real Boolean. No icon decoding.
- One popup per window, every create/show/observe/retire reentrant. Cleanup off native callback stack, exact once including orphan returned after stop. Synchronous callback ack only queues captured work.
- Default popup360x420, clamp25..800x25..600 and screen bounds. Actual owned NSPopover/native extension view, no engine-window/tab delegate replacement.
- Original138 catalog/94 consent/84 permission assertion files unchanged. Full goal active, public main remains WK, no native DMG/installed runtime/uBlock completion claim.

## Review Focus

- Metadata getters/native action reenter page/profile/anchor replacement; before-call and final cached checks must revoke stale authority (Task3 integration checks).
- Resource creation or observation callback closes/replaces a session before returning a handle; no orphan leaks or duplicate close (Task1).
- Malformed action data opens a foreign extension or numbers masquerade as Boolean; no lossy partial registry/state (Task1).
- Popover host owns only newly created extension content and survives native close, Escape/window loss/reentrant cleanup (Tasks1/2).
- Synchronous popup acknowledgement, actual engine's pending browser+extension key and delayed native cleanup differ from fixture behavior (Task3 actual composition and explicit installed-runtime gate).

### Task 1: Action metadata and owned view lifecycle

**Files:** Create Sources/BrowserCore/EngineExtensionActions.swift and EngineExtensionViewSession.swift; scripts/EngineExtensionActionChecks.swift. Modify scripts/build.sh.

**Interfaces:**
- EngineExtensionActionState: Equatable,Sendable: extensionID/title/badgeText:String,popupURL:String?,enabled:Bool; static decode(_ values:[String:Any],extensionIDs:[String]) throws -> [String:Self]; static popupURL(_ value:String,extensionID:String) -> String? (empty handled by decoder). Invalid input throws EngineExtensionCatalogFailure.invalidReply; empty actual state is valid. menuTitle(fallback:String)->String.
- EngineExtensionPopupSize: Equatable,Sendable: width,height:Double; init(preferredWidth:Double,preferredHeight:Double,availableWidth:Double=800,availableHeight:Double=600).
- @MainActor EngineExtensionViewSession<Resource:AnyObject>: Cancel=@MainActor()->Void; init(isCurrent:@escaping()->Bool,observe:@escaping(@escaping()->Void)->Cancel,create:@escaping()->Resource?,show:@escaping(Resource)->Bool,dismiss:@escaping(Resource)->Void,retire:@escaping(Resource)->Void,schedule:@escaping(@escaping()->Void)->Void). start(),reconcile(),close(),resourceClosed(),isClosed:Bool. start schedules deferred open; reconcile coalesces deferred validation; close revokes synchronously before deferred independent cleanup. deinit retires owned resource independently. All closure arguments MainActor.

- [x] Write grammar/URL/size/session behavior checks and build mode; run bash scripts/build.sh engine-extension-action-test. Expected missing production APIs RED.
- [x] Implement the exact bounded fields/URL/size and lifecycle contracts. Test actual lifecycle with test resources and a controlled scheduler; record external create/show/retire outcomes, not mocked framework behavior. Expected zero failures for every specified race and boundary.
- [x] Run original catalog/consent/permission plus action suites; compare original tests to2fbdafa. Expected0 failures. Commit/task-done.

### Task 2: AppKit popup presenter

**Files:** Create Sources/Browser/BrowserExtensionPopup.swift; scripts/BrowserExtensionPopupChecks.swift; modify scripts/build.sh.

**Interfaces:**
- @MainActor BrowserExtensionPopup:NSObject,NSPopoverDelegate: init?(anchor:NSView,content:NSView,preferredSize:NSSize,onClose:@escaping()->Void); show()->Bool; resize(_ size:NSSize); close(); isShown:Bool; contentSize:NSSize. Own only supplied unparented content; anchor is weak and must remain in its original visible window, no hidden/closed target. onClose fires once and content is removed on dismissal, failed show or explicit close. Use Core size helper.

- [x] Write real AppKit presenter checks and mode extension-popup-test; compile-only host (no execution) and run in VM. Expected missing API RED. Fixture does not run vendor engine.
- [x] Implement actual transient NSPopover and content sizing/removal/delegate lifecycle. VM checks include replacement/double close/anchor loss/hidden window/resize boundaries. Expected0 failures; no live test windows retained.
- [x] Host full source compile-only and VM source tests; commit/task-done using actual VM evidence and frozen source equivalence if AppKit cannot run on host. Expected0.

### Task 3: Actual native controls and toolbar composition

**Files:** Create Sources/Browser/ChromiumExtensionControls.swift; modify ChromiumPrimaryWindows.swift, ChromiumStoredPages.swift, ChromiumApplicationUIEvents.swift, BrowserStore.swift, ExtensionControls.swift; actual SDK probe/verifier; .github/workflows/native-extensions.yml; docs/verification/2026-12-04-native-extension-controls.md.

**Interfaces:**
- @MainActor BrowserNativeExtensionControlling:AnyObject { func register(anchor:NSView,store:BrowserStore); func open(from anchor:NSView,store:BrowserStore); func cancel(from anchor:NSView) }. BrowserStore weak nativeExtensionControls:(any BrowserNativeExtensionControlling)?. ExtensionControls.Coordinator routes chromium here and never into WK methods, dismantle cancels original anchor.
- ChromiumStoredPages.cachedExtensionPage(tabID:UUID,ownerID:UUID)->ArdiaCoreTab? reads cache only and requires permissionTicket. ChromiumPrimaryWindows owner controls service supplies exact original native page/window/cached catalog locator for its registered store and anchor. Per-window session and anchor request identity, no other-window lookup fallback.
- ChromiumExtensionControls(runtime:ChromiumApplicationRuntime,windows:ChromiumPrimaryWindows) owns actual action menu/popup resources, cached locator capture, async catalog cancellation and native callbacks. open/cancel implement protocol; receivePopup(_ payload:[String:Any],page:ArdiaCoreTab)->Bool queues exact callback page; retire(window:NSWindow),stop(). Actual selectors actionStates(forExtensions:),executeExtensionAction,window.openExtensionView(...kind:"popup"), preferredSize/view/delegate/closeNow compile against published imports; use real Swift import names observed by probe.
- PrimaryWindows creates/assigns provider before BrowserUI mount, revokes/retire on exact window retirement and shutdown. ApplicationUIEvents first offers popup to native controls; unsupported callback may delegate only when host never accepted it. Existing mandatory services stay required.

- [x] Add actual SDK composition probe for provider/owner/button route and real selectors; run actual verifier before implementation. Expected missing API RED, no host execution.
- [ ] Implement exact typed registry/action reads, menu ordering/state/loading/error/cancellation, user action and deferred programmatic popup paths; bind owned native popup tab with an unowned delegate and reentrant Core session; original source window/profile, native close/resize, close-after-shutdown checks. Add UI/source integration tests with injected real presentation/ownership seams where genuine engine is unavailable. Expected Core/AppKit regressions0 and real SDK all3 stages0 with frozen input hashes.
- [ ] Full affected source/UI/Core modes in VM and macOS15/26 hosted qualification. One fresh whole-change review, one material TDD fix pass, deferred minors/rulings recorded. Expected all selected assertions0, original artifact digests/worker files/input pins authenticated.
- [ ] Add persistent macOS15/26 native Core and popup/source checks in native-extensions.yml so regular updates retain this coverage. Restore exact preexisting ci.yml, final product equality to qualified source, commit/push/sync clean VM. Archive only this plan scratch. Full browser/marketplace/uBlock/runtime/release gates remain active.
