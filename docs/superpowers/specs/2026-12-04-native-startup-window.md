# Native startup window

The application bridge needs a real Chromium window before saved metadata is
available. Its welcome, loading or locked-data UI must not pick a guessed profile,
load a cookie store or wait for Keychain. Bind the exact registered profiles later
without replacing the physical window, owner UUID or mounted UI.

This is a prerequisite to that bridge, under the user's authorization to continue
implementation without repeated design questions. It does not activate the
unfinished native browser entry or arbitrary URL navigation.

## Approach

Extend the existing EngineWindowSession with an initially empty binding set and
explicit, immutable privacy scope. EngineApplication creates and retains this
session synchronously after genuine engine readiness, using its existing profile
pool and actual surface factory. ChromiumApplicationRuntime exposes the same
operation through ChromiumWindowSurface. Later callers use the existing bind
operation and exact EngineWindowBinding; no implicit default profile is introduced.

A temporary WebKit startup window would change window/UI identity at handoff.
Loading a provisional normal profile would choose storage before metadata is
known and needlessly access it. The empty native session avoids both.

## Requirements

- macOS 14 minimum; actual native API remains behind canImport(ArdiaCore).
- Create no profile or page, and make no profile-provider calls at startup.
- Retain the normal session's owner, observers and native close contract.
- Only a running browser may create it; helpers, pending quit and shutdown refuse.
- No engine-mutating creation from inside native callback delivery. The future
  application bridge must schedule UI creation after that callback returns.
- Privacy is immutable. Later binding validates registration, privacy, storage,
  cancellation and current session exactly as for existing bound windows.
- A close request retains the session until confirmed close. Cancellation preserves
  the same session and owner. Closing the last window keeps the engine running.
- Reentrant quit, shutdown, cancellation or invalid surface during construction
  must not return a usable window or leak an unowned native surface.
- No signing, library-validation, hardened-runtime or sandbox bypass; no host GUI.

## Verification and limits

Add Foundation checks for empty startup, later normal/private binding, invalid
scope/storage, pending bind cancellation, close cancellation, shutdown and reentrant
construction. Run the existing application/window/profile/presentation/stored-page
checks. Compile the complete actual native consumer without executing it on the
host. Cross-OS and actual runtime evidence remain distinct. Public entry stays
WebKit; native services, application/menu bridge, ordinary extensions, genuine
signing, navigation protection and release qualification remain subsequent work.
