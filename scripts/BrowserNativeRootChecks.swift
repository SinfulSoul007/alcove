import AppKit
import SwiftUI
import CryptoKit
import BrowserCore

@MainActor private final class NativeRootWindowDelegate: NSObject, NSWindowDelegate {}

@MainActor func runBrowserNativeRootChecks(root:URL,key:SymmetricKey,check:(Bool,String) -> Void) async throws {
    let native = BrowserStore(isPrivate:true,pageEngine:.chromium,dataRoot:root.appendingPathComponent("native-private"),keyProvider:{_ in key})
    let webkit = BrowserStore(isPrivate:true,pageEngine:.webKit,dataRoot:root.appendingPathComponent("webkit-private"),keyProvider:{_ in key})
    let normal = BrowserStore(pageEngine:.chromium,dataRoot:root.appendingPathComponent("native-normal"),keyProvider:{_ in key})
    defer { native.shutdown(); webkit.shutdown(); normal.shutdown() }
    check(native.pageEngine == .chromium && native.privateDataStore == nil && native.privateUserContentController == nil,
          "Native private construction allocates neither WebKit storage nor a WebKit controller")
    check(webkit.pageEngine == .webKit && webkit.privateDataStore != nil && webkit.privateUserContentController != nil,
          "The existing WebKit private constructor preserves its actual private storage")
    check(normal.pageEngine == .chromium && normal.vault != nil && normal.savingEnabled && normal.archiveTimer == nil,
          "Native metadata restoration does not start a WebKit archive scheduler")
    check(normal.ensureExtensionHost() == nil && normal.extensionHosting == nil && normal.namedDataStores.isEmpty,
          "Native metadata cannot lazily create a WebKit extension host or named website store")
    do { try await normal.prepareExtensions(profileID:BrowserProfile.defaultID); check(false,"Native stores refuse the WebKit extension service explicitly") }
    catch { if case ProfileError.wrongEngine = error { check(true,"Native stores refuse the WebKit extension service explicitly") } else { check(false,"Native stores refuse the WebKit extension service explicitly") } }
    let named = try normal.createProfile(name:"Native root account")
    var erasures = 0
    do { try await normal.deleteProfile(named,removeStore:{_ in erasures += 1}); check(false,"Native profile deletion cannot run WebKit erasure") }
    catch { if case ProfileError.wrongEngine = error { check(true,"Native profile deletion cannot run WebKit erasure") } else { check(false,"Native profile deletion cannot run WebKit erasure") } }
    do { try await normal.clearProfileData(named,removeData:{_ in erasures += 1}); check(false,"Native profile clearing cannot run WebKit erasure") }
    catch { if case ProfileError.wrongEngine = error { check(true,"Native profile clearing cannot run WebKit erasure") } else { check(false,"Native profile clearing cannot run WebKit erasure") } }
    check(erasures == 0 && normal.profiles.contains(where:{$0.id == named && !$0.isPendingDeletion && !$0.isPendingClear}),
          "Wrong-engine data requests leave native metadata and erasure callbacks unchanged")
    let group = try BrowserWindowGroup(root:normal), first = try group.openPrimary(copying:nil), second = try group.openPrimary(copying:first)
    defer { group.closePrimary(second); group.closePrimary(first); second.shutdown() }
    check(first.pageEngine == .chromium && second.pageEngine == .chromium && second.metadataWriter === normal,
          "Native grouped windows inherit their writer's immutable engine role")
    check(second.privateDataStore == nil && second.namedDataStores.isEmpty && second.ensureExtensionHost() == nil,
          "A grouped native store cannot start a second WebKit runtime")
    let tab = native.selectedID!, source = SourceFixture(tabID:tab,profileID:BrowserProfile.defaultID,isPrivate:true)
    let wrong = SourceFixture(tabID:webkit.selectedID!,profileID:BrowserProfile.defaultID,isPrivate:true)
    do { try webkit.attachPageSource(wrong,ownerID:wrong.ownerID); check(false,"A WebKit store cannot attach a Chromium page source") }
    catch { check(wrong.callbacks.isEmpty && webkit.pageSource == nil,"A WebKit store cannot attach a Chromium page source") }
    check(native.primaryPageView(for:tab) == nil && native.views.isEmpty,"An unattached native store cannot create a primary WebKit fallback")
    let updates = UpdateController(installedTag:"v0.0.0-preview.1",trustedSigningKey:nil,transport:{_ in throw CancellationError()})
    let window = NSWindow(contentRect:NSRect(x:0,y:0,width:1000,height:720),styleMask:[.titled,.closable,.resizable],backing:.buffered,defer:false)
    window.isReleasedWhenClosed = false
    let delegate = NativeRootWindowDelegate(); window.delegate = delegate
    let content = NSView(frame:NSRect(x:0,y:0,width:1000,height:720)), container = NSView(frame:NSRect(x:0,y:0,width:1000,height:720)), sibling = NSView()
    window.contentView = content; content.addSubview(container); container.addSubview(sibling)
    defer { window.contentView = nil; window.close() }
    let owner = BrowserWindowOwner(store:normal)
    do { try native.associateExtensions(with:owner,profileID:BrowserProfile.defaultID); check(false,"A native private client cannot associate a WebKit extension controller") }
    catch { if case ProfileError.wrongEngine = error { check(true,"A native private client cannot associate a WebKit extension controller") } else { check(false,"A native private client cannot associate a WebKit extension controller") } }
    do { _ = try PrivateExtensionReopenSource(client:native,window:window); check(false,"Native private snapshots cannot enter the WebKit reopen transaction") }
    catch { if case ProfileError.wrongEngine = error { check(true,"Native private snapshots cannot enter the WebKit reopen transaction") } else { check(false,"Native private snapshots cannot enter the WebKit reopen transaction") } }
    check(owner.leaseCount == 0 && native.privateExtensionReopenJob == nil && native.extensionHosting == nil,
          "Rejected cross-engine private operations retain no lease, controller or reopen job")
    native.awaitingInitialMetadata = true
    let mounted = try BrowserNativeWindowHost(window:window,container:container,ownerID:source.ownerID,store:native,updates:updates)
    check(mounted.isMounted && mounted.hostingView?.superview?.superview === container,
          "The complete native root can mount its metadata startup UI before a source attaches")
    check(window.delegate === delegate && window.contentView === content && sibling.superview === container,
          "Root mounting preserves the engine delegate, content view and unrelated children")
    native.awaitingInitialMetadata = false
    let otherSource = SourceFixture(tabID:tab,profileID:BrowserProfile.defaultID,isPrivate:true)
    do { try native.attachPageSource(otherSource,ownerID:otherSource.ownerID); check(false,"A mounted native root rejects another native source owner") }
    catch { check(otherSource.callbacks.isEmpty && native.pageSource == nil,"A mounted native root rejects another native source owner") }
    try native.attachPageSource(source,ownerID:source.ownerID)
    check(mounted.isMounted && native.pageSourceOwnerID == source.ownerID,"The matching source can attach after startup without replacing the root")
    container.setFrameSize(NSSize(width:880,height:610)); mounted.layout()
    check(mounted.hostingView?.superview?.frame == container.bounds && mounted.hostingView?.frame == mounted.hostingView?.superview?.bounds,
          "The native root and hosting view follow the engine container's viewport")
    do { _ = try BrowserNativeWindowHost(window:window,container:container,ownerID:source.ownerID,store:native,updates:updates); check(false,"A competing root cannot replace a live native mount") }
    catch { check(mounted.isMounted,"A competing root cannot replace a live native mount") }
    let otherContainer = NSView(frame:container.frame); content.addSubview(otherContainer)
    do { _ = try BrowserNativeWindowHost(window:window,container:otherContainer,ownerID:source.ownerID,store:native,updates:updates); check(false,"The same store cannot mount in two native roots") }
    catch { check(mounted.isMounted,"The same store cannot mount in two native roots") }
    do { _ = try BrowserNativeWindowHost(window:window,container:otherContainer,ownerID:wrong.ownerID,store:webkit,updates:updates); check(false,"Native root construction refuses a WebKit store") }
    catch { check(webkit.pageSource == nil,"Native root construction refuses a WebKit store") }
    mounted.unmount()
    let replacement = try BrowserNativeWindowHost(window:window,container:container,ownerID:source.ownerID,store:native,updates:updates)
    mounted.unmount()
    check(replacement.isMounted && sibling.superview === container,"A stale root teardown cannot detach a replacement or foreign child")
    check(native.pageSource === source && !native.isShuttingDown,"Unmounting UI does not close its shared store or native source")
    window.close()
    check(!replacement.isMounted && native.pageSource === source,"Confirmed native window close removes only its UI root")
    let shutdownWindow = NSWindow(contentRect:NSRect(x:0,y:0,width:900,height:640),styleMask:[],backing:.buffered,defer:false)
    shutdownWindow.isReleasedWhenClosed = false
    let shutdownContainer = NSView(frame:NSRect(x:0,y:0,width:900,height:640)); shutdownWindow.contentView = shutdownContainer
    defer { shutdownWindow.contentView = nil; shutdownWindow.close() }
    let shutting = BrowserStore(isPrivate:true,pageEngine:.chromium,dataRoot:root.appendingPathComponent("shutting"),keyProvider:{_ in key})
    let teardown = try BrowserNativeWindowHost(window:shutdownWindow,container:shutdownContainer,ownerID:UUID(),store:shutting,updates:updates)
    shutting.shutdown(); teardown.layout()
    check(!teardown.isMounted && shutdownWindow.contentView === shutdownContainer,"Store shutdown revokes its root without replacing engine content")
}
