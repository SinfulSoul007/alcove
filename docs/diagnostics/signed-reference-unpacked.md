# Ordinary original-uBlock installation reference plan

> **For agentic workers:** Use superpowers:executing-plans inline, then one fresh read-only review.

**Goal:** Install the unchanged official original-uBlock1.77.4 MV2 folder through the signed reference browser's ordinary visible Settings/folder/permission flow and verify it remains after normal restart.
**Architecture:** Extend qualified reference Settings case514e021/run47024128784. Use native Extensions→Manage Extensions, source-backed Extensions More→Load Unpacked Extension, real NSOpenPanel and visible Add Extension confirmation. No engine/socket/test APIs or injected extension metadata. Exact authenticated ZIP bytes and extracted members remain unchanged before/after. A distinct test; intro, request blocking, update delivery, Alcove native integration and arbitrary marketplace compatibility stay unqualified.
**Tech Stack:** Swift AppKit/AX/CGEvent/ScreenCaptureKit, Python, disposable GHA macos-26 ARM64.
**Spec:** spike extension-install-plan.md plus signed-reference-settings/authentication.json and pinned upstream InstallDialog/ProfileExtensions/installSheet contracts.

## Global constraints
- No host GUI/vendor execution, private keys, Keychain access, data-dir/test/debug/socket APIs, fake Team, TCC edits or signature/protection changes.
- Same publisher ZIP/AppleTeam U5L5T3NGVV, normal default profile and preexisting AX/capture permissions; no default-browser/import choice.
- Original package ZIP6230574bytes SHAfe5c6ed9c6edfaf0dce1cff875b2629f647be40b8ac571c1a5f8fece8d22e5c4; MV2/nameuBlock Origin/version1.77.4/no key/updateURL. Native install uses original extractedfolder, not modified built-in.
- Before any action require same staged bundle/owner hash, natural foreground PID, own matching window, fresh unique control, and real supported action.
- Native menus require explicit boolean true. Custom source-backed AXButton may omit AXEnabled only for failure(-25200) or attributeUnsupported(-25205), with supported AXPress; explicit false, malformed success and other errors always reject. Preserve raw missing state; never report inferred true.
- For More choose unique button aligned to exact Extensions header in same Settings window. For prompt require exact uBlock name, It can plus actual warning text and Loaded from originalfolder before pressing Add Extension.
- File panel actions target only owned foreground dialog. Pinned ExtensionsModule.swift:18–24 confirms NSOpenPanel/Select/message. GoToFolder via CmdShiftG; set actual focused text input to owned authenticatedfolder, use Return then actual enabled Select button. No clipboard or arbitrarycoordinates.
- Captures only exact-PID/title/frame matched windows; retain failed receipts/cleanup and no unchanged retry.

## Review focus
- Missing AXEnabled must not make disabled buttons actionable; pure policy tests include explicit false, missing status, malformed and unsupported action cases.
- Wrong profile/built-in version cannot satisfy original install; first require1.77.4 absent and then exactversion/name/Developer in displayed manager.
- Folder picker may be a sheet or window and its focused control may move; reject unowned/ambiguous states and keep raw evidence.
- Prompt must belong to Settings and original path; reject error/loading/ambiguous confirmations.
- Restart must use the same signed app/default profile normally and re-observe manager; file/profile metadata alone cannot establish UI persistence.

### Task1: Ordinary original package install and normal restart
**Files:** ReferenceBrowserDiscovery.swift, ReferenceActionPolicy.swift, ReferenceActionPolicyChecks.swift, run-reference-browser-discovery.py, ci.yml, diagnostic doc. Existing provenance/observation helpers remain.
- [ ] Add focused policy tests, observe missing-enabled cases fail against strict old behavior, implement availability-aware supported-action rule, all checksGreen.
- [ ] Preserve existing10 Settings gates and add native menu/manager/source absence/loadfolder/picker/original selection/prompt/install/firstshutdown/matchingrelaunch/restored checks. Capture originalmanager/picker/prompt/installed/restored alongside baseline2images.
- [ ] Driver authenticates/extracts original ZIP safely, hashes every original member before/after; native receives only authenticatedfolder path, no engine API.
- [ ] Optimized warnings-as-errors native/policy compile; existing10 Python tests; AST/YAML. Fresh review and one material fix pass before new diagnostic ref.
- [ ] One disposable native run; authenticate source/receipt/images and inspect actual pixels/AX. Keep any failure, no unchanged retry. Do not infer blocking or automatic updates.

Previous goal turn=progress: Settings native10/10 and two native actions/2images authenticated/viewed; official original CRX signature+update identity verified offline. No live process/job currently remains.
