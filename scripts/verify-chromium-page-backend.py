"""Compile/link actual Chromium adapters and the complete consumer; never launch either."""
import argparse
import hashlib
import json
from pathlib import Path
import shutil
import subprocess

HEADER_SHA256 = '230284b6c56fea1c6e687ef591e8e71375291ac6948f583be836b7a8a0bd282d'
FRAMEWORK_SHA256 = '654c69079880c5352f802fb1f854f679eaccf4a027d39366dd8bb730e5d3e4fb'
ENGINE_SOURCE = '4a1798f6c0b6fed46834c88ca51e9c8c278074c2'
SERVICE_HEADER_SHA256 = 'ffd195dce6886f629005ad4c5e23019581b861396de11023e0d2a075d0989b4c'


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def freeze_compiler_inputs(paths, include):
    imported_header = include/'ArdiaCore.h'
    imported_module = include/'module.modulemap'
    # Keep logical compiler paths so an alias-target change is detected too.
    inputs = {str(path.absolute()): sha(path) for path in [*paths, imported_header, imported_module]}
    assert inputs[str(imported_header.absolute())] == HEADER_SHA256, 'Imported header differs from authenticated source copy'
    return inputs


def compiler_inputs_unchanged(inputs):
    return all(Path(path).is_file() and sha(Path(path)) == digest for path, digest in inputs.items())


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--header', type=Path, required=True)
    parser.add_argument('--framework-parent', type=Path, required=True)
    parser.add_argument('--sdk', default='/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk')
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[1]
    header = args.header.resolve(strict=True)
    framework_parent = args.framework_parent.resolve(strict=True)
    image = framework_parent/'Chromium Framework.framework/Versions/Current/Chromium Framework'
    assert sha(header) == HEADER_SHA256, 'Header differs from authenticated pinned engine API'
    assert sha(image) == FRAMEWORK_SHA256, 'Framework differs from authenticated pinned engine'
    assert Path(args.sdk).is_dir()
    service_include = root/'vendor/ardia-engine-services'
    service_inputs = [service_include/name for name in ['ac_engine.h', 'extension_catalog.h', 'downloads.h', 'module.modulemap']]
    assert sha(service_inputs[0]) == SERVICE_HEADER_SHA256, 'Public C ABI header differs from authenticated pin'
    exports = set(subprocess.check_output(['nm', '-gjU', str(image)], text=True).splitlines())
    assert '_ac_extensions_list' in exports, 'Pinned native catalog service is absent'
    mutation_exports = ['ac_extensions_set_enabled', 'ac_extensions_configure', 'ac_extensions_reload', 'ac_extensions_uninstall']
    assert all('_'+name in exports for name in mutation_exports), 'Pinned native management services are absent'
    dispatcher_exported = '_ac_engine_call' in exports
    out = root/'.build/chromium-page-backend'
    include = out/'include'; include.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(header, include/'ArdiaCore.h')
    (include/'module.modulemap').write_text('module ArdiaCore [system] { header "ArdiaCore.h" export * }\n')
    cache = root/'.build/cache'; cache.mkdir(exist_ok=True)
    core = sorted((root/'Sources/BrowserCore').glob('*.swift'))
    # The standalone adapter shares declarations with the production consumer.
    adapter = [root/'Sources/Browser'/name for name in [
        'BrowserPageBackend.swift', 'ChromiumPageBackend.swift', 'ChromiumProfiles.swift',
        'ChromiumWindows.swift', 'ChromiumApplicationRuntime.swift', 'ChromiumStoredPages.swift',
        'BrowserLocalFileURLPolicy.swift', 'BrowserNativeDeveloperToolsPresentation.swift', 'BrowserPageCapturePayload.swift',
        'ChromiumDerivedEngineIdentity.swift', 'ChromiumProfileControl.swift',
        'PagePDF.swift', 'ReaderArticle.swift', 'ReaderResources.swift',
    ]]
    consumer = sorted((root/'Sources/Browser').glob('*.swift'))
    profile_binding_probe = root/'scripts/ChromiumProfileBindingCompileChecks.swift'
    inputs = freeze_compiler_inputs([header, image, *service_inputs, *core, *consumer, profile_binding_probe, Path(__file__).resolve()], include)
    assert inputs[str(header.absolute())] == HEADER_SHA256
    assert inputs[str(image.absolute())] == FRAMEWORK_SHA256
    assert inputs[str(service_inputs[0].absolute())] == SERVICE_HEADER_SHA256
    flags = ['-sdk', args.sdk, '-module-cache-path', str(cache), '-target', 'arm64-apple-macosx14.0', '-I', str(service_include)]
    commands = [
        ['xcrun', 'swiftc', *flags, '-emit-module', '-emit-library', '-module-name', 'BrowserCore',
         *map(str, core), '-o', str(out/'libBrowserCore.dylib'), '-emit-module-path', str(out/'BrowserCore.swiftmodule')],
        ['xcrun', 'swiftc', *flags, '-parse-as-library', '-warnings-as-errors', '-emit-library',
         '-module-name', 'AlcoveChromiumPage', '-I', str(out), '-I', str(include), '-L', str(out), '-lBrowserCore',
         '-F', str(framework_parent), '-framework', 'Chromium Framework',
         '-Xlinker', '-rpath', '-Xlinker', str(out), *map(str, adapter), '-o', str(out/'libAlcoveChromiumPage.dylib')],
        ['xcrun', 'swiftc', *flags, '-O', '-I', str(out), '-I', str(include), '-L', str(out), '-lBrowserCore',
         '-F', str(framework_parent), '-framework', 'Chromium Framework',
         '-Xlinker', '-rpath', '-Xlinker', str(out), *map(str, consumer), str(profile_binding_probe), '-o', str(out/'AlcoveCompileOnly')],
    ]
    for index, command in enumerate(commands):
        log_path = out/f'compile-{index}.log'
        with log_path.open('w') as log:
            result = subprocess.run(command, cwd=root, stdout=log, stderr=subprocess.STDOUT)
        if result.returncode:
            raise RuntimeError(f'Compiler exit {result.returncode}; see {log_path}')
    library = out/'libAlcoveChromiumPage.dylib'
    symbols = subprocess.check_output(['nm', '-a', str(library)], text=True)
    assert all(name in symbols for name in ['ChromiumPageBackend', 'ChromiumProfileProvider', 'ChromiumWindowRuntime', 'ChromiumWindowSurface', 'ChromiumApplicationRuntime', 'createWindowForNativeBrowser', 'ChromiumStoredPages', 'isPresentable']), 'Conditional engine adapters were not compiled'
    dependencies = subprocess.check_output(['otool', '-L', str(library)], text=True)
    assert '/Chromium Framework.framework/' in dependencies, 'No actual Chromium linkage'
    consumer_dependencies = subprocess.check_output(['otool', '-L', str(out/'AlcoveCompileOnly')], text=True)
    assert '/Chromium Framework.framework/' in consumer_dependencies, 'Complete consumer lost actual Chromium linkage'
    consumer_symbols = subprocess.check_output(['nm', '-a', str(out/'AlcoveCompileOnly')], text=True)
    assert all(name in consumer_symbols for name in ['BrowserApplicationUI', 'ChromiumApplicationUIEvents', 'engineRunReturned']), 'Complete consumer lost native application UI composition'
    assert all(name in consumer_symbols for name in ['ChromiumProfileBindingsRuntime', 'BrowserProfileBindings', 'checkChromiumProfileBindingComposition']), 'Complete consumer lost actual profile binding composition'
    assert all(name in consumer_symbols for name in ['checkChromiumTabAdoptionComposition', 'transferPage', 'recoverMove']), 'Complete consumer lost actual tab adoption composition'
    assert all(name in consumer_symbols for name in ['ChromiumPermissionRequests', 'checkChromiumPermissionComposition', 'permissionLocator', 'checkChromiumPermissionCacheFence', 'permissionTicketIsCurrent']), 'Complete consumer lost actual permission composition'
    assert all(name in consumer_symbols for name in ['ChromiumExtensionConsent', 'checkChromiumExtensionConsentComposition', 'extensionConsentLocator', 'EngineExtensionConsentProfileScope']), 'Complete consumer lost actual extension consent composition'
    assert all(name in consumer_symbols for name in ['ChromiumExtensionCatalog', 'EngineServiceReplyTokens', 'checkChromiumExtensionCatalogComposition', 'extensionCatalogLocator', 'loadExtensionCatalog']), 'Complete consumer lost actual native catalog composition'
    assert all(name in consumer_symbols for name in ['ChromiumExtensionControls', 'ChromiumExtensionControlSource', 'BrowserNativeExtensionControlling', 'checkChromiumExtensionControlsComposition', 'BrowserNativeExtensionRequests', 'BrowserNativeExtensionAuthority', 'cachedExtensionPage', 'receiveExtensionPopup', 'extensionControlSource']), 'Complete consumer lost native extension controls composition'
    assert all(name in consumer_symbols for name in ['ChromiumExtensionPopup', 'BrowserExtensionPopup', 'BrowserNativeExtensionMenu', 'EngineExtensionPopupDeadline']), 'Complete consumer lost real popup ownership and menu/deadline composition'
    assert all(name in consumer_symbols for name in ['receiveExtensionShortcut','registerShortcut','extensionShortcutAnchor','ExtensionShortcutAnchor','cachedPermissionLease']), 'Complete consumer lost actual native shortcut/window-anchor composition'
    assert b'engine:extensionActionShortcut:tab:' in (out/'AlcoveCompileOnly').read_bytes(), 'Actual native shortcut delegate selector was not linked'
    assert all(name in consumer_symbols for name in ['ChromiumExtensionManagement', 'ChromiumExtensionManagers', 'BrowserNativeExtensionManagerWindow', 'BrowserNativeExtensionManagerAction', 'extensionManagerAction', 'EngineExtensionManagementLifetime']), 'Complete consumer lost actual profile manager and revocation composition'
    assert all(selector in (out/'AlcoveCompileOnly').read_bytes() for selector in [b'actionStatesForExtensions:', b'executeExtensionAction:', b'openExtensionView:profile:kind:', b'preferredSize', b'closeNow']), 'Actual SDK action and hosted-popup selectors were not linked'
    assert b'ac_extensions_list\0' in (out/'AlcoveCompileOnly').read_bytes(), 'Complete consumer lost fixed service export'
    assert all((name+'\0').encode() in (out/'AlcoveCompileOnly').read_bytes() for name in mutation_exports), 'Complete consumer lost fixed manager services'
    undefined = set(subprocess.check_output(['nm', '-uj', str(out/'AlcoveCompileOnly')], text=True).splitlines())
    assert '_ac_engine_call' not in undefined, 'Consumer references the absent generic dispatcher'
    assert b'resolveExtensionInstallPrompt:accepted:' in (out/'AlcoveCompileOnly').read_bytes(), 'Actual SDK extension consent resolver was not linked'
    assert b'resolvePermission:result:remember:' in (out/'AlcoveCompileOnly').read_bytes(), 'Actual SDK permission resolver was not linked'
    assert all(selector in library.read_bytes() for selector in [b'canAdoptTab:', b'adoptTab:']), 'Actual SDK adoption selectors were not linked'
    assert compiler_inputs_unchanged(inputs)
    assert sha(include/'ArdiaCore.h') == HEADER_SHA256
    receipt = dict(engineSource=ENGINE_SOURCE, headerSHA256=HEADER_SHA256,
        frameworkSHA256=FRAMEWORK_SHA256, serviceHeaderSHA256=SERVICE_HEADER_SHA256, nativeCatalogExportPresent=True, nativeManagementExportsPresent=True, nativeManagementSymbolsPresent=True, nativeManagementLifetimePresent=True, genericServiceDispatcherExported=dispatcher_exported, nativeCatalogCompositionPresent=True, nativeExtensionControlsSymbolsPresent=True, nativeExtensionRequestCoordinatorPresent=True, nativeExtensionShortcutSymbolsPresent=True, nativeExtensionMountSnapshotPresent=True, actualExtensionActionSelectorsPresent=True, nativeExtensionPopupSymbolsPresent=True, commands=commands, compilerExits=[0, 0, 0], inputsSHA256=inputs,
        inputsUnchanged=True, generatedIncludesSHA256={name: inputs[str((include/name).absolute())] for name in ['ArdiaCore.h', 'module.modulemap']}, importedHeaderMatchesPin=True, adapterSymbolPresent=True, profileProviderSymbolPresent=True, windowRuntimeSymbolPresent=True,
        windowSurfaceSymbolPresent=True, startupRuntimeSymbolPresent=True, nativeWindowRequestSymbolPresent=True, storedPagesSymbolPresent=True, presentationSymbolPresent=True, actualFrameworkLinked=True,
        librarySHA256=sha(library), dependencies=dependencies, completeConsumerCompiledAndLinked=True,
        consumerSourcesCount=len(consumer), consumerSHA256=sha(out/'AlcoveCompileOnly'), applicationUISymbolsPresent=True, profileBindingSymbolsPresent=True, tabAdoptionSymbolsPresent=True, actualAdoptionSelectorsPresent=True, permissionCompositionSymbolsPresent=True, actualPermissionSelectorPresent=True, extensionConsentSymbolsPresent=True, actualExtensionConsentSelectorPresent=True,
        consumerDependencies=consumer_dependencies, shippingArtifact=False, nativeEngineExecuted=False,
        browserExecuted=False, signaturesChanged=False, runtimeProtectionChanged=False)
    (out/'receipt.json').write_text(json.dumps(receipt, indent=2)+'\n')
    print(json.dumps({key: receipt[key] for key in ['engineSource', 'compilerExits', 'inputsUnchanged',
        'adapterSymbolPresent', 'profileProviderSymbolPresent', 'windowRuntimeSymbolPresent', 'windowSurfaceSymbolPresent',
        'startupRuntimeSymbolPresent', 'nativeWindowRequestSymbolPresent', 'actualFrameworkLinked', 'completeConsumerCompiledAndLinked', 'consumerSourcesCount', 'nativeEngineExecuted']}, indent=2))


if __name__ == '__main__':
    main()
