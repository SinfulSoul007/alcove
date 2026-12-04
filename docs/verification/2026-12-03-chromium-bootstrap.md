# Chromium startup component verification

Implementation: `7b7b1ba216b1726522ebd94675b3867a2d7bec54`.
CI diagnostic: `1c347d77bae22e5d0c321b8d0ee49df8296149d7`.
The diagnostic changes only `.github/workflows/ci.yml`; application sources and scripts are identical.

[Run 47273678322](https://github.com/SinfulSoul007/alcove/actions/runs/47273678322) completed successfully. All three component jobs and both full browser regression jobs passed. Authenticated logs contain 4,576 PASS assertions on macOS 15 and 4,573 on macOS 26, with no FAIL lines. The full suite applies to the original implementation source above; later native components have separate focused verification.

| Check | Result |
| --- | --- |
| Production startup/lifetime, macOS 15 and 26 | 52 checks passed per OS |
| Production profile pool, macOS 15 and 26 | 44 checks passed per OS |
| Production window sessions, macOS 15 and 26 | 43 checks passed per OS |
| Actual Chromium startup, window, profile and page adapters | Compiled and linked against the pinned public header/image; all five class symbols present |
| Native compiler inputs | All 56 match tracked source and pinned engine bytes |
| Worker source | All 601 tracked files match exact Git blobs before and after checks in each artifact |
| Full browser regression suite, macOS 26 | 4,573 PASS assertions, no FAIL lines; exact original source |
| Full browser regression suite, macOS 15 | 4,576 PASS assertions, no FAIL lines; exact original source |

The Foundation checks cover browser/helper roles, scoped UTF-8 argv and pointer reordering, directory UID/mode/ACL validation, readiness/storage registration, exact profile-pool ownership, independent window observation, cancelled quit, terminal shutdown and interrupted creation. Review findings were reproduced as failing regressions before correction: terminal factory reentrancy, private-window ownership after creation failure, synchronous close cancellation, and explicit/inherited ACL grants. Deferred native work waits for callback delivery, leaves its stack and rechecks delivery before execution.

Directory validation opens the actual directory without following its final symlink, reads ownership, mode and ACL presence through a successful descriptor stat, refuses access-granting ACL entries and leaves existing permissions unchanged. Restrictive deny-only ACLs remain valid. The absent-ACL case is distinguished from inspection failure. The Darwin API ownership and end-of-iteration behavior were checked against [Apple’s ACL implementation](https://github.com/apple-oss-distributions/Libc/blob/main/posix1e/acl_file.c) and [entry implementation](https://github.com/apple-oss-distributions/Libc/blob/main/posix1e/acl_entry.c).

The actual native bridge calls ArdiaCoreEngine.run, preserves helper arguments without constructing UI, binds the real shared engine, and forwards the complete public delegate interface to a required UI bridge. It includes normal quit/cancellation and terminal cleanup. The current WebKit entry point remains unchanged.

Local checks also passed 14 shared navigation assertions and 34 existing Foundation assertions. The complete current WebKit consumer compiled successfully, with input hashes unchanged. No browser or native engine executed on the host.

## Authenticated component artifacts

| ID | Contents | Archive SHA-256 |
| --- | --- | --- |
| 15811219448 | macOS 15 model logs and source manifests | `78aa0e718bf369a2b184858ce93f49835631cc1ccd78a29e0cca2ed6ab77ddf8` |
| 15812216959 | Actual native compiler receipts/logs and source manifests | `7e229c947e11307cf695b45cfb7886d14e8bcc8c8cf61270bc0107d537f1e308` |
| 15812242000 | macOS 26 model logs and source manifests | `7539bc5bf6933e9d9ef25dff4511608aef3e5bcb30f354e4c283f366876a60ba` |
| 15817977157 | macOS 26 full browser regression log and source manifests | `6874acac43bf99ba60d157259ff6c292867037ed664c05af400db4702b4b8a88` |
| 15821060171 | macOS 15 full browser regression log and source manifests | `9291164b2a7d2004fb28bfebab09fe26033215d6e5049d64faa414c4c1dcc40a` |

Archives match the repository/run, byte count and digest supplied by GitHub. Every worker source hash was compared independently with its Git blob. Successful job status comes from GitHub Actions check runs in the exact workflow check suite.

## Remaining qualification

These model/compiler results do not qualify normal execution of the custom Chromium host, an Alcove Chromium browsing window, or a new downloadable Chromium release. Both full browser regression jobs passed. These checks do not qualify custom-host Chromium execution.

Synchronous new-window ownership and stored-tab identity/model integration have since been verified separately; see [native-window requests](2026-12-03-native-window-requests.md) and [stored native pages](2026-12-03-stored-pages.md). Native UI mounting, URL/security routing, permissions, downloads, media/fullscreen, extension installation/popups and persistence remain integration gates. Genuine matching-Team signing remains a custom-host runtime gate. The unresolved sidebar visual tests, broader site/platform coverage, performance/energy benchmarks and release packaging requirements remain open. The public DMG still uses WebKit.
