# Native Tab Adoption Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans inline. Steps use checkbox (`- [x]`) syntax.

**Goal:** Preserve the live page and its account when an Arc-style normal-window tab is claimed by another window.

**Architecture:** Core sessions borrow the exact already loaded profile and adopt through a typed surface. Stored binding generations follow the physical move. Cached source location drives the real BrowserWindowGroup, including initial window claims and recovery.

**Tech Stack:** Swift, Foundation, AppKit, BrowserCore, authenticated pinned ArdiaCore.

**Spec:** `docs/superpowers/specs/2026-12-04-native-tab-adoption.md`

## Global Constraints

- macOS14; public mainWK; actual adapter under canImport(ArdiaCore).
- No host GUI/app/vendor-engine execution; Core Foundation/compile-only host, AppKit VM/disposable CI.
- Same writer/source, pool, normal privacy and exact storage/profile identity; independent private windows cannot share cookies by adoption.
- No new loader/default profile, URL load/reload/duplicate, SDK substitutes or security/signing weakening.
- Pure cached location cannot grant page commands; live native work leaves EngineNativeEvents.
- Metadata follows verified physical ownership; refuse unknown/busy states and preserve saved identities.

## Review Focus

- The source's final tab moves and closes its original window during SDK callbacks.
- Metadata or engine readiness disappears after native mutation but before binding publication.
- A newer selection or competing claim arrives during native ownership queries/callbacks.
- The destination has no profile binding, or a conflicting physical profile under the same logical ID.
- A new physical window mounts after its copied selection was requested, then closes before deferred completion.

### Task 1: Core synchronous adoption and binding generations

**Files:** Modify EngineWindows.swift, EngineStoredPages.swift, EngineWindowFixtures.swift and build.sh; create scripts/EngineTabAdoptionChecks.swift.

**Interfaces:**
- `EnginePageAdoption`: adopted, refused, busy.
- EngineWindowSurface `canAdopt(_ page: Page) -> EnginePageAdoption`, `adopt(_ page: Page) -> EnginePageAdoption`; default refuse for legacy surfaces.
- EngineWindowSession `canAdopt(_ page: Page, from source: Self, expected: PageContext) -> Bool`, `adopt(_ page: Page, from source: Self, expected: PageContext) -> EnginePageAdoption`.
- EngineStoredPages `canTransfer(_ binding: StoredPageBinding, to destination: Session) -> Bool`, `transfer(_ binding: StoredPageBinding, to destination: Session) throws -> StoredPageBinding`.
- A pending move's new binding is cache identity only; `resolve`/presentation retain existing physical-authority checks. Session adoption caches the exact incoming logical ID after native success so revoked availability can later recover without guessing a profile.

- [x] Add Foundation tests using actual application/pool/sessions/table; compile RED on missing APIs.
- [x] Implement exact synchronous profile borrowing, typed surface adoption, reentrant validation and new stored-owner generation. Test page/object/input sentinel preservation, zero profile/blank loads, busy/refused/no-event-delivery calls, private/wrong-pool/profile denial, old-owner close and stale tickets.
- [x] Test revocation/shutdown during preflight and post-mutation, delayed recovery of the exact page, competing table generation and destination closure. Run `bash scripts/build.sh tab-adoption-test`, expected all new checks0 failures; rerun affected Core suites after code changes. Commit qualified Core step.

### Task 2: Browser cached location and normal window claims

**Files:** Modify BrowserPageBackend.swift, BrowserWindowGroup.swift, BrowserStore.swift, BrowserStoredPages.swift, BrowserProfileBindings.swift and source runner/build; create BrowserNativeTabAdoption.swift and scripts/BrowserTabAdoptionChecks.swift.

**Interfaces:**
- `BrowserPageLocation`: unprepared, prepared(StoredPageBinding), unavailable.
- BrowserPageSource `pageLocation(tabID: UUID, profileID: UUID) -> BrowserPageLocation` pure cache; `canTransferPage(_ binding: StoredPageBinding, to ownerID: UUID) -> Bool`; `transferPage(_ binding: StoredPageBinding, to ownerID: UUID) throws -> StoredPageBinding`; safe default unavailable/refusal.
- BrowserStore `pendingNativeInitialClaim: UUID?`, `resumeNativeInitialClaim()` schedules exact still-current claim after source/profile readiness; coordinator finish invokes it.
- BrowserWindowGroup's native claim path uses the actual shared source/physical owner, reserves one claim per tab, and saves only verified ownership or a proven unprepared tab. Native presentation uses cached owner identity, with existing metadata presentation retained when location is unavailable; cross-window mutation refuses that unknown state.
- Source-change consumption reconciles recovered native assignment only for the exact current owner, without selecting a stale tab.

- [ ] Write an existing-API regression: a live native page claimed through the real group cannot change saved assignment while it stays in its old physical owner. Observe behavioral RED in VM/CI before the fix; new location interfaces compile RED first if needed.
- [ ] Implement native claims and cached owner discovery, preserving WK behavior and model/profile/registration validation before and after source calls. Prove no duplicate renderer and no metadata grant on busy/refused/unknown state; newer selection and replacement writer win.
- [ ] Defer copied-selection claims until the new physical owner/source are ready. Test last-source-window close, late pending initial completion, sleeping tabs, profile mismatch and native capture/retirement denial.
- [ ] Run source/AppKit checks in VM/CI (host compile-only); expect existing277 plus new assertions0 failures and unchanged WK/window/fullscreen/output/extension/Quick behavior. Commit qualified model step.

### Task 3: Actual SDK surface/source adoption and qualification

**Files:** Modify ChromiumWindows.swift, ChromiumStoredPages.swift, actual compiler probe/verifier and verification documentation.

**Interfaces:**
- ChromiumWindowSurface maps the real pinned `canAdoptTab`/`adoptTab` outcomes; no invented API.
- ChromiumStoredPages implements Task2 cached location/transfer using Task1 table/session. It rebinds the observation/backend to the actual destination; pending weak recovery survives temporary authority loss, defers native queries outside delivery and clears on terminal invalidation.

- [ ] Implement actual adoption mapping and exact source record/backend handoff, including source-owner retirement during mutation. Honor SDK refusal/busy and borrowed/fullscreen restrictions.
- [ ] Observe recovery through actual application state; notify/reconcile only a verified new owner generation. Tests cover primitive/model semantics; installed SDK behavior stays a genuine-runtime gate.
- [ ] Compile/link the complete consumer against pinned authenticated engine inputs: three stages0, all input hashes unchanged, real adoption symbols/calls present, no engine execution.
- [ ] Run affected Core/source/WK/fullscreen/Quick/extension/output suites on macOS15/26 and source checks in VM; authenticate exact inputs/artifacts/exits.
- [ ] One fresh whole-change review, material findings one RED-to-GREEN fix pass, defer minors explicitly. Commit/push verified checkpoint, preserve production CI/mainWK and evidence; keep full browser goal active.
