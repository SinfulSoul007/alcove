# Persistent local Chromium framework compiler

The standard hosted source run passed its preparation gates and reached real Siso compilation. The job stopped at the internal wall-clock deadline during a Blink compiler action. Its retained logs and manifests cannot restore the runner's object files. The local compiler driver keeps a single owned checkout and output directory. [Hosted run 47821775825](https://github.com/SinfulSoul007/alcove/actions/runs/47821775825)

## Prepare

Use the committed driver from a clean, stable source checkout. The compiler workspace must be a new absolute path on APFS outside that checkout, with an existing parent directory and at least 64 GiB free. Keep the same workspace, source checkout and selected developer directory for the build. Git commit and hashes bind the driver, shared routines, source-lock files and patch inputs.

Select a legitimate full Apple Xcode 26.5 build 17F42 and its optional Metal Toolchain. The read-only inventory checks the selected SDK version and paths without installing tools. Preparation verifies a tiny owned ANGLE-style Metal compile and link in a separate sibling scratch directory before creating the requested workspace or acquiring sources. It keeps the probe receipt and logs there even when Metal fails. [Apple Developer Downloads](https://developer.apple.com/download/all/?q=Xcode%2026.5) · [Apple Metal Toolchain setup](https://developer.apple.com/documentation/xcode/downloading-and-installing-additional-xcode-components)

```sh
python3 scripts/local-engine-compiler-readiness.py --workspace /absolute/build-parent \
  --developer-dir /Applications/Xcode_26.5.app/Contents/Developer
python3 scripts/build-local-derived-engine.py prepare --workspace /absolute/build-parent/alcove-engine \
  --developer-dir /Applications/Xcode_26.5.app/Contents/Developer
```

The driver uses the same source acquisition, patches, locked dependency and CIPD resolution, decoded PGO validation, GN configuration and framework link checks as the hosted build. The prepared receipt identifies the compiler inputs, including the exact output arguments. The 4 GiB free-space reserve applies throughout compilation and packaging.

On macOS 26.6 or later the local compiler also accepts Xcode 27.2 build 27B52 with SDK 27.2 and Xcode 27.3 build 27C47 with SDK 27.3. For an App Store installation, pass `--developer-dir /Applications/Xcode.app/Contents/Developer` to each local compiler phase. Keep the same Xcode build and its own SDK for the framework and consuming app. Hosted checks still use 26.5. Every local build verifies a Metal compile and link before fetching sources.

## Compile and keep the outputs

For ordinary sidebar and app changes, reuse the verified framework bundle at the app packaging step below. A full Chromium build can occupy every core for hours. The final linker can use multiple threads even with a single build step left.

On a shared Mac, run one phase at a time at background priority. This gives interactive apps priority and can make the build take longer. It does not cap the number of cores or prevent fan noise. Use the same prefix for `resume` and `package`.

```sh
/usr/sbin/taskpolicy -b /usr/bin/nice -n 16 python3 scripts/build-local-derived-engine.py build --workspace /absolute/build-parent/alcove-engine
```

Supply `--developer-dir` on each invocation when using an alternate Xcode location. Use `--deadline-seconds` to set an optional elapsed deadline. The pinned wrapper selects local jobs from the real Mac's CPU and memory. An ordinary SIGINT or SIGTERM requests shutdown of the compiler launcher and retains the checkout, the preexisting and new outputs and bounded process logs. Siso can place actions in separate process groups. Before accepting a completed compile or publishing a checkpoint, the driver requires two empty readings of live process membership in the original owned OS session. A checkpoint also requires Siso dependency state. It reads only PID and process state for the build owner's UID and compares session IDs while the original launcher PID remains reserved. A live session member, unavailable process metadata or an abruptly killed driver leaves the files intact and makes resume unavailable. [Pinned Siso process groups](https://chromium.googlesource.com/build/+/9d159666ea23926a09173bdeeae74fc66fbfa2e4/siso/execute/localexec/proctree_unix.go)

To qualify resume, run `probe-resume` on the prepared workspace. The probe interrupts a tiny build after one object compiles. It checks that the installed Siso preserves the unchanged object and replaces it after the fixture source changes. The proof applies to that Siso binary and that same workspace. It makes no guarantee about the amount of work a later interrupted build will retain.

After a recorded interruption or failure, use the explicit `resume` phase. It checks the existing proof, locked input identities and untouched release output checkpoint. It invokes the same incremental wrapper in place. Input seals use path, inode and timestamp checks on the owned APFS volume, plus digests for the pins, toolchain, compiler/PGO and selected generated inputs. They detect drift in that workspace and are separate from transportable artifact hashes. If source preparation fails partway, preserve its receipt and files. A new preparation requires a new workspace.

The December 15 build completed 57,875 compiler steps. Its post-build seal rejected the result. The wrapper refreshed filesystem metadata for the 171 files mirrored into `chrome/browser/ardia` and for the pinned ARM64 profile. All 171 files matched the derived checkout and the profile matched its locked SHA-256. The old aggregate metadata seal could not be reproduced, so that attempt remains unapproved. New preparations compare the complete mirror against the derived source and bind each mirrored file, the profile and the generated offline page by path, mode and SHA-256. The profile also retains its independent locked size and digest checks. A fresh preparation and compile are required after changing the producer.

## Validate the framework

Run `package` after the compiler finishes. The shared framework archive checks retain the linked arm64 image, exports, headers, framework inventory, and matching corresponding source. The local bundle also includes the prepared and compiled receipts and their hashes. The corresponding source archive uses the exact prepared Ardia commit and tree and is checked against the commit recorded in the archive itself. Local evidence carries explicit compiler provenance. Any hosted qualification of those bytes requires a separately reviewed consumer. Browser execution, installed release signing and runtime qualification remain separate.

### Repackage a sealed framework

The pinned upstream repository includes release videos. Its complete corresponding source archive measured 151,839,784 bytes. The former 100 MB limit stopped publication after the framework had been linked and compressed. Both producer and verifier now allow up to 160 MB for this one archive.

For a workspace in `package-failed` with that specific failure, review the failed attempt's `evidence/build.json` and the compiler receipts. For a package rejected due to AppleDouble metadata, review the previous bundle's `corresponding-source-receipt.json` instead. Pass the reviewed receipt's SHA-256 to the package command in the updated checkout. Keep the same full Xcode selection.

```sh
/usr/sbin/taskpolicy -b /usr/bin/nice -n 16 python3 scripts/build-local-derived-engine.py package \
  --workspace /absolute/build-parent/alcove-engine \
  --retry-package-receipt-sha256 REVIEWED_RECEIPT_SHA256
```

The retry checks the original input and output seals and regenerates both archives from the sealed build and recorded commit. The publisher records the original compiler and the packaging revision separately. Keep both Git commits available. A new package still needs separate input verification and approval.

### Verify local inputs and compile the app

Point the local verifier at the bundle printed by the package phase. It checks the pinned source, original framework archive, prepared and compiled receipts, and exact producer Git objects in the current Alcove repository. It can write a proposed approval with the path, byte count and SHA-256 of every input. The approval reports local compiler provenance and contains no hosted run or artifact IDs.

```sh
python3 scripts/verify-local-derived-chromium-inputs.py \
  --derived-inputs /absolute/alcove-engine-source-build-bundle \
  --approval-manifest /absolute/reviewed-local-approval.json \
  --write-local-approval
```

After reviewing the approval and its SHA-256, use the exact digest for the app packager. Keep the producer commit available to the local Git checkout. Set `DEVELOPER_DIR` to the full Xcode used by the local compiler. For `--sdk`, use the path printed by `xcrun --sdk macosx --show-sdk-path` under that same selection. The example below uses 26.5.

```sh
python3 scripts/prepare-derived-chromium-preview.py --local-producer \
  --derived-inputs /absolute/alcove-engine-source-build-bundle \
  --approval-manifest /absolute/reviewed-local-approval.json \
  --approval-sha256 REVIEWED_SHA256 \
  --app-source-commit ALCOVE_APP_COMMIT \
  --sdk /absolute/MacOSX26.5.sdk --output /absolute/fresh-derived-app
```

The app build uses the verified private framework snapshot, the matching SDK settings, and the existing Mach-O, header, link and signing inventory checks. Its output is an unsealed app. Runtime qualification and release signing remain separate. Existing hosted verification still requires genuine hosted provenance.
