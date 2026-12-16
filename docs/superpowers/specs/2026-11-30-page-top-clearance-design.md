# Page top clearance

Alcove's pinned sidebar already holds the native navigation controls. The page
should start inside its existing eight-point outer margin, preserving any
private-window banner or Find bar. Collapsing the sidebar must retain clearance
for the navigation row above the page. Keep the AppKit-owned toolbar, traffic
lights, popup controls, safe-area policy, page identity and all data behavior.

Root cause: BrowserUI reserves the native content-layout inset inside the page
even when navigation lives in the sidebar. A minimal shown-window experiment at
f441111 on macOS15/26 recovers30/32 points by omitting this pinned-only spacer;
the original native toolbar and trusted top-page clicks remain functional.
The macOS15 frame hit-test reports a toolbar view while actual posted window
mouse events reach the page. Thus view hit-testing alone is insufficient proof.

Approaches: removing the toolbar changes native button geometry; altering
safe-area handling duplicates already-disabled insets; omitting only the pinned
clearance addresses the observed cause. The latter is the implementation call
under the user's request to fix remaining visual defects autonomously.

The complete production browser view must first fail a new geometry regression
with unchanged source, then pass with the minimal spacer change. Test retained
normal/private documents, top-page native input, narrow and wide windows,
repeated collapse/repin, private banner and native toolbar preservation. Native
checks run on disposable Macs, never the host desktop. No engine, entitlement,
profile format, signing, release version or extension changes belong here.
