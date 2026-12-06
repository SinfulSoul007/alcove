import Foundation

/// The diagnostic's real display driver uses this state for ticks and fallback.
/// A terminal callback carries a ticket, so replacement revokes old work.
struct SlideClock {
    struct Sample { let value:Double; let complete:Bool }
    private struct Transition { let ticket:UInt64, from:Double, to:Double, start:Double, duration:Double }
    private var serial:UInt64 = 0
    private var transition:Transition?
    mutating func begin(from:Double,to:Double,start:Double,duration:Double) -> UInt64? {
        cancel()
        guard from.isFinite,to.isFinite,start.isFinite,duration.isFinite,duration>0 else { return nil }
        transition=Transition(ticket:serial,from:from,to:to,start:start,duration:duration)
        return serial
    }
    mutating func request(from:Double,to:Double,start:Double,duration:Double) -> UInt64? {
        // Even an already-visible destination revokes an earlier queued move.
        guard from != to else { cancel();return nil }
        return begin(from:from,to:to,start:start,duration:duration)
    }
    func sample(_ ticket:UInt64,at timestamp:Double) -> Sample? {
        guard let t=transition,t.ticket==ticket,timestamp.isFinite else { return nil }
        if timestamp>=t.start+t.duration { return Sample(value:t.to,complete:true) }
        let progress=max(0,min(1,(timestamp-t.start)/t.duration))
        return Sample(value:t.from+(t.to-t.from)*progress,complete:false)
    }
    mutating func finish(_ ticket:UInt64) -> Double? {
        guard let t=transition,t.ticket==ticket else { return nil }
        transition=nil;return t.to
    }
    mutating func cancel() { serial &+= 1;transition=nil }
}
