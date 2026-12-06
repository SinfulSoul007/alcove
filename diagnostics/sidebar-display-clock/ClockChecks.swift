import Foundation
@main struct ClockChecks {
    static func main() {
        var checks=0, failures=0
        func check(_ value:Bool,_ name:String) { checks += 1; if !value { failures += 1 }; print("\(value ? "PASS" : "FAIL"): \(name)") }
        var clock=SlideClock()
        let first=clock.begin(from:0,to:1,start:10,duration:0.28)!
        check(clock.sample(first,at:9)?.value == 0,"A pre-start display tick cannot move the page backwards")
        check(abs((clock.sample(first,at:10.14)?.value ?? -1)-0.5)<0.000001,"Display timestamps advance the actual slide at its declared linear rate")
        check(clock.sample(first,at:10.28)?.complete == true && clock.sample(first,at:30)?.value == 1,"A late display tick ends at the exact destination")
        check(clock.sample(first,at:.nan) == nil,"An invalid display timestamp cannot create invalid view geometry")
        let second=clock.begin(from:0.5,to:0,start:10.14,duration:0.28)!
        check(clock.finish(first) == nil,"A replaced animation's fallback cannot finish its successor")
        check(clock.sample(second,at:10.14)?.value == 0.5,"A replacement starts from its current visible position")
        check(clock.finish(second) == 0,"An offscreen fallback reaches its own exact destination")
        check(clock.sample(second,at:11) == nil && clock.finish(second) == nil,"A completed slide cannot publish a second terminal update")
        let cancelled=clock.begin(from:1,to:0,start:20,duration:0.28)!
        clock.cancel()
        check(clock.finish(cancelled) == nil,"Cancelling a display link also revokes its queued fallback")
        check(clock.begin(from:0,to:1,start:0,duration:0) == nil,"Zero duration cannot create an unfinished display-clock transition")
        check(clock.begin(from:.nan,to:1,start:0,duration:0.28) == nil,"Invalid positions cannot enter the display-clock state")
        check(clock.begin(from:0,to:1,start:.infinity,duration:0.28) == nil,"An invalid start clock cannot arm a transition")
        var immediate=SlideClock()
        let hiding=immediate.request(from:0,to:1,start:40,duration:0.28)!
        let reversal=immediate.request(from:0,to:0,start:40.001,duration:0.28)
        check(reversal == nil,"An immediate reversal at the visible endpoint needs no new animation")
        check(immediate.sample(hiding,at:40.1) == nil && immediate.finish(hiding) == nil,
              "An immediate reversal revokes the old link and offscreen fallback before its first tick")
        print("\(checks) clock checks, \(failures) failures");exit(failures == 0 ? 0 : 1)
    }
}
