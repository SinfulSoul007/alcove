# Owned attached folder-sheet focus correction

Goal: select unchanged original uBlock through the real native folder picker,
then complete the existing permission, install and cold-restore acceptance.

Evidence/spec: authenticated c3285e46/run47082317810. Rejected guard is exactly
"focused picker for GoToFolder". AXFocusedWindow is the same-PID AXSheet whose
AXParent and AXWindow link to the retained Open panel. AXFocusedUIElement is the
editable, CFBoolean-focused AXTextField, with parent chain field→sheet→panel→app.
The sheet is in the panel subtree with exact Go to Folder static text. Native
13/21; no path or installation attempted. Diagnostic subtree hit its96-node cap,
so do not claim complete traversal; these positive focused ancestry links are
independent of that incomplete traversal.

Architecture: accept either the owned picker or its exact attached owned sheet
as focusedWindow. Preserve active/frontmost app, release identity, native field
focus, parent/window links and sheet membership. Acquire immutable panel/sheet/
field references under the initial Go to Folder marker, then revalidate those
same controls before path write and Return. Do not reacquire by placeholder text
after typing, since the observed marker overlaps the native input placeholder.
The keyboard helper remains strict: pass the actual validated focused sheet.

Global constraints: github-hosted ARM64 only, default normal profile, pinned
signature/archive/source/original669members, no test flags/component route,
permission request, TCC change, focus forcing or host GUI/vendor execution.
Do not change working mouse/menu/HID keys/flags/timing. Keep21nativechecks and
7browser-image acceptance; diagnostic records do not count as install proof.

Task1, inline TDD:

- [x] Add literal observed sheet-focus regression plus unrelated focus, foreign
  PID, wrong role and parent/window-link rejection cases. Observe legacy
  picker-only behavior fail the valid attached-sheet case.
- [x] Implement owned focus policy and native FolderInput lease validation.
  Retain exact initial marker, same focused field, bounded owned sheet subtree,
  value-settable check, exact path readback and actual focused-window keyboard.
- [ ] Compile warnings-as-errors, run updated policy/Python/runner refusal suite.
  Fresh review; private-index diagnostic ref; one dispatch and authenticated
  ordinary picker/prompt/install/normal restart result.

Literal native-sheet regression RED1 against legacy panel-only policy, then GREEN59policy+14Python+2runner-boundary checks. Optimized warnings-as-errors observer compile0. Fresh review0Critical/Important/Minor confirms finalsourcehash5b22456a…27af7 and lease/ownership/input invariants. Native install and restart remain unproven.
