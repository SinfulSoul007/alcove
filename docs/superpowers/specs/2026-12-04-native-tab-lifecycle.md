# Native tab lifecycle

Keep the complete Arc/workflow/visual/customization/onboarding/extension/update
goal. Connect the existing native store/root/source to native page creation,
selection and confirmed retirement. The current entry remains WebKit until
navigation, native services and genuine runtime distribution are qualified.

Use the existing window session and stored-page table. A second tab model or a
WebKit fallback would conflict with the saved-ID and native ownership boundaries.
BrowserPageSource gains lifecycle operations, with unavailable defaults for
sources that do not implement them. ChromiumStoredPages implements the actual
operations using the pinned public engine API. BrowserStore schedules visible
page preparation outside engine callback delivery; blank new-tab UI and Easel
do not allocate a renderer. Preparing a saved target does not navigate or erase it.

Selection must use the exact logical profile, attached source/owner and binding.
Only already-bound native profiles may create pages; the future application
bridge supplies their actual storage bindings, including private parent scope.
Normal/private models remain distinct. Existing native pages cannot be stolen,
duplicated or replaced by a stale preparation/selection task.

Close is a transaction: retain the saved tab and pinned/favorite home state until
actual removal, preserve everything on cancellation, and publish at most once.
Use the public askBeforeLeaving callback, then closeNow only after affirmative
consent and revalidation of the same native page/document/owner. Confirm removal
through the actual native window membership and close state. Closing-after-unload
alone is insufficient because the engine's closed getter can become true before
physical removal. Native close callbacks must not mutate a replacement model,
source attachment, profile or binding, and cannot inspect native objects after
engine shutdown. Last-tab/window handling must retain the native session's close
ownership; full application menu wiring remains an activation gate.

A Foundation PageRetirement transaction owns consent/removal ordering and
exactly-once completion. Its callbacks are the actual adapter boundary, not a
second fake native implementation. It must handle synchronous/delayed consent,
reentrant invalidation, a changed document, duplicate answers, delayed removal
and shutdown. Native callbacks stay outside engine notification stacks.

Verify the transaction in executable Foundation checks. Verify real BrowserStore
selection/close/pinned/reopen/shutdown and source replacement on disposable Mac
CI, retain WebKit regressions and compile the actual complete native consumer.
Run the full existing suite on disposable CI for these shared lifecycle changes.
No host GUI/engine execution or signing/runtime-protection changes. Engine URL
loading, tab moves, downloads, permissions, extension marketplace/uBO and actual
native startup/restart/visual/site/performance qualification remain required.
