# Pinned native extension-list service ABI

`ac_engine.h` is an unmodified header from Ardia4a1798f6c0b6fed46834c88ca51e9c8c278074c2, path `engine/chromium/src/chrome/browser/ardia/public/ac_engine.h`, Git blob5272c5b2a7b58b2335975ad459ac7d35cb9d7806, SHA256ffd195dce6886f629005ad4c5e23019581b861396de11023e0d2a075d0989b4c. Its copyright/Apache-2.0 notice is preserved; LICENSE contains that license text.

Alcove's `extension_catalog.h` fixes lookup to the actual exported `ac_extensions_list` symbol and imports the upstream `ac_engine_call_t` signature. The service contract is in the same pin's `ac_extensions.cc` (blobeb348c10d06b2be7fcdef33bff040dc63d3215ce) and `ac_engine.cc` (blob15d31f7f5668405070e5f9fae3df42000b973576). It accepts a loaded profile path and `{}` and returns the installed-extension registry through its typed callback.

The exact prebuilt image exports individual services and has no `ac_engine_call` dispatcher export despite that newer declaration being present in the source header. The verifier records the actual export set. No generic dispatcher, service selector, event-sink replacement, install mutation or arbitrary command interface is implemented here. Native engine runtime/distribution qualification remains separate.
