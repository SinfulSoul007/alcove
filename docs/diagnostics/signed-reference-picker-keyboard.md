# Native picker keyboard delivery observation

Goal: continue the actual unchanged original-uBlock install through the normal
folder picker and its Go to Folder sheet, preserving all later acceptance.

Evidence: parentdd08e936/run47077879659 is terminal and authenticated:
13/21nativechecks now pass, including the real Load Unpacked AXPress and normal
folder picker capture. Its CmdShiftG pair was posted directly to the app PID;
after5seconds no Go to Folder sheet appeared in the app AX tree. The picker and
failure trees are both1063nodes. No path was typed, no folder selected, no
permission accepted and no extension installed. The actual picker PNG was
directly viewed. The failed shortcut's physical display was not captured, so
neither delivery failure nor an AX-sheet lookup failure is yet established.

Hypothesis: PID-targeted delivery fails to reach the native panel's normal
keyboard handling. Test the normal HID route, which already has preexisting
synthesis permission and a fresh owned foreground window. Do not infer an exact
Chromium/AppKit mechanism merely from a successful alternative.

One functional variable: keyboard delivery route PID→HID for the existing
CmdShiftG/Return sequence. Keep key codes, flags, pairing, timing, target/focus/
field validation, original package and all21nativechecks/7browserimages intact.
Add a fresh CGPreflightPostEventAccess check immediately before posting, with no
permission request. On readiness failure only, capture the disposable display
and AX tree after the deadline so the next action is based on actual UI.

Constraints: github-hosted ARM64 macOS only; immutable signed reference and
original package; default normal profile; no test flags, component install,
control socket, TCC change, forced focus or host GUI/input/capture/execution.
The existing candidate DMG and consumer app remain WebKit.

Task1, inline execution:

- [x] Change only keyboard routing plus fresh preflight; record the delivery
  method. Keep source point-menu correction and working mouse unchanged.
- [x] Capture optional GoToFolder-readiness-failure display/AX evidence; do not
  count diagnostic images toward seven browser acceptance images.
- [x] Optimized warnings-as-errors compile and existing66local checks. The
  delivery hypothesis is tested by the real unchanged native sheet gate, not
  by a unit assertion that merely repeats the event factory.
- [ ] Fresh bounded read-only review, isolated private-index ref, one dispatch.
  Follow exact handle to terminal; authenticate and inspect stage evidence.

Final optimized compile0 and66local checks pass. Fresh read-only review found0Critical/Important/Minor; native delivery remains the probe hypothesis.
