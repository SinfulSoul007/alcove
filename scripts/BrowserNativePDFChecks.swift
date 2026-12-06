import AppKit
import BrowserCore
import CryptoKit
import PDFKit

/// Records only bounded stage names. The watchdog can report the last completed
/// boundary even when AppKit blocks the main actor before an async wait resumes.
private final class PDFStageTrace: @unchecked Sendable {
    private let lock = NSLock()
    private var sequence = 0
    private var last = "not-started"
    func mark(_ name: String) {
        lock.lock(); sequence += 1; let index = sequence; last = String(name.prefix(240)); let value = last; lock.unlock()
        print("PDF_STAGE", index, value); fflush(stdout)
    }
    var snapshot: String {
        lock.lock(); defer { lock.unlock() }
        return "\(sequence) \(last)"
    }
}

/// The real menu, stored-page wrapper, controller and Save panel run here.
/// Vendor PDF callbacks and the accepted-file writer are controlled. Actual
/// panels cover display/cancel/revocation; acceptance uses the controller's
/// existing controlled chooser boundary, never a fabricated native user click.
@MainActor private final class PDFBoundaryPage: BrowserPageBackend {
    let engine = BrowserPageEngine.chromium
    let view = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
    let context: PageContext
    var document = UUID()
    var requests: [(UUID, PageContext)] = []
    var pending: (@MainActor (Result<PagePDFDocument, PagePDFFailure>) -> Void)?
    var beforeExport: (() -> Void)?
    var onDocumentRead: (() -> Void)?
    init(_ context: PageContext) { self.context = context }
    var nativeView: NSView? { view }
    var navigationSnapshot: PageNavigationSnapshot? {
        PageNavigationSnapshot(context: context, state: PageNavigationState(canGoBack: false, canGoForward: false, isLoading: false))
    }
    func performNavigation(_ operation: PageNavigationOperation, expectedContext: PageContext) -> Bool { false }
    var outputDocumentID: UUID? { let action = onDocumentRead; onDocumentRead = nil; action?(); return document }
    func exportPDF(expectedDocument: UUID, expectedContext: PageContext, validating: @escaping @MainActor () -> Bool,
        completion: @escaping @MainActor (Result<PagePDFDocument, PagePDFFailure>) -> Void) -> Bool {
        let action = beforeExport; beforeExport = nil; action?()
        guard expectedDocument == document, expectedContext == context, validating() else { return false }
        requests.append((expectedDocument, expectedContext)); pending = completion; return true
    }
}

@MainActor private final class PDFBoundarySource: BrowserPageSource {
    let engine = BrowserPageEngine.chromium
    let ownerID = UUID(), identity = NSObject()
    let isPrivate: Bool
    let page: PDFBoundaryPage
    var binding: StoredPageBinding
    var generation: UInt64 = 1, presentationVersion: UInt64 = 0
    var current = true
    weak var nativeWindow: NSWindow?
    weak var initialParent: NSView?
    private var observers: [UUID: @MainActor (StoredPageBinding, BrowserPageFields) -> Void] = [:]
    init(tabID: UUID, isPrivate: Bool) {
        self.isPrivate = isPrivate
        let context = PageContext(ownerID: ownerID, profileID: BrowserProfile.defaultID,
            pageID: ObjectIdentifier(identity), isPrivate: isPrivate)
        binding = StoredPageBinding(tabID: tabID, context: context); page = PDFBoundaryPage(context)
    }
    func hasOwner(_ ownerID: UUID) -> Bool { current && self.ownerID == ownerID }
    func pageLocation(tabID: UUID, profileID: UUID) -> BrowserPageLocation {
        current && tabID == binding.tabID && profileID == binding.context.profileID ? .prepared(binding) : .unavailable
    }
    func documentGeneration(for binding: StoredPageBinding) -> UInt64? { isCurrent(binding) ? generation : nil }
    func resolve(tabID: UUID, profileID: UUID, ownerID: UUID) -> BrowserBoundPage? {
        guard hasOwner(ownerID), tabID == binding.tabID, profileID == binding.context.profileID else { return nil }
        return BrowserBoundPage(binding: binding, backend: page,
            metadata: BrowserPageMetadata(title: "PDF / fixture", committedURL: nil, favicon: nil, progress: 0))
    }
    func presentation(tabID: UUID, profileID: UUID, ownerID: UUID) -> BrowserBoundPagePresentation? {
        guard hasOwner(ownerID), tabID == binding.tabID, profileID == binding.context.profileID else { return nil }
        return BrowserBoundPagePresentation(binding: binding, view: page.view, window: nativeWindow, initialParent: initialParent)
    }
    func isCurrent(_ binding: StoredPageBinding) -> Bool { current && self.binding == binding }
    func observe(_ callback: @escaping @MainActor (StoredPageBinding, BrowserPageFields) -> Void) -> UUID {
        let token = UUID(); observers[token] = callback; return token
    }
    func removeObserver(_ token: UUID) { observers.removeValue(forKey: token) }
    func refresh() {}
    func changed() { for callback in Array(observers.values) { callback(binding, .state) } }
    func replaceDocument() { generation += 1; page.document = UUID(); changed() }
}

