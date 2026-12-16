#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
# Enable only for a qualified test run; every existing compile call stays intact.
xcrun() { if [[ "${1:-}" == swiftc && "${ALCOVE_MODULAR_FIXTURE_TESTS:-0}" == 1 ]]; then python3 scripts/swift-browser-fixture-compile.py -- xcrun "$@"; else command xcrun "$@"; fi; }
if [[ "${1:-}" == "easel-live-input-test" ]]; then exec bash scripts/run-easel-live-input.sh; fi
if [[ "${1:-}" == "easel-live-fullscreen-test" ]]; then exec bash scripts/run-easel-live-fullscreen-lifecycle.sh; fi
if [[ "${1:-}" == "easel-live-item-fullscreen-test" ]]; then exec bash scripts/run-easel-live-item-fullscreen.sh; fi
if [[ "${1:-}" == "easel-live-item-cancellation-test" ]]; then exec bash scripts/run-easel-live-item-cancellation.sh; fi
if [[ "${1:-}" == "easel-live-item-navigation-test" ]]; then exec bash scripts/run-easel-live-item-navigation.sh; fi
if [[ "${1:-}" == "easel-live-shared-item-test" ]]; then exec bash scripts/run-easel-live-shared-item.sh; fi
if [[ "${1:-}" == "easel-live-composed-input-test" ]]; then exec bash scripts/run-easel-live-composed-input.sh; fi
if [[ "${1:-}" == "easel-live-shared-preview-test" ]]; then exec bash scripts/run-easel-live-shared-preview.sh; fi
if [[ "${1:-}" == "easel-live-shared-preview-cancellation-test" ]]; then exec bash scripts/run-easel-live-shared-preview-cancellation.sh; fi
if [[ "${1:-}" == "easel-live-preview-history-ui-test" ]]; then exec bash scripts/run-easel-live-preview-history-ui.sh; fi
if [[ "${1:-}" == "easel-live-preview-history-cold-tab-test" ]]; then exec bash scripts/run-easel-live-preview-history-ui.sh cold-tab; fi
if [[ "${1:-}" == "easel-live-focus-test" ]]; then exec bash scripts/run-easel-live-focus.sh; fi
SDK="${BROWSER_SDK:-$(xcrun --show-sdk-path)}"
if [[ -d /Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk ]]; then
    SDK="${BROWSER_SDK:-/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk}"
fi
ARCH="${BROWSER_ARCH:-$(uname -m)}"
OUT="${BROWSER_OUTPUT:-build/Alcove.app}"
MANUAL="$PWD/.build/manual/$ARCH"
FLAGS=(-sdk "$SDK" -module-cache-path "$PWD/.build/cache" -target "$ARCH-apple-macosx14.0")
# Native fixtures include the full browser. Share parsing across those source
# files while keeping their existing unoptimized code and separate processes.
if [[ "${1:-}" == "test" || "${1:-}" == *-test ]]; then
    FLAGS+=(-whole-module-optimization -Onone)
