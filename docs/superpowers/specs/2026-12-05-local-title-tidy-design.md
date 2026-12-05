# On-device pinned tab titles

The full browser goal explicitly retains Arc Max equivalents; the acceptance
ledger currently has none. Arc's [Tidy Tab Titles](https://arc.net/max) shortens
titles when tabs are pinned. This component adds that behavior independently
of the rendering-engine migration. It does not complete all assisted workflows.
The user already authorized inline work and opted out of repeated design and
integration approval menus; this document records implementation choices.

Use Apple's on-device Foundation Models API on macOS26+ when its model is
available. Keep the existing macOS14 minimum. The setting is off by default;
explain that only the saved tab title and hostname are used on-device. No web
page extraction, URL path/query/credentials, cloud fallback, API key, model tools
or conversation persistence. Unsupported hardware/OS, unavailable model, errors,
cancellation or invalid suggestions preserve the original title and browser use.

When enabled, a newly pinned tab (including a drag or Favorite promotion) can
receive a shorter saved label. Preserve manually entered custom names. Do not
retrospectively rename restored or already-pinned tabs on startup. Input title
is capped at512 UTF-8 bytes and host at253 bytes. Accept only a nonempty single
line, at most40 grapheme clusters/512 UTF-8 bytes, without controls or bidi
formatting; it must actually shorten the original label. Website content is
untrusted data and never becomes instructions or application actions.

Store the label in pinnedTitle, leaving website title, navigation, IDs, profile,
folder, order and customTitle unchanged. An optional originalPinnedTitle field
supports Restore Original Tab Title. Both new fields/preferences are backward
compatible with old metadata; remain in existing protected persistence. Unpin
clears the original-name record. Private-window changes remain memory-only.

Async results bind to the exact stored tab/profile/Space, saved address/title and
request epoch. Rename/unpin/move/restore/profile unavailability/shutdown or
preference disable revokes old work, including away-and-back changes. Shared
windows must not generate duplicate jobs. Serialize actual generation, with at
most8 queued requests and1 physical generation; logical cancel does not start a
second physical generation before the first returns. Recheck scope before the
existing durable metadata transaction; failed saves publish no partial rename.

Add the opt-in and availability explanation to Settings. Put Restore Original
Tab Title beside existing rename actions for eligible pinned/Favorite tabs.
Use engine-independent stored metadata and a provider boundary so real policy,
queue, persistence, private and stale-result tests use controlled deferred
responses. Model-output quality still needs actual supported-device evidence.
Preserve all existing release and native rendering gates; do not present tests
with a controlled provider as a successful real-model run.
