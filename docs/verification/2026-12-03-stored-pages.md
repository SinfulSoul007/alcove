# Stored native page verification

Implementation: `b19f1ae4948acf43e4002d794cdccb10cc1e6a8d`.
CI diagnostic: `e8caaef713b4122c4ba288ed66a526fdb97940f5`.
The diagnostic changes only `.github/workflows/ci.yml`; application sources and checks are identical.

[Run 47289911192](https://github.com/SinfulSoul007/alcove/actions/runs/47289911192) completed successfully. Both production model jobs, both actual BrowserStore/WebKit jobs, and the real native compiler job passed. This focused run skipped the full browser matrix.

| Check | Result |
| --- | --- |
| Stored native identity/lifetime, macOS 15 and 26 | 39 checks passed per OS |
| Native window ownership regressions | 48 checks passed per OS |
| Startup/profile/window regressions | 52/44/43 checks passed per OS |
| Actual BrowserStore source integration | 32 checks passed per OS |
| Actual WebKit page/backend baseline | 15 checks passed per OS, with website-store cleanup/recovery |
| Actual engine adapters and complete consumer | Three compiler stages passed; all 159 browser Swift sources compiled and linked |
| Compiler inputs | All 211 match tracked source and pinned engine bytes |
| Worker source | All 613 tracked files match exact Git blobs before and after checks in each artifact |

EngineStoredPages maps persistent saved UUIDs to weak actual native page/window ownership. Binding generations reject duplicate physical identities, live-page replacement, foreign application/profile/private scopes, stale callbacks and stale moves. Application and table revisions are checked after the final native query, including transient suspend/resume and nested binding. Shutdown invokes no later native getters.

ChromiumStoredPages uses the actual tab delegate and page backend, preserves another owner's delegate, coalesces changes after native callback delivery and revalidates before model consumption. Metadata persists only the navigation entry explicitly marked committed. The engine's public visible URL may be provisional, and initial blank pages must not erase saved destinations. Same-document changes use the URL callback because the [native document callback](https://github.com/ardia-browser/ardia/blob/4a1798f6c0b6fed46834c88ca51e9c8c278074c2/engine/ardiacore/src/ardia/core/ac_tab_bridge_navigation.mm) excludes same-document navigation; committed-entry metadata comes from the [navigation API](https://github.com/ardia-browser/ardia/blob/4a1798f6c0b6fed46834c88ca51e9c8c278074c2/engine/ardiacore/src/ardia/core/ardiacore_tab_navigation.mm).

BrowserStore binds one source to an exact native owner and a fresh attachment UUID. Observer registration, callbacks and retained backend wrappers retain that generation, so detaching/reattaching an identical source cannot revive old access or leak observers. A pure model check follows the final source query before direct navigation. Title/address/favicon/progress updates preserve custom pin names, home URLs, folders, favorites and private-model isolation. An attached source cannot create a fallback WebKit page. Without a source, existing WebKit/Peek/live-capture resolution stays on its current path.

Review findings were reproduced before correction: 39 Foundation checks with 4 final-query failures, then 39 with 0; and actual BrowserStore checks on both systems recorded 32 checks with 6 attachment failures in [run 47288800649](https://github.com/SinfulSoul007/alcove/actions/runs/47288800649), then 32 with 0 in this run. Follow-up static review found no remaining material defect within this scope. Local verification passed 240 Foundation assertions and both compiler configurations. No browser or engine executed on the host, and signatures/runtime protections were not changed.

## Authenticated artifacts

| ID | Contents | Archive SHA-256 |
| --- | --- | --- |
| 15818778324 | Actual BrowserStore/WebKit logs; macOS 15 and source manifests | `d67b4207565a73c86ad9b9a5b52b102551b77f35fda1e9bf6f442ad7828ab7f3` |
| 15819954261 | Actual BrowserStore/WebKit logs; macOS 26 and source manifests | `1c676bf9f2e3e59b0c5b145c7267d88dd97aed1009223df00751afa77dc7a696` |
| 15819192604 | Production model logs; macOS 15 and source manifests | `f5b78c9770a55066668121b7fcb5ee0a3362fbaf7ef0db204f6b959fc98ab2c3` |
| 15819596839 | Production model logs; macOS 26 and source manifests | `093837b193bf87042211b4f30f38958a4374dff8efe5d8710789ee0c5ef51914` |
| 15819959652 | Actual native/compiler receipts and logs and source manifests | `baca86ce5e569de3c2e7544d530c6928be8a11bde8d282273ff18cfdda149928` |

Archives match GitHub's exact repository/run, size and digest metadata. Every worker source hash was independently compared with its Git blob, before and after checks. Job status comes from GitHub Actions check runs in the exact workflow check suite.

## Remaining integration

These results qualify identity/model/compiler integration, not an Alcove Chromium browsing window or download. The public DMG and current entry point still use WebKit. The [native presentation component](2026-12-04-native-presentation.md) has since verified the view host and separate display/command authority. Native root-window mounting, complete shared/split presentation and constructor engine choice before WebKit services start remain required. Keep Chrome's NSWindow delegate and intended host/content view intact.

Native URL/security policy, window refusal, permissions, downloads, media/fullscreen/capture, reader/Easel/Quick Browse/Mini Player, Chrome marketplace installation/prompts/actions/popups/removal/updates/private mode and original uBlock behavior must be integrated and exercised in Alcove. Separate signed-reference success does not qualify this custom host. Genuine matching-Team signing, service identity/restart, sidebar visuals, site/platform/architecture/DRM coverage, speed/energy measurements, engine update maintenance and source/license/release packaging remain open. The complete browser goal remains active.
