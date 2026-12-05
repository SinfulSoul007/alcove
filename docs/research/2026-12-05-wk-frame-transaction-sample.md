# Transaction synchronization and owned-process sample

Throwaway research. The opaque patterned showing case removed the fading strip
but retained one frame with header/page left edges 18 px apart. Its placement
callback changes the native header after the geometry transaction commits.
Compare that existing split update with moving the callback into the same
transaction, guarded by current ownership. Keep all other geometry, opacity,
resource limits and original assertions unchanged. Two declared cases, both
opaque/pattern: split versus atomic placement. Reverse the exact callback
relocation when independently authenticating the generated controller.

Both cases also run Apple's sample tool against only the exact fresh diagnostic
child PID created by the qualified wrapper: 8 seconds, 10 ms sampling interval,
-mayDie and an explicit output file. No process-name lookup, privilege escalation,
permission changes, other apps or user profiles. Record target/sampler PID,
command, exit/reaping, timestamps and hashes of original sample/tool logs.
Sampling failure remains explicit; it is not a successful profile.

The installed sample manual states that sampling suspends and resumes the
process and produces an aggregate call tree. It adds overhead and does not
provide an exact frame-by-frame causal trace. These cases cannot support a
general speed claim; use the stacks to guide a targeted next experiment.
No host application or sampler execution: host compile only; all native work
stays behind the same actual disposable-runner guard.

Retain every original screen frame and both generated sources. Apply the same
stricter independent left-boundary measurement to both cases, alongside all
original gates. Normal CI must be restored after evidence retention.

## Profiled result and unsampled follow-up

The profiled run at source `bd144c41e7af8aadd5c59357ad6ce85982893385`,
[47539045367](https://github.com/SinfulSoul007/alcove/actions/runs/47539045367),
authenticated both original archives, 786 tracked worker files before/after,
generated sources, runtime/binary/Info, 137 PNG hashes and 135 independently
decoded stream frames. Split was 43/44 with an 8 px showing header mismatch in
one frame; atomic was 32/44, with hiding capture timeout and only one showing
update. Atomic's zero left mismatches cannot qualify a non-smooth animation.

Both sample invocations exited 0 and were reaped. Target PID and the authenticated
Mach-O LC_UUID match their reports; home paths are redacted by the tool. However,
both Call graph sections are empty. They provide binary metadata, not usable
call-stack profiles. The requested 8 s sampling window also began roughly 10–12 s
before hiding. The wrapper's completedAt records when it reaped the sampler,
not the time of the last collected sample. Do not use it to claim phase coverage
or infer a slow internal function. No profiling permissions are changed.

The next run keeps both generated rendering variants and removes only the
--sample-child invocation from the workflow. This separates the visual
transaction test from profiling overhead. Two declared opaque/pattern cases
remain; all original and stricter left-boundary checks remain unchanged.
