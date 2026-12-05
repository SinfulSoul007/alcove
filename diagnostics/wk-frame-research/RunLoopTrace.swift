// THROWAWAY RESEARCH: public main-run-loop timing only, no product integration.
import CoreFoundation
import QuartzCore

@MainActor enum FrameRunLoopTrace {
    private static var observers: [CFRunLoopObserver] = []
    private static var previous: (label: String, time: Double)?
    private static var recorded = 0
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
