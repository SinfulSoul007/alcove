# Child-document loading investigation

Ordinary sidebar CI
[47334906365](https://github.com/SinfulSoul007/alcove/actions/runs/47334906365),
source `49c8e0fad508605c6a01c4295b0e56f824b7c5d2`, failed on macOS 15
while preparing the second fullscreen lifecycle case's actual child documents.
The first private pinned case passed nine assertions. The other five fixture
processes passed their 133 assertions, leaving the group at 142 passes and one
failure rather than its required 191 passes.

Original artifact `15843926419`, SHA256
`c0d42a2f129c96b235b67d6963f625bf5690b0c937ea717044e51b3b96d9f567`,
was authenticated. All 472 recorded runtime input hashes match that Git source.
That original wrapper recorded inputs after execution; this is not a claim of
before/after coverage it did not provide.

The readiness predicate swallowed JavaScript errors. Diagnostic
`3cbadfc0dc967d0083d8edc0132496496b772c29` added cached loading, ownership,
profile and JavaScript-error observations, printed only if the existing predicate
timed out. It changed only that test and the workflow. Production Sources,
Resources and Info.plist stayed exactly at `49c8e0f`. The six original fixture
launches, assertion counts, JavaScript query, loading gate and deadlines remained.
No extra JavaScript, input or navigation was introduced. Host verification was
compile-only; the actual AppKit fixtures ran on a disposable macOS 15 runner.

[Diagnostic CI 47345438765](https://github.com/SinfulSoul007/alcove/actions/runs/47345438765)
passed all 191 assertions, including all 58 fullscreen lifecycle assertions.
Artifact `15847563112`, 63,081 bytes, SHA256
`6a046edf2f9525a1e1e860327c897e0c1a34db1467504bb625978da661af2d01`,
matches the archive metadata. All 639 tracked worker files matched Git before
and after execution, and all 472 recorded runtime input hashes matched. The
conditional failure trace was not emitted.

The original timeout did not reproduce. Its cause remains unestablished, and no
product repair or complete-browser qualification follows from this positive run.
Retain the original failure and investigate if it recurs with the diagnostic.
