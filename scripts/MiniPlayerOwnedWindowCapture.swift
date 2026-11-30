import AppKit
import ScreenCaptureKit
import CryptoKit

private struct MiniPlayerWindowCaptureError: Error, CustomStringConvertible {
    let description: String
}

@MainActor enum MiniPlayerOwnedWindowCapture {
    static func capture(_ window: NSWindow, kind: String, directory: String) async throws {
        guard #available(macOS 14.4, *) else {
            throw MiniPlayerWindowCaptureError(description: "The own-process compositor fixture requires macOS14.4 or later")
        }
        let broadAccessBefore = CGPreflightScreenCaptureAccess()
        guard window.isVisible, window.windowNumber > 0 else {
            throw MiniPlayerWindowCaptureError(description: "The owned native window is not visible")
        }
        // Apple's public API supplies only content this process may capture
        // without TCC consent. Never enumerate broader desktop content.
        let content = try await SCShareableContent.currentProcess
        let pid = ProcessInfo.processInfo.processIdentifier
        guard let owned = content.windows.first(where: {
            $0.windowID == CGWindowID(window.windowNumber) && $0.owningApplication?.processID == pid
        }) else {
            throw MiniPlayerWindowCaptureError(description: "The exact owned window is unavailable to the OS compositor")
        }
        let configuration = SCStreamConfiguration()
        configuration.width = Int(owned.frame.width.rounded(.up))
        configuration.height = Int(owned.frame.height.rounded(.up))
        configuration.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(
            contentFilter: SCContentFilter(desktopIndependentWindow: owned), configuration: configuration)
        guard image.width >= 400, image.height >= 300,
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw MiniPlayerWindowCaptureError(description: "The OS compositor did not return a usable owned-window image")
        }
        let root = URL(fileURLWithPath: directory, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let name = kind + "-window.png"
        try png.write(to: root.appendingPathComponent(name), options: .atomic)
        let record: [String: Any] = ["method": "SCScreenshotManager.desktopIndependentWindow",
            "case": kind, "ownedProcessID": pid, "ownedWindowID": owned.windowID,
            "width": image.width, "height": image.height,
            "sha256": SHA256.hash(data: png).map { String(format: "%02x", $0) }.joined(),
            "contentScope": "currentProcess", "permissionsRequested": false,
            "screenRecordingAlreadyGranted": broadAccessBefore,
            "screenRecordingStateUnchanged": CGPreflightScreenCaptureAccess() == broadAccessBefore]
        try JSONSerialization.data(withJSONObject: record, options: [.prettyPrinted, .sortedKeys])
            .write(to: root.appendingPathComponent(kind + "-window.json"), options: .atomic)
        print("OWNED_WINDOW_CAPTURE_COMPLETE", kind, image.width, image.height)
    }
}

