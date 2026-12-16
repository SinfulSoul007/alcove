# Actual-Ardia Quick Browse diagnostic

This diagnostic builds a separate `AlcoveChromiumQuickDiagnostic.app` with bundle identifier `dev.openbrowser.chromium-derived-quick-diagnostic`. Its entry starts the real derived identity gate, runtime, UI and Chromium services. A temporary metadata vault and diagnostic key isolate two test processes from ordinary browsing data. The fixture calls the actual New Quick menu, verifies a committed loopback page and saved record, closes the last primary, then verifies the same compact page can navigate. The second process presses Resume in the actual Library sheet, verifies reuse of the exact saved row and closes the compact window.

The Recovery candidate is fixture data. `fixtures/recovery.patch.b64` decodes to the exact reviewed patch with SHA-256 `5d867f3c4e23fa62d288c1f63d95787a3e7791fd589c1b728450a77701d11298`. The adjacent map pins all eight preimages and postimages against the reviewed Chromium settings source. The rebase keeps the Library Resume implementation and all seven other recovery files byte-identical. The diagnostic settings also retain the incoming-link restriction. The build applies it only to private scratch copied from an exact Git commit. The ordinary app entry and package remain separate. The uBlock diagnostic is a separate lane.

The Reader keyboard change updates the two hashes for `BrowserAppDelegate.swift`. Applying the unchanged patch to both inputs produces the same two Reader Escape call changes in the output. All seven other input and output records match the previous map. The Git base and typecheck hashes describe the original diagnostic. Recheck the selected commit with the commands below.

## Offline checks

Run from the repository root. The first command also runs in the Ubuntu Chromium package-input job. It verifies the real fixture bytes and tests the staging mechanism in synthetic scratch using Python and Git. The second command optionally tests the actual overlay against the selected Git commit.

```sh
fixture_dir=diagnostics/chromium-actual-native/quick-browse
app_commit="$(git rev-parse HEAD)"
python3 -B "$fixture_dir/offline_fixture_checks.py"
python3 -B "$fixture_dir/offline_fixture_checks.py" --repo . --app-source-commit "$app_commit"
```

## SDK-only typecheck

On macOS ARM64 with SDK 26.5, `ardia_header` must identify the authenticated public `ArdiaCore.h`. The script checks its SHA-256 before staging it and emits a BrowserCore Swift module for the fixture typecheck. No runtime verdict follows from this step.

```sh
fixture_sha=94516a53497f8cd951bcbee9260c70d158fdfdc6e4242879d91063143390f605
guard_sha=ce979f58f51248865f326adbefe7e00d5d905d20d6a500213da8b9536f1e94e0
sdk="$(xcrun --sdk macosx --show-sdk-path)"
mkdir -p .build
python3 -B "$fixture_dir/typecheck_fixture.py" --repo . --app-source-commit "$app_commit" \
  --sdk "$sdk" --ardia-header "$ardia_header" --fixture-sha256 "$fixture_sha" \
  --output .build/chromium-quick-diagnostic-typecheck
```

The browser and helper entries derive the same engine root from the inherited configuration pathname inside the runner's private scratch directory. Helpers validate that scope before entering the ordinary derived startup gate and use their original argv. The isolated Swift regression exercises the actual launch plan and gate without importing AppKit or Ardia. Run it on macOS ARM64 with SDK 26.5.

```sh
/usr/bin/swiftc -sdk "$sdk" -target arm64-apple-macosx14.0 -parse-as-library -warnings-as-errors \
  Sources/BrowserCore/EngineProfiles.swift Sources/BrowserCore/EngineLaunch.swift \
  Sources/BrowserCore/EngineDerivedIdentity.swift "$fixture_dir/QuickFixtureLaunchLocation.swift" \
  "$fixture_dir/fixtures/QuickFixtureHelperLaunchChecks.swift" -o .build/chromium-quick-helper-checks
.build/chromium-quick-helper-checks
```

## Linked diagnostic on the qualified hosted runner

Select `engine-derived-core-smoke` for [navigation, windows and storage](../core-smoke/README.md), `engine-derived-ublock-diagnostic` for [original uBlock](../../original-ublock-native/README.md), `engine-derived-sidebar-motion` for [sidebar motion](../sidebar-motion/README.md), or `engine-derived-quick-diagnostic` for Quick Browse. All four use the same authenticated fetch. Each selects its own fixed app build, loopback source, runner, evidence files and verdict. The dispatch inputs keep the names `derived_quick_approval_b64` and `derived_quick_approval_sha256` for every suite.

