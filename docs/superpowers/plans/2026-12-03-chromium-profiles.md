# Chromium profile runtime implementation plan

> **For agentic workers:** Use superpowers:executing-plans inline, then fresh read-only review.

**Goal:** Acquire verified real Chromium profiles through cancel-safe owned leases.

**Architecture:** Foundation generic pool and ownership logic, with a typed pinned ArdiaCore provider in Browser. The native UI starts using it only after remaining startup/window/page integration and normal runtime qualification.

**Tech Stack:** Swift concurrency/Foundation, actual ArdiaCore Objective-C profile API, direct compiler checks.

**Spec:** docs/superpowers/specs/2026-12-03-chromium-profiles.md

## Global constraints

- macOS14 floor; existing native UI and public WebKit preview retained.
- Exact storage UUID/path/private/physical profile identity.
- Normal signed-host gate and engine protections unchanged; no host engine/GUI execution.
- No regular-profile deletion, data migration or mocked Keychain.
- Never treat compile/model checks as actual Chromium runtime qualification.

## Review focus

- defaultProfile is last-used, not the metadata default; request explicit directories.
- One canceled waiter must not cancel other callers sharing a load.
- Stale private callback must not destroy a newer active private profile.
- Private leases require the correct parent and release only after final ownership ends.
- Shutdown/authority loss and duplicate callbacks must not resume continuations twice.

### Task1: Production profile pool and Foundation regression checks

Files: Sources/BrowserCore/EngineProfiles.swift; scripts/EngineProfileChecks.swift; scripts/build.sh.

- [x] Write failing checks for explicit scope binding and delayed/coalesced profile acquisition.
- [x] Implement validated path policy, cancel-safe request tickets and owned leases.
- [x] Exercise cancellation, stale/private completion, parent/private release, busy eviction and shutdown.
- [x] Run all model checks and relevant existing checks.

### Task2: Actual Chromium provider and compile gate

Files: Sources/Browser/ChromiumProfiles.swift; scripts/verify-chromium-page-backend.py; profile qualification workflow as needed.

- [x] Add actual ArdiaCoreProfile descriptor and Engine load/private/release provider.
- [x] Extend authenticated compile/link gate to include the real provider and its symbol.
- [x] Fresh read-only review and local verification.
- [x] Commit/push and qualify the focused model/compile workflow on macOS15/26.
- [x] Record model/compile evidence separately from remaining runtime/startup/UI/signing gates.

Local verification:44 profile checks and128 existing Foundation checks pass;
the actual Chromium provider compiles/links against the pinned engine and the
existing complete WebKit consumer compiles. No browser or Chromium was launched
on the host. Fresh review's incomplete-release, duplicate-callback and late
shutdown ownership findings each have observed failing checks followed by fixes.
No review blockers remain. Normal native runtime and startup remain unqualified.

CI qualification: [run47233899872](https://github.com/SinfulSoul007/alcove/actions/runs/47233899872)
passed44/0 on both operating systems and the actual provider compile/link gate.
See [evidence and limits](../../verification/2026-12-03-chromium-profiles.md).
