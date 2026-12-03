# Normal application role query before page control observation

Previous turn was progress: native source62a09704/run47117209448 completes24normal
welcome steps and visibly renders actual originaluBlock dashboard.19baseline+
4extensionchecks pass; noAXWebArea/AXURL in observedtree so strictgate remainsred.
Alljob/session handles terminal; nativeappterminated andcleanup0.

Exact Chromium158.0.8127.88 source chrome_browser_application_mac.mm488-504 says
normal accessibilityRole read enables scoped kNativeAPIs|kFromPlatform on recent
macOS. Reference app's pinned Info.plist NSPrincipalClass is BrowserCrApplication.
Current observer seeds windows/menubar and does not query AXApplication role.
Sources authenticated under chromium-engine-spike/references/accessibility-contract.
This is a hypothesis, not yet proven root cause.

Add one normal readonly ownedapplication AXRole query after welcome completion.
Require fresh bundle/hash/focus/ownedPID and exact returnedAXApplication/status0;
record method and rawresult. No AXEnhancedUserInterface setter, launchflag,hidden
preference, globalaccessibility/TCC change or directenginecall. Existing strict
originalID/URL/knownpanes/realDOMbuttons/AXhit/capturedCGwindow checks unchanged.
Baseline21checks7images +6extensionchecks3images. All135localchecks retained;
no mirrorunit for a readonlyquery. Review then one isolatedCI run and authenticate.
Consumer Sources/Resources and publicengine remain unchanged.

Optimizedwarnings-as-errorscompile0; existing135checks allpass. Freshscopedreview0remainingfindings; nativequeryeffect remainsunproven.
