#if canImport(ArdiaCore)
import AppKit
import ArdiaCore
import ArdiaEngineServices
import BrowserCore

/// Actual public service ABI and complete consumer route. Compile only.
@MainActor func checkChromiumDownloadsComposition(runtime:ChromiumApplicationRuntime,window:ChromiumWindowRuntime,
                                                  store:BrowserStore,entry:EngineDownloadEntry) {
    let _:ac_engine_call_t?=alcove_downloads_list_function()
    let _:ac_engine_call_t?=alcove_downloads_command_function()
    let downloads=ChromiumDownloads(runtime:runtime,session:window.session,store:store)
    store.chromiumDownloads=downloads
    let token=downloads.show(profileID:store.activeProfileID)
    downloads.tick(token);downloads.perform(.cancel,item:entry,profileID:store.activeProfileID)
    downloads.perform(.pause,item:entry,profileID:store.activeProfileID)
    downloads.perform(.resume,item:entry,profileID:store.activeProfileID)
    downloads.reveal(entry,profileID:store.activeProfileID)
    downloads.open(entry,profileID:store.activeProfileID)
    downloads.perform(.keep,item:entry,profileID:store.activeProfileID)
    _ = ChromiumDownloadsPanel(downloads:downloads,profileID:store.activeProfileID)
    downloads.hide(token);downloads.stop()
}
#endif
