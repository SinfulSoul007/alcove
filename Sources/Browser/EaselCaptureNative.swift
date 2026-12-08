import AppKit
import WebKit
import SwiftUI
import ImageIO
import BrowserCore

extension EaselRaster {
    func cropped(to unit: CGRect) throws -> EaselRaster {
        guard [unit.minX, unit.minY, unit.width, unit.height].allSatisfy(\.isFinite),
              unit.minX >= 0, unit.minY >= 0, unit.width > 0, unit.height > 0,
              unit.maxX <= 1, unit.maxY <= 1 else { throw EaselImageError.size }
        if unit == CGRect(x: 0, y: 0, width: 1, height: 1) { return self }
        let image = try thumbnail(maxPixelSize: min(8192, max(pixelWidth, pixelHeight)))
        let rect = CGRect(x: unit.minX * CGFloat(image.width), y: unit.minY * CGFloat(image.height),
                          width: unit.width * CGFloat(image.width), height: unit.height * CGFloat(image.height)).integral
            .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let cropped = image.cropping(to: rect), !rect.isEmpty else { throw EaselImageError.damaged }
        return try Self.png(cropped)
    }
}

@MainActor struct EaselCaptureNative {
    var environment: EaselCaptureEnvironment {
        EaselCaptureEnvironment(snapshot: { web, done in
            let bounds = web.bounds, backing = max(1, web.window?.backingScaleFactor ?? 1)
            guard bounds.width.isFinite, bounds.height.isFinite, bounds.width > 0, bounds.height > 0 else { done(.failure(EaselImageError.size)); return }
            let ratio = bounds.height / bounds.width
            let pixels = min(4096, 4096 / ratio, sqrt(16_000_000 / ratio), bounds.width * backing)
            guard pixels.isFinite, pixels >= 1 else { done(.failure(EaselImageError.size)); return }
            let configuration = WKSnapshotConfiguration(); configuration.rect = bounds
            configuration.snapshotWidth = NSNumber(value: Double(pixels / backing)); configuration.afterScreenUpdates = true
            web.takeSnapshot(with: configuration) { image, error in
                if let error { done(.failure(error)); return }
                guard let cg = image?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { done(.failure(EaselImageError.damaged)); return }
                do { done(.success(try EaselRaster.png(cg))) } catch { done(.failure(error)) }
            }
        }, preview: { source, raster, window, accept in
            let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 740, height: 640), styleMask: [.titled], backing: .buffered, defer: false)
            panel.title = source.liveTarget == nil ? "Save Page to Easel" : "Replace Capture Source"; panel.isReleasedWhenClosed = false
            panel.contentView = NSHostingView(rootView: EaselCapturePreview(source: source, raster: raster, accept: accept))
            window.beginSheet(panel)
            return { [weak window] in
                if window?.attachedSheet === panel { window?.endSheet(panel, returnCode: .cancel) }
                panel.orderOut(nil)
            }
        }, viewport: { web, done in Self.viewport(web, done: done) })
    }
    private static func viewport(_ web: WKWebView, done: @escaping (Result<EaselCaptureViewport, Error>) -> Void) {
        let bounds = web.bounds, zoom = web.pageZoom
        web.callAsyncJavaScript("return [window.scrollX, window.scrollY];", arguments: [:], in: nil, in: .defaultClient) { [weak web] result in
            do {
                guard let web, web.bounds == bounds, web.pageZoom == zoom,
                      let scroll = try result.get() as? [Double], scroll.count == 2 else { throw SearchInputError.contextChanged }
                done(.success(try EaselCaptureViewport(width: Double(bounds.width), height: Double(bounds.height),
                    scrollX: scroll[0], scrollY: scroll[1], pageZoom: zoom)))
            } catch { done(.failure(error)) }
        }
    }
}

struct EaselCaptureBoard: Identifiable { let id: UUID, title: String, revision: UUID }

