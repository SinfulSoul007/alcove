import Foundation
import ObjectiveC
import WebKit

/// Compatibility adapter for the optional audio UI. The public playback enum
/// includes never-played media and can miss mixed Web Audio. The private cached
/// getter is a documented project exception; it never changes page behavior.
@MainActor enum SidebarAudioState {
    private static let getters = ["isPlayingAudio", "_isPlayingAudio"]

    static var isAvailable: Bool { getters.contains { valid($0, in: WKWebView.self) } }

    static func playing(in web: WKWebView) -> Bool? {
        guard let type = object_getClass(web) else { return nil }
        for key in getters {
            guard valid(key, in: type), web.responds(to: NSSelectorFromString(key)) else { continue }
            // KVC boxes the validated BOOL. Object-returning perform would use
            // the wrong ABI for this getter and must not be used here.
            return (web.value(forKey: key) as? NSNumber)?.boolValue
        }
        return nil
    }

    private static func valid(_ key: String, in type: AnyClass) -> Bool {
        guard let method = class_getInstanceMethod(type, NSSelectorFromString(key)),
              method_getNumberOfArguments(method) == 2,
              let encoding = method_getTypeEncoding(method) else { return false }
        // Objective-C BOOL encodes as B on arm64 and c on older Intel ABIs.
        return encoding.pointee == 66 || encoding.pointee == 99
    }
}