Use the existing verifier's approval format. Its provenance names the exact successful engine source commit, derived commit, key, GitHub run, attempt, artifact ID and original ZIP digest. The app checkout is recorded separately. Wait for independently authenticated full engine output before dispatch. The lane verifies the same repository, exact producer attempt and full build job, original archive digest, and every expected file pin. It uses the hosted Actions read token only to resolve the download. [GitHub run attempts](https://docs.github.com/en/rest/actions/workflow-runs#get-a-workflow-run-attempt) · [GitHub artifact download](https://docs.github.com/en/rest/actions/artifacts#download-an-artifact)

Prepare the dispatch input with the actual reviewed manifest file and trusted detached digest. Run the manual workflow only after verifying the selected app ref and engine artifact.

```sh
python3 - "$approved_manifest" "$reviewed_manifest_sha256" "$diagnostic_suite" > "$dispatch_input" <<'PY'
import base64, json, sys
from pathlib import Path
manifest = Path(sys.argv[1]).read_bytes()
assert sys.argv[3] in {"engine-derived-core-smoke", "engine-derived-ublock-diagnostic",
                       "engine-derived-sidebar-motion", "engine-derived-quick-diagnostic"}
print(json.dumps({"suite": sys.argv[3],
                  "derived_quick_approval_b64": base64.b64encode(manifest).decode("ascii"),
                  "derived_quick_approval_sha256": sys.argv[2]}))
PY
gh workflow run ci.yml --ref "$reviewed_app_ref" --json < "$dispatch_input"
```

The run uploads bounded fetch, compile and runtime evidence, source byte manifests and the approval. Recheck the GitHub run head against the reviewed app commit and keep the original framework artifact separately. The Ubuntu package-input job runs the transport, manifest and recipe checks. The direct offline command is `python3 -B "$fixture_dir/offline_hosted_quick_checks.py"`.

### Direct driver commands

Use a fresh GitHub-hosted macOS 26 ARM64 job with Xcode and SDK 26.5. Select an independently authenticated successful derived engine output, its approved input manifest and that manifest's reviewed digest. Use the exact app commit containing the checked packager. The diagnostic packager reuses the approved reader, checks framework linkage before publishing a separate fixture bundle, and records the owner and helper bytes.

```sh
python3 -B "$fixture_dir/prepare-quick-fixture.py" \
  --repo . --app-source-commit "$app_commit" \
  --derived-inputs "$approved_engine_bundle" --approval-manifest "$approved_manifest" \
  --approval-sha256 "$reviewed_manifest_sha256" --sdk "$sdk" \
  --fixture-sha256 "$fixture_sha" --runtime-guard-sha256 "$guard_sha" \
  --output "$RUNNER_TEMP/alcove-quick-diagnostic-build"
```

Retrieve `diagnostic_build_receipt_sha256` from the successful diagnostic build. Run with the same fixture input and reviewed loopback digest. The runner checks the bundle before, between and after the two processes, manages process-group deadlines, and retains bounded logs and assertions. Upload the package receipt and evidence directory. The private scratch vault and its key live elsewhere.

```sh
loopback_sha=83ed97ddfec5ed6638d9a8f54853f058a8112f4767751712a911fb00d432d71a
python3 -B "$fixture_dir/run-quick-fixture.py" \
  --receipt "$RUNNER_TEMP/alcove-quick-diagnostic-build/package/receipt.json" \
  --receipt-sha256 "$diagnostic_build_receipt_sha256" --loopback-sha256 "$loopback_sha" \
  --evidence "$RUNNER_TEMP/alcove-quick-diagnostic-evidence"
```

`basicDiagnosticPassed` covers observed startup, the committed pages and metadata, normal-profile ownership after the last primary closes, actual Library Resume, and physical window close. The diagnostic supplies its own data and key and skips onboarding. Ordinary Finder launch, Keychain access, signing and release are separate. The close check records the native commit and the pre-close model state. Public inputs do not expose exact callback and merge revisions at physical closure, so `rapidUnmergedAtPhysicalCloseQualified` stays false. Beforeunload cancellation, duplicate Resume during pending preparation and failed vault writes require separate native checks. This packet has SDK and offline verification. Linked and runtime results require the approved derived engine.
