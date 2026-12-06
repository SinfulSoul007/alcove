# Native Primary Windows Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Use the existing browser application/window/menu orchestration with actual owned Chromium windows, preserving WebKit behavior and native close ownership.

**Architecture:** Add an injected primary-window provider and explicit registration/close/event callbacks. The actual Chromium provider creates the existing empty native session, registers its logical lease, then mounts ChromiumWindowPresentation. Metadata/profile binding and public entry activation remain separate gates.

**Tech Stack:** Swift, AppKit, SwiftUI, Combine, BrowserCore, pinned public ArdiaCore.

**Spec:** `docs/superpowers/specs/2026-12-04-native-primary-windows.md`

## Global Constraints

- macOS 14 minimum. Actual Chromium implementation remains under canImport(ArdiaCore).
- Capture one immutable application engine; no WK fallback or guessed storage keys.
- Preserve native NSWindow delegate, content, close implementation and foreign subviews.
- Release registered logical leases only on confirmed close, not request or temporary unavailability.
- Native close veto is inside EngineNativeEvents; host event handling leaves native delivery.
- No host GUI/app/engine execution, signing bypass, sandbox or runtime weakening.
- Public main.swift stays WebKit until all remaining activation gates are qualified.

## Review Focus

- UI mount failure after native registration must not drop a physically live writer/lease.
- Metadata/reopen arriving during deferred close cleanup must not revive a closed native window.
- One failed restored window must not leak other unpresented restoration leases.
- CmdW before profile/source attachment must close the window without deleting saved tabs.
- Shutdown/stale notifications must not clear engine-owned content or affect a replacement registration.

---

### Task 1: Native primary-window provider, registry and menu boundary

**Files:**
- Create: `Sources/Browser/BrowserPrimaryWindows.swift` — provider/callback contract and focused primary creation helpers.
- Create: `Sources/Browser/ChromiumPrimaryWindows.swift` — actual runtime/presentation owner and native observations.
- Modify: `Sources/Browser/BrowserAppDelegate.swift` — immutable engine/store creation, registry routing, creation callers, close/cleanup.
- Modify: `Sources/Browser/ChromiumWindows.swift` — host close-veto hook inside native delivery.
- Create: `scripts/BrowserNativePrimaryWindowChecks.swift` — meaningful AppKit integration checks.
- Modify: `scripts/BrowserStoredPageChecks.swift`, `scripts/build.sh` — include/run new checks in existing source mode.

**Interfaces:**
- `BrowserPrimaryWindowEvent`: becameKey, resignedKey, moved, resized, closed.
- `BrowserPrimaryWindowCallbacks`: main-actor `register: (NSWindow) throws -> Void`, `shouldClose: (NSWindow) -> Bool`, `changed: (NSWindow, BrowserPrimaryWindowEvent) -> Void`.
- `BrowserPrimaryWindowProviding`: `engine: BrowserPageEngine`, `createWindow(store: BrowserStore, updates: UpdateController, callbacks: BrowserPrimaryWindowCallbacks) throws -> NSWindow`, `owns(_ window: NSWindow, store: BrowserStore) -> Bool`, `retireWindow(_ window: NSWindow)`, `shutdown()`.
- Distinguish `canPresent(_ window: NSWindow, store: BrowserStore) -> Bool`
  from physical `owns`, and expose cached `hasConfirmedClose(_ window: NSWindow)`
  for a writer-preserving handoff before saved restoration.
- `ChromiumPrimaryWindows.init(runtime: ChromiumApplicationRuntime)` implements that contract, with immutable .chromium role and exact entry identities.
- Extend AppDelegate's existing initializer with optional `primaryWindows` provider and optional main-actor `(Bool, BrowserPageEngine) -> BrowserStore` creator. Defaults preserve current behavior. Retain a last primary-creation error for startup handling.
- `makePrimaryWindow(_:owner:lease:) throws -> NSWindow` registers before native mounting; creation callers distinguish registered/unregistered failures.
- `ChromiumWindowSurface.shouldClose`: optional main-actor `(NSWindow) -> Bool`; host veto and existing closeRequested publication share native delivery.
- `runBrowserNativePrimaryWindowChecks(root:key:check:) async throws` joins the existing source check harness; test helpers never load Chromium.

- [x] Write failing integration checks: normal/private immutable role and no WK
  allocation; metadata-waiting/unbound CmdW; exact active backend; engine delegate/
  content/foreign view preservation; close cancellation/confirmation; failures
  before/after registration; restoration batch failure; immediately stale closed
  window lookup; queued notification validation; idempotent terminal cleanup.
  Compile/run the RED on disposable workers; host compilation only. Preserve
  compilation RED versus behavior RED scope explicitly.
- [x] Implement provider contract and move primary creation into its focused
  helper. Validate exact registration and retain registered failures until close.
  Handle restored entries independently and record creation errors.
- [x] Route immutable engine/store creation, active backend, native unbound CmdW,
  confirmed-close source detachment, stale ownership lookup and terminal cleanup.
  Leave the existing WK initial-focus/Peek/Quick/fullscreen paths intact.
- [x] Implement actual Chromium provider using createStartupWindow and
  ChromiumWindowPresentation, a tracked entry and cached close confirmation.
  Install observers before registration; forward queued events after delivery;
  close veto stays in delivery. Never replace native delegate/content or force close.
- [x] Run `bash scripts/build.sh stored-page-source-test --compile-only` locally,
  expecting compiler exit0 and unchanged inputs. Execute that source mode, real
  WK routing and native fullscreen checks on macOS15/26 workers, expecting all
  original plus new assertions and no failures. Run existing Core ownership suites.
- [x] Compile the complete actual Chromium consumer against authenticated engine
  inputs using `scripts/verify-chromium-page-backend.py`, expecting all3 stages0
  and all new consumer sources included/unchanged; never execute it on host.
- [x] Request one fresh whole-change review, address material findings with
  observed RED→GREEN, verify, commit/push and authenticate exact CI artifacts.
  Record remaining native/browser/runtime/release gates without a completion claim.

Development checkpoint: `b7aabdbac47091e68a87ed03f0e14004a3861921` pushed to
`feature/chromium-primary-windows` and exact remote SHA verified. Three material
review findings reproduced as eight failures, then passed in one fix pass.
Authenticated qualification combines unchanged-production Core/native compiler
CI 47360807943 with final source/WebKit/fullscreen CI 47361732349: each OS
325 Core + 163 source + 15 WebKit + 15 fullscreen assertions, and all three
actual native compiler/link stages with 167 consumer sources/220 inputs. The VM
independently passed 163/0. This completes this component's plan; native runtime,
full-browser and release qualification remain separate work. See the scoped
verification record in `docs/verification/2026-12-04-native-primary-windows.md`.
