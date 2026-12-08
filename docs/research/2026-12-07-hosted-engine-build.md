# Hosted Chromium source build

The [hosted environment probe](https://github.com/SinfulSoul007/alcove/actions/runs/47792679598)
at `14f9062199e19efb660f50a23682a330f5b29ad9` measured 102,820,610,048 available
bytes (95.76 GiB) on the shared APFS checkout/scratch device. It used Xcode
26.5 build 17F42 and SDK 26.5. The owned Metal source compiled and linked;
the retained 3,526-byte Metal library was independently hashed and never
executed. The original artifact and all 978 tracked inputs before and after
matched their expected identities. This measured capacity exceeded the
advertised standard-runner storage; it does not guarantee the next machine's
capacity. [GitHub runner specifications](https://docs.github.com/en/actions/reference/runners/github-hosted-runners)

The runner had three CPUs and 7 GiB RAM. The pinned Ardia build guide records
about 30–32 GB for source/dependencies and roughly 45 GB for its observed
combined footprint. Those are historical measurements on different hardware.
Full build duration and memory use on the hosted runner remain to be measured.
[Pinned engine build guide](https://github.com/ardia-browser/ardia/blob/4a1798f6c0b6fed46834c88ca51e9c8c278074c2/docs/engine-build.md#rebuilding)

## Full build lane

The first [full source-build run](https://github.com/SinfulSoul007/alcove/actions/runs/47796500909)
at `69f9fb5190bc23d877e81331d5a679d842545da6` completed source acquisition,
dependency sync and hooks, then stopped at the driver’s PGO check. All 22
recorded setup commands succeeded; the original evidence ZIP and all 979
tracked files before and after were authenticated. Helium, GN, compilation and
linking were not reached. The check compared the hook’s uncompressed profile
with the publisher’s gzip-object size and MD5.

The exact GCS object generation `1794357178183958` was independently retrieved
with gzip transfer encoding preserved. Both the stored object and its streamed
expansion were verified:

| Representation | Bytes | SHA-256 |
| --- | ---: | --- |
| Stored gzip | 89,985,444 | `edd6ba4facde2cf6944d7ed4a7f7851d370b0ebaed131f7f1a70816bf7260cf9` |
| Compiler profile | 318,905,408 | `7e57c60838e577ccf1e27993bfc320844892b1f990499342d36a22471b34ce2c` |

At `750c5972f97b908016110535c2ebe9d538b31547`, the driver checks the decoded
compiler input’s exact size and SHA-256 and records expected and observed
values before refusal. Publisher transport metadata is labeled as reference
evidence, not as an independently downloaded object in that CI run. Three
offline regression tests cover decoded acceptance, compressed/wrong-length/
same-size-changed input, missing input and changed markers. Existing unittest
discovery includes them.

The second full run at `750c5972f97b908016110535c2ebe9d538b31547` matched
the decoded PGO size and SHA-256. All 22 recorded setup commands succeeded.
Helium applied 371 patches without fuzz, then stopped during domain substitution.
The suffixless cache filename selected plain tar mode, which rejected the
`compresslevel` passed by the pinned Helium script. The original evidence ZIP
and 980 tracked files before and after matched their expected identities.
[Second full run](https://github.com/SinfulSoul007/alcove/actions/runs/47801936038)

The third full run at `b1f91aaacb1fb25ace6891911cee479bef0f44d9` gave the
cache a `.tar.gz` suffix. The decoded PGO check passed again, and Helium,
post-Helium base capture and both ordered engine layers completed. The next
command, `04-check-ordered-series`, reported one replay mismatch across 95
steps and 317 paths in
`chrome/browser/resources/settings/appearance_page/appearance_behavior_page.html`.
The original logs identify the path. They contain neither compared file.
The original 146,311-byte ZIP (artifact 16055941255) matched GitHub's SHA-256
`38376866b58787e1204a369a2713bc5fcb9e4bc47328ef1147ef84ca168b0d09`, and all
981 tracked inputs matched Git before and after. Of 26 recorded commands, 25
exited successfully and the replay check exited 1. GN generation, compilation
and linking did not start. No framework artifact was uploaded.
[Third full run](https://github.com/SinfulSoul007/alcove/actions/runs/47806918849)

The prior apply log marked the settings patch as already applied. On the exact
captured base, BSD `patch` accepted a fuzzy reverse dry run while Git rejected
the reverse and applied the stock patch strictly. The driver now records the
patch, captured base and live file hashes. It applies the stock patch only to
the exact known base and checks the expected postimage. It leaves an exact
postimage intact and refuses any unexpected input. The full ordered replay
still runs and must pass. Three owned-input tests passed. Native build
qualification remains open.

The fourth full run at `aedfc3f2165952421cce1451859cd7a43a2aa251` applied
the strict repair. The full replay matched all 317 paths across 95 ordered
steps. Both individual engine layers passed their checks. Of 30 recorded
commands, 29 exited successfully. The release GN wrapper exited 1 because
`python3_bin_reldir.txt` was missing. Effective GN validation, compilation
and linking did not run. The original evidence ZIP (artifact 16058078171,
147,346 bytes) matched GitHub's SHA-256
`dd4d3802f963091e919703eb64d61198490698d99da4d54c06c8e9d1162b7fc5`,
and all 981 tracked files matched Git before and after. The job uploaded
only evidence. [Fourth full run](https://github.com/SinfulSoul007/alcove/actions/runs/47813393094)

With depot_tools automatic updates disabled, the pinned `gclient` wrapper
uses `vpython3`. The pinned GN and autoninja wrappers use a separate interpreter
launcher that reads the missing marker. The driver correction provisions the
pinned ARM64 CPython 3.11.8 package from the depot_tools bootstrap manifest in
the owned checkout. It verifies the installed CIPD instance and ARM64 client
before writing the marker exclusively, then probes the exact interpreter and
GN. It preserves the existing PGO, patch replay, toolchain and compilation
gates. Four isolated bootstrap tests and three existing PGO tests passed.
Hosted provisioning and GN results remain pending.
[Pinned depot_tools source](https://chromium.googlesource.com/chromium/tools/depot_tools/+/d18cd705fdb3541d6ff3dd5202c1e0b30f7383fc/)

The manual `engine-source-build` suite in the existing CI workflow uses a fresh
standard hosted Mac. It checks the actual OS, architecture, SDK, disk budget
and Metal toolchain on that run, then acquires the exact Chromium, Ardia,
Helium and depot_tools revisions. It freezes the resolved Ardia Siso instance,
checks the Chromium dependency specification before hooks, and verifies the
installed Siso and ARM PGO inputs, and records the installed compiler version
and digest. The three locked Alcove patches
are applied to a separate derived Ardia commit. Helium transformation, base
capture, ordered patches, layer checks and release GN generation precede the
memory-limited official ThinLTO/PGO `chrome_framework` build.

The driver reserves upload time before the hosted job's six-hour limit. Its
64 GiB initial disk budget and 4 GiB reserve are operational choices, not
upstream minimum requirements. Existing CI jobs and release gates are retained.
Build children receive no Actions or proxy credentials from the driver.

```sh
gh workflow run ci.yml --repo SinfulSoul007/alcove \
  --ref feature/connection-information \
  -f suite=engine-source-build -f engine_build_phase=full
```

`full` is the default phase. The separate `prepare` phase stops after GN
generation and cannot publish a framework. Only a successful full build may
upload the source-built arm64 framework, matching headers, inventory, selected
exports, source archives, patches, notices and input receipts. Bounded evidence
logs are retained when a stage fails. A normal compiler-created signature is
not Developer ID signing or notarization. This lane launches no browser and
changes none of the eight retained preview pins.

## What follows

A successful full artifact still needs independent source, archive, ABI,
helper, resource and signature inspection before an explicit derived-preview
packaging path can consume it. Existing retained preview inputs remain the
default. Actual browser startup, websites, normal/private uBlock filtering,
arbitrary extensions, sidebar pixels, installed distribution and updates need
their own native evidence. The public download remains the WebKit preview.
The [browser checkpoint](2026-12-07-engine-identity-and-pane-focus.md) records
the currently verified app and native-control behavior.

The corrected direct Library fixture passed 13/17 with the guard removed and
17/17 with it enabled. Both runs exercised the same visible AppKit Library
action and production BrowserStore against a controlled Chromium page boundary.
Without the guard the button consumed the archive and inserted a Quick record
in both the live and saved documents. The ciphertext changed. The guarded
action displayed the refusal and preserved the records and exact ciphertext.
[Guard removed](https://github.com/SinfulSoul007/alcove/actions/runs/47812133212) ·
[Guard enabled](https://github.com/SinfulSoul007/alcove/actions/runs/47810683797)
