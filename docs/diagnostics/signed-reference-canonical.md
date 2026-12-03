# Canonical-name signed reference discovery

Previous goal turn/phase made progress: normal Apple signature verification of
Ardia0.2.49 succeeded, and the unchangedownedHRloaderstillrefusedoutsideCodex's
sandbox. Initialnative discovery8658487/run47000125465 reached3preflight passes
but refusedmatching-app; no referencePIDclaimed, noUIcapture, noextensionresult.
Artifact15669861660/57657bytes/SHAe2ef9e4fa2ee8015c2419621f0e85d726ba05cad58ab4432933028c3e37c3bf7.
ItsdriverthenlostreceiptwhenpostlaunchhashingthestaleownerpathraisedFileNotFound.

ExactreleasedsourceLegacyMigration.swift(release2763e843...) contains the cause:
renamex_np changes the oldNetnyahoo.app outerdirectory to executableName.app,
registersArdia.app andexecv restarts. Stage the authenticated archive under its
canonicalArdia.app outername beforelaunch. This changes no code/resource/signature
byte; keepZIPuntouched and runnormaldeepstrictAppleTeam/hardened/noLVexception
verification aftertheouterdirectorymove. Noidentity guardrelaxation orfollowing
arbitrarynewpaths. Same11nativechecks andsame observerbyte-for-byte.

Preserve a prelaunch verification record and use tested postlaunch provenance
collection that reportsmissing/changedfiles instead of abortingreceiptwrite.
Keepfailedoriginalartifacts. NoextensionorAlcovequalificationfromthissetupfix.
Use freshdisposableGHA profile/account, noARDIA_DATA_DIR/test/debug/token/CLI/
Keychain/sandbox/Team changes; normalprivacyoptouts only. Originalimages/AXmust
stillbeinspected beforecallingthepostSkip screenusable. Sameboundedownercleanup.
Reviewchangedstager/provenance,staticcompileobserverunchanged,thenrunonenewcase.

Focused review0Critical/Important;3provenancetestsGreen,5inputhashesmatch,Swiftobserverbyte-identicaltoverifiedcompile0. Correctednativecasepending; postSkipimageinspectionrequirementretained.
