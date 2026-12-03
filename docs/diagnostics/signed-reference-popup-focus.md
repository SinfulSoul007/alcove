# Native extension popup focus observation

> Implement inline with the executing-plans skill. This is a bounded diagnostic,
> not a new browser feature or extension acceptance waiver.

Goal: explain why the app-scoped accessibility lookup misses the visible native
More menu, so the unchanged ordinary original-uBlock install path can continue.
Architecture: retain all existing release authentication, normal-profile,
ownership, input, permission, cleanup, 21 native checks and seven browser-image
gates. Add narrow read-only evidence for the focused UI and three points near
the source-backed More control on the disposable GitHub-hosted Mac.
Spec: physical-display authentication.json and the pinned ProfileExtensions.tsx
and MenusModule.swift implementation. The source uses NSMenu.popUp at the mouse
position with two ordinary enabled native menu entries. Do not use its test
menu files, app flags, CLI or control socket.

## Current evidence

Source249fa62da1094546c6eb981f2b5ff416dbf8acbd/run47070796649 is terminal.
Two authenticated, directly viewed physical-display PNGs prove that input opens
the expected menu. The app AX tree remains958 nodes with no corresponding
labels. Original uBlock was never installed. Do not adjust click routing,
timestamps, dwell, coordinates or focus based on this lookup failure.

## Constraints and review focus

- Whole-display and system-wide diagnostics run only with GITHUB_ACTIONS=true,
  RUNNER_OS=macOS, RUNNER_ENVIRONMENT=github-hosted, on the existing ARM64 driver.
- Never run a browser, input, screenshot or focused-UI inspection on the host.
- No additional action, permission request, TCC/window-policy or vendor change.
- Freshly verify expected release URL/hash, active owner and owned Settings
  window before broadening a read-only lookup. Record failures explicitly.
- Limit parent walks, point samples, messaging timeouts and metadata size.
  Do not enumerate arbitrary windows' titles or traverse other apps' contents.
- New records are diagnostics only. Do not claim install or popup AX acceptance
  from a screenshot or from an unrelated focused element.

## Task1: bounded focus and point evidence

Files: ReferenceBrowserDiscovery.swift; ci.yml; this plan.

- [x] Add a read-only function recording app and system focused elements, their
  bounded parent lineages, and AX hit elements at the More point and two menu
  row points derived from that frame and the directly viewed reference image.
- [x] Record only CG window owner/application/PID/layer/frame metadata intersecting
  those points. Point samples must never be used as action targets in this phase.
- [x] Call once after the existing after-input display capture. Keep lookup and
  all later ordinary install behavior unchanged.
- [x] Compile warnings-as-errors; run35 policy/event/window,14 Python and2
  self-hosted/missing-class refusal checks. No local GUI execution.
- [x] Fresh read-only review; address material findings; prepare an isolated ref
  with a private index and assert consumer Sources/Resources unchanged.
- [ ] Push and dispatch once; follow that handle to terminal, authenticate all
  inputs/output image scope and inspect the new evidence before choosing a fix.

Ruling: this observation reads a small amount of system-wide accessibility
metadata in a fresh disposable CI session because the PID-only tree omits a
menu visibly on that display. It is not a relaxation of action ownership.

Review found one Important issue: a system-wide AX messaging timeout persists globally for the observer process. It is now guarded and restored to its unchanged default with defer before install behavior resumes; reset status is recorded. The reviewer re-read this fix, checked actual parent images against probe points, and reported no remaining findings. All51 local checks and optimized observer compilation pass.
