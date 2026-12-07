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

The [corrected full build](https://github.com/SinfulSoul007/alcove/actions/runs/47801936038)
was dispatched at `750c597`. Its result must be read from the run and retained
artifacts; launching it is not evidence of a successful framework build.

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
