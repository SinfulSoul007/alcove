# Native window root and engine choice

Keep the complete browser/Arc workflows/visuals/themes/onboarding/extensions/update
goal. This component makes engine selection precede store services and mounts the
full existing BrowserUI in Chrome's intended host view. It does not activate the
unfinished native application entry or qualify a Chromium download.

## Store boundary

BrowserStore.pageEngine is immutable, explicitly selected as chromium for native
stores, defaulting to webKit for the current entry. Grouped stores inherit their
writer's engine; mixed groups are invalid. Native private stores allocate neither
WKWebsiteDataStore nor WKUserContentController. Native metadata restoration,
normal/private/child stores and UI hosting do not start WK extension/profile/page
services or a WK archive scheduler. Legacy WK page/data-store factories remain
WK-only programming APIs; native command/feature ports must precede entry activation.
Native stores reject WK profile clear/deletion and extension edits before changing
metadata or invoking WK erasure/publication callbacks. This preserves the wrong
engine's data until native service ports exist; it does not implement those ports.

Source attachment requires the store's declared engine and the current mounted
native root's owner ID when one exists. Reject wrong role/private/native owner
without installing observers or changing the existing attachment. Primary WK
presentation never creates a fallback for a native store, even before source attach.

## Root mounting

BrowserNativeWindowHost owns only its own mounting view/NSHostingView containing BrowserUI.
Use the existing update/theme/sidebar/onboarding/metadata-startup UI. Require a
native store, a container in the exact provided NSWindow, a matching existing
source owner when attached, and exclusive live root ownership for both container
and store. Locked/awaiting metadata may mount the startup UI without a page source.
When that root exists, future source attachment must use its owner.

Preserve NSWindow.delegate/contentView and unrelated engine children. Fit the root
immediately and during resizing. Teardown removes only this root's own subtree;
stale teardown/deinit cannot remove a replacement. Observe confirmed window close
and store shutdown, without shutting a shared model or native engine down merely
because a UI root unmounts. Registry entries use weak references and live identity.
Mount/update/dismantle side effects must revalidate generations after callbacks.

ChromiumWindowPresentation is the actual typed integration: validate the real
ChromiumWindowRuntime's live open session/private scope and actual hostView/window,
then mount the generic host using that session's owner ID. Keep this UI consumer
outside the low-level adapter-only library. Native window/root application lifetime
must retain and retire it; no NSWindow delegate replacement or stock-window fallback.

## Evidence and remaining activation gates

Tests use actual BrowserStore/NSWindow/NSHostingView on disposable macOS only,
covering native metadata normal/private/group roles, service refusal without side
effects, startup before metadata, owner mismatch, resizing, exclusive mounts,
confirmed close, store shutdown, stale teardown and weak lifetime. Compile the
actual typed wrapper and all consumers against the pinned real engine module.
Do not execute host GUI/engine code or change signing/runtime protection.

Actual restore/selection/visibility/focus/splits/new-tab and close/archive/reopen,
protected URLs/redirects/popups, permissions/downloads/extensions/marketplace/uBO,
media/fullscreen/capture/reader/Easel/Quick Browse, service identity/restart, genuine
signing, visuals/site/platform/performance and release gates remain required.
