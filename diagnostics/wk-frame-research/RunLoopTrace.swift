// THROWAWAY RESEARCH: public main-run-loop timing only, no product integration.
import AppKit
import CoreFoundation
import QuartzCore

@MainActor enum FrameRunLoopTrace {
    private static var observers: [CFRunLoopObserver] = []
    private static var previous: (label: String, time: Double)?
    private static var recorded = 0
    private static var geometryRecords = 0
    static func recordGeometry(_ clip: NSView, _ web: NSView, _ old: NSView) {
        guard geometryRecords < 256 else {
            if geometryRecords == 256 { print("CLIP_TRACE_LIMIT") }
            geometryRecords += 1; return
        }
        geometryRecords += 1
        func state(_ view: NSView) -> [String: Any] {
            var value: [String: Any] = ["frame": NSStringFromRect(view.frame), "bounds": NSStringFromRect(view.bounds),
                "windowRect": NSStringFromRect(view.convert(view.bounds, to: nil)), "visibleRect": NSStringFromRect(view.visibleRect),
                "clipsToBounds": view.clipsToBounds, "wantsLayer": view.wantsLayer, "hasLayer": view.layer != nil]
            if let layer = view.layer {
                value["modelFrame"] = NSStringFromRect(layer.frame); value["modelBounds"] = NSStringFromRect(layer.bounds)
                value["modelPosition"] = NSStringFromPoint(layer.position); value["modelAnchor"] = NSStringFromPoint(layer.anchorPoint)
                value["modelMask"] = layer.masksToBounds; value["modelOpacity"] = layer.opacity
                value["modelAnimations"] = layer.animationKeys() ?? []
                if let mask = layer.mask {
                    value["ownedMaskFrame"] = NSStringFromRect(mask.frame)
                    value["ownedMaskHasSuperlayer"] = mask.superlayer != nil
                    if let shown = mask.presentation() { value["ownedMaskPresentationFrame"] = NSStringFromRect(shown.frame) }
                }
                value["parentIsClip"] = layer.superlayer === clip.layer
                value["hasPresentation"] = layer.presentation() != nil
                if let shown = layer.presentation() {
                    value["presentationFrame"] = NSStringFromRect(shown.frame); value["presentationBounds"] = NSStringFromRect(shown.bounds)
                    value["presentationPosition"] = NSStringFromPoint(shown.position); value["presentationAnchor"] = NSStringFromPoint(shown.anchorPoint)
                    value["presentationMask"] = shown.masksToBounds; value["presentationOpacity"] = shown.opacity
                }
            }
            return value
        }
        let record: [String: Any] = ["time": CACurrentMediaTime(), "clip": state(clip), "web": state(web), "old": state(old)]
        guard let data = try? JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else { print("CLIP_TRACE_ENCODING_FAILURE"); return }
        print("CLIP_TRACE", text)
    }
    static func install() {
        guard observers.isEmpty else { return }
        for (side, order) in [("pre", Int.min), ("post", Int.max)] {
            guard let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.allActivities.rawValue, true, order, { _, activity in
                MainActor.assumeIsolated {
                    let time = CACurrentMediaTime()
                    let label = "\(activity.rawValue):\(side)"
                    if let previous, time-previous.time > 0.025 {
                        if recorded < 256 {
                            print("RUNLOOP_TRACE", previous.label, label, previous.time, time, (time-previous.time)*1000)
                        } else if recorded == 256 { print("RUNLOOP_TRACE_LIMIT") }
                        recorded += 1
                    }
                    previous = (label, time)
                }
            }) else { fatalError("Cannot install public run-loop timing observer") }
            observers.append(observer)
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        }
    }
}
