# Native extension controls: verified implementation checkpoint

The full browser goal remains active. Public main and the unsigned WebKit preview are unchanged. This checkpoint supplies no new DMG or installed Chromium-extension/full-uBlock qualification.

## Evidence

Qualified source: `a602367af69c4244036e0e61487afdbf80b455cb`. [GitHub qualification run](https://github.com/SinfulSoul007/alcove/actions/runs/47479417279): all 11 jobs succeeded, with 3,013 assertions and zero failures across macOS 15/26 and actual native compilation. Original artifact ZIP digests, every worker's 738 tracked files before/after, exact source SHA and each test exit were authenticated. The actual SDK compiled/linked all three stages with 183 Browser sources and 253 unchanged input hashes, including generated imported header/modulemap and the production coordinator/authority/selectors. No host GUI or vendor engine was executed.

VM source `a42112ecbc7be471a5abb1d51479e2033a8f13ea` has identical product sources/scripts to the qualified source. Eight VM modes passed 550 assertions with zero failures; every saved exit was zero, no FAIL/UNAVAILABLE output, clean git and full HEAD were checked, and all QA windows closed. The modes cover request orchestration20, application/mount361, presenter22, routing18, menu11, action/deadline73, catalog authority5 and original WebKit actions40. Earlier notes listing46 WebKit assertions were transcription errors; all saved runs contain the same40.

Original catalog138/consent94/permission84/WebKit40 regression files remain byte-identical to base `2fbdafa`. Persistent `native-extensions.yml` includes the new authority/request modes with macOS15/26 coverage; all its modes were exercised in the broader qualification matrix. The normal `ci.yml` is restored exactly to the base configuration.

## Material fixes

The sole review found zero Critical, five Important and two Minor issues. The single material fix pass reproduced three catalog-authority failures,16 request failures and four mount failures before fixing them. It preserves the original target and live gate through native registry dispatch; supersedes unhanded programmatic requests globally while preserving shown independent popups; freezes selection, writer, metadata lease and mount generations; finishes reentrant queries before foreground/UI authority; re-reads enabled matching popup state at deferred creation; and gives the original toolbar button loading/unavailable feedback with exact cancellation ownership.

Creation and presentation use a foreground gate separate from the shown resource's lifetime, allowing its own popup to take keyboard focus. Ordinary layout preserves mount authority; owner changes, remounting, hide/show and detach/reattach revoke it. Actual native action execution remains distinct from programmatic popup handling. Original profile/page/source/window/anchor authority has no later-focus/default/private/WebKit fallback.

Two Minor findings remain explicitly deferred: same-extension dot-path canonicalization, and observations retained after menu dismissal until replacement or teardown.

## Remaining browser gates

Genuine installed registry/actions/activeTab/promise delivery/profile isolation/render/focus; side panels, shortcuts, marketplace/install/updates/pins/icons/full uBlock; all-initiator URL policy and mandatory services remain integration gates. Arc UI/sidebar/onboarding/themes/performance, Intel, signing, distribution, regular release qualification and public native activation remain full-goal requirements. Fixture and compiler evidence does not count these complete.
