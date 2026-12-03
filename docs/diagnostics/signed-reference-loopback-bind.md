# Deterministic loopback fixture binding

Parentaf42d7d6/run47184816401 fails fixture readiness before nativebrowserlaunch.
Artifactprelaunch14sourcehashes/signatures available, cleanupmatches0remaining0;
fixture.logempty andnative.logabsent. SevenHTTPchecks took35.305seconds inCI vs
0.18locally. Exact Python HTTPServer.server_bind performs socket.getfqdn evenfor
127.0.0.1. This is an unnecessaryresolverdependency and a plausible readiness
bottleneck; nativebrowser/filtering didnotrun, not yetproven exact timingcause.

Use scoped loopback HTTPServer subclass that binds TCP normally and sets its
knownliteral server_name andactualboundport withoutreverseDNS. Unitregression
makesgetfqdnraise ifcalled. Do notpatchglobalresolver inruntime orchange10second
readinessdeadline. Add flushedstartupstage/timinglogs and readinessduration.
No counter/protocol/native/UI/gate changes; causal4cases remainmandatory. Full
previousnative29check milestone remainsvalid. Actualcausalblockingpending.

ReverseDNSregressionRED1→GREEN8realHTTP. Optimizedcompile0;126policy43Python2boundary=171checks pass; scopedfreshreview0findings. Native265.../observer6edf...unchanged. ActualCIstartupimprovement andcausalblockingpending.
