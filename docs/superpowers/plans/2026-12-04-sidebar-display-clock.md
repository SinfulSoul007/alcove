# Sidebar Display-Clock Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans inline. Steps use checkbox (`- [x]`) syntax.

**Goal:** Determine whether display-clock frame updates repair actual live-page
alignment during sidebar width changes.

**Architecture:** A bounded minimal public AppKit/WKWebView comparison preserves
the prior pixel oracle. A guarded wrapper compiles, measures and records exact
runtime inputs; an independent artifact decode determines the outcome.

**Tech Stack:** Swift, AppKit, WebKit, CADisplayLink, ScreenCaptureKit, Python, GitHub macOS26 ARM64.

**Spec:** docs/superpowers/specs/2026-12-04-sidebar-display-clock.md

## Global Constraints

- No host GUI/app/vendor-engine execution; host compile-only.
- Qualified runtime only: GitHub-hosted macOS26 ARM64, Xcode26.5, SDK26.5.
- Same0.28s linear curve,3 axes,2 drivers; preserve37checks+2actual-driver updates=39.
- All-frame2px markers/ruler/coverage, every copied stream frame retained; no weakening.
- No private API/fake resize, engine/security/signing change, product Source change or release.
- Keep mainWK; restore production CI after diagnostic dispatch; full goal active.

## Review Focus

- Offscreen/replaced animations cannot let a stale fallback finish a newer transition.
- A successful job may contain valid pixel RED; classification must distinguish it from repair.
- Incomplete source/image/exit/runtime evidence cannot count as a measured failure or success.
- Native execution must refuse the host before AppKit allocation, even if wrapper is bypassed.
- The selected clock must actually update frames in both transitions; labels alone are insufficient.

### Task1: Guarded paired diagnostic and measured decision

**Files:** Create diagnostics/sidebar-display-clock/{Checks.swift,DisplayClock.swift,ClockChecks.swift,CaptureRuntime.swift,RuntimeChecks.swift,run.py,contract.py,test_contract.py};
create docs/research/2026-12-04-sidebar-display-clock.md and verification record;
modify .github/workflows/ci.yml temporarily for6case diagnostic, restore before final.

**Interfaces:**
- `runtime_allowed(environment,system,machine,major,sdk)->bool` and
  `classify_measurement(exit_code,timed_out,passes,failures,motion,provenance_valid)->str`
  return invalid/pixel-red/aligned, tested independently before implementation.
- `SlideClock.begin/sample/finish/cancel` owns a revocable ticket and literal linear progress;
  fourteen Foundation clock checks cover replaced/cancelled/offscreen completion and invalid clocks.
- `CaptureRuntime.allows/qualified` queries the actual selected SDK/Xcode before AppKit;
  six Foundation checks cover wrong selected tools despite an inherited stamp.
- `PlainPageMotion` selected per-tick/display-clock, generation-bound targetTimestamp
  updates and fallback; actual driver updates recorded per phase.
- `run.py --compile-only` produces compiler/binary/source receipts without signing
  or launch. Runtime guard rejects unsupported environments before side effects.
- Native39-check result retains actual source/driver/curve/duration/window/PID and
  all pixel images; receipt and worker before/after maps authenticate them.

- [x] Add missing-API RED tests for runtime rejection and strict classification;
      implement contract, expect all tests pass. Cover timeout, missing frame,
      wrong count/driver, nonpixel failure, valid pixel RED and fully aligned result.
- [x] Reuse pinned f79490a8 minimal fixture/oracle, replace transaction driver with
      display-clock, add per-transition updates proof and native startup guard.
      Preserve copy-before-publication and generation-bound offscreen fallback.
- [x] Implement wrapper/isolated6case workflow, actual original-source input and
      native binary/Info hashes, guard before signing/launch and compile-only path.
      Compile both driver paths againstSDK26.5, expect0 and no host execution.
- [x] One fresh whole-change read-only review before native dispatch; one fix pass
      for material findings, minors ledgered. No per-task builder/reviewer agents.
- [x] Commit/push frozen diagnostic, dispatch registeredCI410925127 once, follow same
      run/handles. Independently authenticate6archives/workerinputs/binary/images
      and recompute actual pixel predicates. Valid RED is evidence, not a fix.
- [x] Record outcome/next action from evidence; restore productionCI, commit/push,
      archive this plan's evidence and remove only its privateSDD workspace.
