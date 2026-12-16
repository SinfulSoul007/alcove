# Shared page backend verification

Implementation: `fb673043caeecf48f9d6c8f0738b726226ce0308`.
Diagnostic: `72837844e6eda48f7e0ae4acbe03064209f8f7cb`.
Only the diagnostic CI workflow differs; application sources and scripts match.

[Run 47220182433](https://github.com/SinfulSoul007/alcove/actions/runs/47220182433)
completed successfully with all four jobs passing:

| Check | Result |
| --- | --- |
| Shared live navigation routing | 14 passed, 0 failures |
| Concrete WebKit page/storage ownership | 15 passed, 0 failures |
| Existing full browser suite, macOS 15 | 4,437 logged pass assertions, no failure lines |
| Existing full browser suite, macOS 26 | 4,434 logged pass assertions, no failure lines |
| Actual Chromium page adapter | Compiled/linked; class symbol and actual framework dependency present |
| Worker source | All 580 tracked files match exact Git blobs before/after native and full checks |
| Chromium compiler input authentication | 49 inputs match tracked source and pinned header/image bytes |

Pass-line counts describe the retained logs rather than a fixed cross-platform
test total. The full command is `bash scripts/build.sh test`, on disposable
GitHub-hosted Macs. The logs also include platform-dependent checks and suite
summaries. Successful Actions check runs in the exact workflow check suite,
authenticated complete logs and unchanged source manifests establish the result.
The jobs endpoint's per-step data was stale or missing; that inconsistency is
retained in the local evidence rather than treated as current execution state.

The concrete checks exercise actual WKWebView data-store identity, named and
private stores, profile suspension, registration removal/adoption, shutdown and
weak owner/view deallocation. A prior red run reproduced four mismatched-store
failures; the fix now validates the store's actual current ownership before
granting page access. Sidebar/menu/quick navigation resolves current state.

## Retained artifacts

| ID | Contents | Archive SHA-256 |
| --- | --- | --- |
| 15781196669 | Native WebKit/routing evidence | `8bae8e3cf0806f431c08ecf57316fa6f864d8a266e95b59c0015352b63fe98cc` |
| 15780926936 | Actual Chromium compiler/input evidence | `74e514c9882fc12f1c2bf680dc90822894cb105db675a84074738216818d6fd4` |
| 15791226991 | Full macOS 15 log and source manifests | `6698d515a29b1fdf9f2d7cd4b3303f328af932d2197e13817396b67cedcb4cd1` |
| 15790770288 | Full macOS 26 log and source manifests | `d830d437989ba8b61d688a236f8c5b1465277125994af1e6e28f37d61b888f96` |

Archives match GitHub's run/repository, byte-count and digest metadata. Recorded
source manifests were compared independently with the exact Git blobs. The
downloaded artifacts were read as evidence; their code was not executed on the
host. Genuine WebKit fixture execution occurred on the disposable CI Macs.

## Limits

These regressions qualify the shared navigation migration in the existing WebKit
consumer. They do not execute or qualify Alcove's Chromium consumer, prove full
Arc parity, certify data security, or resolve the known sidebar resize/paint
visual gates. Chromium startup, UI mounting, URL/security and remaining feature
migration, normal runtime/signing and public release qualification remain open.
The public download remains WebKit.