@main struct BrowserNativePDFChecks {
    @MainActor static func main() {
        guard CaptureRuntime.qualified() else { fputs("Refusing native PDF checks outside qualified disposable runner\n", stderr); exit(78) }
        setbuf(stdout, nil)
        let trace = PDFStageTrace()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 90) {
            fputs("FAIL: Native PDF fixture timeout; last stage: \(trace.snapshot)\n", stderr); fflush(stderr); _exit(124)
        }
        NSApplication.shared.setActivationPolicy(.regular)
        Task { @MainActor in
            do { exit(try await run(trace: trace)) } catch { print("FAIL: Native PDF fixture precondition", error, "last stage:", trace.snapshot); exit(2) }
        }
        NSApp.run()
    }
    @MainActor private static func run(trace: PDFStageTrace) async throws -> Int32 {
        trace.mark("run.begin pid=\(ProcessInfo.processInfo.processIdentifier)")
        var count = 0, failures = 0
        func check(_ value: Bool, _ label: String) { count += 1; if !value { failures += 1 }; print("\(value ? "PASS" : "FAIL"): \(label)") }
        func settle(_ condition: () -> Bool, line: Int = #line) async throws -> Bool {
            trace.mark("settle.begin line=\(line)")
            for _ in 0..<400 {
                if condition() { trace.mark("settle.ready line=\(line)"); return true }
                try await Task.sleep(for: .milliseconds(10))
            }
            let ready = condition(); trace.mark("settle.expired line=\(line) ready=\(ready)"); return ready
        }
        func focus(_ window: NSWindow) async throws {
            window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
            guard try await settle({ NSApp.isActive && NSApp.keyWindow === window }) else { throw CocoaError(.userCancelled) }
        }
        func outputItem(_ menu: NSMenu?) -> NSMenuItem? {
            for item in menu?.items ?? [] {
                if item.action == #selector(AppDelegate.exportPDF) { return item }
                if let found = outputItem(item.submenu) { return found }
            }
            return nil
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("alcove-native-pdf-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var writes: [(Data, URL)] = [], writeReplies: [(Result<Void, Error>) -> Void] = []
        let output = PageOutputCoordinator(environment: PageOutputEnvironment(capture: { _, _, reply in reply(.failure(CocoaError(.featureUnsupported))) },
            choose: { _, _, _, _ in {} }, print: { _, _, _ in {} },
            write: { data, url, reply in
                trace.mark("accepted-writer.enter"); writes.append((data, url)); writeReplies.append(reply); trace.mark("accepted-writer.return")
            },
            reportError: { _, _ in }, reportOrphanedError: { _ in }))
        let key = SymmetricKey(size: .bits256), provider = PrimaryFixtureProvider()
        let app = AppDelegate(pageOutput: output, primaryWindows: provider, makeStore: { isPrivate, engine in
            let store = BrowserStore(isPrivate: isPrivate, pageEngine: engine,
                dataRoot: root.appendingPathComponent(isPrivate ? "private" : "normal"), keyProvider: { _ in key })
            store.preferences.onboardingCompleted = true; store.onboardingVisible = false
            store.preferences.automaticUpdateChecks = false; store.preferences.quickBrowseArchiveHours = 0
            return store
        })
        defer {
            trace.mark("cleanup.applicationWillTerminate.before")
            app.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
            trace.mark("cleanup.applicationWillTerminate.after")
            trace.mark("cleanup.provider.closeAll.before"); provider.closeAll(); trace.mark("cleanup.provider.closeAll.after")
        }
        app.openWindow(isPrivate: false); app.openWindow(isPrivate: true); app.buildMenu()
        guard let normal = provider.history.first(where: { !$0.store.isPrivate }),
              let privateEntry = provider.history.first(where: { $0.store.isPrivate }),
              let normalID = normal.store.selectedID, let privateID = privateEntry.store.selectedID else { throw CocoaError(.fileNoSuchFile) }
        normal.store.update(normalID) { $0.url = "https://example.com/pdf"; $0.title = "PDF / fixture" }
        privateEntry.store.update(privateID) { $0.url = "https://private.example.com/pdf" }
        let source = PDFBoundarySource(tabID: normalID, isPrivate: false)
        let privateSource = PDFBoundarySource(tabID: privateID, isPrivate: true)
        normal.content.addSubview(source.page.view); privateEntry.content.addSubview(privateSource.page.view)
        try normal.store.attachPageSource(source, ownerID: source.ownerID)
        try privateEntry.store.attachPageSource(privateSource, ownerID: privateSource.ownerID)
        let bytes = fixturePDF(), document = try PagePDFDocument.decode(["data": fixturePDF().base64EncodedString()], error: nil).get()
        check(PDFDocument(data: bytes)?.pageCount == 1, "The native fixture has one independently parseable PDF page")
        try await focus(normal.window)
        guard let menu = outputItem(NSApp.mainMenu) else { throw CocoaError(.fileNoSuchFile) }
        check(app.validateMenuItem(menu) && source.page.requests.isEmpty, "Export PDF availability does not prepare or save a page")
        app.exportPDF()
        check(source.page.requests.count == 1 && source.page.requests[0].0 == source.page.document && source.page.requests[0].1 == source.binding.context,
              "The command reaches the original exact document through the stored wrapper")
        let oldReply = source.page.pending
        app.exportPDF()
        check(source.page.requests.count == 1 && !app.validateMenuItem(menu), "Repeated commands cannot replace a preparing export")
        source.replaceDocument(); oldReply?(.success(document))
        try await Task.sleep(for: .milliseconds(100))
        check(normal.window.attachedSheet == nil && writes.isEmpty, "A stale preparation callback cannot display a Save panel")
        let countBeforeRace = source.page.requests.count
        source.page.beforeExport = { source.replaceDocument() }
        app.exportPDF()
        check(source.page.requests.count == countBeforeRace && normal.window.attachedSheet == nil,
              "A document replacement at the final dispatch fence prevents the native request")
        app.exportPDF()
        let invalid = try PagePDFDocument.decode(["data": Data("%PDF-1.7\ninvalid body\n%%EOF\n".utf8).base64EncodedString()], error: nil).get()
        source.page.pending?(.success(invalid))
        check(try await settle({ !app.nativePDFExports.isBusy(in: normal.window) }) && normal.window.attachedSheet == nil && writes.isEmpty,
              "PDFKit rejects an unreadable PDF envelope before presenting a destination")
        normal.store.update(normalID) { $0.url = root.appendingPathComponent("selected.html").absoluteString }
        let beforeFile = source.page.requests.count
        app.exportPDF(); source.page.pending?(.success(document))
        guard try await settle({ normal.window.attachedSheet is NSSavePanel }), let panel = normal.window.attachedSheet as? NSSavePanel else { throw CocoaError(.userCancelled) }
        check(source.page.requests.count == beforeFile + 1 && normal.store.views.isEmpty,
              "An already bound local-file document exports without loading a fallback page or granting file access")
        check(panel.allowedContentTypes == [.pdf] && !panel.allowsOtherFileTypes && panel.nameFieldStringValue.hasSuffix(".pdf"),
              "The actual native Save panel offers only a PDF destination")
        panel.cancel(nil)
        _ = try await settle({ normal.window.attachedSheet == nil })
        check(writes.isEmpty && app.validateMenuItem(menu), "Cancelling the native Save panel discards the prepared bytes")
        app.exportPDF()
        source.presentationVersion += 1; source.changed(); source.page.pending?(.success(document))
        check(try await settle({ normal.window.attachedSheet is NSSavePanel }),
              "An unrelated presentation revision does not revoke the original unchanged PDF document")
        (normal.window.attachedSheet as? NSSavePanel)?.cancel(nil)
        _ = try await settle({ normal.window.attachedSheet == nil })
        app.exportPDF(); source.page.pending?(.success(document))
        guard try await settle({ normal.window.attachedSheet is NSSavePanel }) else { throw CocoaError(.userCancelled) }
        source.replaceDocument()
        check(try await settle({ normal.window.attachedSheet == nil }), "Replacing the source document actively dismisses its Save panel")
        check(writes.isEmpty, "Revocation before acceptance never starts a file write")
        source.nativeWindow = normal.window; source.initialParent = normal.content
        let oldHost = NativePageHost(frame: normal.content.bounds), newHost = NativePageHost(frame: normal.content.bounds)
        normal.content.addSubview(oldHost); normal.content.addSubview(newHost)
        let mountID = UUID()
        guard let presentation = normal.store.pagePresentation(forTabID: normalID), oldHost.bind(presentation, ownerID: mountID) else { throw CocoaError(.userCancelled) }
        app.exportPDF(); source.page.pending?(.success(document))
        guard try await settle({ normal.window.attachedSheet is NSSavePanel }) else { throw CocoaError(.userCancelled) }
        oldHost.unbind(ownerID: mountID)
        guard newHost.bind(presentation, ownerID: UUID()) else { throw CocoaError(.userCancelled) }
        check(try await settle({ normal.window.attachedSheet == nil }) && writes.isEmpty,
              "Actual native-host remount notification dismisses the old Save panel without a source event")
        // NSSavePanel.ok(_:) cannot be invoked programmatically on macOS 10.15+.
        // Keep the actual-panel checks above, then control destination consent
        // through the existing chooser seam to test host authorization and IO.
        // https://developer.apple.com/documentation/appkit/nssavepanel/ok(_:)
        var choiceWindows: [ObjectIdentifier] = []
        var choiceNames: [String] = []
        var chooseReplies: [@MainActor (URL?) -> Void] = []
        app.nativePDFExports = BrowserNativePDFExportController(output: output, choose: { window, name, reply in
            trace.mark("controlled-chooser.enter")
            choiceWindows.append(ObjectIdentifier(window)); choiceNames.append(name); chooseReplies.append(reply)
            return { trace.mark("controlled-chooser.dismiss") }
        })
        trace.mark("accepted-export.dispatch.before")
        app.exportPDF()
        trace.mark("accepted-export.dispatch.after requests=\(source.page.requests.count)")
        trace.mark("accepted-export.reply.before")
        source.page.pending?(.success(document))
        trace.mark("accepted-export.reply.after")
        guard try await settle({ chooseReplies.count == 1 }) else { throw CocoaError(.userCancelled) }
        let revokedChoice = chooseReplies[0]
        source.replaceDocument(); revokedChoice(root.appendingPathComponent("revoked.pdf"))
        check(writes.isEmpty && !app.nativePDFExports.isBusy(in: normal.window),
              "A delayed controlled destination choice cannot commit a revoked source document")
        app.exportPDF(); source.page.pending?(.success(document))
        guard try await settle({ chooseReplies.count == 2 }) else { throw CocoaError(.userCancelled) }
        check(choiceWindows == [ObjectIdentifier(normal.window), ObjectIdentifier(normal.window)] && choiceNames.allSatisfy({ $0.hasSuffix(".pdf") }) && normal.window.attachedSheet == nil,
              "Controlled destination consent receives the original source window and PDF filename")
        trace.mark("controlled-acceptance.before")
        chooseReplies[1](root.appendingPathComponent("accepted.pdf"))
        trace.mark("controlled-acceptance.after")
        guard try await settle({ writes.count == 1 }) else { throw CocoaError(.userCancelled) }
        check(writes[0].0 == bytes && writes[0].1 == root.appendingPathComponent("accepted.pdf"),
              "Controlled chooser acceptance commits the frozen bytes only to its supplied destination")
        check(output.pendingWriteCount == 1 && output.pendingOutputCount == 1, "An accepted PDF participates in the existing Quit drain")
        var drained: Bool?
        output.waitForPendingOutput { drained = $0 }
        trace.mark("accepted-source.replace.before"); source.replaceDocument(); trace.mark("accepted-source.replace.after")
        trace.mark("accepted-source.close.before"); normal.window.close(); trace.mark("accepted-source.close.after")
        check(output.pendingWriteCount == 1 && drained == nil && writes.count == 1,
              "Closing the source preserves its accepted write without starting another write")
        trace.mark("accepted-writer.complete.before"); writeReplies[0](.success(())); trace.mark("accepted-writer.complete.after")
        check(output.pendingOutputCount == 0 && drained == true, "The accepted writer completion releases the global drain exactly once")
        try await focus(privateEntry.window)
        app.exportPDF()
        check(privateSource.page.requests.count == 1 && privateSource.page.requests[0].1.isPrivate,
              "Private export retains its original private physical context")
        privateSource.page.pending?(.failure(.failed))
        check(!app.nativePDFExports.isBusy(in: privateEntry.window) && privateEntry.window.attachedSheet == nil,
              "An engine PDF failure releases preparation without a destination or a file write")
        app.nativePDFExports = BrowserNativePDFExportController(output: output, preparationTimeout: .milliseconds(30))
        app.exportPDF()
        let timedOutReply = privateSource.page.pending
        check(try await settle({ !app.nativePDFExports.isBusy(in: privateEntry.window) }),
              "A bounded preparation deadline releases a nonresponding engine request")
        timedOutReply?(.success(document))
        try await Task.sleep(for: .milliseconds(100))
        check(privateEntry.window.attachedSheet == nil && writes.count == 1,
              "A callback after the deadline cannot reopen destination choice")
        app.exportPDF()
        let privateReply = privateSource.page.pending
        privateEntry.window.close(); privateReply?(.success(document))
        try await Task.sleep(for: .milliseconds(100))
        check(writes.count == 1, "A closed private window cannot publish delayed PDF bytes")
        print("BROWSER_NATIVE_PDF_CHECKS", count, "FAILURES", failures)
        return failures == 0 ? 0 : 1
    }
    static func fixturePDF() -> Data {
        let content = "BT /F1 12 Tf 20 100 Td (Alcove PDF fixture) Tj ET\n"
        let objects = ["<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] /Resources << /Font << /F1 4 0 R >> >> /Contents 5 0 R >>",
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>", "<< /Length \(content.utf8.count) >>\nstream\n\(content)endstream"]
        var pdf = "%PDF-1.4\n", offsets: [Int] = []
        for (index, object) in objects.enumerated() { offsets.append(pdf.utf8.count); pdf += "\(index + 1) 0 obj\n\(object)\nendobj\n" }
        let xref = pdf.utf8.count
        pdf += "xref\n0 6\n0000000000 65535 f \n"
        for offset in offsets { pdf += String(format: "%010d 00000 n \n", offset) }
        pdf += "trailer\n<< /Size 6 /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
        return Data(pdf.utf8)
    }
}
