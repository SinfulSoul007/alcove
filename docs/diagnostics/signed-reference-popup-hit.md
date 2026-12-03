# Owned popup hit correction

> Execute inline; use the executing-plans and TDD skills. Preserve the full
> ordinary extension install/restart acceptance, not just menu discovery.

Goal: let the reference test select the real Load Unpacked menu item through
the native popup it opens, then continue the unchanged original-uBlock install.
Spec: authenticated add69d56/run47073270940 focus-and-point evidence. Both app
and system focus remain the owned Settings window. The More-point hit returns
the owned AXMenu directly parented by AXApplication; menu row hits return the
expected enabled AXMenuItems with AXPress. CG confirms the same app's layer101
menu window. The immediate display capture ran before menu presentation in this
run; it does not visibly show the menu. The parent249fa62 run does show it.

Architecture: extend popup discovery with one fresh system-wide point hit at
the already validated More-control center. Walk a bounded owned parent chain,
reject menubar/foreign/ambiguous/off-point surfaces, and feed only the resulting
native menu into the existing exact-title, enabled, AXPress install path.
No new mouse action, coordinate offset or acceptance waiver.

## Constraints and review focus

All prior github-hosted/ARM64/default-profile/signature/archive/provenance,
permission, cleanup and21native-check/7browser-image requirements remain.
Consumer app Sources/Resources and the working click delivery remain unchanged.
No host GUI/input/capture/vendor execution. Tests use only Foundation/CG geometry
and unposted CGEvent objects. The point is derived from actual owned geometry.
Check wrong PID, menubar ancestry, unrelated windows, malformed or off-point
frames, missing app roots and multiple menus. A native hit is not installation.

## Task1

Files: ReferenceActionPolicy.swift/Checks.swift; ReferenceBrowserDiscovery.swift;
ci.yml; this plan. No driver/provenance changes.

- [x] Add literal observed menu/item ancestry tests and negative ownership/frame
  cases; run them against a nil-return implementation and observe two failures.
- [x] Implement referenceOwnedPopupMenuIndex returning the unique matching menu
  index only for an owned, bounded, finite, point-containing detached menu chain.
- [x] Extend popupMenu with fresh point-hit candidates at the validated More
  center, retaining app focus/tree candidates and all action ownership checks.
- [x] Require the source-backed two exact menu entry titles before selecting
  Load Unpacked. Keep ordinary picker, permission, install and restart checks.
- [ ] Compile warnings-as-errors and run50policy/window/event/popup +14Python
  +2runner-boundary refusal checks. Fresh review, isolated private-index ref,
  dispatch once, authenticate and inspect actual native results.

Local RED: both observed positive native shapes fail against nil-return helper (48pass/2fail). GREEN: optimized warnings-as-errors observer compile0;50policy/window/event/popup+14Python+2runner-boundary checks pass. Fresh review reported0Critical/Important/Minor and matched final hashes. No native browser or GUI executed locally.
