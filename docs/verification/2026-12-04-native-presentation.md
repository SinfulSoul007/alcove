# Native page presentation verification

Implementation: `65cb1131ffefe0ac3cb827c1fb6d6dd4f2519428`.
CI diagnostic: `e4c5a0dfb5507c75f29aceeb2137110b44486c92`.
The diagnostic changes only `.github/workflows/ci.yml`; application sources and checks are identical.

[Run 47296904092](https://github.com/SinfulSoul007/alcove/actions/runs/47296904092) completed successfully. The two production model jobs, two actual BrowserStore/NSView/WebKit jobs and actual native compiler job passed. This focused run skipped the full browser matrix.

| Check | Result |
| --- | --- |
| Production display/command lifetime | 41 checks passed per OS |
| Stored identity/native window/startup/profile/window regressions | 39/48/52/44/43 checks passed per OS |
| Actual BrowserStore and NSView-host checks | 62 checks passed per OS |
| Actual WebKit page/backend baseline | 15 checks passed per OS, including cleanup/recovery |
| Actual native adapters and complete consumer | All three compiler stages passed; all 161 browser Swift sources compiled and linked |
| Native compiler inputs | All 213 match tracked source and pinned engine bytes |
| Worker source | All 620 tracked files match exact Git blobs before and after checks in every artifact |

Presentation uses a separate internal profile lease and actual session/table membership. Pending close/quit preserves already-owned page display while navigation, selection and creation remain blocked. Cancellation retains the stored generation. Suspended/unregistered storage, wrong private/profile/window scope, removal, replacement and terminal shutdown revoke presentation. Lifecycle observers invalidate UI after native delivery without granting metadata or command authority.

A pure monotonic source revision spans view resolution and final validation. Revocable model tickets include the physical binding and exact source attachment. Mounted views cache only the validated revision/identity and a weak owning window; routine input revalidates the pure ticket without repeating native tab enumeration. A view or scope change during lookup rejects the stale snapshot. NativePageHost sizes the page to its viewport, preserves routine first-responder state, prevents competing hosts, rejects foreign parents, and makes stale dismantles unable to remove replacement/transferred views. An already-parented engine view requires the exact parent supplied by the native source and its actual owning window. That parent is the engine's [explicit host view](https://github.com/ardia-browser/ardia/blob/4a1798f6c0b6fed46834c88ca51e9c8c278074c2/engine/ardiacore/src/ardia/core/ac_window_host.mm), rather than any sibling in the same window.

Fresh review findings were reproduced before fixes. Foundation checks recorded 41 checks with 4 failures for final-query close/quit races and terminal/late profile reads, then 41 with 0. Actual macOS 26 BrowserStore/NSView checks recorded 62 checks with 4 failures for transient source revisions, stale view identity, foreign-parent reparenting and repeated input resolution in [run 47295707133](https://github.com/SinfulSoul007/alcove/actions/runs/47295707133), then 62 with 0 on both systems. The unchanged-mount input test proves no repeated source resolution; it is not a browser latency or energy benchmark. Terminal tests count native profile getters as well as page getters. Actual native profile callbacks now check liveness before inspecting returned descriptors.

Local checks passed 281 Foundation assertions, the default source/UI compile-only binary, and the actual engine adapters/full consumer. No browser or engine executed on the user's host; signatures and runtime protections were not changed. The native compiler jobs also did not execute Chromium. CI GUI checks use real AppKit views and actual BrowserStore/WebKit with controlled native page sources; they do not prove a Chromium browsing window.

## Authenticated artifacts

| ID | Contents | Archive SHA-256 |
| --- | --- | --- |
| 15823450464 | Actual BrowserStore/NSView/WebKit logs; macOS 15 and source manifests | `392e7fc28689ab523181e0ba7ab097743c6ef8bff02d5a0af78ec5b3a54baba4` |
| 15822162988 | Actual BrowserStore/NSView/WebKit logs; macOS 26 and source manifests | `6b07476ef3e28313e8a2df0316988d1868f75379ee98372e0e365ec88b0671b4` |
| 15823151876 | Production model logs; macOS 15 and source manifests | `6acfeb37ad3524fc57be73f5cee9f6ccb66e4edf723b397b251843e846c11680` |
| 15821549072 | Production model logs; macOS 26 and source manifests | `1c366a60ee0742549c967526e93ee29905e97e9445b9d39f81b8477faf8340e6` |
| 15823595125 | Actual native/compiler receipts and logs and source manifests | `a211737d28d907551d83269092f011dd4f7babbac3572afb2c8a55076fcfb101` |

All archive sizes/digests match GitHub metadata for the exact repository/run. Every worker source hash was independently matched to its Git blob before and after checks; job status was checked in the exact GitHub Actions workflow check suite.

## Remaining browser integration

The public DMG and default entry still use WebKit. Native window root mounting inside owner.hostView, constructor engine selection before WebKit services start, saved-tab restore/selection/visibility/focus and close/archive/reopen flows remain required. The UI bridge must refresh native metadata after quit cancellation or storage access resumes, including commits suppressed while commands were unavailable.

Protected native URLs/redirects/popups, native window refusal, permissions, downloads, extension marketplace/install prompts/actions/popups/removal/updates/private mode and original uBlock must work in Alcove. Media/fullscreen/capture/Mini Player, reader/Easel/Quick Browse, service identity/Keychain/restart, genuine matching-Team signing, full visual/site/platform/architecture/DRM coverage, speed/energy measurements and engine/source/license/release packaging remain open. Existing sidebar paint defects remain unqualified. These results do not qualify a Chromium browser download or the complete browser goal.

The separate [bootstrap full regression run](2026-12-03-chromium-bootstrap.md) also completed successfully on its original implementation source: 4,576 PASS assertions on macOS 15 and 4,573 on macOS 26, no FAIL lines. It remains separate from the focused checks of this implementation.
