# Live Folder Indentation Implementation Plan

> **For agentic workers:** Use superpowers:executing-plans inline. The user has
> authorized continued fixes and waived repeated design/approval questions.

**Goal:** Apply the current folder inset immediately when a pin moves.
**Architecture:** Use the same row padding wrapper at every folder depth.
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

### Task 1: Consistent saved-row layout

**Files:** Sources/Browser/SidebarSavedTabs.swift.
**Interface:** savedRow(_:depth:) with default root depth zero.

- [x] Observe the live failure before editing: root-to-folder retains zero inset;
  cold restore gives 11 points, and child-to-Ungrouped retains 11 incorrectly.
- [ ] Move the existing leading-padding modifier into savedRow(_:depth:) so
  root and child rows have the same wrapper and the current depth is a value.
- [ ] Compile and build the candidate, then repeat the actual live moves in the
  VM. Check nested/favorite/collapse behavior and retain before/after captures.
- [ ] Run the existing sidebar layout/interaction regressions on disposable Mac
  infrastructure, review the small diff, then commit/push the verified fix.

This is a reversible layout correction. Use the observed live failure and
existing integration checks; do not add a test that merely repeats the padding
formula. Record any unverified visual or motion scope explicitly.
