# Private uBlock for Chromium — verified source checkpoint

Production source: `f7fa2b366b059fc202ab7f72db3cb80d6a531a8d`.
This adds an explicit private-uBlock installation path in development source.
Actual Chromium startup, installation and private filtering remain unqualified.
The public DMG is still the WebKit 0.24 preview.

## Behavior and ownership

The Chromium private toolbar and Extensions command now prepare the exact
private window's profile before its first website opens. The ordinary profile
binder owns that explicit demand, with cancellation and a 30-second preparation
deadline. No temporary website URL or saved normal account is used. Private
management is an explicit provider capability; its default remains denied.

Installation uses the existing official, hash-pinned, unmodified uBlock Origin
1.77.0 package. The review explicitly covers access to private website data,
developer mode, manual updates and possible extension storage on disk. It does
not promise that closing a window erases every extension artifact. Normal
installation keeps its existing review and leaves private access off.

A distinct extension-only capability validates the held OTR profile, its actual
loaded regular parent and the fresh reserved parent directory. It never borrows
the downloads capability. Monotonic window, engine-lifecycle and exact-storage
authority stamps reject close/quit/revoke-and-restore cycles while preserving
unrelated profile activity. Native callbacks read caches; SDK and filesystem
validation happen after native delivery.

The original source must survive download, review, publication, installation,
configuration and final status. Both newly published and reused packages retain
root/owner/record/revision directory descriptors. Same-path directory replacement
or removal invalidates the operation. `created=false` still confers no cleanup
ownership. This guards published directory identity; it is not a promise that
other software running as the same user cannot edit unpacked files later.

Private access is configured once, after a fresh registry match for installed
ID, exact published path, enabled state and policy. Success requires another
fresh enabled registry row with incognito access. Chromium reloads unpacked
extensions after changing the preference, so confirmation allows up to 30
100 ms read-only rechecks under the original 45-second deadline. Only the
specific absent/reloading states qualify; foreign identity/path or policy changes
fail. No permission write is retried. See [Chromium's reload transition](https://github.com/chromium/chromium/blob/158.0.8127.88/extensions/browser/extension_registrar.cc#L1098-L1141).

## Verification

The [focused CI run](https://github.com/SinfulSoul007/alcove/actions/runs/47755857645)
passed all five selected jobs at the production source above.

| Check | Result | Actual scope |
| --- | --- | --- |
| Private toolbar routing | 29/29 | Real AppKit toolbar/coordinator, original provider/store/anchor, revocation and reentrant replacement/hide/reparent/shutdown |
| Normal/private uBlock review | 7/7 | Actual NSAlert construction, disclosure and affirmative/cancel button defaults; synthetic package |
| Stored-page/profile regression | 369/369 | Actual BrowserStore and binder, including blank-private preparation, deadline and close/cancel; controlled engine boundary |
| Private activation | 61/61 | Fresh identity/path, policy, acknowledgement vs reload readiness, one configure, cancellation, duplicate and reentrant replies |
| Private ownership scope | 25/25 | Exact OTR/parent, callback-safe liveness, relevant and unrelated authority changes, directory replacement during native queries |
| Published package revision | 51/51 | New/reused identity, replacement/removal and cleanup ownership, plus package regressions |
| Original uBlock installer model | 39/39 | Existing default behavior plus activation hook, original completion and teardown revocation |
| BrowserCore XCTest / package integrity | Passed | Selected existing CI gates; this is not the complete release suite |

The three native artifacts were authenticated against their GitHub ZIP digests
and all 950 tracked source inputs before/after execution. Repeated policy logs
are not extra unique coverage. Native fixtures execute only in disposable
macOS 26 ARM / Xcode 26.5 CI and use controlled engine boundaries. No vendor
Chromium process, real extension code, private browsing session, signing
credential or user Keychain data was exercised by these tests.

The optimized Apple silicon app compiles/links against the actual pinned SDK:
340 Git-bound inputs, both compiler exits zero, empty logs, all 531 vendor
entries unchanged and 16 native images. The retained unsealed app is
`work/browser-delivery-20261207-private-extensions-optimized/package/AlcoveChromiumPreview.app`.
Owner SHA-256: `dc9adad10833281c17c0fcab17fdc526635d57764267c81ab86836a05e33d2fb`.
Strict seal verification still fails as expected for this development package.
No signing, vendor byte modification or protection relaxation was performed.

## Remaining browser work

- Actual Chromium startup/sites and normal/private uBlock filtering, installation,
  options/action behavior and reload timing; child-process confinement,
  performance, supported OS/architecture and installed distribution checks.
- General private extension installation/management and private toolbar actions,
  beyond this original-uBlock setup path. General private-permission applicability
  and file-access UI still need authoritative engine metadata.
- Alcove's own engine safe-storage namespace and password-save request identity,
  followed by real secure-storage and prompt testing. Current Ardia identifiers
  are unchanged; the dedicated VM still reports no guest display and legitimate
  development signing setup remains unresolved.
- The retained temporal WebKit sidebar failures (four on macOS 15, five on 26),
  native live-page Easel capture, selected-local-file restoration and full release
  qualification. No existing gate was removed or waived.

The [previous native workflow checkpoint](2026-12-07-native-chromium-workflows.md)
records devices, address/card prompts, casting, Options and earlier feature
verification. This milestone does not establish full Arc parity, Safari speed,
arbitrary extension compatibility or a release-ready Chromium download.
