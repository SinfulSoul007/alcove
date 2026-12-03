# Original extension confirmation and native Add

Goal: install unchanged original uBlock through the visible normal permission
confirmation, then verify the existing normal shutdown/relaunch/restore gates.

Spec/evidence: authenticated5af85e87/run47087350957. The real820x640 Settings
capture was directly viewed. It shows exact original name, loaded path, the two
permission warnings, Cancel and Add. Native ancestry records Add's immediate
parent as the exact owned Settings AXWindow. AXPress is absent on Add/Cancel,
but both expose explicit true CFBoolean enabled state. Native13/21; no Add click.

Design: permit the exact expected window as a bounded prompt ancestor, preserving
the250-node complete owned-tree limit. Require unique title/path/heading/Add/
Cancel, and one small native warning scroll area containing exactly the two
observed original-package warnings. Retain native control/marker identities and
warning text. Click only the actual Add button through normal HID after fresh
prompt/owner/focus/hash/enabled/action/geometry/window/AX-hit revalidation.
No fake AXPress or direct engine API grant. One click, no blind retry.

Constraints: all existing defaultprofile/signature/provenance/original669members,
github-hosted ARM64,21nativechecks/7images, normal restart/cleanup remain. No
host GUI/input/capture/vendor execution, permission request/TCC change, test
flags/component route or consumer-engine change. Existing mouse/menu/folder/HID
keyboard behavior unchanged. Full uBlock blocking remains a later qualification.

Task1, inline TDD:

- [x] Add literal observed window-ancestor and wide-Add geometry fixtures and
  rejection cases; observe legacy assumptions fail those two valid cases.
- [x] Implement bounded owned ancestor and Add geometry policies, native prompt
  snapshot with exact visible warning set, and scoped ordinary mouse confirmation.
- [ ] Compile warnings-as-errors and run all local checks; fresh source review.
  Isolated private-index ref, one native run, authenticate/view actual install
  and normal restart result before making any success claim.

RED2 observed for legacy window-ancestor/wide-button assumptions; GREEN74policy+14Python+2boundary=90. Optimized warnings-as-errors compile0. Fresh review0Critical/Important/Minor independentlyreran90checks and matched input/binary hashes. Actual native250-node scope, warning subtree, one Add and normal restart remain unproven; no local GUI/vendor/input/capture.
