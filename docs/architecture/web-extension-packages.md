# Extension package verification

Alcove inspects packages before granting permissions or loading a native extension context. Folder/ZIP sources stay unsigned. Imported code/assets are plaintext files; catalogs and grants use the existing encrypted metadata file. A signature establishes identity, without certifying code safety or engine compatibility.

CRX3 authenticates its exact signed-header bytes and ZIP payload. Every supplied RSA or P-256 proof must verify, and a developer key must match the signed 16-byte ID. RSA uses PKCS#1 v1.5 with SHA-256, following the [pinned Chromium verifier](https://raw.githubusercontent.com/chromium/chromium/3b505743bc9f8871e748b0dc79fff94d5a3c2416/components/crx_file/crx_verifier.cc). Alcove requires RSA keys of 2048–8192 bits. The [schema](https://chromium.googlesource.com/chromium/src/+/HEAD/components/crx_file/crx3.proto) describes framing. Strict DER and protobuf bounds reject ambiguous encodings. Web Store downloads additionally require the production publisher SPKI SHA-256 `61f7f2a6bfcf74cd0bc1fe2497cc9b04254c658f79f2145392867ea8366367cf`. Test publisher keys are never accepted.

ZIP parsing checks central/local records, descriptors, CRCs, names, ranges and resource caps before publication; it accepts stored/raw-deflated resources. See [PKWARE's format](https://pkware.cachefly.net/webdocs/casestudies/APPNOTE.TXT) and [zlib](https://zlib.net/manual.html). Filesystem operations pin directory/file descriptors, reject links and copy a bounded snapshot. Immutable revision names derive from account/package UUIDs and a deterministic resource digest. Exclusive publication preserves an existing revision, and cleanup stays bound to installer-owned directories.

## Checking the Chromium Discover suggestions

The Chromium app selects Store packages using the version of the Chromium framework in its own app bundle. Missing or inconsistent framework metadata stops the request. The WebKit preview continues to use Chrome’s stable version metadata for its compatibility checks.

In Chromium, pasting the original uBlock Origin ID or listing and pressing Return opens its separate release review or the controls for the verified local installation. The Lite extension follows the normal Store path. Search and category controls stay fixed during review so the selected listing stays visible.

The default tests use generated keys and local resources. Run these from the repository root on macOS.

```sh
bash scripts/build.sh extension-core-test
bash scripts/build.sh chromium-extension-installation-core-test
bash scripts/build.sh extension-download-test
```

After building the download checks, run this optional command from the repository root. It uses the Chromium version in `engine/alcove/source-lock.json` to check current Chrome Web Store packages.

```sh
".build/manual/${BROWSER_ARCH:-$(uname -m)}/extension-download-checks" --verify-suggestions
```

The command downloads each suggested package through Alcove’s review transport, verifies the publisher and listing ID, inspects the manifest and checks the staged file. It reports the version and removes the temporary files without installing or running any extensions. Browser compatibility still requires live testing. Original uBlock Origin has its own pinned release and separate review flow.
