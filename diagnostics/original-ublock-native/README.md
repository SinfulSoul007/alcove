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

## Build and verify from a local compiler

Use the [local compiler and approval procedure](../../docs/research/2026-12-07-persistent-engine-compile.md) to produce the framework bundle and a reviewed local manifest. Set `DEVELOPER_DIR` to the same Xcode installation used for that framework. The app and diagnostic both check the exact build of Xcode and the SDK settings recorded by the compiler. The hosted workflow continues to use its own artifact verifier.

```sh
python3 -B diagnostics/original-ublock-native/prepare-ublock-fixture.py \
  --local-producer --derived-inputs "$approved_engine_bundle" \
  --approval-manifest "$approved_manifest" --approval-sha256 "$approved_manifest_sha256" \
  --app-source-commit "$fixture_commit" --sdk "$matching_macos_sdk" --output "$fresh_output"
```

Review the build receipt and the loopback script and supply their separate SHA-256 digests. Keep the app and producer Git commits available in the checkout. The verifier reads the package without opening a browser, rechecks its original compiler receipts, compares the source inputs against both commits and checks the framework and owner bytes. It reports `engineExecuted: false` even on success.

```sh
python3 -B diagnostics/original-ublock-native/run-ublock-fixture.py \
  --verify-only --local-producer --app-source-commit "$fixture_commit" \
  --approval-sha256 "$approved_manifest_sha256" --receipt "$fresh_output/package/receipt.json" \
  --receipt-sha256 "$diagnostic_build_receipt_sha256" --loopback-sha256 "$reviewed_loopback_sha256"
```

For core smoke or sidebar motion, add `--core-smoke` or `--sidebar-motion` to both commands and use the corresponding loopback script's digest. Each build needs a fresh output directory. Keep local diagnostic packages private because their receipts contain absolute build paths.

`--local-producer` selects the engine's origin. By default, the diagnostic above still requires the hosted environment below for execution. On that runner, keep the same verification arguments and replace `--verify-only` with `--evidence "$RUNNER_TEMP/alcove-local-evidence"`. The hosted workflow fetches hosted builds only. The separate sidebar motion runner accepts hosted builds only.

## Test on a disposable Mac

Use a clean, logged-in Apple silicon macOS 26 guest outside CI. The guest must have a visible desktop, a non-root user, Git and Python with process supervision through `os.waitid` or macOS `kqueue`. Only the build machine needs the producer's exact Xcode and SDK. The guest checks the recorded compiler provenance and launches a prebuilt diagnostic. The explicit opt-in declares the guest disposable. The supervisor cannot determine whether the machine contains personal data.

On the build machine, prepare a separate owner. Add `--core-smoke` to **both** commands in this section for [core smoke](../chromium-actual-native/core-smoke/README.md). Use a fresh package and fresh evidence directory for each test.

```sh
python3 -B diagnostics/original-ublock-native/prepare-ublock-fixture.py \
  --local-producer --disposable-mac --derived-inputs "$approved_engine_bundle" \
  --approval-manifest "$approved_manifest" --approval-sha256 "$approved_manifest_sha256" \
  --app-source-commit "$fixture_commit" --sdk "$matching_macos_sdk" --output "$fresh_output"
```

Review the build receipt and the matching loopback script (`loopback_ublock.py` or `loopback_core_smoke.py`). Record their SHA-256 digests separately. Transfer the complete private `package` directory with its original permissions and symlinks. The guest checkout needs the exact fixture commit and local Git objects for the approved producer and any packaging retry. Keep macOS protections in place. If the unsealed bundle cannot launch, retain the failure evidence. Changing or signing the packaged images invalidates the receipt.

Run the following from that checkout inside the guest. For a preliminary offline check, replace `--evidence "$fresh_evidence"` with `--verify-only` and omit the environment opt-in.

```sh
ALCOVE_DISPOSABLE_MAC=1 python3 -B diagnostics/original-ublock-native/run-ublock-fixture.py \
  --local-producer --disposable-mac --app-source-commit "$fixture_commit" \
  --approval-sha256 "$approved_manifest_sha256" --receipt "$guest_package/receipt.json" \
  --receipt-sha256 "$diagnostic_build_receipt_sha256" --loopback-sha256 "$reviewed_loopback_sha256" \
  --evidence "$fresh_evidence"
```

The supervisor uses a fresh mode-0700 directory, private home and temporary paths, and a restricted child environment. The uBlock installer needs access to its pinned public release. Both tests retain the usual independent HTTP checks and reverify the package after execution. The receipt and `native-diagnostic.json` identify `executionTarget` as `disposable-mac` and keep `productQualified` false. Hosted and disposable packages have distinct executable names, bundle IDs and runtime guards. Their receipts cannot be interchanged.

## Run the diagnostic on the qualified hosted runner

Use the reviewed SHA-256 of the linked diagnostic build receipt and the reviewed SHA-256 of `loopback_ublock.py`. Run from the same diagnostic source as the built fixture.

```sh
python3 -B diagnostics/original-ublock-native/run-ublock-fixture.py \
  --receipt "$fresh_output/package/receipt.json" \
  --receipt-sha256 "$diagnostic_build_receipt_sha256" \
  --loopback-sha256 "$reviewed_loopback_sha256" \
  --evidence "$RUNNER_TEMP/alcove-ublock-diagnostic-evidence"
```

The supervisor requires GitHub-hosted ARM64 macOS 26 with Xcode and SDK 26.5. It verifies the bundle, launches the exact diagnostic owner under the runner's ordinary launch policy, and supervises the owner and loopback server in separate process groups. It passes canonical `RUNNER_TEMP` and `ALCOVE_UBLOCK_DIAGNOSTIC_INPUT` for Chromium helpers to inherit. The launcher writes that input to a fresh mode-0700 child of `RUNNER_TEMP`. Only the owner reads the JSON and creates its test profile and metadata.

The native installer needs the normal public GitHub release route. Retain the build receipt and the evidence directory, which contains bounded logs, the launch verdict, and any available native report and separate HTTP request counts. The profile and metadata live in temporary scratch and are excluded from evidence. `diagnosticPassed` requires clean exits, a reverified bundle and agreement between the native report and the loopback server's own records for every probe. `productQualified` remains false.

Each probe compares the exact mounted Chromium tab's nonce-specific rendered title with request counts independently recorded by the loopback server. The normal control cycles through absent, enabled, disabled, enabled again, and removed. The private test distinguishes an ordinary private group, the explicitly opted-in group, and a genuinely fresh group opened after all earlier private native owners retire. A mismatch or timeout retains partial evidence and fails the lane.

## Offline coverage

```sh
python3 -B -m unittest discover -s diagnostics/chromium-delivery -p 'original_ublock_*checks.py' -v
python3 -B -m unittest discover -s diagnostics/chromium-delivery -p 'local_native_diagnostic_checks.py' -v
```

The existing Ubuntu package-input job discovers these checks. They cover response generation, request accounting, evidence validation, bounded process logs and timeout cleanup using an owned Python process. Native filtering and installer behavior require the separately launched fixture.

On ARM64 macOS, offline Swift checks exercise the production launch plan, helper startup gate, and registry readback used by the diagnostic. They simulate a failed refresh retaining a previously valid uBlock row. Set `macos_26_5_sdk` to the explicit SDK path and run from the repository root.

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
    "$qa/UBlockFixtureLocation.swift" "$qa/DerivedChromiumNativeExtensionLane.swift" \
    "$qa/UBlockFixtureLocationChecks.swift" -o "$scratch/checks" &&
  "$scratch/checks"
)
```
