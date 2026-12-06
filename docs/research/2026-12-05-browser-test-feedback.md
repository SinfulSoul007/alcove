# Browser fixture compile feedback, 2026-12-05

`scripts/build.sh` now compiles test targets with
`-whole-module-optimization -Onone`. This changes how Swift schedules compilation,
while retaining unoptimized code generation. It applies only when the requested
mode is `test` or ends in `-test`; the production release flags are unchanged.

At measured commit `bab73eebc2776ccd97c8e64f68b764cc32a36138`, the full browser
fixture contains 188 Browser source files plus its fixture. Previously the driver
scheduled 189 frontend jobs, each with access to the other source files.
Whole-module mode schedules one frontend job. This removes repeated
parsing within each compile, including the first compile of a fixture. It does
not require a cached test executable or a previous successful run.

Every existing fixture source, compile warning policy, executable invocation,
argument, environment assignment and exit handling remains in place. The
macOS 14 deployment target, resource validation and release gates remain in place.
Fixtures continue to run as separate processes. No generated fixture source or
test launcher is introduced.

## Measurement

The experiment used Apple Swift 6.3.3
(`swiftlang-6.3.3.1.3 clang-2100.1.1.101`), the macOS 26.5 SDK and the
`arm64-apple-macosx14.0` target. Only a Foundation fixture ran on the host.
Browser/AppKit fixture verification here is compile-only; native runtime gates
still require the qualified disposable CI environment.

The actual `BrowserSheetQuitChecks.swift` fixture was compiled and linked against
all 188 Browser source files. The 64 BrowserCore inputs were first compiled to the
same testable library for both measurements. Sources came from a frozen
`git archive` of the measured commit, so concurrent worktree changes could not
affect the comparison. Both compile modes used the same warmed SDK module cache,
same output path and exact source bytes, with newly emitted objects each time.

| Actual browser fixture | Frontend jobs | Compile and link | Exit / stderr |
| --- | ---: | ---: | --- |
| Existing defaults | 189 | 62.193 s | 0 / empty |
| Whole module, `-Onone` | 1 | 24.245 s | 0 / empty |

This is a 2.57 times speedup, or a 61% reduction in compilation time, for one real
fixture. All 253 input hashes matched before and after compilation. The native
executable was never launched. The canonical source-map SHA-256 is
`ae6f198b669528838b5c7e4e1842d458acf5d944bbf53957dc650852e078fecf`;
the fixture's SHA-256 is
`07415f5de72b10ba56bce230ac15ed2e383ab295556bcc5b85134556e56adcbe`.
`native-compile-receipt.json` in the local experiment directory below records
both exact commands, all input hashes and the compile results. Full-suite runtime
duration and native UI behavior still need CI verification on the resulting
candidate.

A 37-file Foundation program used the same source paths, output path, module
cache, compiler flags and inherited environment for both modes. Each invocation
compiled and linked its executable again. The added flags were the only compile
change. Alternating modes after warming the SDK module cache gave:

| Mode | Frontend jobs | First measurement | Repeated measurement |
| --- | ---: | ---: | ---: |
| Existing defaults | 37 | 2.730 s | 2.606 s |
| Whole module, `-Onone` | 1 | 0.313 s | 0.322 s |

That is approximately 8.4 times faster for this small fixture; it is not a
prediction of total CI duration. Both executables produced identical JSON
results for literal arguments containing spaces and `$VALUE`, the same inherited
environment marker, and the same calculated result. Both returned 0 normally
and 23 for the deliberate failure argument. Both modes also rejected an
unmutated `var` with the same `-warnings-as-errors` diagnostic and exit status 1.
SHA-256 checks before and after compilation confirmed unchanged source bytes.

The Foundation receipt's source-map SHA-256 is
`a36ac167c5d59be46a7fdbd71f4eac532c15afa54a1cebbcf0e89e662fa82d03`.
The local experiment directory is
`/private/tmp/alcove-browser-build-feedback`; its
`foundation-receipt.json` records the full argv, source hashes, timings, stdout,
stderr and exit statuses. This temporary directory is supporting local evidence,
not a dependency of the build.

## Reproduction

For a source list assembled exactly as `STORE_SOURCES` in the build script,
compare these two compile commands, keeping their output and dependency paths
the same. Use an isolated output directory. The browser executable must only run
in the qualified native test environment.

```bash
# Recreate the original base flags; do not copy the new test-only additions.
FLAGS=(-sdk "$SDK" -module-cache-path "$MANUAL/module-cache" \
  -target "$ARCH-apple-macosx14.0")
# Use the exact STORE_SOURCES array from scripts/build.sh.
xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors \
  -I "$MANUAL" -L "$MANUAL" -lBrowserCore \
  -Xlinker -rpath -Xlinker "$MANUAL" \
  "${STORE_SOURCES[@]}" scripts/BrowserSheetQuitChecks.swift \
  -o "$MANUAL/browser-sheet-quit-checks"

# Repeat with the new driver/code-generation mode:
xcrun swiftc "${FLAGS[@]}" -whole-module-optimization -Onone \
  -parse-as-library -warnings-as-errors \
  -I "$MANUAL" -L "$MANUAL" -lBrowserCore \
  -Xlinker -rpath -Xlinker "$MANUAL" \
  "${STORE_SOURCES[@]}" scripts/BrowserSheetQuitChecks.swift \
  -o "$MANUAL/browser-sheet-quit-checks"
```

Append `-driver-print-jobs` to inspect scheduling without compiling. Capture
source hashes before and after, compiler version, exact commands and
`time.monotonic()` durations. Do not use a previously emitted executable as a
passing compile result.

## Why this mode

The initial `-enable-batch-mode` experiment reduced frontend jobs, but this
installed Swift driver wrote temporary objects named `*-2.o` while its linker
expected `*-1.o`. Both explicit and automatic batch partitioning failed to link.
An explicit output-file map resolved that synthetic failure, but would require
an additional compiler wrapper. Whole-module compilation with `-Onone` compiled
and linked directly, keeping the implementation to the test flags above.

The first unqualified `xcrun` experiment selected SDK 27, which was incompatible
with this installed compiler's textual Swift interfaces. The measured successful
experiments explicitly select SDK 26.5, matching the existing build script's SDK
preference. No SDK selection or compiler diagnostic was relaxed in the build.

Swift documents whole-module compilation independently of optimization level in
[CompilerPerformance.md](https://github.com/swiftlang/swift/blob/main/docs/CompilerPerformance.md).
The implementation retains `-Onone`; no fixture assertions or release requirements
were changed to obtain these timings.
