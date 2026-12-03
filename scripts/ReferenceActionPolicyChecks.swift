import Foundation
import CoreGraphics
@main struct ReferenceActionPolicyChecks {
    static func main() {
        let cases: [(String, Int32, Bool?, Bool, Bool)] = [
            ("explicit-enabled-supported", 0, true, true, true),
            ("explicit-disabled-supported-rejected", 0, false, true, false),
            ("explicit-disabled-no-action-rejected", 0, false, false, false),
            ("missing-enabled-failure-supported", -25200, nil, true, true),
            ("unsupported-enabled-attribute-supported", -25205, nil, true, true),
            ("missing-enabled-without-press-rejected", -25200, nil, false, false),
            ("missing-enabled-unknown-error-rejected", -25204, nil, true, false),
            ("malformed-success-no-boolean-rejected", 0, nil, true, false),
            ("error-with-contradictory-value-rejected", -25200, true, true, false),
            ("enabled-without-press-rejected", 0, true, false, false),
        ]
        var failures = 0
        for (name,status,value,press,wanted) in cases {
            let good = referenceCustomButtonMayPress(enabledStatus: status, enabledValue: value, supportedPress: press, enabledValueAbsent: value == nil) == wanted
            print(good ? "PASS:" : "FAIL:",name)
            if !good { failures += 1 }
        }
        let malformed = referenceCustomButtonMayPress(enabledStatus: -25200, enabledValue: nil, supportedPress: true, enabledValueAbsent: false)
        print(!malformed ? "PASS:" : "FAIL:", "missing-error-with-raw-payload-rejected"); if malformed { failures += 1 }
        let rows: [(String,[String],[Int],Bool)] = [
            ("exact-combined-row",["uBlock Origin  1.77.4 · Developer"],[1],true),
            ("exact-split-row",["uBlock Origin","1.77.4 · Developer"],[1],true),
            ("longer-version-rejected",["uBlock Origin 1.77.40 · Developer"],[1],false),
            ("disabled-original-rejected",["uBlock Origin 1.77.4 · Developer"],[0],false),
            ("neighbor-toggle-rejected",["uBlock Origin 1.77.4 · Developer","Other extension"],[0,1],false),
            ("unrelated-fields-rejected",["uBlock Origin","Some other version1.77.4","Developer"],[1],false),
        ]
        for (name,values,toggles,wanted) in rows {
            let good = referenceOriginalRowMatches(textValues: values, toggleValues: toggles) == wanted
            print(good ? "PASS:" : "FAIL:",name); if !good { failures += 1 }
        }
        let win = CGRect(x:102,y:41,width:820,height:640)
        let geometry: [(String,CGRect,CGRect,CGPoint?)] = [
            ("observed-icon-center",CGRect(x:851,y:257,width:24,height:24),win,CGPoint(x:863,y:269)),
            ("off-window-rejected",CGRect(x:951,y:257,width:24,height:24),win,nil),
            ("partially-clipped-rejected",CGRect(x:910,y:257,width:24,height:24),win,nil),
            ("empty-icon-rejected",CGRect(x:851,y:257,width:0,height:24),win,nil),
            ("negative-icon-width-rejected",CGRect(x:851,y:257,width:-24,height:24),win,nil),
            ("negative-window-width-rejected",CGRect(x:851,y:257,width:24,height:24),CGRect(x:922,y:41,width:-820,height:640),nil),
            ("nonfinite-icon-rejected",CGRect(x:Double.nan,y:257,width:24,height:24),win,nil),
            ("oversized-control-rejected",CGRect(x:200,y:100,width:500,height:24),win,nil),
            ("non-settings-sized-window-rejected",CGRect(x:5,y:5,width:24,height:24),CGRect(x:0,y:0,width:40,height:40),nil),
        ]
        for (name,button,window,wanted) in geometry {
            let good = referenceOwnedButtonCenter(button:button,window:window) == wanted
            print(good ? "PASS:" : "FAIL:",name);if !good { failures += 1 }
        }
        let expected = ReferenceWindowCandidate(layer:0,pid:1696,windowID:41,frame:win,alpha:1)
        let foreign = ReferenceWindowCandidate(layer:0,pid:2000,windowID:90,frame:win,alpha:1)
        let full = ReferenceWindowCandidate(layer:20,pid:360,windowID:6,frame:CGRect(x:0,y:0,width:1024,height:768),alpha:1)
        let clear = ReferenceWindowCandidate(layer:0,pid:2000,windowID:90,frame:win,alpha:0)
        let away = ReferenceWindowCandidate(layer:0,pid:2000,windowID:90,frame:CGRect(x:0,y:0,width:100,height:100),alpha:1)
        let wrong = ReferenceWindowCandidate(layer:0,pid:1696,windowID:99,frame:win,alpha:1)
        let stacks:[(String,[ReferenceWindowCandidate],Bool)] = [
            ("observed-layer20-does-not-replace-normal-window",[full,expected],true),
            ("covering-foreign-normal-window-rejected",[foreign,expected],false),
            ("foreign-normal-behind-owned-window-allowed",[expected,foreign],true),
            ("same-pid-wrong-window-rejected",[wrong,expected],false),
            ("off-point-window-ignored",[away,expected],true),
            ("transparent-window-ignored",[clear,expected],true),
            ("no-normal-window-rejected",[full],false),
        ]
        for (name,windows,wanted) in stacks {
            let selected = referenceNormalWindowAtPoint(windows,point:CGPoint(x:863,y:269))
            let matches = selected?.pid == 1696 && selected?.windowID == 41
            let good = matches == wanted
            print(good ? "PASS:" : "FAIL:",name);if !good { failures += 1 }
        }
        let clickCases:[(String,CGEventType)] = [("single-click-press",.leftMouseDown),("single-click-release",.leftMouseUp)]
        for (name,type) in clickCases {
            let event = referenceSingleClickEvent(type:type,point:CGPoint(x:863,y:269))
            let good = event?.type == type && event?.getIntegerValueField(.mouseEventClickState) == 1 && event?.location == CGPoint(x:863,y:269)
            print(good ? "PASS:" : "FAIL:",name);if !good { failures += 1 }
        }
        print("Reference action/row/geometry/window/event checks:", cases.count + rows.count + geometry.count + stacks.count + clickCases.count + 1 - failures, "pass;", failures, "fail")
        exit(failures == 0 ? 0 : 1)
    }
}
