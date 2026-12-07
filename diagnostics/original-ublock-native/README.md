# Actual Chromium uBlock Origin diagnostic

This lane qualifies the existing original uBlock Origin installer, normal extension controls, private opt-in and real network filtering. It uses an independently approved derived Ardia framework and a separate diagnostic owner with the production engine identity gate. The ordinary app entry and product bundle remain unchanged.

The candidate script request matches a generic network rule in the default bundled EasyList. [The rule receipt](official-filter-source.json) binds its location and digest to the official Chromium 1.77.0 ZIP pinned by Alcove. The fixture uses the normal product installer to retrieve and authenticate that release. Before probing traffic or opening an installer, it checks the product pin’s version, archive size, and SHA-256 against this receipt. An installer pin change requires renewed rule verification and an updated receipt and guard. The only generated pages and scripts belong to the owned loopback server. The default filter lists determine the live result, including any ordinary list refresh. [Official uBlock Origin release](https://github.com/gorhill/uBlock/releases/tag/1.77.0) · [EasyList project](https://easylist.to/)

## Build the diagnostic

Use an exact committed Alcove source tree, an independently authenticated hosted engine artifact, and the separately recorded SHA-256 of its approved input manifest. Select SDK 26.5 and a fresh output directory. The QA recipe uses the same verified engine snapshot, headers, compiler and Mach-O checks as the [derived app packager](../../scripts/prepare-derived-chromium-preview.py). It substitutes only its explicit diagnostic Swift entry and generates the separate `dev.openbrowser.chromium-derived-ublock-diagnostic` bundle.

```sh
python3 -B diagnostics/original-ublock-native/prepare-ublock-fixture.py \
  --derived-inputs "$approved_engine_bundle" \
  --approval-manifest "$approved_manifest" \
  --approval-sha256 "$approved_manifest_sha256" \
  --app-source-commit "$fixture_commit" \
  --sdk "$macos_26_5_sdk" \
  --output "$fresh_output"
```

The package and receipt are under `$fresh_output/package`. The receipt records the actual linked owner, engine and helpers. The package is unsealed. Launch qualification separately requires a disposable environment that accepts the actual bundle without changing native protections.

## Run the diagnostic on the qualified hosted runner

Keep the companion server running until the app exits. Copy the printed origin into `UBLOCK_LOOPBACK_ORIGIN`.

```sh
python3 -B diagnostics/original-ublock-native/loopback_ublock.py --seconds 900
```

Create a fresh mode-0700 directory named `alcove-ublock-fixture-*` directly under canonical `RUNNER_TEMP`. Write `input.json` there with `root` set to its canonical file URL and `origin` set to the printed HTTP origin. Pass the canonical JSON path in `ALCOVE_UBLOCK_DIAGNOSTIC_INPUT`. The browser process requires qualified hosted ARM64 macOS 26 with Xcode and SDK 26.5. The diagnostic creates its own profile and metadata paths inside that directory.

Keep `RUNNER_TEMP` and `ALCOVE_UBLOCK_DIAGNOSTIC_INPUT` in the owner launch environment for Chromium to inherit. The owner and helpers derive the same engine profile root from the validated scratch location. Only the owner reads the JSON and creates fixture state.

Start the diagnostic bundle's exact owner executable under the qualified runner's ordinary launch policy and an owned process supervisor with a deadline. The native installer needs the normal public GitHub release route. Retain actual launch status, stderr and the fresh `native-original-ublock.json`; leave the test data roots in runner scratch. Success requires a zero exit, the retained report with no failure, and the full set of native and HTTP observations. Missing evidence or a launch refusal leaves filtering unqualified.

Each probe compares the exact mounted Chromium tab's nonce-specific rendered title with request counts independently recorded by the loopback server. The normal control cycles through absent, enabled, disabled, enabled again, and removed. The private test distinguishes an ordinary private group, the explicitly opted-in group, and a genuinely fresh group opened after all earlier private native owners retire. A mismatch or timeout retains partial evidence and fails the lane.

## Offline coverage

```sh
python3 -B -m unittest discover -s diagnostics/chromium-delivery -p 'original_ublock_loopback_checks.py' -v
```

The same test is discovered by the existing Ubuntu package-input checks. It exercises only response generation and request accounting. Native filtering and installer behavior require the separately launched fixture.

On ARM64 macOS, the fixture location check uses the production launch plan and startup gate with Foundation and Darwin only. Set `macos_26_5_sdk` to the explicit SDK path and run from the repository root.

```sh
(
  scratch="$(mktemp -d)" || exit
  trap 'rm -rf -- "$scratch"' EXIT
  qa=diagnostics/original-ublock-native
  swiftc_flags=(-sdk "$macos_26_5_sdk" -target arm64-apple-macosx14.0 \
    -module-cache-path "$scratch/cache" -parse-as-library -warnings-as-errors)
  /usr/bin/swiftc "${swiftc_flags[@]}" -emit-module -emit-object -whole-module-optimization \
    -module-name BrowserCore -emit-module-path "$scratch/BrowserCore.swiftmodule" \
    Sources/BrowserCore/EngineProfiles.swift Sources/BrowserCore/EngineLaunch.swift \
    Sources/BrowserCore/EngineDerivedIdentity.swift -o "$scratch/BrowserCore.o" &&
  /usr/bin/swiftc "${swiftc_flags[@]}" -I "$scratch" "$scratch/BrowserCore.o" \
    "$qa/UBlockFixtureLocation.swift" "$qa/UBlockFixtureLocationChecks.swift" -o "$scratch/checks" &&
  "$scratch/checks"
)
```
