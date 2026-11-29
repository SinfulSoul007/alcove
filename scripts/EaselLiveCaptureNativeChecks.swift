import AppKit
import WebKit
import BrowserCore
import ImageIO

@main struct EaselLiveCaptureNativeChecks {
    @MainActor static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited); setbuf(stdout, nil)
        var checks = 0, failures = 0
        func check(_ value: Bool, _ name: String) { checks += 1; print("\(value ? "PASS" : "FAIL"): \(name)"); if !value { failures += 1 } }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Alcove.LiveFallback." + UUID().uuidString)
        let store = BrowserStore(isPrivate: true, dataRoot: root, keyProvider: { _ in fatalError("Private fallback requested a normal key") })
        defer { store.shutdown(); try? FileManager.default.removeItem(at: root) }
        let pixels = CGContext(data: nil, width: 40, height: 40, bitsPerComponent: 8, bytesPerRow: 160,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        pixels.setFillColor(CGColor(srgbRed: 0.8, green: 0.2, blue: 0.4, alpha: 1)); pixels.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
        let raster = try EaselRaster.png(pixels.makeImage()!)
        let tab = try store.createEasel()
        let geometry = EaselCaptureGeometry(viewport: try EaselCaptureViewport(width: 800, height: 600, scrollX: 0, scrollY: 237, pageZoom: 1.25),
            crop: try EaselCaptureCrop(x: 0.25, y: 0.25, width: 0.5, height: 0.5))
        let title = "Source 🌲 <script>window.liveExportRan=1</script>"
        let item = try store.addEaselImage(raster, to: store.easelImageDestination(for: tab),
            sourceURL: "https://example.com/capture?x=1&y=2", sourceTitle: title, liveGeometry: geometry)
        let canvas = EaselCanvasView(store: store, tabID: tab)
        guard let content = canvas.cards[item.id]?.imageContent, let asset = item.content.previewAssetID else { fatalError("Missing native live fallback") }
        content.requestPreview()
        for _ in 0..<200 where content.displayedImage == nil { try await Task.sleep(for: .milliseconds(10)) }
        func isSavedColor(_ image: CGImage?, x: Int, y: Int) -> Bool {
            guard let image, image.width <= 512, image.height <= 512,
                  let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            let converted = context.makeImage()!, offset = y * converted.bytesPerRow + x * 4
            let bytes = converted.dataProvider!.data! as Data
            return bytes.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                abs(Int(raw[offset]) - 204) <= 2 && abs(Int(raw[offset + 1]) - 51) <= 2 &&
                abs(Int(raw[offset + 2]) - 102) <= 2 && raw[offset + 3] == 255
            }
        }
        let displayed = content.displayedImage
        check(displayed?.width == 40 && displayed?.height == 40 && isSavedColor(displayed, x: 20, y: 20),
              "An actual native live card decodes and displays its saved fallback pixels")
        check(store.views.isEmpty, "Mounting a saved live card starts no website automatically")
        var portable = try Easel(title: "Offline live capture")
        try portable.apply(.insert(EaselItem(frame: EaselFrame(x: 100, y: 100, width: 160, height: 160), content: item.content)), expectedRevision: portable.revision)
        let assets = try store.easelAssets(for: BrowserProfile.defaultID)
        let renderer = EaselCanvasExport(easel: portable, assets: assets)
        let pngSource = CGImageSourceCreateWithData(try renderer.png() as CFData, nil)!
        let png = CGImageSourceCreateImageAtIndex(pngSource, 0, nil)!
        check(png.width == 512 && png.height == 512 && isSavedColor(png, x: 256, y: 256),
              "Native PNG export renders live fallback pixels at the bounded canvas size")
        let configuration = WKWebViewConfiguration(); configuration.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), configuration: configuration)
        defer { web.stopLoading(); web.loadHTMLString("", baseURL: nil) }
        web.load(try renderer.html(), mimeType: "text/html", characterEncodingName: "UTF-8", baseURL: URL(string: "about:blank")!)
        for _ in 0..<1000 {
            if (try? await web.evaluateJavaScript("document.readyState==='complete' && document.images.length===1 && document.images[0].naturalWidth===40")) as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        check((try? await web.evaluateJavaScript("document.images.length===1 && document.images[0].naturalWidth===40 && document.images[0].naturalHeight===40 && document.images[0].src.startsWith('data:image/png;base64,')")) as? Bool == true,
              "Actual WebKit opens a portable live capture as an embedded offline preview")
        let sourceText = (try? await web.evaluateJavaScript("document.querySelector('a').textContent")) as? String
        let inert = (try? await web.evaluateJavaScript("typeof window.liveExportRan==='undefined' && document.querySelectorAll('script,iframe,object,form,video,audio').length===0")) as? Bool
        check(sourceText == title && inert == true,
              "Live source markup remains literal attribution without executable or embedded content")
        check((try? await web.evaluateJavaScript("document.querySelector('a').href")) as? String == "https://example.com/capture?x=1&y=2",
              "The offline preview keeps the explicit original source link")
        check(store.views.isEmpty && !FileManager.default.fileExists(atPath: root.path),
              "Rendering and exporting a private live fallback create no browser page, normal key or data directory")
        try assets.remove(asset)
        var missingRefused = false
        do { _ = try renderer.png() } catch { missingRefused = true }
        check(missingRefused, "Missing live preview bytes fail PNG export without substituting blank content")
        missingRefused = false
        do { _ = try renderer.html() } catch { missingRefused = true }
        check(missingRefused, "Missing live preview bytes fail portable HTML export")
        store.shutdown()
        check(content.displayedImage == nil, "A retained native live card drops its private fallback when its store closes")
        print("Easel live capture native checks: \(checks) checked, \(failures) failed")
        exit(failures == 0 ? 0 : 1)
    }
}
