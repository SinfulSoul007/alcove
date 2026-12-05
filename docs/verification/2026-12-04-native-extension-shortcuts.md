# Native extension keyboard actions

Alcove's Chromium development branch routes the engine's extension action shortcut callback through the same original-window action and owned popup lifecycle as its Extensions menu. Named extension commands and browser-reserved keys continue to use the engine's existing routes. This component does not activate Chromium in the public WebKit app.

The callback captures a registered original page/window/profile and defers native work. A live, enabled extension action executes once; a programmatic `action.openPopup` request executes no action. Shortcut requests have an absolute eight-second eligibility deadline. Their replacement and popup ownership are independent of the engine's global pending programmatic-popup promise.

The native window owns a transparent, noninteractive 1×1 popup anchor, inset 24 points from its top/right edges. Hiding or rebuilding the sidebar preserves that anchor. Resize retains its identity; root unmount cancels its requests before removing owned views. Other windows retain their own popup lifetimes.

## Evidence recorded so far

- Pinned engine source: `4a1798f6c0b6fed46834c88ca51e9c8c278074c2`. The actual hook and shortcut source blobs were authenticated against this pin before implementation.
- Coordinator checkpoint `ce85bb8`: 40 shortcut assertions and the original 20 request assertions passed in the separate Mac VM. The Foundation action/deadline/resource suite passed all 73 assertions.
- Window baseline `5f93c91`: all 40 coordinator assertions still passed, while six real window-host checks failed as expected with the deliberately unattached zero-size baseline anchor. Full source and exit 1 were observed directly in the VM before the producer fix.
- Actual SDK baseline failed on the missing concrete facade/primary shortcut methods, with the Core and adapter stages succeeding. Final native composition and window-runtime verification remain in progress.

The permanent native-extension workflow includes the shortcut mode on macOS 15 and 26. Detailed final verification will be added after the new producer and callback routes pass their checks.

## Remaining full-browser gates

This component's fixture and compile evidence does not qualify a genuine installed Chromium engine or full uBlock Origin in Alcove. Local native execution still requires a real matching signing identity; public downloads remain the unsigned WebKit preview. Native side panels, shortcut settings/rebinding/global-command behavior, marketplace installation/update/management, the remaining native browser services and URL policy, and complete Arc-style UI/performance/release qualification remain separate work.
