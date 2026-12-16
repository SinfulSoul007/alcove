import AppKit
import BrowserCore
import SwiftUI
import UniformTypeIdentifiers

/// The review only displays the selected file's parsed metadata. It never
/// renders Markdown, resolves favicons or creates a browser page.
struct SidebarMarkdownReview: View {
    let imported: SidebarMarkdownImport
    let profileName: String
    let spaceNames: [String]
    let cancel: () -> Void
    let confirm: (Bool) -> Void
    @State private var useSharedFavorites = false

    private func count(_ value: Int, _ item: String) -> String {
        "\(value.formatted()) \(item)\(value == 1 ? "" : "s")"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "square.stack.3d.up")
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 42, height: 42)
                    .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 11))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Import \(count(imported.spaces.count, "Space"))")
                        .font(.title2.weight(.semibold))
                    Text("Profile · \(profileName)")
                        .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                        .help(profileName)
                }
            }
            Text("Alcove will add pinned tabs to new Spaces without opening any websites.")
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 8) {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(imported.spaces.indices, id: \.self) { index in
                            let space = imported.spaces[index]
                            HStack(spacing: 10) {
                                Text(verbatim: spaceNames[index]).fontWeight(.medium)
                                    .lineLimit(1).truncationMode(.middle).help(spaceNames[index])
                                Spacer(minLength: 0)
                                Text(count(space.folders.count, "folder"))
                                    .foregroundStyle(.secondary).fixedSize()
                                Text(count(space.links.count, "link"))
                                    .frame(minWidth: 60, alignment: .trailing).fixedSize()
                            }
                            .monospacedDigit()
                            .padding(.horizontal, 14).frame(height: 38)
                            .overlay(alignment: .bottom) {
                                if index + 1 < imported.spaces.count { Divider().padding(.leading, 14) }
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: CGFloat(min(imported.spaces.count, 5)) * 38)
                .background(.background, in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(.quaternary))
                .accessibilityIdentifier("sidebar-markdown-spaces")
                HStack {
                    Text("\(count(imported.linkCount, "link")) in total")
                    Spacer()
                    if imported.skippedLinkCount > 0 {
                        Label("\(count(imported.skippedLinkCount, "link")) skipped", systemImage: "exclamationmark.triangle")
                    }
                }
                .font(.callout).foregroundStyle(.secondary)
            }
            if imported.sharedFavoriteCount > 0 {
                VStack(alignment: .leading, spacing: 5) {
                    Toggle("Move \(count(imported.sharedFavoriteCount, "repeated Favorite")) to the profile’s Favorites row",
                           isOn: $useSharedFavorites)
                        .toggleStyle(.checkbox)
                        .accessibilityIdentifier("sidebar-markdown-shared-favorites")
                    Text(useSharedFavorites
                         ? "These links will appear once, across all Spaces in this profile."
                         : "These links will stay pinned in each Space’s Favorites folder.")
                        .font(.callout).foregroundStyle(.secondary).padding(.leading, 20)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: 8) {
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button("Import") { confirm(imported.sharedFavoriteCount > 0 && useSharedFavorites) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(imported.spaces.isEmpty || imported.linkCount == 0)
                    .accessibilityIdentifier("sidebar-markdown-import")
            }
        }
        .padding(22)
        .frame(width: 492, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }
}

extension AppDelegate {
    fileprivate func ownsMarkdownDestination(_ store: BrowserStore, in window: NSWindow) -> Bool {
        let writer = store.metadataWriter
        return !terminalCleanupComplete && !EngineNativeEvents.isDelivering &&
            windows[window] === store && browserStore(in: window) === store &&
            store.canImportBookmarkHTML && store.acceptsNewRuntimeWork && !store.profileInUse &&
            (store.pageEngine != .chromium || store.nativeProfileAuthorityValid) &&
            writer.acceptsNewRuntimeWork && writer.savingEnabled && !writer.awaitingInitialMetadata &&
            !writer.profileInUse && writer.vault != nil && writer.metadataOwnership != nil
    }

    func canImportSidebarMarkdown(in window: NSWindow?, store: BrowserStore) -> Bool {
        guard let window, activeQuick == nil, window.attachedSheet == nil,
              sidebarMarkdownImports[ObjectIdentifier(window)] == nil,
              !pageOutput.isBusy(in: window), !bookmarkExports.isBusy(in: window) else { return false }
        return ownsMarkdownDestination(store, in: window)
    }

    @objc func importSidebarMarkdown() {
        guard let window = activeBrowserWindow, let store = windows[window],
              canImportSidebarMarkdown(in: window, store: store) else { return }
        let request = SidebarMarkdownRequest(host: self, window: window, store: store)
        sidebarMarkdownImports[ObjectIdentifier(window)] = request
        request.chooseFile()
    }
}

/// A pending file choice belongs to its original window and profile. Another
/// window can rename or remove that profile while the local file is being read.
@MainActor final class SidebarMarkdownRequest {
    private weak var host: AppDelegate?
    private weak var window: NSWindow?
    private weak var store: BrowserStore?
    private weak var writer: BrowserStore?
    private weak var ownership: MetadataOwnershipLease?
    private let key: ObjectIdentifier
    private let lease: UUID?
    private let profile: BrowserProfile
    private let authorityEpoch: UInt64
    private var sheet: NSWindow?
    private var worker: Task<SidebarMarkdownImport, Error>?

    init(host: AppDelegate, window: NSWindow, store: BrowserStore) {
        self.host = host
        self.window = window
        self.store = store
        writer = store.metadataWriter
        ownership = store.metadataWriter.metadataOwnership
        key = ObjectIdentifier(window)
        lease = host.primaryLeases[window]
        profile = store.activeProfile
        authorityEpoch = store.nativeURLAuthorityEpoch
    }

    private func currentStore() -> BrowserStore? {
        guard let host, let window, let store, let writer, let ownership,
              host.sidebarMarkdownImports[key] === self, host.primaryLeases[window] == lease,
              host.ownsMarkdownDestination(store, in: window),
              store.metadataWriter === writer, writer.metadataOwnership === ownership,
              store.nativeURLAuthorityEpoch == authorityEpoch, store.activeProfile == profile,
              writer.profiles.contains(profile), !writer.profileUnavailable(profile.id),
              (try? ownership.validate()) != nil else { return nil }
        return store
    }

    func chooseFile() {
        guard let host, let window else { cancel(); return }
        let picker = host.makeOpenFilePanel()
        picker.allowedContentTypes = ["md", "markdown"].compactMap { UTType(filenameExtension: $0) }
        picker.canChooseFiles = true
        picker.canChooseDirectories = false
        picker.allowsMultipleSelection = false
        picker.prompt = "Review"
        picker.message = "Choose a Markdown file to review before adding Spaces to the \(profile.name) profile."
        guard currentStore() != nil, window.attachedSheet == nil else { cancel(); return }
        sheet = picker
        picker.beginSheetModal(for: window) { [weak self, weak picker] response in
            guard let self, let picker, self.sheet === picker else { return }
            self.sheet = nil
            guard response == .OK, let file = picker.url, file.isFileURL, self.currentStore() != nil else {
                self.cancel()
                return
            }
            let worker = Task.detached(priority: .userInitiated) {
                try Task.checkCancellation()
                return try SidebarMarkdownImport.read(from: file)
            }
            self.worker = worker
            Task { @MainActor [weak self] in
                let result = await worker.result
                self?.review(result)
            }
        }
    }

    private func review(_ result: Result<SidebarMarkdownImport, Error>) {
        worker = nil
        guard let window, let store = currentStore(), window.attachedSheet == nil else { cancel(); return }
        let imported: SidebarMarkdownImport
        do { imported = try result.get() }
        catch {
            cancel()
            if !(error is CancellationError) { store.message = "Couldn’t read the Markdown file. " + error.localizedDescription }
            return
        }
        let panel = NSPanel(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        panel.title = "Import Spaces from Markdown"
        panel.isReleasedWhenClosed = false
        let names = imported.spaceNames(avoiding: store.session.spaces.map(\.name))
        let content = NSHostingView(rootView: SidebarMarkdownReview(imported: imported, profileName: profile.name, spaceNames: names,
            cancel: { [weak self] in self?.cancel() },
            confirm: { [weak self] shared in self?.commit(imported, names: names, useSharedFavorites: shared) }))
        panel.setContentSize(content.fittingSize)
        panel.contentView = content
        guard currentStore() != nil, window.attachedSheet == nil else { cancel(); return }
        sheet = panel
        window.beginSheet(panel) { [weak self] _ in
            panel.orderOut(nil)
            panel.contentView = nil
            if self?.sheet === panel { self?.sheet = nil; self?.cancel() }
        }
    }

    private func commit(_ imported: SidebarMarkdownImport, names: [String], useSharedFavorites: Bool) {
        guard let window, let panel = sheet, window.attachedSheet === panel, panel.sheetParent === window,
              let store = currentStore() else { cancel(); return }
        guard imported.spaceNames(avoiding: store.session.spaces.map(\.name)) == names else {
            cancel()
            store.message = "A Space changed during review. Choose the file again to review the updated names."
            return
        }
        // Consume the one explicit confirmation before the model can publish
        // changes and synchronously reenter any window or menu callbacks.
        host?.sidebarMarkdownImports.removeValue(forKey: key)
        sheet = nil
        do {
            try store.importSidebarMarkdown(imported, into: profile.id, useSharedFavorites: useSharedFavorites)
        } catch {
            // Preserve the vault's more specific error if persistence failed.
            if writer?.savingEnabled == true { store.message = "Couldn’t import Spaces. " + error.localizedDescription }
        }
        if panel.sheetParent === window { window.endSheet(panel, returnCode: .OK) }
    }

    func cancel() {
        if host?.sidebarMarkdownImports[key] === self { host?.sidebarMarkdownImports.removeValue(forKey: key) }
        worker?.cancel()
        worker = nil
        let panel = sheet
        sheet = nil
        if let picker = panel as? NSOpenPanel { picker.cancel(nil) }
        else if let panel, let parent = panel.sheetParent { parent.endSheet(panel, returnCode: .cancel) }
    }
}
