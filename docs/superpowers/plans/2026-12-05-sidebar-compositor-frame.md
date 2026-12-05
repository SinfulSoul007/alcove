# Sidebar Single-Frame Compositor Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans inline. The user has already chosen autonomous inline work.

**Goal:** Test a single old-frame overlay plus a final-size live viewport, preserving the original page and strict pixel oracle.

**Architecture:** Foundation state separates logical generation from noncancellable physical capture; a public AppKit controller owns clipping/opacity and bounded own-window capture. A guarded native harness compares actual pixels to the per-tick control.

**Tech Stack:** Swift/Foundation, AppKit, WebKit, ScreenCaptureKit, Python, hosted macOS.

**Spec:** docs/superpowers/specs/2026-12-05-sidebar-compositor-frame.md

## Global Constraints

- Existing isolated worktree; no production Browser Sources/release/engine changes.
- No host GUI execution. Reuse immutable runtime guard and original marker predicates.
- 50ms preparation / 0.28s linear / 8MP / one physical request; no fallback counted as animation.
- Real state tests first, native compile on host, actual native checks/pixels on qualified CI.
- One fresh whole-component reviewer at end, one material fix pass; no per-task agents.

## Review Focus

- Immediate reversal, duplicate or foreign replies cannot revive or free newer work.
- Timeout logically cancels without allowing another physical capture until callback.
- Window/frame/scale/document/mount changes and real input cannot reveal a stale image.
- Actual old image is unscaled and noninteractive; live page identity and dirty form survive.
- Qualifier rejects cold/busy/fallback, missing images and incomplete animation evidence.
- Guard runs before AppKit allocation, and no production qualification is inferred.

### Task 1: Generation, deadline and physical capture state

**Files:** Create diagnostics/sidebar-compositor-frame/{TransitionState.swift,StateChecks.swift,check-state.sh}.

**Interfaces:** `FrameTransitionState.begin` returns refused/unchanged/immediate/capture(ticket); `reply` releases only its physical request and returns discard/fallback/animate; `expire` never releases physical work; `sample`/`finish`/`cancel`/`invalidate` are generation bound. `FrameCaptureGate` serializes requests across controller instances. `FrameScope` includes actual owner identities, window frame and scale. Rectangles are window-space; sample gives clip rect, fixed live target, fixed old rect and old opacity.

- [x] Write literal Foundation checks for replacement/equality, timeout/late/duplicate/foreign, context withdrawal/restoration, reduced motion/busy, invalid geometry/clock/pixel budget, linear geometry/opacity, teardown and global lease isolation. Run before implementation. Expected: missing-API RED.
- [x] Implement state and gate. Run `bash diagnostics/sidebar-compositor-frame/check-state.sh`. Expected: all checks pass, no AppKit execution.
- [x] Commit state/tests; close task with the same full command. Expected: exit0.

### Task 2: Native controller and authenticated experiment

**Files:** Create diagnostics/sidebar-compositor-frame/{Compositor.swift,NativeChecks.swift,run.py,test_contract.py,contract.py}; adapt a new Checks.swift from the existing diagnostic without editing its source/oracle. Add an isolated hosted workflow.

**Interfaces:** Controller retains one mounted WKWebView, weakly scopes its window, serializes exact own-window capture and clips an unscaled old image over the final live viewport. Source validation and generation checks surround asynchronous/reentrant work. Reports preparation time, physical requests, live size changes, animation updates/completion and fallback reason. Native fixture uses dirty form/token/live canvas and optional responsive pattern band above the unchanged marker scan row. Wrapper records all input/binary/Info/image hashes and refuses host execution before side effects.

- [ ] Write contract rejection tests and real native checks before implementation. Expected: missing-API RED on host for contracts/compile-only native checks.
- [ ] Implement controller, native checks and guarded harness; compile-only against SDK26.5. Expected: compiler0, no host GUI execution; all Foundation/Python checks green.
- [ ] Commit/push frozen diagnostic branch (already authorized), dispatch paired control/candidate and flat/pattern cases on hosted macOS26 ARM64. Follow the same run. Expected: complete authenticated evidence; pixel-red is a measured negative, fallback/invalid never qualifies.
- [ ] Independently authenticate original artifacts and decode pixels; record measured outcome and next integration decision. Expected: no softened predicates or app/release claim.
- [ ] Close with a strict verifier of the original artifacts plus full state/contract checks; one fresh whole-component review and one fix pass. Commit/push report. Expected: evidence current and no material findings left unhandled.
