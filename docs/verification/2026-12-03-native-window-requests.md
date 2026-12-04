# Native Chromium window request verification

Implementation: `879b98af812096f46889c61a6ead51dddc0b775a`.
CI diagnostic: `a56b9a5a56e9552d2d284b2180d4a5f1f58edb08`.
The diagnostic changes only `.github/workflows/ci.yml`; application sources and scripts are identical.

[Run 47278570167](https://github.com/SinfulSoul007/alcove/actions/runs/47278570167) completed successfully. Both model jobs and the actual native compiler job passed. This focused run skipped the full browser matrix; the separate bootstrap full-suite run [47273678322](https://github.com/SinfulSoul007/alcove/actions/runs/47273678322) has since completed both full regression jobs successfully on its original source; see the [bootstrap evidence](2026-12-03-chromium-bootstrap.md).

| Check | Result |
| --- | --- |
| Synchronous native-window ownership, macOS 15 and 26 | 48 checks passed per OS |
| Startup/lifetime regressions, macOS 15 and 26 | 52 checks passed per OS |
| Profile-pool regressions, macOS 15 and 26 | 44 checks passed per OS |
| Window-session regressions, macOS 15 and 26 | 43 checks passed per OS |
| Actual native adapters and synchronous method | Compiled and linked; class/method symbols present |
| Complete existing consumer with the real engine module enabled | All 157 browser Swift sources compiled and linked |
| Native compiler inputs | All 208 match tracked source and pinned engine bytes |
| Worker source | All 605 tracked files match exact Git blobs before and after checks in all three artifacts |

The production profile pool synchronously adopts the exact registered native profile, coalesces pending loads without cancelling a running parent loader, and refuses conflicting, destroyed or retired private contexts. Private adoption requires its ready regular parent. The production application/session installs ownership and event handlers before the native factory returns, so later native tab insertion has a valid owner. It uses the actual Chromium runtime/window surface rather than an emulated engine API.

Fresh review exposed private lease retirement during native delivery when a surface factory threw or returned another owned surface. An already-closed returned surface had the same problem. The expanded regression first recorded 48 checks with 6 failures, then 48 with 0 after cleanup was deferred until callback unwind. Cancelled close keeps ownership without immediately retrying; actual close or terminal shutdown ends it.

Local routing checks also passed 14 assertions, and 34 existing Foundation assertions passed. The complete default WebKit consumer compiled separately. All recorded compiler inputs remained unchanged. The native-module consumer is a compile-only output with the existing WebKit entry point: no browser/engine was launched, no shipping bundle was created, and runtime protections/signatures were not changed.

## Authenticated artifacts

| ID | Contents | Archive SHA-256 |
| --- | --- | --- |
| 15813459138 | macOS 26 model logs and source manifests | `0d3714781b15ad8dbf57bed240fb80e74af6104e3e881cbba78d6e087ab397f5` |
| 15814447349 | macOS 15 model logs and source manifests | `3724d76c2de15fe9e282923c156d435a354371f8458d3a1af07c72ad15d907ce` |
| 15814717457 | Actual adapters/full-consumer compiler receipts and logs and source manifests | `3fb18671fe3ec270b84312c3952cdb27f4e263dab0bdbc873108a32390520551` |

Archives match GitHub repository/run, byte-count and digest metadata. Every source manifest was independently compared with its Git blobs. Successful status was verified through GitHub Actions check runs in the exact workflow check suite.

## Remaining integration

The UI delegate must bind stored tab identities and metadata to actual native pages, preserve pinned/favorite/folder behavior and multi-window presentation, mount inside Chrome’s intended host view, and handle all native window types. Returning nil is not a window denial: the [pinned engine factory hook](https://github.com/ardia-browser/ardia/blob/4a1798f6c0b6fed46834c88ca51e9c8c278074c2/engine/ardiacore/apply.sh#L213) falls back to a stock Chrome window. Refused/unknown requests therefore need explicit policy before native activation.

URL/security routing, permissions, downloads, extensions and original uBlock installation/update/private behavior, media/fullscreen/capture, reader/Easel/Quick Browse, Keychain/service identity and normal restart remain actual native integration/runtime gates. Genuine custom-host signing, visual/site/platform/performance coverage, engine updates, licensing and shipping packaging remain required. The unresolved sidebar visual gates remain open. The public DMG still uses WebKit; these results do not qualify a downloadable Chromium browser.
