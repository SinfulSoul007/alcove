# Optional shared compilation for browser fixtures

Manual test builds can opt in with `ALCOVE_MODULAR_FIXTURE_TESTS=1`.
Defaults and production builds retain their original compiler commands.

```sh
ALCOVE_MODULAR_FIXTURE_TESTS=1 bash scripts/build.sh browser-page-find-test
```

The helper compiles the complete Browser source group as a testable support
module, then compiles and links each real fixture and its original helpers.
It caches compiler artifacts; every test executable is compiled again and every
existing test invocation still runs. Unsupported source groups, flags and
module incompatibilities use the original compile and preserve its exit status.

Cache identity includes source bytes, compiler/frontend, SDK contents, flags,
macros, visible headers/modules/frameworks, linked libraries and toolchain
selection. Products have content hashes and publication uses a lock. Temporary
source copies retain original bodies and use public `#sourceLocation` to preserve
file paths, line numbers and resource lookups. The support dylib uses `@rpath`.

Moving declarations changes module-qualified type names and `#fileID` prefixes.
Compilation alone does not establish runtime equivalence. Qualified disposable
macOS CI must compare the actual native fixtures before using this mode for a
full-suite verification. The original release gates remain in place.

The frozen three-fixture prototype reduced compilation from 72.509 seconds to
27.565 seconds including support creation. The final wrapper, including dependency
and cache checks, measured 33.547 seconds for the first fixture and 4.523/4.177
seconds for the next two. These are compilation measurements, not browser
performance measurements. Foundation controls verified paths/lines, arguments,
environment, exits, invalidation, warning failures and corrupted-cache rebuilding.