fi
run_engine_derived_identity_checks() (
    umask 077
    mkdir -p "$MANUAL"
    local identity_scratch
    identity_scratch="$(mktemp -d "$MANUAL/engine-derived-identity.XXXXXX")"
    trap 'rm -rf -- "$identity_scratch"' EXIT

    # Compile just the Foundation and Darwin model, without the browser module.
    command xcrun swiftc -sdk "$SDK" -target "$ARCH-apple-macosx14.0" \
        -module-cache-path "$identity_scratch/cache" -O -parse-as-library -warnings-as-errors \
        Sources/BrowserCore/EngineProfiles.swift Sources/BrowserCore/EngineLaunch.swift \
        Sources/BrowserCore/EngineDerivedIdentity.swift Sources/BrowserCore/EngineDerivedProfileDirectory.swift \
        scripts/EngineDerivedIdentityChecks.swift -o "$identity_scratch/checks"
    ALCOVE_IDENTITY_TEST_SCRATCH="$identity_scratch" "$identity_scratch/checks"
)
if [[ "${1:-}" == "engine-derived-identity-test" ]]; then run_engine_derived_identity_checks; exit; fi
mkdir -p "$MANUAL" "$OUT/Contents/MacOS"
python3 scripts/refresh-website-protection.py --verify Resources/WebsiteProtection
mkdir -p "$MANUAL/ReaderAssets"
cp Sources/Browser/ReaderAssets/* "$MANUAL/ReaderAssets/"
mkdir -p "$MANUAL/WebsiteProtection"
for resource in domains.txt source.json LICENSE.PhishDestroy.txt; do
    cp "Resources/WebsiteProtection/$resource" "$MANUAL/WebsiteProtection/$resource"
done
xcrun swiftc "${FLAGS[@]}" -emit-module -emit-library -enable-testing -module-name BrowserCore Sources/BrowserCore/*.swift -o "$MANUAL/libBrowserCore.dylib" -emit-module-path "$MANUAL/BrowserCore.swiftmodule"
run_connection_information_core_checks() {
    xcrun swiftc "${FLAGS[@]}" -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" scripts/ConnectionInformationCoreChecks.swift -o "$MANUAL/connection-information-core-checks"
    "$MANUAL/connection-information-core-checks"
}
if [[ "${1:-}" == "connection-information-core-test" ]]; then run_connection_information_core_checks; exit; fi
run_browser_start_view_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore \
        -Xlinker -rpath -Xlinker "$MANUAL" Sources/Browser/SidebarTheme.swift Sources/Browser/AlcovePortal.swift \
        Sources/Browser/BrowserStartView.swift scripts/BrowserStartViewChecks.swift -o "$MANUAL/browser-start-view-checks"
    "$MANUAL/browser-start-view-checks"
}
if [[ "${1:-}" == "browser-start-view-test" ]]; then run_browser_start_view_checks; exit; fi
run_chromium_extension_installation_core_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" scripts/ChromiumExtensionInstallationChecks.swift -o "$MANUAL/chromium-extension-installation-checks"
    "$MANUAL/chromium-extension-installation-checks"
}
if [[ "${1:-}" == "chromium-extension-installation-core-test" ]]; then run_chromium_extension_installation_core_checks; exit; fi
run_chromium_preview_configuration_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors Sources/Browser/ChromiumPreviewConfiguration.swift diagnostics/chromium-delivery/PreviewConfigurationChecks.swift -o "$MANUAL/chromium-preview-configuration-checks"
    "$MANUAL/chromium-preview-configuration-checks"
}
if [[ "${1:-}" == "chromium-preview-configuration-test" ]]; then run_chromium_preview_configuration_checks; exit; fi
run_chromium_initial_navigation_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" scripts/ChromiumInitialNavigationChecks.swift -o "$MANUAL/chromium-initial-navigation-checks"
    "$MANUAL/chromium-initial-navigation-checks"
}
if [[ "${1:-}" == "chromium-initial-navigation-core-test" ]]; then run_chromium_initial_navigation_checks; exit; fi
run_chromium_preview_update_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" Sources/Browser/UpdateController.swift scripts/ChromiumPreviewUpdateChecks.swift -o "$MANUAL/chromium-preview-update-checks"
    "$MANUAL/chromium-preview-update-checks"
}
if [[ "${1:-}" == "chromium-preview-update-test" ]]; then run_chromium_preview_update_checks; exit; fi
run_extension_profile_consent_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" scripts/EngineExtensionProfileConsentChecks.swift -o "$MANUAL/extension-profile-consent-checks"
    "$MANUAL/extension-profile-consent-checks"
}
if [[ "${1:-}" == "extension-profile-consent-core-test" ]]; then run_extension_profile_consent_checks; exit; fi
run_update_product_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" scripts/UpdateProductChecks.swift -o "$MANUAL/update-product-checks"
    "$MANUAL/update-product-checks"
}
if [[ "${1:-}" == "update-product-core-test" ]]; then run_update_product_checks; exit; fi
run_chromium_update_controller_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" Sources/Browser/UpdateController.swift scripts/ChromiumUpdateControllerChecks.swift -o "$MANUAL/chromium-update-controller-checks"
    "$MANUAL/chromium-update-controller-checks"
}
if [[ "${1:-}" == "chromium-update-controller-test" ]]; then run_chromium_update_controller_checks; exit; fi
run_update_publisher_product_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors Sources/BrowserCore/Updates.swift Sources/BrowserCore/UpdateReleaseManifest.swift Sources/BrowserCore/UpdateInstallerFile.swift scripts/SignUpdateManifest.swift -o "$MANUAL/update-product-publisher"
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" scripts/UpdatePublisherProductChecks.swift -o "$MANUAL/update-publisher-product-checks"
    "$MANUAL/update-publisher-product-checks" "$MANUAL/update-product-publisher"
}
if [[ "${1:-}" == "update-publisher-product-test" ]]; then run_update_publisher_product_checks; exit; fi
run_legacy_update_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" Sources/Browser/UpdateController.swift scripts/UpdateChecks.swift -o "$MANUAL/legacy-update-checks"
    "$MANUAL/legacy-update-checks"
}
if [[ "${1:-}" == "update-legacy-test" ]]; then run_legacy_update_checks; exit; fi
run_live_media_deadline_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -D ALCOVE_LIVE_MEDIA_DEADLINE_CHECKS scripts/EaselLiveMediaChecks.swift -o "$MANUAL/live-media-deadline-checks"
    "$MANUAL/live-media-deadline-checks"
}
if [[ "${1:-}" == "live-media-deadline-test" ]]; then run_live_media_deadline_checks; exit; fi
run_chromium_downloads_core_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" scripts/ChromiumDownloadsChecks.swift -o "$MANUAL/chromium-downloads-checks"
    "$MANUAL/chromium-downloads-checks"
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" scripts/EngineWindowFixtures.swift scripts/PrivateDownloadsChecks.swift -o "$MANUAL/private-downloads-checks"
    "$MANUAL/private-downloads-checks"
}
if [[ "${1:-}" == "chromium-downloads-core-test" ]]; then run_chromium_downloads_core_checks; exit; fi
run_page_find_session_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" scripts/PageFindSessionChecks.swift -o "$MANUAL/page-find-session-checks"
    "$MANUAL/page-find-session-checks"
}
if [[ "${1:-}" == "page-find-session-test" ]]; then run_page_find_session_checks; exit; fi
run_native_window_adoption_core_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" scripts/EngineWindowFixtures.swift scripts/EngineNativeWindowAdoptionChecks.swift -o "$MANUAL/engine-native-window-adoption-checks"
    "$MANUAL/engine-native-window-adoption-checks"
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" scripts/EngineWindowFixtures.swift scripts/EngineNativeWindowHoldChecks.swift -o "$MANUAL/engine-native-window-hold-checks"
    "$MANUAL/engine-native-window-hold-checks"
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" scripts/EngineWindowFixtures.swift scripts/EnginePrivateParentOwnershipChecks.swift -o "$MANUAL/private-parent-ownership-checks"
    "$MANUAL/private-parent-ownership-checks"
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" scripts/EngineWindowFixtures.swift scripts/EngineNativeWindowRecoveryChecks.swift -o "$MANUAL/native-window-recovery-checks"
    "$MANUAL/native-window-recovery-checks"
}
if [[ "${1:-}" == "native-window-adoption-core-test" ]]; then run_native_window_adoption_core_checks; exit; fi
run_chromium_reader_article_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors Sources/Browser/ReaderArticle.swift Sources/Browser/ReaderResources.swift scripts/ChromiumReaderArticleChecks.swift -o "$MANUAL/chromium-reader-article-checks"
    "$MANUAL/chromium-reader-article-checks"
}
if [[ "${1:-}" == "chromium-reader-article-test" ]]; then run_chromium_reader_article_checks; exit; fi
run_published_extension_revision_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" scripts/ExtensionZIPChecks.swift scripts/ExtensionPackageChecks.swift scripts/PublishedExtensionRevisionChecks.swift -o "$MANUAL/published-extension-revision-checks"
    "$MANUAL/published-extension-revision-checks"
}
if [[ "${1:-}" == "published-extension-revision-test" ]]; then run_published_extension_revision_checks; exit; fi
run_private_extension_activation_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" scripts/EnginePrivateExtensionActivationChecks.swift -o "$MANUAL/private-extension-activation-checks"
    "$MANUAL/private-extension-activation-checks"
}
if [[ "${1:-}" == "private-extension-activation-test" ]]; then run_private_extension_activation_checks; exit; fi
run_private_extensions_scope_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" scripts/EngineWindowFixtures.swift scripts/EnginePrivateExtensionsScopeChecks.swift -o "$MANUAL/private-extensions-scope-checks"
    "$MANUAL/private-extensions-scope-checks"
}
if [[ "${1:-}" == "private-extensions-scope-test" ]]; then run_private_extensions_scope_checks; exit; fi
if [[ "${1:-}" == "native-original-ublock-review-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" Sources/Browser/ChromiumOriginalUBlockInstallation.swift diagnostics/sidebar-display-clock/CaptureRuntime.swift scripts/NativeOriginalUBlockReviewChecks.swift -o "$MANUAL/native-original-ublock-review-checks"
    if [[ "${2:-}" != "--compile-only" ]]; then "$MANUAL/native-original-ublock-review-checks"; fi
    exit
fi
run_original_ublock_installation_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" scripts/OriginalUBlockInstallationChecks.swift -o "$MANUAL/original-ublock-installation-checks"
    if [[ -n "${ALCOVE_UBLOCK_RELEASE_ARCHIVE:-}" ]]; then "$MANUAL/original-ublock-installation-checks" "$ALCOVE_UBLOCK_RELEASE_ARCHIVE"; else "$MANUAL/original-ublock-installation-checks"; fi
}
if [[ "${1:-}" == "original-ublock-installation-test" ]]; then run_original_ublock_installation_checks; exit; fi
run_device_chooser_core_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" scripts/EngineDeviceChooserChecks.swift -o "$MANUAL/device-chooser-core-checks"
    "$MANUAL/device-chooser-core-checks"
}
if [[ "${1:-}" == "device-chooser-core-test" ]]; then run_device_chooser_core_checks; exit; fi
run_autofill_prompt_core_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" scripts/EngineAutofillPromptChecks.swift -o "$MANUAL/autofill-prompt-core-checks"
    "$MANUAL/autofill-prompt-core-checks"
}
if [[ "${1:-}" == "autofill-prompt-core-test" ]]; then run_autofill_prompt_core_checks; exit; fi
run_cast_dialog_core_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" scripts/EngineCastDialogChecks.swift -o "$MANUAL/engine-cast-dialog-checks"
    "$MANUAL/engine-cast-dialog-checks"
}
if [[ "${1:-}" == "engine-cast-dialog-test" ]]; then run_cast_dialog_core_checks; exit; fi
if [[ "${1:-}" == "device-chooser-native-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" Sources/Browser/BrowserDeviceChooserPrompt.swift diagnostics/sidebar-display-clock/CaptureRuntime.swift scripts/BrowserDeviceChooserChecks.swift -o "$MANUAL/device-chooser-native-checks"
    if [[ "${2:-}" != "--compile-only" ]]; then "$MANUAL/device-chooser-native-checks"; fi
    exit
fi
if [[ "${1:-}" == "autofill-prompt-native-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" Sources/Browser/BrowserAutofillPrompt.swift diagnostics/sidebar-display-clock/CaptureRuntime.swift scripts/BrowserAutofillPromptChecks.swift -o "$MANUAL/autofill-prompt-native-checks"
    if [[ "${2:-}" != "--compile-only" ]]; then "$MANUAL/autofill-prompt-native-checks"; fi
    exit
fi
if [[ "${1:-}" == "browser-cast-dialog-native-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" Sources/Browser/BrowserCastDialog.swift diagnostics/sidebar-display-clock/CaptureRuntime.swift scripts/BrowserCastDialogNativeChecks.swift -o "$MANUAL/browser-cast-dialog-native-checks"
    if [[ "${2:-}" != "--compile-only" ]]; then "$MANUAL/browser-cast-dialog-native-checks"; fi
    exit
fi
run_extension_options_policy_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" scripts/EngineExtensionOptionsChecks.swift -o "$MANUAL/extension-options-policy-checks"
    "$MANUAL/extension-options-policy-checks"
}
if [[ "${1:-}" == "extension-options-policy-test" ]]; then run_extension_options_policy_checks; exit; fi
run_extension_management_core_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" scripts/EngineWindowFixtures.swift scripts/EngineExtensionManagementChecks.swift -o "$MANUAL/extension-management-checks"
    "$MANUAL/extension-management-checks"
}
if [[ "${1:-}" == "extension-management-test" ]]; then run_extension_management_core_checks; exit; fi
if [[ "${1:-}" == "native-extension-permission-controls-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" Sources/Browser/BrowserNativeExtensionManager.swift Sources/Browser/ExtensionDiscovery.swift diagnostics/sidebar-display-clock/CaptureRuntime.swift scripts/NativeExtensionPermissionControlsChecks.swift -o "$MANUAL/native-extension-permission-controls-checks"
    if [[ "${2:-}" != "--compile-only" ]]; then "$MANUAL/native-extension-permission-controls-checks"; fi
    exit
fi
run_developer_tools_geometry_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors Sources/Browser/BrowserDeveloperToolsGeometry.swift scripts/BrowserDeveloperToolsGeometryChecks.swift -o "$MANUAL/developer-tools-geometry-checks"
    "$MANUAL/developer-tools-geometry-checks"
}
if [[ "${1:-}" == "developer-tools-geometry-test" ]]; then run_developer_tools_geometry_checks; exit; fi
run_default_browser_core_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" scripts/DefaultBrowserRequestChecks.swift -o "$MANUAL/default-browser-checks"
    "$MANUAL/default-browser-checks"
}
if [[ "${1:-}" == "default-browser-core-test" ]]; then run_default_browser_core_checks; exit; fi
run_page_pdf_core_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors Sources/Browser/PagePDF.swift scripts/PagePDFChecks.swift -o "$MANUAL/page-pdf-checks"
    "$MANUAL/page-pdf-checks"
}
if [[ "${1:-}" == "page-pdf-core-test" ]]; then run_page_pdf_core_checks; exit; fi
run_page_capture_payload_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors Sources/Browser/BrowserPageCapturePayload.swift scripts/BrowserPageCapturePayloadChecks.swift -o "$MANUAL/page-capture-payload-checks"
    "$MANUAL/page-capture-payload-checks"
}
if [[ "${1:-}" == "page-capture-payload-test" ]]; then run_page_capture_payload_checks; exit; fi
run_extension_sidepanel_core_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" scripts/EngineExtensionSidePanelChecks.swift -o "$MANUAL/extension-sidepanel-core-checks"
    "$MANUAL/extension-sidepanel-core-checks"
}
if [[ "${1:-}" == "extension-sidepanel-core-test" ]]; then run_extension_sidepanel_core_checks; exit; fi
if [[ "${1:-}" == "native-output-core-test" ]]; then
    run_page_pdf_core_checks
    run_page_capture_payload_checks
    run_extension_sidepanel_core_checks
    exit
fi
if [[ "${1:-}" == "chromium-policy-test" ]]; then
    evidence="${ALCOVE_POLICY_EVIDENCE_DIR:-$PWD/.build/chromium-policy-evidence}"
    mkdir -p "$evidence"
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors Sources/Browser/BrowserLocalFileURLPolicy.swift scripts/BrowserLocalFileURLPolicyChecks.swift -o "$MANUAL/selected-local-file-url-checks"
    "$MANUAL/selected-local-file-url-checks" 2>&1 | tee "$evidence/selected-local-file-policy.log"
    run_chromium_downloads_core_checks 2>&1 | tee "$evidence/downloads-core.log"
    run_chromium_reader_article_checks 2>&1 | tee "$evidence/reader-article.log"
    run_device_chooser_core_checks 2>&1 | tee "$evidence/device-chooser-core.log"
    run_autofill_prompt_core_checks 2>&1 | tee "$evidence/autofill-prompt-core.log"
    run_cast_dialog_core_checks 2>&1 | tee "$evidence/cast-dialog-core.log"
    run_extension_options_policy_checks 2>&1 | tee "$evidence/extension-options-policy.log"
    run_extension_management_core_checks 2>&1 | tee "$evidence/extension-management-core.log"
    run_developer_tools_geometry_checks 2>&1 | tee "$evidence/developer-tools-geometry.log"
    run_default_browser_core_checks 2>&1 | tee "$evidence/default-browser-core.log"
    run_page_pdf_core_checks 2>&1 | tee "$evidence/page-pdf-core.log"
    run_page_capture_payload_checks 2>&1 | tee "$evidence/page-capture-payload.log"
    run_extension_sidepanel_core_checks 2>&1 | tee "$evidence/extension-sidepanel-core.log"
    run_original_ublock_installation_checks 2>&1 | tee "$evidence/original-ublock.log"
    run_published_extension_revision_checks 2>&1 | tee "$evidence/published-extension-revisions.log"
    run_private_extension_activation_checks 2>&1 | tee "$evidence/private-extension-activation.log"
    run_private_extensions_scope_checks 2>&1 | tee "$evidence/private-extensions-scope.log"
    run_page_find_session_checks 2>&1 | tee "$evidence/find-session.log"
    run_native_window_adoption_core_checks 2>&1 | tee "$evidence/window-adoption-core.log"
    run_chromium_extension_installation_core_checks 2>&1 | tee "$evidence/core.log"
    run_chromium_preview_configuration_checks 2>&1 | tee "$evidence/configuration.log"
    run_chromium_initial_navigation_checks 2>&1 | tee "$evidence/initial-navigation.log"
    run_chromium_preview_update_checks 2>&1 | tee "$evidence/preview-update.log"
    run_extension_profile_consent_checks 2>&1 | tee "$evidence/profile-consent.log"
    run_update_product_checks 2>&1 | tee "$evidence/update-product.log"
    run_chromium_update_controller_checks 2>&1 | tee "$evidence/update-controller.log"
    run_update_publisher_product_checks 2>&1 | tee "$evidence/update-publisher.log"
    run_legacy_update_checks 2>&1 | tee "$evidence/update-legacy.log"
    run_engine_derived_identity_checks 2>&1 | tee "$evidence/engine-derived-identity.log"
    exit
fi
if [[ "${1:-}" == "native-extension-crx-ui-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" Sources/Browser/BrowserNativeExtensionManager.swift Sources/Browser/ExtensionDiscovery.swift diagnostics/sidebar-display-clock/CaptureRuntime.swift scripts/NativeExtensionCRXActionsChecks.swift -o "$MANUAL/native-extension-crx-ui-checks"
    if [[ "${2:-}" != "--compile-only" ]]; then "$MANUAL/native-extension-crx-ui-checks"; fi
    exit
fi
if [[ "${1:-}" == "native-extension-menu-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" Sources/Browser/BrowserNativeExtensionMenu.swift scripts/NativeExtensionMenuChecks.swift -o "$MANUAL/native-extension-menu-checks"
    if [[ "${2:-}" != "--compile-only" ]]; then "$MANUAL/native-extension-menu-checks"; fi
    exit
fi
if [[ "${1:-}" == "extension-popup-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" Sources/Browser/BrowserExtensionPopup.swift scripts/BrowserExtensionPopupChecks.swift -o "$MANUAL/extension-popup-checks"
    if [[ "${2:-}" != "--compile-only" ]]; then "$MANUAL/extension-popup-checks"; fi
    exit
fi
if [[ "${1:-}" == "engine-extension-control-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" scripts/EngineExtensionCatalogAuthorityChecks.swift -o "$MANUAL/engine-extension-control-checks"
    "$MANUAL/engine-extension-control-checks"
    exit
fi
if [[ "${1:-}" == "engine-extension-action-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" scripts/EngineExtensionActionChecks.swift -o "$MANUAL/extension-action-checks"
    "$MANUAL/extension-action-checks"
    exit
fi
if [[ "${1:-}" == "extension-catalog-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" scripts/EngineExtensionCatalogChecks.swift -o "$MANUAL/extension-catalog-checks"
    "$MANUAL/extension-catalog-checks"
    exit
fi
if [[ "${1:-}" == "extension-consent-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" scripts/EngineExtensionConsentChecks.swift -o "$MANUAL/extension-consent-checks"
    "$MANUAL/extension-consent-checks"
    exit
fi
if [[ "${1:-}" == "permission-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" scripts/EnginePermissionChecks.swift -o "$MANUAL/permission-checks"
    "$MANUAL/permission-checks"
    exit
fi
run_engine_profile_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" scripts/EngineProfileChecks.swift -o "$MANUAL/engine-profile-checks"
    "$MANUAL/engine-profile-checks"
}
if [[ "${1:-}" == "engine-profile-test" ]]; then run_engine_profile_checks; exit; fi
run_engine_window_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" scripts/EngineWindowFixtures.swift scripts/EngineWindowChecks.swift -o "$MANUAL/engine-window-checks"
    "$MANUAL/engine-window-checks"
}
if [[ "${1:-}" == "engine-window-test" ]]; then run_engine_window_checks; exit; fi
run_engine_application_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" scripts/EngineWindowFixtures.swift scripts/EngineApplicationChecks.swift -o "$MANUAL/engine-application-checks"
    "$MANUAL/engine-application-checks"
}
if [[ "${1:-}" == "engine-application-test" ]]; then run_engine_application_checks; exit; fi
if [[ "${1:-}" == "engine-transient-profile-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" scripts/EngineWindowFixtures.swift scripts/EngineTransientProfileChecks.swift -o "$MANUAL/engine-transient-profile-checks"
    "$MANUAL/engine-transient-profile-checks"
    exit
fi
run_native_window_request_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" scripts/EngineWindowFixtures.swift scripts/NativeWindowRequestChecks.swift -o "$MANUAL/native-window-request-checks"
    "$MANUAL/native-window-request-checks"
}
if [[ "${1:-}" == "engine-native-window-test" ]]; then run_native_window_request_checks; exit; fi
run_stored_page_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" scripts/EngineWindowFixtures.swift scripts/EngineStoredPageChecks.swift -o "$MANUAL/stored-page-checks"
    "$MANUAL/stored-page-checks"
}
if [[ "${1:-}" == "stored-page-test" ]]; then run_stored_page_checks; exit; fi
if [[ "${1:-}" == "tab-adoption-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" scripts/EngineWindowFixtures.swift scripts/EngineTabAdoptionChecks.swift -o "$MANUAL/tab-adoption-checks"
    "$MANUAL/tab-adoption-checks"
    exit
fi
if [[ "${1:-}" == "stored-owner-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" scripts/EngineWindowFixtures.swift scripts/EngineStoredOwnerChecks.swift -o "$MANUAL/stored-owner-checks"
    "$MANUAL/stored-owner-checks"
    exit
fi
run_presentation_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" scripts/EngineWindowFixtures.swift scripts/EnginePresentationChecks.swift -o "$MANUAL/presentation-checks"
    "$MANUAL/presentation-checks"
}
if [[ "${1:-}" == "presentation-test" ]]; then run_presentation_checks; exit; fi
run_page_retirement_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" scripts/PageRetirementChecks.swift -o "$MANUAL/page-retirement-checks"
    "$MANUAL/page-retirement-checks"
}
if [[ "${1:-}" == "page-retirement-test" ]]; then run_page_retirement_checks; exit; fi
run_page_backend_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" scripts/PageBackendChecks.swift -o "$MANUAL/page-backend-checks"
    "$MANUAL/page-backend-checks"
}
if [[ "${1:-}" == "page-backend-test" ]]; then run_page_backend_checks; exit; fi
run_easel_core_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" scripts/EaselCoreChecks.swift -o "$MANUAL/easel-core-checks"
    "$MANUAL/easel-core-checks"
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" scripts/EaselAssetChecks.swift -o "$MANUAL/easel-asset-checks"
    "$MANUAL/easel-asset-checks"
}
run_easel_drawing_core_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" scripts/EaselDrawingCoreChecks.swift -o "$MANUAL/easel-drawing-core-checks"
    "$MANUAL/easel-drawing-core-checks"
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" scripts/EaselDrawingDocumentChecks.swift -o "$MANUAL/easel-drawing-document-checks"
    "$MANUAL/easel-drawing-document-checks"
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" scripts/EaselDrawingGestureChecks.swift -o "$MANUAL/easel-drawing-gesture-checks"
    "$MANUAL/easel-drawing-gesture-checks"
}
run_easel_live_core_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" scripts/EaselLiveCaptureCoreChecks.swift -o "$MANUAL/easel-live-core-checks"
    "$MANUAL/easel-live-core-checks"
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" scripts/EaselLiveCaptureDocumentChecks.swift -o "$MANUAL/easel-live-document-checks"
    "$MANUAL/easel-live-document-checks"
}
if [[ "${ALCOVE_EASEL_LIVE_CORE_ONLY:-0}" == 1 ]]; then run_easel_core_checks; run_easel_drawing_core_checks; run_easel_live_core_checks; exit; fi
if [[ "${ALCOVE_EASEL_DRAWING_CORE_ONLY:-0}" == 1 ]]; then run_easel_core_checks; run_easel_drawing_core_checks; exit; fi
if [[ "${ALCOVE_EASEL_CORE_ONLY:-0}" == 1 ]]; then run_easel_core_checks; exit; fi
run_easel_route_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" scripts/EaselRouteChecks.swift -o "$MANUAL/easel-route-checks"
    "$MANUAL/easel-route-checks"
}
if [[ "${ALCOVE_EASEL_ROUTES_ONLY:-0}" == 1 ]]; then run_easel_route_checks; exit; fi
run_window_model_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" scripts/BrowserWindowWorkspaceChecks.swift -o "$MANUAL/window-workspace-checks"
    "$MANUAL/window-workspace-checks"
}
if [[ "${1:-}" == "window-model-test" ]]; then run_window_model_checks; exit; fi
run_bookmark_export_core_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" scripts/BookmarkHTMLExportChecks.swift -o "$MANUAL/bookmark-export-core-checks"
    "$MANUAL/bookmark-export-core-checks"
}
if [[ "${1:-}" == "bookmark-export-core-test" ]]; then run_bookmark_export_core_checks; exit; fi
run_sidebar_markdown_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" scripts/SidebarMarkdownImportChecks.swift -o "$MANUAL/sidebar-markdown-checks"
    "$MANUAL/sidebar-markdown-checks"
}
if [[ "${1:-}" == "sidebar-markdown-test" ]]; then run_sidebar_markdown_checks; exit; fi
STORE_SOURCES=()
for source in Sources/Browser/*.swift; do [[ "$source" == "Sources/Browser/main.swift" ]] || STORE_SOURCES+=("$source"); done
if [[ "${1:-}" == "chromium-compact-presentation-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/StoredPageSourceFixtures.swift diagnostics/sidebar-display-clock/CaptureRuntime.swift scripts/ChromiumCompactPresentationChecks.swift -o "$MANUAL/chromium-compact-presentation-checks"
    if [[ "${2:-}" != "--compile-only" ]]; then "$MANUAL/chromium-compact-presentation-checks"; fi
    exit
fi
if [[ "${1:-}" == "browser-pane-focus-native-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -D ALCOVE_PANE_FOCUS_FIXTURE -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" diagnostics/sidebar-display-clock/CaptureRuntime.swift scripts/BrowserPaneFocusNativeChecks.swift -o "$MANUAL/browser-pane-focus-checks"
    if [[ "${2:-}" != "--compile-only" ]]; then "$MANUAL/browser-pane-focus-checks"; fi
    exit
fi
if [[ "${1:-}" == "browser-native-bookmark-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/StoredPageSourceFixtures.swift scripts/BrowserNativePrimaryWindowChecks.swift diagnostics/sidebar-display-clock/CaptureRuntime.swift scripts/BrowserNativeBookmarkChecks.swift -o "$MANUAL/browser-native-bookmark-checks"
    if [[ "${2:-}" != "--compile-only" ]]; then "$MANUAL/browser-native-bookmark-checks"; fi
    exit
fi
if [[ "${1:-}" == "browser-page-save-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/StoredPageSourceFixtures.swift scripts/BrowserNativePrimaryWindowChecks.swift diagnostics/sidebar-display-clock/CaptureRuntime.swift scripts/BrowserPageSaveChecks.swift -o "$MANUAL/browser-page-save-checks"
    if [[ "${2:-}" != "--compile-only" ]]; then "$MANUAL/browser-page-save-checks"; fi
    exit
fi
if [[ "${1:-}" == "browser-local-file-open-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/StoredPageSourceFixtures.swift scripts/BrowserNativePrimaryWindowChecks.swift diagnostics/sidebar-display-clock/CaptureRuntime.swift scripts/BrowserLocalFileOpenNativeChecks.swift -o "$MANUAL/browser-local-file-open-checks"
    if [[ "${2:-}" != "--compile-only" ]]; then "$MANUAL/browser-local-file-open-checks"; fi
    exit
fi
if [[ "${1:-}" == "browser-local-file-acceptance-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/StoredPageSourceFixtures.swift scripts/BrowserNativePrimaryWindowChecks.swift diagnostics/sidebar-display-clock/CaptureRuntime.swift scripts/ControlledLocalFileOpenPanel.swift scripts/BrowserLocalFileAcceptanceChecks.swift -o "$MANUAL/browser-local-file-acceptance-checks"
    if [[ "${2:-}" != "--compile-only" ]]; then "$MANUAL/browser-local-file-acceptance-checks"; fi
    exit
fi
if [[ "${1:-}" == "browser-page-print-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/StoredPageSourceFixtures.swift scripts/BrowserNativePrimaryWindowChecks.swift diagnostics/sidebar-display-clock/CaptureRuntime.swift scripts/BrowserPagePrintChecks.swift -o "$MANUAL/browser-page-print-checks"
    if [[ "${2:-}" != "--compile-only" ]]; then "$MANUAL/browser-page-print-checks"; fi
    exit
fi
if [[ "${1:-}" == "browser-tab-audio-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/StoredPageSourceFixtures.swift scripts/BrowserNativePrimaryWindowChecks.swift diagnostics/sidebar-display-clock/CaptureRuntime.swift scripts/BrowserTabAudioChecks.swift -o "$MANUAL/browser-tab-audio-checks"
    if [[ "${2:-}" != "--compile-only" ]]; then "$MANUAL/browser-tab-audio-checks"; fi
    exit
fi
if [[ "${1:-}" == "browser-native-developer-tools-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/StoredPageSourceFixtures.swift scripts/BrowserNativePrimaryWindowChecks.swift diagnostics/sidebar-display-clock/CaptureRuntime.swift scripts/BrowserNativeDeveloperToolsChecks.swift -o "$MANUAL/browser-native-developer-tools-checks"
    if [[ "${2:-}" != "--compile-only" ]]; then "$MANUAL/browser-native-developer-tools-checks"; fi
    exit
fi
if [[ "${1:-}" == "browser-native-pdf-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/StoredPageSourceFixtures.swift scripts/BrowserNativePrimaryWindowChecks.swift diagnostics/sidebar-display-clock/CaptureRuntime.swift scripts/BrowserNativePDFChecks.swift -o "$MANUAL/browser-native-pdf-checks"
    if [[ "${2:-}" != "--compile-only" ]]; then "$MANUAL/browser-native-pdf-checks"; fi
    exit
fi
if [[ "${1:-}" == "browser-native-easel-capture-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/StoredPageSourceFixtures.swift scripts/BrowserNativePrimaryWindowChecks.swift diagnostics/sidebar-display-clock/CaptureRuntime.swift scripts/BrowserNativeEaselCaptureChecks.swift -o "$MANUAL/browser-native-easel-capture-checks"
    if [[ "${2:-}" != "--compile-only" ]]; then "$MANUAL/browser-native-easel-capture-checks"; fi
    exit
fi
if [[ "${1:-}" == "native-extension-sidepanel-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/NativeExtensionRequestFixtures.swift diagnostics/sidebar-display-clock/CaptureRuntime.swift scripts/NativeExtensionSidePanelChecks.swift -o "$MANUAL/native-extension-sidepanel-checks"
    if [[ "${2:-}" != "--compile-only" ]]; then "$MANUAL/native-extension-sidepanel-checks"; fi
    exit
fi
if [[ "${1:-}" == "browser-native-reader-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/StoredPageSourceFixtures.swift scripts/BrowserNativePrimaryWindowChecks.swift diagnostics/sidebar-display-clock/CaptureRuntime.swift scripts/BrowserNativeReaderChecks.swift -o "$MANUAL/browser-native-reader-checks"
    if [[ "${2:-}" != "--compile-only" ]]; then "$MANUAL/browser-native-reader-checks"; fi
    exit
fi
if [[ "${1:-}" == "native-download-actions-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" Sources/Browser/NativeDownloadsUI.swift diagnostics/sidebar-display-clock/CaptureRuntime.swift scripts/NativeDownloadActionsChecks.swift -o "$MANUAL/native-download-actions-checks"
    if [[ "${2:-}" != "--compile-only" ]]; then "$MANUAL/native-download-actions-checks"; fi
    exit
fi
if [[ "${1:-}" == "native-downloads-availability-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" diagnostics/sidebar-display-clock/CaptureRuntime.swift scripts/NativeDownloadsAvailabilityChecks.swift -o "$MANUAL/native-downloads-availability-checks"
    if [[ "${2:-}" != "--compile-only" ]]; then "$MANUAL/native-downloads-availability-checks"; fi
    exit
fi
if [[ "${1:-}" == "native-window-adoption-ui-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/StoredPageSourceFixtures.swift diagnostics/sidebar-display-clock/CaptureRuntime.swift scripts/BrowserNativeWindowAdoptionChecks.swift -o "$MANUAL/browser-native-window-adoption-checks"
    if [[ "${2:-}" != "--compile-only" ]]; then "$MANUAL/browser-native-window-adoption-checks"; fi
    exit
fi
if [[ "${1:-}" == "browser-page-find-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/StoredPageSourceFixtures.swift scripts/BrowserNativePrimaryWindowChecks.swift diagnostics/sidebar-display-clock/CaptureRuntime.swift scripts/BrowserPageFindChecks.swift -o "$MANUAL/browser-page-find-checks"
    if [[ "${2:-}" != "--compile-only" ]]; then "$MANUAL/browser-page-find-checks"; fi
    exit
fi
if [[ "${1:-}" == "browser-page-zoom-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/StoredPageSourceFixtures.swift scripts/BrowserNativePrimaryWindowChecks.swift diagnostics/sidebar-display-clock/CaptureRuntime.swift scripts/BrowserPageZoomChecks.swift -o "$MANUAL/browser-page-zoom-checks"
    if [[ "${2:-}" != "--compile-only" ]]; then "$MANUAL/browser-page-zoom-checks"; fi
    exit
fi
if [[ "${1:-}" == "welcome-customization-native-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" diagnostics/sidebar-display-clock/CaptureRuntime.swift scripts/MiniPlayerOwnedWindowCapture.swift scripts/WelcomeCustomizationNativeChecks.swift -o "$MANUAL/welcome-customization-native-checks"
    if [[ "${2:-}" != "--compile-only" ]]; then "$MANUAL/welcome-customization-native-checks"; fi
    exit
fi
if [[ "${1:-}" == "sidebar-native-rendering-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/StoredPageSourceFixtures.swift diagnostics/sidebar-display-clock/CaptureRuntime.swift scripts/MiniPlayerOwnedWindowCapture.swift scripts/SidebarNativeRenderingChecks.swift -o "$MANUAL/sidebar-native-rendering-checks"
    if [[ "${2:-}" != "--compile-only" ]]; then "$MANUAL/sidebar-native-rendering-checks"; fi
    exit
fi
if [[ "${1:-}" == "chromium-incoming-link-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/StoredPageSourceFixtures.swift scripts/BrowserNativePrimaryWindowChecks.swift diagnostics/sidebar-display-clock/CaptureRuntime.swift scripts/ChromiumIncomingLinkChecks.swift -o "$MANUAL/chromium-incoming-link-checks"
    if [[ "${2:-}" != "--compile-only" ]]; then "$MANUAL/chromium-incoming-link-checks"; fi
    exit
fi
if [[ "${1:-}" == "native-url-navigation-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/StoredPageSourceFixtures.swift diagnostics/sidebar-display-clock/CaptureRuntime.swift scripts/BrowserNativeURLNavigationChecks.swift -o "$MANUAL/browser-native-url-navigation-checks"
    if [[ "${2:-}" != "--compile-only" ]]; then "$MANUAL/browser-native-url-navigation-checks"; fi
    exit
fi
if [[ "${1:-}" == "native-extension-installation-ui-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" Sources/Browser/BrowserNativeExtensionManager.swift Sources/Browser/ExtensionDiscovery.swift diagnostics/sidebar-display-clock/CaptureRuntime.swift scripts/NativeExtensionInstallationActionsChecks.swift -o "$MANUAL/native-extension-installation-actions-checks"
    if [[ "${2:-}" != "--compile-only" ]]; then "$MANUAL/native-extension-installation-actions-checks"; fi
    exit
fi
if [[ "${1:-}" == "local-title-tidy-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" diagnostics/sidebar-display-clock/CaptureRuntime.swift scripts/LocalTitleTidyChecks.swift -o "$MANUAL/local-title-tidy-checks"
    if [[ "${2:-}" != "--compile-only" ]]; then "$MANUAL/local-title-tidy-checks"; fi
    exit
fi
if [[ "${1:-}" == "local-title-ui-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" diagnostics/sidebar-display-clock/CaptureRuntime.swift scripts/MiniPlayerOwnedWindowCapture.swift scripts/LocalTitleUIChecks.swift -o "$MANUAL/local-title-ui-checks"
    if [[ "${2:-}" != "--compile-only" ]]; then "$MANUAL/local-title-ui-checks"; fi
    exit
fi
if [[ "${1:-}" == "native-extension-manager-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/NativeExtensionRequestFixtures.swift scripts/NativeExtensionManagerChecks.swift -o "$MANUAL/native-extension-manager-checks"
    if [[ "${2:-}" != "--compile-only" ]]; then "$MANUAL/native-extension-manager-checks"; fi
    exit
fi
run_browser_stored_page_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/StoredPageSourceFixtures.swift scripts/BrowserStoredPageChecks.swift scripts/NativePageHostChecks.swift scripts/BrowserNativeRootChecks.swift scripts/NativeWindowRootReviewChecks.swift scripts/BrowserNativeTabChecks.swift scripts/BrowserNativePrimaryWindowChecks.swift scripts/BrowserApplicationUIChecks.swift scripts/BrowserApplicationUIReviewChecks.swift scripts/BrowserProfileShutdownChecks.swift scripts/BrowserProfileStateChecks.swift scripts/BrowserProfileBindingChecks.swift scripts/BrowserTabAdoptionChecks.swift scripts/BrowserPermissionChecks.swift scripts/BrowserExtensionConsentChecks.swift scripts/EngineWindowFixtures.swift scripts/PageOutputFixtures.swift -o "$MANUAL/browser-stored-page-checks"
    if [[ "${2:-}" != "--compile-only" ]]; then "$MANUAL/browser-stored-page-checks"; fi
}
if [[ "${1:-}" == "stored-page-source-test" ]]; then run_browser_stored_page_checks "$@"; exit; fi
if [[ "${1:-}" == "native-extension-shortcut-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/StoredPageSourceFixtures.swift scripts/NativeExtensionMountReceiptChecks.swift scripts/NativeExtensionRequestFixtures.swift scripts/NativeExtensionWindowAnchorChecks.swift scripts/NativeExtensionShortcutChecks.swift -o "$MANUAL/native-extension-shortcut-checks"
    if [[ "${2:-}" != "--compile-only" ]]; then "$MANUAL/native-extension-shortcut-checks"; fi
    exit
fi
if [[ "${1:-}" == "native-extension-request-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/StoredPageSourceFixtures.swift scripts/NativeExtensionRequestFixtures.swift scripts/NativeExtensionRequestChecks.swift -o "$MANUAL/native-extension-request-checks"
    if [[ "${2:-}" != "--compile-only" ]]; then "$MANUAL/native-extension-request-checks"; fi
    exit
fi
if [[ "${1:-}" == "native-extension-control-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" diagnostics/sidebar-display-clock/CaptureRuntime.swift scripts/NativeExtensionControlRoutingChecks.swift -o "$MANUAL/native-extension-control-routing-checks"
    if [[ "${2:-}" != "--compile-only" ]]; then "$MANUAL/native-extension-control-routing-checks"; fi
    exit
fi

run_page_backend_native_checks() {
    local result=0
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/OwnedWebsiteStores.swift scripts/PageBackendNativeChecks.swift -o "$MANUAL/page-backend-native-checks"
    "$MANUAL/page-backend-native-checks" || result=1
    ALCOVE_CHECK_STORE_RECOVERY=1 "$MANUAL/page-backend-native-checks" || result=1
    return "$result"
}
if [[ "${1:-}" == "page-backend-native-test" ]]; then run_page_backend_native_checks; exit; fi
run_mini_player_checks() {
    local generated fixture result=0
    generated="$(mktemp -d "$MANUAL/mini-player-sources.XXXXXX")"
    python3 scripts/prepare-easel-live-checks.py "$generated" SidebarMiniPlayerChecks SidebarMiniPlayerReviewChecks QuickBrowseLifecycleChecks
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/OwnedWebsiteStores.swift scripts/SidebarMiniPlayerTestActions.swift "$generated/"*.swift -o "$MANUAL/mini-player-checks"
    for fixture in SidebarMiniPlayerChecks SidebarMiniPlayerReviewChecks QuickBrowseLifecycleChecks; do
        "$MANUAL/mini-player-checks" "$fixture" || result=1
    done
    rm -rf "$generated"
    return "$result"
}
if [[ "${1:-}" == "mini-player-test" ]]; then run_mini_player_checks; exit; fi
if [[ "${1:-}" == "mini-player-review-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/SidebarMiniPlayerTestActions.swift scripts/SidebarMiniPlayerReviewChecks.swift -o "$MANUAL/mini-player-review-checks"
    "$MANUAL/mini-player-review-checks"
    exit
fi
run_easel_live_store_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/EaselLiveCaptureStoreChecks.swift -o "$MANUAL/easel-live-store-checks"
    "$MANUAL/easel-live-store-checks"
}
if [[ "${1:-}" == "easel-live-store-test" ]]; then run_easel_live_store_checks; exit; fi
run_easel_drawing_native_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" Sources/Browser/EaselDrawingRenderer.swift scripts/EaselDrawingRendererChecks.swift -o "$MANUAL/easel-drawing-renderer-checks"
    "$MANUAL/easel-drawing-renderer-checks"
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/EaselDrawingNativeChecks.swift -o "$MANUAL/easel-drawing-native-checks"
    "$MANUAL/easel-drawing-native-checks"
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/EaselDrawingStoreChecks.swift -o "$MANUAL/easel-drawing-store-checks"
    "$MANUAL/easel-drawing-store-checks"
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/EaselDrawingInteractionChecks.swift -o "$MANUAL/easel-drawing-interaction-checks"
    "$MANUAL/easel-drawing-interaction-checks"
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/EaselDrawingToolbarChecks.swift -o "$MANUAL/easel-drawing-toolbar-checks"
    "$MANUAL/easel-drawing-toolbar-checks"
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/EaselDrawingReviewChecks.swift -o "$MANUAL/easel-drawing-review-checks"
    "$MANUAL/easel-drawing-review-checks"
}
if [[ "${1:-}" == "easel-drawing-test" ]]; then run_easel_core_checks; run_easel_drawing_core_checks; run_easel_drawing_native_checks; exit; fi
run_easel_tab_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/EaselTabChecks.swift -o "$MANUAL/easel-tab-checks"
    "$MANUAL/easel-tab-checks"
}
if [[ "${1:-}" == "easel-tab-test" ]]; then run_easel_route_checks; run_easel_tab_checks; exit; fi
run_easel_draft_checks() {
    for fixture in EaselDraftChecks EaselDraftRecoveryChecks; do
        xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" "scripts/$fixture.swift" -o "$MANUAL/$fixture"
        "$MANUAL/$fixture"
    done
}
if [[ "${1:-}" == "easel-draft-test" ]]; then run_easel_draft_checks; exit; fi
run_easel_canvas_checks() {
    for fixture in EaselCanvasChecks EaselCanvasHistoryWriteChecks EaselLibraryChecks EaselPaneChecks; do
        xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" "scripts/$fixture.swift" -o "$MANUAL/$fixture"
        "$MANUAL/$fixture"
    done
}
if [[ "${1:-}" == "easel-canvas-test" ]]; then run_easel_canvas_checks; exit; fi
run_easel_capture_website_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/EaselCaptureWebsiteChecks.swift -o "$MANUAL/easel-capture-website-checks"
    run_easel_capture_website_binary "$MANUAL/easel-capture-website-checks"
}
run_easel_capture_website_binary() {
    local capture_port capture_pid capture_result capture_alive capture_log
    local capture_case="${2:-$(basename "$1")}"
    capture_port="$(mktemp "$MANUAL/capture-port.XXXXXX")"
    capture_log="$(mktemp "$MANUAL/capture-fixture.XXXXXX")"
    python3 scripts/ReaderFixture.py "$capture_port" > "$capture_log" 2>&1 &
    capture_pid=$!
    trap 'kill "$capture_pid" 2>/dev/null || true; wait "$capture_pid" 2>/dev/null || true; rm -f "$capture_port"' EXIT
    for attempt in {1..500}; do [[ -s "$capture_port" ]] && break; kill -0 "$capture_pid" 2>/dev/null || break; sleep 0.02; done
    if [[ ! -s "$capture_port" ]]; then
        capture_alive=0
        if kill -0 "$capture_pid" 2>/dev/null; then capture_alive=1; fi
        printf 'FAIL: Owned ReaderFixture startup: fixture=%s attempts=%s python_alive=%s port_file=%s log=%s\n' "$capture_case" "$attempt" "$capture_alive" "$capture_port" "$capture_log"
        if [[ "${ALCOVE_FIXTURE_STARTUP_TRACE:-0}" == 1 && "$capture_alive" == 1 && "$(<"$capture_log")" == *"TRACE ReaderFixture diagnostics ready"* ]]; then
            kill -USR1 "$capture_pid" 2>/dev/null || true
            sleep 0.05
        fi
        cat "$capture_log"
        kill "$capture_pid" 2>/dev/null || true; wait "$capture_pid" 2>/dev/null || true
        rm -f "$capture_port"; trap - EXIT
        return 1
    fi
    printf 'TRACE owned ReaderFixture ready: fixture=%s attempt=%s pid=%s\n' "$capture_case" "$attempt" "$capture_pid"
    capture_result=0
    ALCOVE_CAPTURE_FIXTURE_URL="http://127.0.0.1:$(cat "$capture_port")/" ALCOVE_LIVE_FIXTURE_URL="http://127.0.0.1:$(cat "$capture_port")/" "$@" || capture_result=$?
    kill "$capture_pid" 2>/dev/null || true; wait "$capture_pid" 2>/dev/null || true
    rm -f "$capture_port"; trap - EXIT
    return "$capture_result"
}
run_easel_static_capture_checks() {
    for fixture in EaselCaptureChecks EaselCaptureCoordinatorChecks; do
        xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/PageOutputFixtures.swift "scripts/$fixture.swift" -o "$MANUAL/$fixture"
        "$MANUAL/$fixture"
    done
    run_easel_capture_website_checks
}
if [[ "${1:-}" == "easel-static-capture-test" ]]; then run_easel_static_capture_checks; exit; fi
run_easel_image_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors Sources/Browser/EaselImageImport.swift scripts/EaselImageChecks.swift -o "$MANUAL/easel-image-checks"
    "$MANUAL/easel-image-checks"
    for fixture in EaselImagePublicationChecks EaselImagePreviewChecks; do
        xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" "scripts/$fixture.swift" -o "$MANUAL/$fixture"
        "$MANUAL/$fixture"
    done
    for fixture in EaselCaptureChecks EaselCaptureCoordinatorChecks EaselLiveCapturePipelineChecks; do
        xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/PageOutputFixtures.swift "scripts/$fixture.swift" -o "$MANUAL/$fixture"
        "$MANUAL/$fixture"
    done
    run_easel_capture_website_checks
}
if [[ "${1:-}" == "easel-image-test" ]]; then run_easel_image_checks; exit; fi
run_easel_export_checks() {
    cp scripts/Fixtures/Easel16Bit.png "$MANUAL/Easel16Bit.png"
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" scripts/EaselExportCoreChecks.swift -o "$MANUAL/easel-export-core-checks"
    "$MANUAL/easel-export-core-checks"
    for fixture in EaselExportRenderChecks EaselExportWebsiteChecks; do
        xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" "scripts/$fixture.swift" -o "$MANUAL/$fixture"
        "$MANUAL/$fixture"
    done
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/PageOutputFixtures.swift scripts/EaselExportStoreChecks.swift -o "$MANUAL/easel-export-store-checks"
    "$MANUAL/easel-export-store-checks"
}
if [[ "${1:-}" == "easel-export-test" ]]; then run_easel_export_checks; exit; fi
run_easel_review_checks() {
    local fixture review_status=0
    for fixture in EaselReviewDraftChecks EaselReviewHistoryChecks EaselReviewRouteChecks EaselReviewMissingRecoveryChecks EaselReviewExtensionChecks EaselReviewPresentationChecks EaselReviewCaptureRefreshChecks; do
        xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" "scripts/$fixture.swift" scripts/PageOutputFixtures.swift scripts/OwnedWebsiteStores.swift scripts/OwnedExtensionControllers.swift -o "$MANUAL/$fixture"
        "$MANUAL/$fixture" || review_status=1
    done
    return "$review_status"
}
if [[ "${1:-}" == "easel-review-test" ]]; then run_easel_review_checks; exit; fi
run_easel_live_capture_checks() {
    run_easel_core_checks
    run_easel_drawing_core_checks
    run_easel_live_core_checks
    local generated fixture result=0
    local fixtures=(EaselLiveCaptureStoreChecks EaselLiveCapturePipelineChecks EaselLiveCaptureNativeChecks
        EaselCaptureChecks EaselCaptureCoordinatorChecks EaselCaptureWebsiteChecks
        EaselImagePublicationChecks EaselImagePreviewChecks EaselExportCoreChecks
        EaselExportRenderChecks EaselExportWebsiteChecks EaselExportStoreChecks
        EaselReviewHistoryChecks EaselReviewCaptureRefreshChecks)
    generated="$(mktemp -d "$MANUAL/live-check-sources.XXXXXX")"
    python3 scripts/prepare-easel-live-checks.py "$generated" "${fixtures[@]}"
    cp "$generated/original-fixture-sha256.json" "$MANUAL/live-check-fixture-sha256.json"
    cp scripts/Fixtures/Easel16Bit.png "$MANUAL/Easel16Bit.png"
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/PageOutputFixtures.swift "$generated/"*.swift -o "$MANUAL/easel-live-capture-checks"
    for fixture in "${fixtures[@]}"; do
        if [[ "$fixture" == EaselCaptureWebsiteChecks ]]; then
            run_easel_capture_website_binary "$MANUAL/easel-live-capture-checks" "$fixture" || result=1
        else
            "$MANUAL/easel-live-capture-checks" "$fixture" || result=1
        fi
    done
    rm -rf "$generated"
    return "$result"
}
if [[ "${1:-}" == "easel-live-capture-test" ]]; then run_easel_live_capture_checks; exit; fi
run_easel_live_page_checks() {
    local generated fixture result=0
    local fixtures=(EaselLivePageChecks EaselLiveNormalPageChecks MetadataCachedRetryChecks EaselLivePolicyChecks EaselReviewExtensionChecks
        EaselLiveCaptureStoreChecks EaselLiveCapturePipelineChecks EaselLiveCaptureNativeChecks
        EaselCaptureChecks EaselCaptureCoordinatorChecks EaselCaptureWebsiteChecks
        EaselImagePublicationChecks EaselImagePreviewChecks EaselExportCoreChecks
        EaselExportRenderChecks EaselExportWebsiteChecks EaselExportStoreChecks
        EaselReviewHistoryChecks EaselReviewCaptureRefreshChecks)
    generated="$(mktemp -d "$MANUAL/live-page-sources.XXXXXX")"
    python3 scripts/prepare-easel-live-checks.py "$generated" "${fixtures[@]}"
    cp "$generated/original-fixture-sha256.json" "$MANUAL/live-page-fixture-sha256.json"
    cp scripts/Fixtures/Easel16Bit.png "$MANUAL/Easel16Bit.png"
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/PageOutputFixtures.swift scripts/OwnedWebsiteStores.swift scripts/OwnedExtensionControllers.swift "$generated/"*.swift -o "$MANUAL/easel-live-page-checks"
    for fixture in "${fixtures[@]}"; do
        case "$fixture" in
            EaselCaptureWebsiteChecks|EaselLivePageChecks|EaselLiveNormalPageChecks|EaselLivePolicyChecks)
                run_easel_capture_website_binary "$MANUAL/easel-live-page-checks" "$fixture" || result=1 ;;
            *) "$MANUAL/easel-live-page-checks" "$fixture" || result=1 ;;
        esac
    done
    rm -rf "$generated"
    return "$result"
}
if [[ "${1:-}" == "easel-live-page-test" ]]; then run_easel_live_page_checks; exit; fi
run_easel_live_preview_checks() {
    local generated fixture result=0
    local fixtures=(EaselLivePreviewChecks EaselLivePreviewRecoveryChecks EaselLivePreviewPipelineChecks
        EaselLiveCaptureStoreChecks EaselLiveCapturePipelineChecks EaselImagePublicationChecks
        EaselReviewHistoryChecks EaselCanvasChecks EaselLiveNormalPageChecks MetadataCachedRetryChecks
        EaselCaptureCoordinatorChecks EaselReviewCaptureRefreshChecks EaselCaptureWebsiteChecks)
    generated="$(mktemp -d "$MANUAL/live-preview-sources.XXXXXX")"
    python3 scripts/prepare-easel-live-checks.py "$generated" "${fixtures[@]}"
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/PageOutputFixtures.swift scripts/OwnedWebsiteStores.swift "$generated/"*.swift -o "$MANUAL/easel-live-preview-checks"
    for fixture in "${fixtures[@]}"; do
        case "$fixture" in
            EaselLivePreviewChecks|EaselLivePreviewRecoveryChecks|EaselLivePreviewPipelineChecks|EaselLiveNormalPageChecks|EaselCaptureWebsiteChecks)
                run_easel_capture_website_binary "$MANUAL/easel-live-preview-checks" "$fixture" || result=1 ;;
            *) "$MANUAL/easel-live-preview-checks" "$fixture" || result=1 ;;
        esac
    done
    rm -rf "$generated"
    return "$result"
}
if [[ "${1:-}" == "easel-live-preview-test" ]]; then run_easel_live_preview_checks; exit; fi
run_easel_live_controls_checks() {
    local generated fixture result=0
    local fixtures=(EaselLiveControlsChecks EaselLivePageChecks EaselLiveHandoffChecks BrowserWindowHandoffChecks
        EaselCanvasChecks EaselReviewHistoryChecks EaselLivePreviewChecks EaselLivePreviewRecoveryChecks
        EaselLivePreviewPipelineChecks EaselLiveNormalPageChecks MetadataCachedRetryChecks)
    generated="$(mktemp -d "$MANUAL/live-controls-sources.XXXXXX")"
    python3 scripts/prepare-easel-live-checks.py "$generated" "${fixtures[@]}"
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/PageOutputFixtures.swift scripts/OwnedWebsiteStores.swift "$generated/"*.swift -o "$MANUAL/easel-live-controls-checks"
    for fixture in "${fixtures[@]}"; do
        case "$fixture" in
            EaselLiveControlsChecks|EaselLivePageChecks|EaselLiveHandoffChecks|BrowserWindowHandoffChecks|EaselLivePreviewChecks|EaselLivePreviewRecoveryChecks|EaselLivePreviewPipelineChecks|EaselLiveNormalPageChecks)
                run_easel_capture_website_binary "$MANUAL/easel-live-controls-checks" "$fixture" || result=1 ;;
            *) "$MANUAL/easel-live-controls-checks" "$fixture" || result=1 ;;
        esac
    done
    rm -rf "$generated"
    return "$result"
}
if [[ "${1:-}" == "easel-live-controls-test" ]]; then run_easel_live_controls_checks; exit; fi
run_easel_live_media_binary() {
    local media_port media_pid media_result
    media_port="$(mktemp "$MANUAL/live-media-port.XXXXXX")"
    python3 scripts/EaselLiveMediaFixture.py "$media_port" > "$MANUAL/live-media-fixture.log" 2>&1 &
    media_pid=$!
    trap 'kill "$media_pid" 2>/dev/null || true; wait "$media_pid" 2>/dev/null || true; rm -f "$media_port"' EXIT
    for attempt in {1..500}; do [[ -s "$media_port" ]] && break; kill -0 "$media_pid" 2>/dev/null || break; sleep 0.02; done
    [[ -s "$media_port" ]] || { cat "$MANUAL/live-media-fixture.log"; return 1; }
    media_result=0
    ALCOVE_LIVE_MEDIA_URL="http://127.0.0.1:$(cat "$media_port")/" "$@" || media_result=$?
    kill "$media_pid" 2>/dev/null || true; wait "$media_pid" 2>/dev/null || true
    rm -f "$media_port"; trap - EXIT
    return "$media_result"
}
if [[ "${1:-}" == "mini-player-media-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/OwnedWebsiteStores.swift scripts/MiniPlayerOwnedWindowCapture.swift scripts/SidebarMiniPlayerTestActions.swift scripts/SidebarMiniPlayerMediaChecks.swift -o "$MANUAL/mini-player-media-checks"
    run_easel_live_media_binary "$MANUAL/mini-player-media-checks"
    exit
fi
if [[ "${1:-}" == "connection-information-native-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" diagnostics/sidebar-display-clock/CaptureRuntime.swift scripts/MiniPlayerOwnedWindowCapture.swift scripts/ConnectionInformationNativeChecks.swift -o "$MANUAL/connection-information-native-checks"
    if [[ "${2:-}" != "--compile-only" ]]; then run_easel_live_media_binary "$MANUAL/connection-information-native-checks"; fi
    exit
fi
run_easel_live_media_checks() {
    local generated fixture fixture_result result=0
    local fixtures=(EaselLiveMediaChecks QuickBrowseLifecycleChecks EaselLivePageChecks EaselLiveHandoffChecks
        BrowserWindowHandoffChecks EaselLivePolicyChecks EaselLiveControlsChecks)
    generated="$(mktemp -d "$MANUAL/live-media-sources.XXXXXX")"
    python3 scripts/prepare-easel-live-checks.py "$generated" "${fixtures[@]}"
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/PageOutputFixtures.swift scripts/OwnedWebsiteStores.swift scripts/OwnedExtensionControllers.swift "$generated/"*.swift -o "$MANUAL/easel-live-media-checks"
    for fixture in "${fixtures[@]}"; do
        fixture_result=0
        printf 'BEGIN easel-live-media fixture=%s\n' "$fixture"
        case "$fixture" in
            EaselLiveMediaChecks) run_easel_live_media_binary "$MANUAL/easel-live-media-checks" "$fixture" || fixture_result=$? ;;
            QuickBrowseLifecycleChecks) "$MANUAL/easel-live-media-checks" "$fixture" || fixture_result=$? ;;
            *) run_easel_capture_website_binary "$MANUAL/easel-live-media-checks" "$fixture" || fixture_result=$? ;;
        esac
        printf 'END easel-live-media fixture=%s exit=%s\n' "$fixture" "$fixture_result"
        if [[ "$fixture_result" != 0 ]]; then result=1; fi
    done
    rm -rf "$generated"
    return "$result"
}
if [[ "${1:-}" == "easel-live-media-test" ]]; then run_easel_live_media_checks; exit; fi
run_easel_live_recovery_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/OwnedWebsiteStores.swift scripts/EaselLiveRecoveryChecks.swift -o "$MANUAL/easel-live-recovery-checks"
    run_easel_live_media_binary "$MANUAL/easel-live-recovery-checks"
}
if [[ "${1:-}" == "easel-live-recovery-test" ]]; then run_easel_live_recovery_checks; exit; fi
run_easel_live_process_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/OwnedWebsiteStores.swift scripts/EaselLiveProcessChecks.swift -o "$MANUAL/easel-live-process-checks"
    run_easel_live_media_binary "$MANUAL/easel-live-process-checks"
}
if [[ "${1:-}" == "easel-live-process-test" ]]; then run_easel_live_process_checks; exit; fi
run_easel_live_cleanup_checks() {
    local result=0
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/OwnedWebsiteStores.swift scripts/EaselLiveCleanupChecks.swift -o "$MANUAL/easel-live-cleanup-checks"
    run_easel_live_media_binary "$MANUAL/easel-live-cleanup-checks" || result=1
    run_easel_live_media_checks || result=1
    return "$result"
}
if [[ "${1:-}" == "easel-live-cleanup-test" ]]; then run_easel_live_cleanup_checks; exit; fi
run_easel_live_close_checks() {
    local result=0
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/OwnedWebsiteStores.swift scripts/EaselLiveCloseChecks.swift -o "$MANUAL/easel-live-close-checks"
    run_easel_live_media_binary "$MANUAL/easel-live-close-checks" || result=1
    run_easel_live_cleanup_checks || result=1
    run_easel_tab_checks || result=1
    return "$result"
}
if [[ "${1:-}" == "easel-live-close-test" ]]; then run_easel_live_close_checks; exit; fi
run_easel_live_item_checks() {
    local result=0
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/OwnedWebsiteStores.swift scripts/EaselLiveItemRetirementChecks.swift -o "$MANUAL/easel-live-item-checks"
    run_easel_live_media_binary "$MANUAL/easel-live-item-checks" || result=1
    run_easel_live_preview_checks || result=1
    return "$result"
}
if [[ "${1:-}" == "easel-live-item-test" ]]; then run_easel_live_item_checks; exit; fi
run_easel_live_review_checks() {
    local fixture
    for fixture in EaselLiveCleanupTransactionChecks EaselLiveExtensionNavigationChecks; do
        xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/OwnedWebsiteStores.swift scripts/OwnedExtensionControllers.swift "scripts/$fixture.swift" -o "$MANUAL/$fixture"
        if [[ "$fixture" == EaselLiveCleanupTransactionChecks ]]; then
            run_easel_live_media_binary "$MANUAL/$fixture"
        else
            run_easel_capture_website_binary "$MANUAL/$fixture"
        fi
    done
}
if [[ "${1:-}" == "easel-live-review-test" ]]; then run_easel_live_review_checks; exit; fi
run_metadata_cached_retry_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/MetadataCachedRetryChecks.swift -o "$MANUAL/metadata-cached-retry-checks"
    "$MANUAL/metadata-cached-retry-checks"
}
if [[ "${1:-}" == "metadata-cached-retry-test" ]]; then run_metadata_cached_retry_checks; exit; fi
run_bookmark_export_store_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/PageOutputFixtures.swift scripts/BookmarkExportStoreChecks.swift -o "$MANUAL/bookmark-export-store-checks"
    "$MANUAL/bookmark-export-store-checks"
}
if [[ "${1:-}" == "bookmark-export-store-test" ]]; then run_bookmark_export_store_checks; exit; fi
SIDEBAR_SOURCES=()
for source in Sources/Browser/SidebarInteraction.swift Sources/Browser/SidebarRevealController.swift Sources/Browser/SidebarTracking.swift; do
    [[ ! -f "$source" ]] || SIDEBAR_SOURCES+=("$source")
done
run_reader_load_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors Sources/Browser/ReaderLoadState.swift scripts/ReaderLoadChecks.swift -o "$MANUAL/reader-load-checks"
    "$MANUAL/reader-load-checks"
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors Sources/Browser/ReaderResources.swift scripts/ReaderResourceChecks.swift -o "$MANUAL/reader-resource-checks"
    "$MANUAL/reader-resource-checks"
}
if [[ "${1:-}" == "reader-load-test" ]]; then run_reader_load_checks; exit; fi
run_reader_checks() {
    local mode="$1"
    if [[ "$mode" == "extraction" ]]; then
        xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors Sources/Browser/ReaderResources.swift scripts/ReaderExtractionChecks.swift -o "$MANUAL/reader-extraction-checks"
    else
        xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/ReaderModeChecks.swift scripts/OwnedWebsiteStores.swift scripts/OwnedExtensionControllers.swift -o "$MANUAL/reader-mode-checks"
    fi
    if [[ "$mode" == "extraction" ]]; then "$MANUAL/reader-$mode-checks"; return; fi
    local reader_port reader_pid reader_result
    reader_port="$(mktemp "$MANUAL/reader-port.XXXXXX")"
    python3 scripts/ReaderFixture.py "$reader_port" > "$MANUAL/reader-fixture.log" 2>&1 &
    reader_pid=$!
    trap 'kill "$reader_pid" 2>/dev/null || true; wait "$reader_pid" 2>/dev/null || true; rm -f "$reader_port"' EXIT
    for attempt in {1..500}; do [[ -s "$reader_port" ]] && break; kill -0 "$reader_pid" 2>/dev/null || break; sleep 0.02; done
    [[ -s "$reader_port" ]] || { cat "$MANUAL/reader-fixture.log"; return 1; }
    reader_result=0
    ALCOVE_READER_FIXTURE_URL="http://127.0.0.1:$(cat "$reader_port")/" "$MANUAL/reader-mode-checks" || reader_result=$?
    kill "$reader_pid" 2>/dev/null || true; wait "$reader_pid" 2>/dev/null || true
    rm -f "$reader_port"; trap - EXIT
    return "$reader_result"
}
if [[ "${1:-}" == "reader-extraction-test" ]]; then run_reader_checks extraction; exit; fi
if [[ "${1:-}" == "reader-mode-test" ]]; then run_reader_checks mode; exit; fi
run_website_checks() {
    if [[ "${1:-}" != "quick-website-test" ]]; then
        xcrun swiftc "${FLAGS[@]}" -parse-as-library -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/ProfileWebsiteChecks.swift -o "$MANUAL/profile-website-checks"
    fi
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/QuickBrowseWebsiteChecks.swift scripts/OwnedWebsiteStores.swift -o "$MANUAL/quick-website-checks"
    FIXTURE_PORT_FILE="$(mktemp "$MANUAL/profile-fixture.XXXXXX")"
    python3 scripts/ProfileFixture.py "$FIXTURE_PORT_FILE" > "$MANUAL/profile-fixture.log" 2>&1 &
    FIXTURE_PID=$!
    trap 'kill "$FIXTURE_PID" 2>/dev/null || true; wait "$FIXTURE_PID" 2>/dev/null || true; rm -f "$FIXTURE_PORT_FILE"' EXIT
    for attempt in {1..500}; do [[ -s "$FIXTURE_PORT_FILE" ]] && break; kill -0 "$FIXTURE_PID" 2>/dev/null || break; sleep 0.02; done
    [[ -s "$FIXTURE_PORT_FILE" ]] || { cat "$MANUAL/profile-fixture.log"; exit 1; }
    if [[ "${1:-}" != "quick-website-test" ]]; then
        ALCOVE_PROFILE_FIXTURE_URL="http://127.0.0.1:$(cat "$FIXTURE_PORT_FILE")/" "$MANUAL/profile-website-checks"
    fi
    ALCOVE_PROFILE_FIXTURE_URL="http://127.0.0.1:$(cat "$FIXTURE_PORT_FILE")/" "$MANUAL/quick-website-checks"
    kill "$FIXTURE_PID" 2>/dev/null || true
    wait "$FIXTURE_PID" 2>/dev/null || true
    rm -f "$FIXTURE_PORT_FILE"
    trap - EXIT

}
run_site_search_checks() {
    local mode="$1"
    if [[ "$mode" == "store" ]]; then
        xcrun swiftc "${FLAGS[@]}" -parse-as-library -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/SiteSearchFixtures.swift scripts/SiteSearchStoreChecks.swift -o "$MANUAL/site-search-store-checks"
    else
        xcrun swiftc "${FLAGS[@]}" -parse-as-library -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/SiteSearchWebsiteChecks.swift scripts/OwnedWebsiteStores.swift -o "$MANUAL/site-search-website-checks"
    fi
    local search_port_file
    search_port_file="$(mktemp "$MANUAL/site-search-port.XXXXXX")"
    python3 scripts/SiteSearchFixture.py "$search_port_file" > "$MANUAL/site-search-fixture.log" 2>&1 &
    local search_fixture_pid=$!
    trap 'kill "$search_fixture_pid" 2>/dev/null || true; wait "$search_fixture_pid" 2>/dev/null || true; rm -f "$search_port_file"' EXIT
    for attempt in {1..500}; do [[ -s "$search_port_file" ]] && break; kill -0 "$search_fixture_pid" 2>/dev/null || break; sleep 0.02; done
    [[ -s "$search_port_file" ]]
    ALCOVE_SITE_SEARCH_FIXTURE_URL="http://127.0.0.1:$(cat "$search_port_file")/" "$MANUAL/site-search-$mode-checks"
    kill "$search_fixture_pid" 2>/dev/null || true
    wait "$search_fixture_pid" 2>/dev/null || true
    rm -f "$search_port_file"
    trap - EXIT
}
run_link_routing_website_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/LinkRoutingWebsiteChecks.swift scripts/OwnedWebsiteStores.swift -o "$MANUAL/link-routing-website-checks"
    local routing_port_file routing_fixture_pid
    routing_port_file="$(mktemp "$MANUAL/link-routing-port.XXXXXX")"
    python3 scripts/LinkRoutingFixture.py "$routing_port_file" > "$MANUAL/link-routing-fixture.log" 2>&1 &
    routing_fixture_pid=$!
    trap 'kill "$routing_fixture_pid" 2>/dev/null || true; wait "$routing_fixture_pid" 2>/dev/null || true; rm -f "$routing_port_file"' EXIT
    for attempt in {1..500}; do [[ -s "$routing_port_file" ]] && break; kill -0 "$routing_fixture_pid" 2>/dev/null || break; sleep 0.02; done
    [[ -s "$routing_port_file" ]]
    ALCOVE_LINK_ROUTING_FIXTURE_URL="http://127.0.0.1:$(cat "$routing_port_file")/" "$MANUAL/link-routing-website-checks"
    kill "$routing_fixture_pid" 2>/dev/null || true
    wait "$routing_fixture_pid" 2>/dev/null || true
    rm -f "$routing_port_file"
    trap - EXIT
}
run_boosts_website_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/SiteSearchFixtures.swift scripts/BoostWebsiteChecks.swift -o "$MANUAL/boosts-website-checks"
    local boost_port_file boost_fixture_pid
    boost_port_file="$(mktemp "$MANUAL/boost-port.XXXXXX")"
    python3 scripts/BoostFixture.py "$boost_port_file" > "$MANUAL/boost-fixture.log" 2>&1 &
    boost_fixture_pid=$!
    trap 'kill "$boost_fixture_pid" 2>/dev/null || true; wait "$boost_fixture_pid" 2>/dev/null || true; rm -f "$boost_port_file"' EXIT
    for attempt in {1..500}; do [[ -s "$boost_port_file" ]] && break; kill -0 "$boost_fixture_pid" 2>/dev/null || break; sleep 0.02; done
    [[ -s "$boost_port_file" ]]
    ALCOVE_BOOST_FIXTURE_URL="http://127.0.0.1:$(cat "$boost_port_file")/" "$MANUAL/boosts-website-checks"
    kill "$boost_fixture_pid" 2>/dev/null || true
    wait "$boost_fixture_pid" 2>/dev/null || true
    rm -f "$boost_port_file"
    trap - EXIT
}
run_extension_core_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" scripts/ExtensionCoreChecks.swift scripts/ExtensionManifestChecks.swift scripts/ExtensionZIPChecks.swift scripts/ExtensionPackageChecks.swift scripts/ExtensionCRXChecks.swift scripts/ExtensionStoreLocationChecks.swift -o "$MANUAL/extension-core-checks"
    "$MANUAL/extension-core-checks"
}
if [[ "${1:-}" == "extension-core-test" ]]; then run_extension_core_checks; exit; fi
run_website_threat_core_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" scripts/WebsiteThreatCoreChecks.swift -o "$MANUAL/website-threat-core-checks"
    "$MANUAL/website-threat-core-checks"
}
if [[ "${1:-}" == "website-protection-core-test" ]]; then run_website_threat_core_checks; exit; fi
run_website_protection_service_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" Sources/Browser/WebsiteProtectionService.swift scripts/WebsiteProtectionServiceChecks.swift -o "$MANUAL/website-protection-service-checks"
    "$MANUAL/website-protection-service-checks"
}
if [[ "${1:-}" == "website-protection-service-test" ]]; then run_website_protection_service_checks; exit; fi
run_website_protection_ticket_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/WebsiteProtectionTicketChecks.swift -o "$MANUAL/website-protection-ticket-checks"
    "$MANUAL/website-protection-ticket-checks"
}
if [[ "${1:-}" == "website-protection-ticket-test" ]]; then run_website_protection_ticket_checks; exit; fi
run_website_protection_navigation_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/WebsiteProtectionNavigationChecks.swift -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker scripts/WebsiteProtectionFixture.plist -o "$MANUAL/website-protection-navigation-checks"
    local protection_port protection_pid
    protection_port="$(mktemp "$MANUAL/protection-port.XXXXXX")"
    python3 scripts/WebsiteThreatFixture.py "$protection_port" > "$MANUAL/protection-fixture.log" 2>&1 &
    protection_pid=$!
    trap 'kill "$protection_pid" 2>/dev/null || true; wait "$protection_pid" 2>/dev/null || true; rm -f "$protection_port"' EXIT
    for attempt in {1..500}; do [[ -s "$protection_port" ]] && break; kill -0 "$protection_pid" 2>/dev/null || break; sleep 0.02; done
    [[ -s "$protection_port" ]] || { cat "$MANUAL/protection-fixture.log"; return 1; }
    ALCOVE_OWNED_PROXY_PORT="$(cat "$protection_port")" "$MANUAL/website-protection-navigation-checks"
    kill "$protection_pid" 2>/dev/null || true; wait "$protection_pid" 2>/dev/null || true
    rm -f "$protection_port"
    trap - EXIT
}
if [[ "${1:-}" == "website-protection-navigation-test" ]]; then run_website_protection_navigation_checks; exit; fi
run_website_protection_surface_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/WebsiteProtectionSurfaceChecks.swift scripts/OwnedWebsiteStores.swift scripts/OwnedExtensionControllers.swift -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker scripts/WebsiteProtectionFixture.plist -o "$MANUAL/website-protection-surface-checks"
    local protection_port protection_pid
    protection_port="$(mktemp "$MANUAL/protection-surface-port.XXXXXX")"
    python3 scripts/WebsiteThreatFixture.py "$protection_port" > "$MANUAL/protection-surface-fixture.log" 2>&1 &
    protection_pid=$!
    trap 'kill "$protection_pid" 2>/dev/null || true; wait "$protection_pid" 2>/dev/null || true; rm -f "$protection_port"' EXIT
    for attempt in {1..500}; do [[ -s "$protection_port" ]] && break; kill -0 "$protection_pid" 2>/dev/null || break; sleep 0.02; done
    [[ -s "$protection_port" ]] || { cat "$MANUAL/protection-surface-fixture.log"; return 1; }
    ALCOVE_OWNED_PROXY_PORT="$(cat "$protection_port")" "$MANUAL/website-protection-surface-checks"
    kill "$protection_pid" 2>/dev/null || true; wait "$protection_pid" 2>/dev/null || true
    rm -f "$protection_port"
    trap - EXIT
}
if [[ "${1:-}" == "website-protection-surface-test" ]]; then run_website_protection_surface_checks; exit; fi
run_extension_download_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" Sources/Browser/ExtensionStoreDownload.swift scripts/ExtensionDownloadChecks.swift scripts/ExtensionZIPChecks.swift scripts/ExtensionCRXChecks.swift -o "$MANUAL/extension-download-checks"
    "$MANUAL/extension-download-checks"
}
if [[ "${1:-}" == "extension-download-test" ]]; then run_extension_download_checks; exit; fi
run_extension_store_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/ExtensionStoreChecks.swift scripts/OwnedWebsiteStores.swift scripts/OwnedExtensionControllers.swift scripts/ExtensionZIPChecks.swift scripts/ExtensionCRXChecks.swift -o "$MANUAL/extension-store-checks"
    "$MANUAL/extension-store-checks"
}
if [[ "${1:-}" == "extension-store-test" ]]; then run_extension_store_checks; exit; fi
run_extension_ui_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/ExtensionUIChecks.swift scripts/OwnedWebsiteStores.swift scripts/OwnedExtensionControllers.swift -o "$MANUAL/extension-ui-checks"
    "$MANUAL/extension-ui-checks"
}
if [[ "${1:-}" == "extension-ui-test" ]]; then run_extension_ui_checks; exit; fi
run_extension_runtime_checks() {
    local extension_check_name="${1:-runtime}" extension_check_source="scripts/ExtensionRuntimeChecks.swift"
    if [[ "$extension_check_name" == "navigation" ]]; then extension_check_source="scripts/ExtensionNavigationChecks.swift"; fi
    if [[ "$extension_check_name" == "adapter" ]]; then extension_check_source="scripts/ExtensionAdapterChecks.swift"; fi
    if [[ "$extension_check_name" == "multi-window" ]]; then extension_check_source="scripts/ExtensionMultiWindowChecks.swift"; fi
    if [[ "$extension_check_name" == "private" ]]; then extension_check_source="scripts/ExtensionPrivateChecks.swift"; fi
    if [[ "$extension_check_name" == "permission" ]]; then extension_check_source="scripts/ExtensionPermissionChecks.swift"; fi
    if [[ "$extension_check_name" == "action" ]]; then extension_check_source="scripts/ExtensionActionChecks.swift"; fi
    if [[ "$extension_check_name" == "command" ]]; then extension_check_source="scripts/ExtensionCommandChecks.swift"; fi
    if [[ "$extension_check_name" == "reopen" ]]; then extension_check_source="scripts/ExtensionReopenChecks.swift"; fi
    if [[ "$extension_check_name" == "surface" ]]; then extension_check_source="scripts/ExtensionSurfaceChecks.swift"; fi
    if [[ "$extension_check_name" == "erasure" ]]; then extension_check_source="scripts/ExtensionErasureChecks.swift"; fi
    if [[ "$extension_check_name" == "idle" ]]; then extension_check_source="scripts/ExtensionIdleChecks.swift"; fi
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" "$extension_check_source" scripts/OwnedWebsiteStores.swift scripts/OwnedExtensionControllers.swift -o "$MANUAL/extension-$extension_check_name-checks"
    local extension_port_file extension_fixture_pid
    extension_port_file="$(mktemp "$MANUAL/extension-port.XXXXXX")"
    python3 scripts/ExtensionFixture.py "$extension_port_file" > "$MANUAL/extension-fixture.log" 2>&1 &
    extension_fixture_pid=$!
    trap 'kill "$extension_fixture_pid" 2>/dev/null || true; wait "$extension_fixture_pid" 2>/dev/null || true; python3 -c "import pathlib,sys; pathlib.Path(sys.argv[1]).unlink(missing_ok=True)" "$extension_port_file"' EXIT
    for attempt in {1..500}; do [[ -s "$extension_port_file" ]] && break; kill -0 "$extension_fixture_pid" 2>/dev/null || break; sleep 0.02; done
    [[ -s "$extension_port_file" ]]
    ALCOVE_EXTENSION_FIXTURE_URL="http://127.0.0.1:$(cat "$extension_port_file")/" "$MANUAL/extension-$extension_check_name-checks"
    kill "$extension_fixture_pid" 2>/dev/null || true
    wait "$extension_fixture_pid" 2>/dev/null || true
    python3 -c 'import pathlib,sys; pathlib.Path(sys.argv[1]).unlink(missing_ok=True)' "$extension_port_file"
    trap - EXIT
}
if [[ "${1:-}" == "extension-runtime-test" ]]; then run_extension_runtime_checks; exit; fi
if [[ "${1:-}" == "extension-idle-test" ]]; then run_extension_runtime_checks idle; exit; fi
if [[ "${1:-}" == "extension-navigation-test" ]]; then run_extension_runtime_checks navigation; exit; fi
if [[ "${1:-}" == "extension-adapter-test" ]]; then run_extension_runtime_checks adapter; exit; fi
if [[ "${1:-}" == "extension-multi-window-test" ]]; then run_extension_runtime_checks multi-window; exit; fi
if [[ "${1:-}" == "extension-private-test" ]]; then run_extension_runtime_checks private; exit; fi
if [[ "${1:-}" == "extension-permission-test" ]]; then run_extension_runtime_checks permission; exit; fi
if [[ "${1:-}" == "extension-action-test" ]]; then run_extension_runtime_checks action; exit; fi
if [[ "${1:-}" == "extension-command-test" ]]; then run_extension_runtime_checks command; exit; fi
if [[ "${1:-}" == "extension-reopen-test" ]]; then run_extension_runtime_checks reopen; exit; fi
if [[ "${1:-}" == "extension-surface-test" ]]; then run_extension_runtime_checks surface; exit; fi
if [[ "${1:-}" == "extension-erasure-test" ]]; then run_extension_runtime_checks erasure; exit; fi
run_sidebar_organization_checks() {
    local sidebar_check_source="scripts/SidebarOrganizationChecks.swift" sidebar_check_binary="$MANUAL/sidebar-organization-checks"
    if [[ "${1:-}" == "layout" ]]; then sidebar_check_source="scripts/SidebarOrganizationLayoutChecks.swift"; sidebar_check_binary="$MANUAL/sidebar-organization-layout-checks"; fi
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" "$sidebar_check_source" -o "$sidebar_check_binary"
    local sidebar_port_file sidebar_fixture_pid
    sidebar_port_file="$(mktemp "$MANUAL/sidebar-port.XXXXXX")"
    python3 scripts/ExtensionFixture.py "$sidebar_port_file" > "$MANUAL/sidebar-fixture.log" 2>&1 &
    sidebar_fixture_pid=$!
    trap 'kill "$sidebar_fixture_pid" 2>/dev/null || true; wait "$sidebar_fixture_pid" 2>/dev/null || true; python3 -c "import pathlib,sys; pathlib.Path(sys.argv[1]).unlink(missing_ok=True)" "$sidebar_port_file"' EXIT
    for attempt in {1..500}; do [[ -s "$sidebar_port_file" ]] && break; kill -0 "$sidebar_fixture_pid" 2>/dev/null || break; sleep 0.02; done
    [[ -s "$sidebar_port_file" ]]
    ALCOVE_EXTENSION_FIXTURE_URL="http://127.0.0.1:$(cat "$sidebar_port_file")/" "$sidebar_check_binary"
    kill "$sidebar_fixture_pid" 2>/dev/null || true
    wait "$sidebar_fixture_pid" 2>/dev/null || true
    python3 -c 'import pathlib,sys; pathlib.Path(sys.argv[1]).unlink(missing_ok=True)' "$sidebar_port_file"
    trap - EXIT
}
if [[ "${1:-}" == "sidebar-organization-test" ]]; then run_sidebar_organization_checks; exit; fi
run_sidebar_organization_layout_checks() {
    run_sidebar_organization_checks layout
}
if [[ "${1:-}" == "sidebar-organization-layout-test" ]]; then run_sidebar_organization_layout_checks; exit; fi
run_spaces_layout_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/SpacesLayoutChecks.swift -o "$MANUAL/spaces-layout-checks"
    "$MANUAL/spaces-layout-checks"
}
if [[ "${1:-}" == "spaces-layout-test" ]]; then run_spaces_layout_checks; exit; fi
run_space_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/SpaceManagementChecks.swift scripts/OwnedExtensionControllers.swift -o "$MANUAL/space-checks"
    "$MANUAL/space-checks"
}
if [[ "${1:-}" == "space-test" ]]; then run_space_checks; exit; fi
run_window_group_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/BrowserWindowGroupChecks.swift -o "$MANUAL/window-group-checks"
    "$MANUAL/window-group-checks"
}
if [[ "${1:-}" == "window-group-test" ]]; then run_window_group_checks; exit; fi
run_multi_window_native_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/BrowserMultiWindowNativeChecks.swift -o "$MANUAL/multi-window-native-checks"
    "$MANUAL/multi-window-native-checks"
}
if [[ "${1:-}" == "multi-window-native-test" ]]; then run_multi_window_native_checks; exit; fi
run_window_handoff_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/BrowserWindowHandoffChecks.swift scripts/OwnedWebsiteStores.swift -o "$MANUAL/window-handoff-checks"
    "$MANUAL/window-handoff-checks"
}
if [[ "${1:-}" == "window-handoff-test" ]]; then run_window_handoff_checks; exit; fi
run_writer_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/WriterOwnershipChecks.swift -o "$MANUAL/writer-checks"
    "$MANUAL/writer-checks"
}
if [[ "${1:-}" == "writer-test" ]]; then run_writer_checks; exit; fi
run_startup_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/StartupChecks.swift -o "$MANUAL/startup-checks"
    "$MANUAL/startup-checks"
}
if [[ "${1:-}" == "startup-test" ]]; then run_startup_checks; exit; fi
if [[ "${1:-}" == "store-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/StoreChecks.swift -o "$MANUAL/store-checks"
    "$MANUAL/store-checks"
    exit
fi
if [[ "${1:-}" == "boosts-input-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/SiteSearchFixtures.swift scripts/BoostInputChecks.swift -o "$MANUAL/boosts-input-checks"
    "$MANUAL/boosts-input-checks"
    exit
fi
if [[ "${1:-}" == "boosts-website-test" ]]; then run_boosts_website_checks; exit; fi
if [[ "${1:-}" == "boosts-store-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/SiteSearchFixtures.swift scripts/BoostProcessTerminationChecks.swift scripts/WebsiteProcessRecoveryChecks.swift scripts/BoostStoreChecks.swift -o "$MANUAL/boosts-store-checks"
    "$MANUAL/boosts-store-checks"
    exit
fi
if [[ "${1:-}" == "boosts-core-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" scripts/BoostCoreChecks.swift -o "$MANUAL/boosts-core-checks"
    "$MANUAL/boosts-core-checks"
    exit
fi
if [[ "${1:-}" == "link-routing-input-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/SiteSearchFixtures.swift scripts/LinkRoutingInputChecks.swift -o "$MANUAL/link-routing-input-checks"
    "$MANUAL/link-routing-input-checks"
    exit
fi
if [[ "${1:-}" == "link-routing-website-test" ]]; then
    run_link_routing_website_checks
    exit
fi
if [[ "${1:-}" == "link-routing-store-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/SiteSearchFixtures.swift scripts/LinkRoutingStoreChecks.swift -o "$MANUAL/link-routing-store-checks"
    "$MANUAL/link-routing-store-checks"
    exit
fi
if [[ "${1:-}" == "link-routing-core-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" scripts/LinkRoutingCoreChecks.swift -o "$MANUAL/link-routing-core-checks"
    "$MANUAL/link-routing-core-checks"
    exit
fi
if [[ "${1:-}" == "site-search-input-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/SiteSearchFixtures.swift scripts/SiteSearchInputChecks.swift -o "$MANUAL/site-search-input-checks"
    "$MANUAL/site-search-input-checks"
    exit
fi
if [[ "${1:-}" == "site-search-website-test" ]]; then
    run_site_search_checks website
    exit
fi
if [[ "${1:-}" == "site-search-store-test" ]]; then
    run_site_search_checks store
    exit
fi
if [[ "${1:-}" == "site-search-core-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" scripts/SiteSearchCoreChecks.swift -o "$MANUAL/site-search-core-checks"
    "$MANUAL/site-search-core-checks"
    exit
fi
if [[ "${1:-}" == "page-output-lifetime-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/PageOutputFixtures.swift scripts/PageOutputLifetimeChecks.swift -o "$MANUAL/page-output-lifetime-checks"
    "$MANUAL/page-output-lifetime-checks"
    exit
fi
if [[ "${1:-}" == "page-output-website-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/PageOutputWebsiteChecks.swift -o "$MANUAL/page-output-website-checks"
    "$MANUAL/page-output-website-checks"
    exit
fi
run_website_prompt_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/PageOutputFixtures.swift scripts/WebsitePromptChecks.swift -o "$MANUAL/website-prompt-checks"
    "$MANUAL/website-prompt-checks"
}
if [[ "${1:-}" == "website-prompt-test" ]]; then run_website_prompt_checks; exit; fi
if [[ "${1:-}" == "page-output-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/PageOutputFixtures.swift scripts/PageOutputChecks.swift -o "$MANUAL/page-output-checks"
    "$MANUAL/page-output-checks"
    exit
fi
if [[ "${1:-}" == "sidebar-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${SIDEBAR_SOURCES[@]}" scripts/SidebarInteractionChecks.swift -o "$MANUAL/sidebar-checks"
    "$MANUAL/sidebar-checks"
    exit
fi
if [[ "${1:-}" == "sidebar-layout-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/SidebarLayoutChecks.swift -o "$MANUAL/sidebar-layout-checks"
    "$MANUAL/sidebar-layout-checks"
    exit
fi
run_native_fullscreen_checks() {
    xcrun swiftc "${FLAGS[@]}" -parse-as-library Sources/Browser/NativeChromeToolbarLeases.swift Sources/Browser/NativeWindowChrome.swift scripts/NativeChromeFullscreenChecks.swift -o "$MANUAL/native-fullscreen-checks"
    if [[ "${2:-}" != "--compile-only" ]]; then "$MANUAL/native-fullscreen-checks"; fi
}
if [[ "${1:-}" == "native-fullscreen-test" ]]; then run_native_fullscreen_checks "$@"; exit; fi
run_browser_sheet_quit_checks() {
    xcrun swiftc "${FLAGS[@]}" -warnings-as-errors -parse-as-library -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/BrowserSheetQuitChecks.swift -o "$MANUAL/browser-sheet-quit-checks"
    "$MANUAL/browser-sheet-quit-checks"
}
if [[ "${1:-}" == "browser-sheet-quit-test" ]]; then run_browser_sheet_quit_checks; exit; fi
if [[ "${1:-}" == "chrome-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/ChromeChecks.swift -o "$MANUAL/chrome-checks"
    "$MANUAL/chrome-checks"
    exit
fi
# Explicit GUI mode; never enter native windows during the default CI suite.
if [[ "${1:-}" == "quick-focus-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/QuickBrowseFocusChecks.swift -o "$MANUAL/quick-focus-checks"
    "$MANUAL/quick-focus-checks"
    exit
fi
if [[ "${1:-}" == "quick-native-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/QuickBrowseNativeChecks.swift -o "$MANUAL/quick-native-checks"
    "$MANUAL/quick-native-checks"
    exit
fi
if [[ "${1:-}" == "quick-window-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/QuickBrowseWindowChecks.swift -o "$MANUAL/quick-window-checks"
    "$MANUAL/quick-window-checks"
    exit
fi
if [[ "${1:-}" == "quick-lifecycle-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/QuickBrowseLifecycleChecks.swift scripts/OwnedWebsiteStores.swift -o "$MANUAL/quick-lifecycle-checks"
    "$MANUAL/quick-lifecycle-checks"
    exit
fi
if [[ "${1:-}" == "quick-store-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/QuickBrowseStoreChecks.swift scripts/OwnedWebsiteStores.swift -o "$MANUAL/quick-store-checks"
    "$MANUAL/quick-store-checks"
    exit
fi
if [[ "${1:-}" == "quick-core-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" scripts/QuickBrowseCoreChecks.swift -o "$MANUAL/quick-core-checks"
    "$MANUAL/quick-core-checks"
    exit
fi
if [[ "${1:-}" == "website-test" || "${1:-}" == "quick-website-test" ]]; then run_website_checks "${1:-}"; exit; fi
if [[ "${1:-}" == "command-import-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/ProfileCommandImportChecks.swift -o "$MANUAL/profile-command-import-checks"
    "$MANUAL/profile-command-import-checks"
    exit
fi
if [[ "${1:-}" == "favorites-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/ProfileFavoriteChecks.swift -o "$MANUAL/profile-favorite-checks"
    "$MANUAL/profile-favorite-checks"
    exit
fi
if [[ "${1:-}" == "lifecycle-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/ProfileLifecycleChecks.swift -o "$MANUAL/profile-lifecycle-checks"
    "$MANUAL/profile-lifecycle-checks"
    exit
fi
if [[ "${1:-}" == "profile-store-test" ]]; then
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/ProfileStoreChecks.swift -o "$MANUAL/profile-store-checks"
    "$MANUAL/profile-store-checks"
    exit
fi
if [[ "${1:-}" == "test" ]]; then
    run_browser_start_view_checks
    run_live_media_deadline_checks
    run_chromium_downloads_core_checks
    run_chromium_reader_article_checks
    run_device_chooser_core_checks
    run_autofill_prompt_core_checks
    run_cast_dialog_core_checks
    run_extension_options_policy_checks
    run_extension_management_core_checks
    run_developer_tools_geometry_checks
    run_default_browser_core_checks
    run_page_pdf_core_checks
    run_page_capture_payload_checks
    run_extension_sidepanel_core_checks
    run_original_ublock_installation_checks
    run_published_extension_revision_checks
    run_private_extension_activation_checks
    run_private_extensions_scope_checks
    run_page_find_session_checks
    run_native_window_adoption_core_checks
    run_connection_information_core_checks
    run_chromium_extension_installation_core_checks
    run_chromium_preview_configuration_checks
    run_chromium_initial_navigation_checks
    run_chromium_preview_update_checks
    run_extension_profile_consent_checks
    run_update_product_checks
    run_chromium_update_controller_checks
    run_update_publisher_product_checks
    run_page_retirement_checks
    run_presentation_checks
    run_stored_page_checks
    run_browser_stored_page_checks
    run_native_window_request_checks
    run_engine_application_checks
    run_engine_window_checks
    run_engine_profile_checks
    run_page_backend_checks
    run_page_backend_native_checks
    run_metadata_cached_retry_checks
    run_easel_tab_checks
    run_easel_draft_checks
    run_easel_canvas_checks
    run_easel_image_checks
    run_easel_live_store_checks
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -warnings-as-errors -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/EaselLiveCaptureNativeChecks.swift -o "$MANUAL/easel-live-native-checks"
    "$MANUAL/easel-live-native-checks"
    run_easel_export_checks
    run_easel_review_checks
    run_easel_route_checks
    run_easel_core_checks
    run_easel_drawing_core_checks
    run_easel_live_core_checks
    run_easel_drawing_native_checks
    run_bookmark_export_core_checks
    run_sidebar_markdown_checks
    run_bookmark_export_store_checks
    run_reader_load_checks
    run_reader_checks extraction
    run_reader_checks mode
    run_website_threat_core_checks
    python3 scripts/WebsiteThreatResourceChecks.py
    run_website_protection_service_checks
    run_website_protection_ticket_checks
    run_website_protection_navigation_checks
    run_website_protection_surface_checks
    run_extension_core_checks
    run_extension_download_checks
    run_extension_store_checks
    run_extension_ui_checks
    run_extension_runtime_checks
    run_extension_runtime_checks idle
    run_extension_runtime_checks navigation
    run_extension_runtime_checks adapter
    run_extension_runtime_checks multi-window
    run_extension_runtime_checks private
    run_extension_runtime_checks permission
    run_extension_runtime_checks action
    run_extension_runtime_checks command
    run_extension_runtime_checks reopen
    run_extension_runtime_checks surface
    run_extension_runtime_checks erasure
    run_sidebar_organization_checks
    run_sidebar_organization_layout_checks
    run_spaces_layout_checks
    run_space_checks
    run_window_model_checks
    run_window_group_checks
    run_multi_window_native_checks
    run_window_handoff_checks
    run_website_prompt_checks
    run_writer_checks
    run_startup_checks
    run_browser_sheet_quit_checks
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/SiteSearchFixtures.swift scripts/BoostInputChecks.swift -o "$MANUAL/boosts-input-checks"
    "$MANUAL/boosts-input-checks"
    run_boosts_website_checks
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/SiteSearchFixtures.swift scripts/BoostProcessTerminationChecks.swift scripts/WebsiteProcessRecoveryChecks.swift scripts/BoostStoreChecks.swift -o "$MANUAL/boosts-store-checks"
    "$MANUAL/boosts-store-checks"
    xcrun swiftc "${FLAGS[@]}" -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" scripts/BoostCoreChecks.swift -o "$MANUAL/boosts-core-checks"
    "$MANUAL/boosts-core-checks"
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/SiteSearchFixtures.swift scripts/LinkRoutingInputChecks.swift -o "$MANUAL/link-routing-input-checks"
    "$MANUAL/link-routing-input-checks"
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/SiteSearchFixtures.swift scripts/LinkRoutingStoreChecks.swift -o "$MANUAL/link-routing-store-checks"
    "$MANUAL/link-routing-store-checks"
    run_link_routing_website_checks
    xcrun swiftc "${FLAGS[@]}" -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" scripts/LinkRoutingCoreChecks.swift -o "$MANUAL/link-routing-core-checks"
    "$MANUAL/link-routing-core-checks"
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/SiteSearchFixtures.swift scripts/SiteSearchInputChecks.swift -o "$MANUAL/site-search-input-checks"
    "$MANUAL/site-search-input-checks"
    run_site_search_checks store
    run_site_search_checks website
    xcrun swiftc "${FLAGS[@]}" -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" scripts/SiteSearchCoreChecks.swift -o "$MANUAL/site-search-core-checks"
    "$MANUAL/site-search-core-checks"
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/PageOutputFixtures.swift scripts/PageOutputLifetimeChecks.swift -o "$MANUAL/page-output-lifetime-checks"
    "$MANUAL/page-output-lifetime-checks"
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/PageOutputFixtures.swift scripts/PageOutputChecks.swift -o "$MANUAL/page-output-checks"
    "$MANUAL/page-output-checks"
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/PageOutputWebsiteChecks.swift -o "$MANUAL/page-output-website-checks"
    "$MANUAL/page-output-website-checks"
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${SIDEBAR_SOURCES[@]}" scripts/SidebarInteractionChecks.swift -o "$MANUAL/sidebar-checks"
    "$MANUAL/sidebar-checks"
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/SidebarLayoutChecks.swift -o "$MANUAL/sidebar-layout-checks"
    "$MANUAL/sidebar-layout-checks"
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/ChromeChecks.swift -o "$MANUAL/chrome-checks"
    "$MANUAL/chrome-checks"
    xcrun swiftc "${FLAGS[@]}" -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" scripts/CoreChecks.swift -o "$MANUAL/checks"
    "$MANUAL/checks"
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/StoreChecks.swift -o "$MANUAL/store-checks"
    "$MANUAL/store-checks"
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/ProfileStoreChecks.swift -o "$MANUAL/profile-store-checks"
    "$MANUAL/profile-store-checks"
    run_mini_player_checks
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/QuickBrowseStoreChecks.swift scripts/OwnedWebsiteStores.swift -o "$MANUAL/quick-store-checks"
    "$MANUAL/quick-store-checks"
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/QuickBrowseWindowChecks.swift -o "$MANUAL/quick-window-checks"
    "$MANUAL/quick-window-checks"
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/QuickBrowseNativeChecks.swift -o "$MANUAL/quick-native-checks"
    "$MANUAL/quick-native-checks"
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/ProfileCommandImportChecks.swift -o "$MANUAL/profile-command-import-checks"
    "$MANUAL/profile-command-import-checks"
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/ProfileFavoriteChecks.swift -o "$MANUAL/profile-favorite-checks"
    "$MANUAL/profile-favorite-checks"
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" "${STORE_SOURCES[@]}" scripts/ProfileLifecycleChecks.swift -o "$MANUAL/profile-lifecycle-checks"
    "$MANUAL/profile-lifecycle-checks"
    xcrun swiftc "${FLAGS[@]}" -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" scripts/QuickBrowseCoreChecks.swift -o "$MANUAL/quick-core-checks"
    "$MANUAL/quick-core-checks"
    xcrun swiftc "${FLAGS[@]}" -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" scripts/AppearanceChecks.swift -o "$MANUAL/appearance-checks"
    "$MANUAL/appearance-checks"
    xcrun swiftc "${FLAGS[@]}" -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" scripts/ProfileChecks.swift -o "$MANUAL/profile-checks"
    "$MANUAL/profile-checks"
    xcrun swiftc "${FLAGS[@]}" -parse-as-library -I "$MANUAL" -L "$MANUAL" -lBrowserCore -Xlinker -rpath -Xlinker "$MANUAL" Sources/Browser/UpdateController.swift scripts/UpdateChecks.swift -o "$MANUAL/update-checks"
    "$MANUAL/update-checks"
    run_website_checks
    exit
fi
xcrun swiftc "${FLAGS[@]}" -O -parse-as-library -whole-module-optimization -emit-object -module-name BrowserCore Sources/BrowserCore/*.swift -o "$MANUAL/BrowserCore.o"
xcrun swiftc "${FLAGS[@]}" -O -I "$MANUAL" Sources/Browser/*.swift "$MANUAL/BrowserCore.o" -o "$OUT/Contents/MacOS/Alcove"
mkdir -p "$OUT/Contents/Resources" .build/resources
if [[ ! -f .build/resources/Alcove.icns || scripts/Icon.swift -nt .build/resources/Alcove.icns ]]; then
    xcrun swiftc -sdk "$SDK" -module-cache-path "$PWD/.build/cache" -target "$(uname -m)-apple-macosx14.0" scripts/Icon.swift -o .build/resources/make-icon
    .build/resources/make-icon .build/resources/Alcove.iconset
fi
cp .build/resources/Alcove.icns "$OUT/Contents/Resources/Alcove.icns"
cp LICENSE "$OUT/Contents/Resources/LICENSE.txt"
mkdir -p "$OUT/Contents/Resources/ReaderAssets"
cp Sources/Browser/ReaderAssets/* "$OUT/Contents/Resources/ReaderAssets/"
mkdir -p "$OUT/Contents/Resources/WebsiteProtection"
for resource in domains.txt source.json LICENSE.PhishDestroy.txt; do
    cp "Resources/WebsiteProtection/$resource" "$OUT/Contents/Resources/WebsiteProtection/$resource"
done
cp scripts/Info.plist "$OUT/Contents/Info.plist"
if [[ -n "${BROWSER_BUNDLE_ID:-}" ]]; then
    /usr/libexec/PlistBuddy -c "Set CFBundleIdentifier $BROWSER_BUNDLE_ID" "$OUT/Contents/Info.plist"
fi
if [[ -n "${BROWSER_DISPLAY_NAME:-}" ]]; then
    /usr/libexec/PlistBuddy -c "Set CFBundleName $BROWSER_DISPLAY_NAME" "$OUT/Contents/Info.plist"
    /usr/libexec/PlistBuddy -c "Set CFBundleDisplayName $BROWSER_DISPLAY_NAME" "$OUT/Contents/Info.plist"
fi
codesign --force --sign - --options runtime --entitlements scripts/Entitlements.plist "$OUT"
printf 'Built %s/%s (%s, ad hoc signed, not notarized)\n' "$PWD" "$OUT" "$ARCH"
