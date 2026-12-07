import CoreFoundation
import CoreMedia
import Darwin
import Foundation

@MainActor final class SidebarRunLoopTelemetry {
    struct StreamFrame: Encodable {
        let oracleIndex: Int
        let phase: String
        let presentationTime: Double
        let enteredHostTime: Double
        let pixelWorkCompletedHostTime: Double
        let geometryEnqueuedHostTime: Double?
        let callbackWorkCompletedHostTime: Double
    }

    private struct Point: Encodable {
        let activity: CFOptionFlags
        let observer: String
        let hostTime: Double
        let threadCPUNanoseconds: UInt64?
    }

    private struct Interval: Encodable {
        let start: Point
        let end: Point
    }

    private struct Report: Encodable {
        let schemaVersion = 1
        let ownedProcessID: Int32
        let ownedWindowID: UInt32
        let startedHostTime: Double?
        let stoppedHostTime: Double?
        let observersInstalled: Int
        let minimumIntervalSeconds: Double
        let intervalLimit: Int
        let streamFrameLimit: Int
        let observerCallbacks: Int
        let droppedIntervals: Int
        let invalidHostClockReadings: Int
        let failedCPUClockReadings: Int
        let omittedStreamFrames: Int
        let intervals: [Interval]
        let streamFrames: [StreamFrame]
    }

    // Retain all measured delays at or above the threshold up to the cap.
    // Observers record elapsed time, so intervals across sleep are descriptive.
    private let minimumInterval = 0.008
    private let intervalLimit = 256
    private var intervals: [Interval] = []
    private var observers: [CFRunLoopObserver] = []
    private var previous: Point?
    private var startedHostTime: Double?
    private var stoppedHostTime: Double?
    private var observersInstalled = 0
    private var observerCallbacks = 0
    private var droppedIntervals = 0
    private var invalidHostClockReadings = 0
    private var failedCPUClockReadings = 0

    nonisolated static func hostTime() -> Double {
        CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock()))
    }

    func start() {
        guard startedHostTime == nil else { return }
        intervals.reserveCapacity(intervalLimit)
        startedHostTime = Self.hostTime()
        for (side, order) in [("pre", Int.min), ("post", Int.max)] {
            guard let observer = CFRunLoopObserverCreateWithHandler(
                nil, CFRunLoopActivity.allActivities.rawValue, true, order, { [weak self] _, activity in
                    // The observer is only registered with the main run loop.
                    MainActor.assumeIsolated { self?.record(activity, side: side) }
                }
            ) else { continue }
            observers.append(observer)
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        }
        observersInstalled = observers.count
    }

    func stop() {
        guard startedHostTime != nil, stoppedHostTime == nil else { return }
        stoppedHostTime = Self.hostTime()
        for observer in observers {
            CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes)
            CFRunLoopObserverInvalidate(observer)
        }
        observers.removeAll()
        previous = nil
    }

    private func record(_ activity: CFRunLoopActivity, side: String) {
        observerCallbacks += 1
        let now = Self.hostTime()
        guard now.isFinite else {
            invalidHostClockReadings += 1
            previous = nil
            return
        }
        var cpu = timespec()
        let nanoseconds: UInt64?
        if clock_gettime(CLOCK_THREAD_CPUTIME_ID, &cpu) == 0 {
            nanoseconds = UInt64(cpu.tv_sec) * 1_000_000_000 + UInt64(cpu.tv_nsec)
        } else {
            failedCPUClockReadings += 1
            nanoseconds = nil
        }
        let current = Point(activity: activity.rawValue, observer: side, hostTime: now, threadCPUNanoseconds: nanoseconds)
        defer { previous = current }
        guard let previous, now - previous.hostTime >= minimumInterval else { return }
        guard intervals.count < intervalLimit else {
            droppedIntervals += 1
            return
        }
        intervals.append(Interval(start: previous, end: current))
    }

    func write(to output: URL, pid: Int32, windowID: UInt32, streamFrameLimit: Int,
               streamFrames: [StreamFrame], omittedStreamFrames: Int) throws {
        let report = Report(ownedProcessID: pid, ownedWindowID: windowID,
                            startedHostTime: startedHostTime, stoppedHostTime: stoppedHostTime,
                            observersInstalled: observersInstalled, minimumIntervalSeconds: minimumInterval,
                            intervalLimit: intervalLimit, streamFrameLimit: streamFrameLimit,
                            observerCallbacks: observerCallbacks, droppedIntervals: droppedIntervals,
                            invalidHostClockReadings: invalidHostClockReadings,
                            failedCPUClockReadings: failedCPUClockReadings,
                            omittedStreamFrames: omittedStreamFrames, intervals: intervals, streamFrames: streamFrames)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(report).write(to: output.appendingPathComponent("runloop-telemetry.json"), options: .atomic)
    }
}
