import Foundation
import Combine

/// Disposable diagnostic only. Publisher callbacks do not read or mutate observed state.
@MainActor final class StartupTrace {
    static var current:StartupTrace?
    private var subscriptions:[ObjectIdentifier:AnyCancellable] = [:]
    private var perLabel:[String:Int] = [:]
    private(set) var records:[[String:Any]] = []
    private(set) var dropped = 0
    private(set) var phase = "initial"
    private var recording = true
    private let began = ProcessInfo.processInfo.systemUptime

    func enter(_ phase:String) {
        self.phase = phase
        mark("phase")
    }
    func observe<O:ObservableObject>(_ object:O,label:String) where O.ObjectWillChangePublisher == ObservableObjectPublisher {
        let id = ObjectIdentifier(object)
        guard recording,subscriptions[id] == nil else { return }
        subscriptions[id] = object.objectWillChange.sink { [weak self] _ in
            MainActor.assumeIsolated { self?.mark("willChange:"+label,stack:true) }
        }
        mark("observe:"+label)
    }
    func mark(_ kind:String,stack:Bool = false) {
        guard recording else { return }
        let key = phase+":"+kind,count = perLabel[key,default:0]
        guard records.count<240,count<12 else { dropped += 1;return }
        perLabel[key] = count+1
        var r:[String:Any] = ["index":records.count,"phase":phase,"kind":kind,
            "milliseconds":(ProcessInfo.processInfo.systemUptime-began)*1000,"mainThread":Thread.isMainThread]
        if stack && count<3 { r["stack"] = Array(Thread.callStackSymbols.prefix(32)) }
        records.append(r)
        if let data = try? JSONSerialization.data(withJSONObject:r,options:[.sortedKeys]),
           let text = String(data:data,encoding:.utf8) { print("STARTUP_TRACE",text) }
    }
    func stop() {
        mark("stop")
        recording = false
        subscriptions.values.forEach { $0.cancel() }
        subscriptions.removeAll()
        Self.current = nil
    }
}
