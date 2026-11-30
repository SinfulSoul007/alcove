# Idle Audio Prefilter Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Reduce unnecessary native audio discovery requests while preserving media behavior and ownership.
**Architecture:** Filter validated silent/unavailable candidates before native requests; retain callback revalidation and the generic media path.
**Tech Stack:** Swift, AppKit, WebKit, existing native fixtures.
**Spec:** docs/superpowers/specs/2026-11-30-idle-audio-prefilter-design.md

## Global Constraints

- Frozen preview4f840 and its live CI remain unchanged; use an isolated Git index/branch and ignored fixture preparation in the existing linked worktree.
- No new API/dependency/entitlement/persistence/OS changes; existing private cached-getter exception remains bounded to audio discovery.
- Public playback actions and all ownership guards stay intact; generic media discovery must retain silent-video/native-playing behavior.

## Review Focus

- Cached false/absent evidence must avoid native requests, not merely hide results afterward.
- Cached true with a paused public enum must still discover mixed Web Audio.
- Evidence disappearing before the reply must not publish stale audio.
- Generic inventory must still query silent media.
- Profile/document retirement must keep all existing regressions passing.

### Task 1: Query budget and preserved media semantics

**Files:** Modify Sources/Browser/SidebarPlayback.swift and scripts/SidebarMiniPlayerChecks.swift.
**Interfaces:** Keep playingSidebarTabs(audibleOnly: Bool = false) async -> [SidebarPlaybackTab] unchanged.

- [x] Extend the existing API-boundary spy and add four behavioral contracts from the spec, preserving original29 assertions. Model33+review14+lifecycle45=92; unchanged production should fail exactly the two new budget assertions.
- [x] Observe actual native RED in a disposable Mac, complete92 summary/exit/input hashes; no host GUI execution.
- [x] Add only the cached-evidence prefilter after existing ownership checks, retaining callback revalidation and default generic behavior.
- [x] Require native92/0 and unchanged real-media49/0 with authenticated inputs; inspect the one scoped diff in one fresh review and one fix pass if necessary.
- [x] Review fix pass: add the unavailable-getter query-budget assertion (model34 + review14 + lifecycle45 =93). A guard mutation that excludes only explicit false must fail exactly this new assertion; canonical code must pass93/0. Keep its source and real-media fixture bytes unchanged from the qualified49/0 run. Label count-only reporting honestly and keep the experimental runner outside the final consumer diff.
- [ ] Commit/push the separate development branch. Full project/both-architecture/package/installed qualification remains mandatory before merge/publication; do not restart the frozen0.24 release CI.

## Component verification and integration gate

Native baseline46367693078 observed exactly two budget failures in92 checks.
Optimized-source46368475838 passes92/0 and unchanged realMedia49/0. Its four
owned layout PNGs are byte-identical to the already inspected macOS15 baseline.
The one fresh review found no Critical/Important issue; its two Minor evidence
findings are addressed in one pass. Run46370242652 proves the missing-getter
assertion catches its precise guard mutation (33PASS/1namedFAIL), then canonical
34model+14review+45lifecycle=93/0 with each actual native child reaped. Production
source and the executed real-media fixture stay unchanged between these runs.
The one-off experiment runner stays in the diagnostic Git history and is absent
from the final feature diff. The normal consumer CI is byte-identical to4f840.

- [ ] Full project checks, both optimized architectures, exact package/installed qualification and integration into a later preview. The current frozen0.24 release candidate is unchanged; these native component results are not a release or measured CPU/energy claim.
