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
        print("Reference action/row/geometry checks:", cases.count + rows.count + geometry.count + 1 - failures, "pass;", failures, "fail")
        exit(failures == 0 ? 0 : 1)
    }
}