@MainActor final class EaselCapturePreviewState: ObservableObject {
    private let source: EaselCaptureSource, raster: EaselRaster
    @Published private(set) var boards: [EaselCaptureBoard]
    @Published var destination: UUID?
    @Published var name = "Page capture"
    @Published var crop = CGRect(x: 0, y: 0, width: 1, height: 1)
    @Published var isLive = false
    init(source: EaselCaptureSource, raster: EaselRaster) {
        self.source = source; self.raster = raster
        boards = Self.boards(from: source)
        if let target = source.liveTarget {
            destination = target.easelID; isLive = true
            let region = target.definition.crop
            crop = CGRect(x: region.x, y: region.y, width: region.width, height: region.height)
        }
    }
    private static func boards(from source: EaselCaptureSource) -> [EaselCaptureBoard] {
        if let target = source.liveTarget, let board = target.canvas?.context?.easel {
            return [EaselCaptureBoard(id: board.id, title: board.title, revision: target.revision)]
        }
        return (source.store?.library(for: source.profileID).easels ?? []).map { EaselCaptureBoard(id: $0.id, title: $0.title, revision: $0.revision) }
    }
    func refreshDestinations() throws {
        guard source.isCurrent, let store = source.store else { throw SearchInputError.contextChanged }
        if let target = source.liveTarget {
            destination = target.easelID; boards = Self.boards(from: source); return
        }
        if let destination { try store.existingEaselDrafts?.flush(easelID: destination, profileID: source.profileID) }
        guard source.isCurrent else { throw SearchInputError.contextChanged }
        boards = Self.boards(from: source)
    }
    func choice() throws -> EaselCaptureChoice {
        guard source.isCurrent else { throw SearchInputError.contextChanged }
        let target: EaselCaptureDestination
        if let replacement = source.liveTarget {
            guard destination == replacement.easelID, isLive else { throw SearchInputError.contextChanged }
            target = .existing(id: replacement.easelID, revision: replacement.revision)
        } else if let destination {
            guard let board = boards.first(where: { $0.id == destination }) else { throw EaselError.staleRevision }
            target = .existing(id: board.id, revision: board.revision)
        } else { target = .new(title: name) }
        let cropped = try raster.cropped(to: crop)
        var geometry: EaselCaptureGeometry?
        if isLive {
            guard source.canCaptureLive, let viewport = source.capturedViewport else { throw EaselCapturePreviewError.liveGeometryUnavailable }
            // CGRect's rounded edge sum can equal 1 while an extent exceeds 1-origin.
            // Normalize only that rounding after the raster has validated the whole requested rectangle.
            let x = Double(crop.minX), y = Double(crop.minY)
            geometry = EaselCaptureGeometry(viewport: viewport, crop: try EaselCaptureCrop(x: x, y: y,
                width: min(Double(crop.width), 1 - x), height: min(Double(crop.height), 1 - y)))
        }
        return EaselCaptureChoice(raster: cropped, destination: target, liveGeometry: geometry)
    }
}
private enum EaselCapturePreviewError: LocalizedError {
    case liveGeometryUnavailable
    var errorDescription: String? { "Live capture is unavailable for this preview. Save a static image, or capture the page again without scrolling or resizing." }
}
private struct EaselCapturePreview: View {
    let source: EaselCaptureSource, raster: EaselRaster
    let accept: (EaselCaptureChoice?) throws -> Void
    @StateObject private var draft: EaselCapturePreviewState
    private let preview: NSImage?
    private let previewSize: CGSize
    @State private var error: String?
    @State private var saving = false
    init(source: EaselCaptureSource, raster: EaselRaster, accept: @escaping (EaselCaptureChoice?) throws -> Void) {
        self.source = source; self.raster = raster; self.accept = accept
        _draft = StateObject(wrappedValue: EaselCapturePreviewState(source: source, raster: raster))
        if let image = try? raster.thumbnail(maxPixelSize: 1024) { preview = NSImage(cgImage: image, size: NSSize(width: raster.pixelWidth, height: raster.pixelHeight)) } else { preview = nil }
        let scale = min(660 / CGFloat(raster.pixelWidth), 300 / CGFloat(raster.pixelHeight))
        previewSize = CGSize(width: CGFloat(raster.pixelWidth) * scale, height: CGFloat(raster.pixelHeight) * scale)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 4) { Text(source.liveTarget == nil ? "Keep this page." : "Choose its new view.").font(.title2.bold()); Text(source.title).font(.callout).foregroundStyle(.secondary).lineLimit(1) }
                Spacer()
                Button("Cancel") { try? accept(nil) }.keyboardShortcut(.cancelAction).disabled(saving)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
            HStack { Spacer(); cropPreview; Spacer() }.frame(height: 300)
            HStack {
                Text("Drag over the preview to crop.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Text("\(max(1, Int(CGFloat(raster.pixelWidth) * draft.crop.width))) × \(max(1, Int(CGFloat(raster.pixelHeight) * draft.crop.height))) px").font(.caption).monospacedDigit()
                Button("Reset Crop") { draft.crop = CGRect(x: 0, y: 0, width: 1, height: 1) }
            }
            if source.liveTarget == nil {
            Picker("Save to", selection: $draft.destination) {
                Text("New Easel").tag(UUID?.none)
                ForEach(draft.boards) { Text($0.title).tag(Optional($0.id)) }
            }
            if draft.destination == nil { TextField("Easel name", text: $draft.name).textFieldStyle(.roundedBorder) }
            Button("Refresh Destinations") {
                do { try draft.refreshDestinations(); error = nil }
                catch { self.error = error.localizedDescription }
            }.controlSize(.small).disabled(saving)
                Toggle("Live capture", isOn: $draft.isLive)
                    .disabled(!source.canCaptureLive || source.capturedViewport == nil || saving)
                Text(source.isNative ? "This capture is saved as an image of the displayed page."
                     : source.canCaptureLive && source.capturedViewport != nil
                     ? "Play this webpage inside its Easel. It stays offline until you choose Play."
                     : "Live capture needs a stable webpage viewport. This preview can be saved as an image.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Replace the saved source with this page and crop.").font(.callout)
                Text(source.url.absoluteString).font(.caption).foregroundStyle(.secondary).lineLimit(2).textSelection(.enabled)
            }
            if let error { Text(error).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
                }
            }
            Spacer(minLength: 0)
            HStack {
                Text(source.store?.isPrivate == true ? "Private · Kept only for this browsing session" : "Saved in this page’s profile").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(saving ? "Saving…" : (source.liveTarget == nil ? "Save to Easel" : "Replace Source")) { save() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).disabled(saving)
            }
        }.padding(24).frame(width: 740, height: 640)
    }
    private var cropPreview: some View {
        ZStack(alignment: .topLeading) {
            if let preview { Image(nsImage: preview).resizable().frame(width: previewSize.width, height: previewSize.height) }
            Rectangle().fill(.black.opacity(0.2))
            Rectangle().stroke(.white, lineWidth: 2)
                .frame(width: previewSize.width * draft.crop.width, height: previewSize.height * draft.crop.height)
                .offset(x: previewSize.width * draft.crop.minX, y: previewSize.height * draft.crop.minY)
        }.frame(width: previewSize.width, height: previewSize.height).clipped().contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 3).onChanged { value in
                func point(_ p: CGPoint) -> CGPoint { CGPoint(x: min(1, max(0, p.x / previewSize.width)), y: min(1, max(0, p.y / previewSize.height))) }
                let a = point(value.startLocation), b = point(value.location)
                let rect = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
                if rect.width * CGFloat(raster.pixelWidth) >= 1, rect.height * CGFloat(raster.pixelHeight) >= 1 { draft.crop = rect }
            }).accessibilityLabel("Page capture preview. Use Reset Crop to keep the whole page.")
    }
    private func save() {
        saving = true; error = nil
        do { try accept(try draft.choice()) }
        catch { self.error = error.localizedDescription; saving = false }
    }
}
