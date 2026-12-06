# Idle audio discovery budget

Audio-only sidebar discovery should avoid native media-state requests for pages whose validated cached audio evidence is false or unavailable. Potential audio pages retain the native request and the callback-time cached-evidence check. Generic media inventory still queries and includes silent video/native-playing pages. Existing owner/profile/document/presentation/address validation and the two-second rescan/deadline remain intact.

This is a separate development change after frozen preview4f840. No current-release source, private getter policy, playback action, persistence field, entitlement or OS floor changes. A false cached flag can become true after sampling; the next existing poll discovers it. This is a request-budget improvement, not measured Safari-speed/energy proof.

Native contracts: two silent registered pages issue zero native queries; a true-audio and a silent page query only the true candidate and return its original identity; generic inventory still queries both and includes a native-playing page even with false audio evidence; a true flag that becomes false before the native reply cannot publish stale audio. Real normal/private decoded-media checks remain required. Full project/package/installed gates are required before shipping this change.
