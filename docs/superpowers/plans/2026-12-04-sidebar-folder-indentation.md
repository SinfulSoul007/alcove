# Live Folder Indentation Implementation Plan

> **For agentic workers:** Use superpowers:executing-plans inline. The user has
> authorized continued fixes and waived repeated design/approval questions.

**Goal:** Apply the current folder inset immediately when a pin moves.
**Architecture:** Project saved rows into one ordered list and keep each tab
under one ForEach parent while its folder depth changes.
**Tech Stack:** SwiftUI, AppKit, existing dedicated macOS VM and CI.
**Spec:** ../specs/2026-12-04-sidebar-folder-indentation.md

## Global Constraints

- No host GUI or native engine execution; live UI runs in the dedicated VM.
- Preserve identity, page ownership, state, motion and existing width rules.
- Do not edit compiler inputs while that checkout is compiling.
- Native-engine and full-browser release gates remain open.

## Review Focus

- Moving a root pin into a folder and back without restarting.
- Nested folders, capped indentation and selected-row background alignment.
- Moving a favorite back into its retained folder.
- Folder collapse and active-row return targets retain their identities.
- Rename, hover and drag/drop retain the existing SidebarTabRow state.

### Task 1: Stable saved-row layout

**Files:** Sources/Browser/SidebarSavedTabs.swift.
**Interface:** Internal SidebarSavedRow projection on SidebarSavedLayout; keep
existing saved-row tab/folder IDs and add a distinct empty-folder ID.

- [x] Observe the live failure before editing: root-to-folder retains zero inset;
  cold restore gives 11 points, and child-to-Ungrouped retains 11 incorrectly.
- [x] Reject the wrapper-only candidate after its actual VM move still retains
  the wrong inset. Its diagnostic CI run is cancelled, not a passing fix.
- [x] Render the ordered tabs, folder headers and empty-folder placeholders
  through one ForEach; apply the current depth to the same tab construction.
- [x] Compile and build the candidate, then repeat the actual live moves in the
  VM. Check nested/favorite/collapse behavior and retain before/after captures.
- [x] Authenticate the existing macOS 26 sidebar layout/interaction regressions,
  complete the source review, and push the development checkpoint.
- [x] Observe and authenticate the macOS 15 job in CI 47332629195. Both jobs
  completed successfully with 289 existing regression assertions per OS.

This is a reversible layout correction. Use the observed live failure and
existing integration checks; do not add a test that merely repeats the padding
formula. Record any unverified visual or motion scope explicitly.

Implementation checkpoint: `49c8e0fad508605c6a01c4295b0e56f824b7c5d2`.
See `docs/verification/2026-12-04-sidebar-folder-indentation.md` for the passing
scope and remaining browser/motion gates.
