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
        let menu=ReferencePopupAncestor(role:"AXMenu",pid:1432,frame:CGRect(x:798,y:264,width:220,height:58))
        let item=ReferencePopupAncestor(role:"AXMenuItem",pid:1432,frame:CGRect(x:798,y:293,width:220,height:24))
        let app=ReferencePopupAncestor(role:"AXApplication",pid:1432,frame:.zero)
        let focused=ReferencePopupAncestor(role:"AXWindow",pid:1432,frame:win)
        let bar=ReferencePopupAncestor(role:"AXMenuBarItem",pid:1432,frame:.zero)
        let other=ReferencePopupAncestor(role:"AXApplication",pid:2000,frame:.zero)
        let point=CGPoint(x:863,y:269)
        let popupCases:[(String,[ReferencePopupAncestor],Int32,CGPoint,Int?)]=[
            ("observed-More-hit-detached-menu",[menu,app],1432,point,0),
            ("observed-item-parent-owned-menu",[item,menu,app],1432,CGPoint(x:895,y:305),1),
            ("unchanged-Settings-focus-is-not-menu",[focused,app],1432,point,nil),
            ("foreign-application-ancestor-rejected",[menu,other],1432,point,nil),
            ("wrong-expected-PID-rejected",[menu,app],2000,point,nil),
            ("menubar-menu-rejected",[menu,bar,app],1432,point,nil),
            ("window-parented-unrelated-menu-rejected",[menu,focused,app],1432,point,nil),
            ("off-point-menu-rejected",[menu,app],1432,CGPoint(x:20,y:20),nil),
            ("nonfinite-point-rejected",[menu,app],1432,CGPoint(x:Double.nan,y:269),nil),
            ("negative-menu-width-rejected",[ReferencePopupAncestor(role:"AXMenu",pid:1432,frame:CGRect(x:798,y:264,width:-220,height:58)),app],1432,point,nil),
            ("nonfinite-menu-frame-rejected",[ReferencePopupAncestor(role:"AXMenu",pid:1432,frame:CGRect(x:Double.nan,y:264,width:220,height:58)),app],1432,point,nil),
            ("missing-owned-application-rejected",[menu],1432,point,nil),
            ("ambiguous-nested-menu-rejected",[menu,menu,app],1432,point,nil),
            ("empty-hit-chain-rejected",[],1432,point,nil),
            ("invalid-owner-PID-rejected",[menu,app],0,point,nil),
        ]
        for (name,chain,pid,point,wanted) in popupCases {
            let good=referenceOwnedPopupMenuIndex(chain,expectedPID:pid,point:point)==wanted
            print(good ? "PASS:" : "FAIL:",name);if !good { failures += 1 }
        }
        let folderCases:[(String,Int32,Int32,Int32,String,Bool,Bool,ReferenceFolderFocusedWindow,Bool)]=[
            ("observed-owned-attached-sheet-focus",1539,1539,1539,"AXSheet",true,true,.sheet,true),
            ("owned-picker-focus-retained",1539,1539,1539,"AXSheet",true,true,.panel,true),
            ("unrelated-focused-window-rejected",1539,1539,1539,"AXSheet",true,true,.other,false),
            ("foreign-sheet-PID-rejected",1539,1539,2000,"AXSheet",true,true,.sheet,false),
            ("foreign-panel-PID-rejected",1539,2000,1539,"AXSheet",true,true,.sheet,false),
            ("wrong-sheet-role-rejected",1539,1539,1539,"AXWindow",true,true,.sheet,false),
            ("unrelated-sheet-parent-rejected",1539,1539,1539,"AXSheet",false,true,.sheet,false),
            ("unrelated-sheet-window-link-rejected",1539,1539,1539,"AXSheet",true,false,.sheet,false),
            ("invalid-folder-owner-rejected",0,0,0,"AXSheet",true,true,.sheet,false),
        ]
        for (name,owner,panel,sheet,role,parent,window,focus,wanted) in folderCases {
            let good=referenceOwnedFolderFocus(expectedPID:owner,panelPID:panel,sheetPID:sheet,sheetRole:role,
                parentIsPanel:parent,windowIsPanel:window,focused:focus)==wanted
            print(good ? "PASS:" : "FAIL:",name);if !good { failures += 1 }
        }
        // Role/PID/window identity are observed; 220 is a representative bounded
        // subtree size. The native run must still enforce the actual 250 limit.
        let promptCases:[(String,String,Int32,Bool,Int,Bool,Bool)]=[
            ("observed-expected-window-prompt", "AXWindow",1582,true,220,true,true),
            ("bounded-owned-group-retained", "AXGroup",1582,false,20,true,true),
            ("other-window-rejected", "AXWindow",1582,false,220,true,false),
            ("foreign-prompt-owner-rejected", "AXWindow",2000,true,220,true,false),
            ("oversized-ancestor-rejected", "AXWindow",1582,true,251,true,false),
            ("incomplete-ancestor-rejected", "AXWindow",1582,true,220,false,false),
            ("application-scope-rejected", "AXApplication",1582,false,220,true,false),
            ("empty-ancestor-rejected", "AXWindow",1582,true,0,true,false),
        ]
        for (name,role,pid,sameWindow,count,complete,wanted) in promptCases {
            let good=referenceOriginalPromptAncestor(role:role,pid:pid,expectedPID:1582,isExpectedWindow:sameWindow,descendants:count,complete:complete)==wanted
            print(good ? "PASS:" : "FAIL:",name);if !good { failures += 1 }
        }
        let addGeometry:[(String,CGRect,CGPoint?)]=[
            ("observed-wide-Add-center",CGRect(x:589,y:439,width:114,height:28),CGPoint(x:646,y:453)),
            ("off-window-Add-rejected",CGRect(x:890,y:439,width:114,height:28),nil),
            ("negative-Add-width-rejected",CGRect(x:589,y:439,width:-114,height:28),nil),
            ("nonfinite-Add-rejected",CGRect(x:Double.nan,y:439,width:114,height:28),nil),
            ("oversized-Add-rejected",CGRect(x:300,y:439,width:500,height:28),nil),
            ("narrow-non-Add-control-rejected",CGRect(x:589,y:439,width:12,height:28),nil),
            ("short-non-Add-control-rejected",CGRect(x:589,y:439,width:114,height:10),nil),
        ]
        for (name,button,wanted) in addGeometry {
            let good=referenceOriginalAddPoint(button:button,window:win)==wanted
            print(good ? "PASS:" : "FAIL:",name);if !good { failures += 1 }
        }
        let profileViewport=CGRect(x:318,y:93,width:604,height:588)
        let originalRow=CGRect(x:344,y:325,width:535,height:44)
        let originalLabel=CGRect(x:392,y:330,width:413,height:17)
        let originalToggle=CGRect(x:817,y:340,width:26,height:15)
        let rowPoints:[(String,CGRect,CGRect,CGRect,CGRect,CGPoint?)]=[
            ("visible-original-label-center",originalRow,originalLabel,originalToggle,profileViewport,CGPoint(x:598.5,y:338.5)),
            ("restored-offscreen-row-rejected",originalRow.offsetBy(dx:0,dy:1125),originalLabel.offsetBy(dx:0,dy:1125),originalToggle.offsetBy(dx:0,dy:1125),profileViewport,nil),
            ("partially-clipped-row-rejected",originalRow,originalLabel,originalToggle,CGRect(x:318,y:340,width:604,height:341),nil),
            ("toggle-covering-label-point-rejected",originalRow,originalLabel,CGRect(x:585,y:332,width:26,height:15),profileViewport,nil),
            ("label-outside-row-rejected",originalRow,originalLabel.offsetBy(dx:0,dy:60),originalToggle,profileViewport,nil),
            ("foreign-viewport-rejected",originalRow,originalLabel,originalToggle,CGRect(x:0,y:0,width:1200,height:800),nil),
            ("nonfinite-row-rejected",CGRect(x:Double.nan,y:325,width:535,height:44),originalLabel,originalToggle,profileViewport,nil),
            ("negative-row-width-rejected",CGRect(x:344,y:325,width:-535,height:44),originalLabel,originalToggle,profileViewport,nil),
        ]
        for (name,row,label,toggle,viewport,wanted) in rowPoints {
            let good=referenceOriginalRowPoint(row:row,label:label,toggle:toggle,viewport:viewport,window:win)==wanted
            print(good ? "PASS:" : "FAIL:",name);if !good { failures += 1 }
        }
        let installedID=String(repeating:"a",count:32),dashboardURL="chrome-extension://"+String(repeating:"a",count:32)+"/dashboard.html"
        let dashboardCases:[(String,String,String,Bool)]=[
            ("dashboard-before-pane",dashboardURL,installedID,true),
            ("source-ready-settings-pane",dashboardURL+"#settings.html",installedID,true),
            ("source-my-filters-pane",dashboardURL+"#1p-filters.html",installedID,true),
            ("foreign-extension-dashboard-rejected",dashboardURL, String(repeating:"b",count:32),false),
            ("dashboard-query-rejected",dashboardURL+"?other=true#settings.html",installedID,false),
            ("dashboard-credentials-rejected","chrome-extension://user@"+installedID+"/dashboard.html",installedID,false),
            ("other-dashboard-path-rejected",dashboardURL.replacingOccurrences(of:"/dashboard.html",with:"/nested/dashboard.html"),installedID,false),
            ("unknown-dashboard-pane-rejected",dashboardURL+"#other.html",installedID,false),
            ("encoded-dashboard-pane-rejected",dashboardURL+"#%73ettings.html",installedID,false),
            ("invalid-installed-ID-rejected","chrome-extension://invalid/dashboard.html","invalid",false),
        ]
        for (name,url,id,wanted) in dashboardCases {
            let good=referenceOriginalDashboardURL(url,installedID:id)==wanted
            print(good ? "PASS:" : "FAIL:",name);if !good { failures += 1 }
        }
        let wheelCases:[(String,CGPoint,Int32,Bool)]=[
            ("normal-down-pixel-wheel",CGPoint(x:620,y:387),-440,true),
            ("normal-up-pixel-wheel",CGPoint(x:620,y:387),440,true),
            ("zero-wheel-rejected",CGPoint(x:620,y:387),0,false),
            ("excessive-wheel-rejected",CGPoint(x:620,y:387),2000,false),
            ("nonfinite-wheel-point-rejected",CGPoint(x:Double.nan,y:387),-440,false),
        ]
        for (name,point,delta,wanted) in wheelCases {
            let event=referencePixelScrollEvent(point:point,delta:delta)
            let good=(event != nil)==wanted && (!wanted || (event?.type == .scrollWheel && event?.location==point && event?.getIntegerValueField(.scrollWheelEventPointDeltaAxis1)==Int64(delta) && event?.getIntegerValueField(.scrollWheelEventIsContinuous)==1))
            print(good ? "PASS:" : "FAIL:",name);if !good { failures += 1 }
        }
        let scrollStatuses:[(String,Int32,Bool,Bool)]=[
            ("observed-advertised-scroll-attribute-unsupported",-25205,true,true),
            ("advertised-scroll-action-unsupported",-25206,true,true),
            ("unadvertised-scroll-not-a-fallback",-25205,false,false),
            ("successful-scroll-no-fallback",0,true,false),
            ("cannot-complete-scroll-rejected",-25204,true,false),
            ("general-scroll-failure-rejected",-25200,true,false),
        ]
        for (name,status,advertised,wanted) in scrollStatuses {
            let good=referenceWheelFallback(status:status,advertised:advertised)==wanted
            print(good ? "PASS:" : "FAIL:",name);if !good { failures += 1 }
        }
        let welcomeWindow=CGRect(x:0,y:41,width:1024,height:677),skipButton=CGRect(x:139,y:648,width:60,height:36)
        let welcomeCases:[(String,CGRect,CGRect,Bool)]=[
            ("actual-current-source-heading",CGRect(x:32,y:205,width:368,height:33),skipButton,true),
            ("actual-faded-next-heading-rejected",CGRect(x:32,y:557,width:368,height:33),skipButton,false),
            ("actual-hidden-outro-rejected",CGRect(x:32,y:7373,width:368,height:65),skipButton,false),
            ("offwindow-welcome-button-rejected",CGRect(x:32,y:205,width:368,height:33),skipButton.offsetBy(dx:1000,dy:0),false),
            ("top-unrelated-button-rejected",CGRect(x:32,y:205,width:368,height:33),skipButton.offsetBy(dx:0,dy:-400),false),
            ("right-preview-title-rejected",CGRect(x:600,y:205,width:368,height:33),skipButton,false),
        ]
        for (name,heading,button,wanted) in welcomeCases {
            let good=referenceWelcomeControl(heading:heading,button:button,window:welcomeWindow)==wanted
            print(good ? "PASS:" : "FAIL:",name);if !good { failures += 1 }
        }
        let welcomeSelections:[(String,[(Int,CGFloat)],Int?)]=[
            ("current-and-204px-next-peek",[(18,205),(19,409)],18),
            ("single-current-heading",[(18,205)],18),
            ("previous-still-visible-remains-first",[(17,100),(18,205)],17),
            ("duplicate-current-heading-rejected",[(18,205),(18,205),(19,409)],nil),
            ("source-and-geometric-order-disagree",[(18,409),(19,205)],nil),
            ("nonfinite-heading-selection-rejected",[(18,.nan)],nil),
            ("empty-heading-selection-rejected",[],nil),
        ]
        for (name,values,wanted) in welcomeSelections {
            let good=referenceWelcomeHeadingIndex(values)==wanted
            print(good ? "PASS:" : "FAIL:",name);if !good { failures += 1 }
        }
        let pageButtons:[(String,String,Int32,Bool,Bool?,Int32,[String],Bool)]=[
            ("observed-Myfilters-no-press-actions","AXButton",0,true,true,0,["AXShowMenu","AXScrollToVisible"],true),
            ("owned-page-button-no-actions","AXButton",0,true,true,0,[],true),
            ("disabled-page-button-rejected","AXButton",0,true,false,0,["AXShowMenu"],false),
            ("missing-enabled-page-button-rejected","AXButton",-25205,false,nil,0,["AXShowMenu"],false),
            ("nonboolean-enabled-page-button-rejected","AXButton",0,false,true,0,["AXShowMenu"],false),
            ("foreign-role-not-page-button","AXUnknown",0,true,true,0,["AXShowMenu"],false),
            ("unrecognized-page-action-rejected","AXButton",0,true,true,0,["AXDelete"],false),
            ("unavailable-page-actions-rejected","AXButton",0,true,true,-25200,[],false),
            ("real-press-not-HID-fallback","AXButton",0,true,true,0,["AXPress"],false),
            ("duplicate-page-action-rejected","AXButton",0,true,true,0,["AXShowMenu","AXShowMenu"],false),
        ]
        for (name,role,enabledStatus,isBoolean,enabled,actionStatus,names,wanted) in pageButtons {
            let good=referencePageButtonFallback(role:role,enabledStatus:enabledStatus,isBoolean:isBoolean,enabled:enabled,actionsStatus:actionStatus,names:names)==wanted
            print(good ? "PASS:" : "FAIL:",name);if !good { failures += 1 }
        }
        let headerTitle=CGRect(x:416,y:138,width:413,height:21),headerVersion=CGRect(x:416,y:160,width:413,height:15),headerToggle=CGRect(x:841,y:150,width:26,height:15)
        let headerCases:[(String,CGRect,CGRect,CGRect,CGPoint?)]=[
            ("observed-native-original-header-toggle",headerTitle,headerVersion,headerToggle,CGPoint(x:854,y:157.5)),
            ("pin-control-not-header",headerTitle,headerVersion,headerToggle.offsetBy(dx:0,dy:290),nil),
            ("incognito-control-not-header",headerTitle,headerVersion,headerToggle.offsetBy(dx:0,dy:336),nil),
            ("text-overlap-toggle-rejected",headerTitle,headerVersion,headerToggle.offsetBy(dx:-300,dy:0),nil),
            ("offwindow-header-toggle-rejected",headerTitle,headerVersion,headerToggle.offsetBy(dx:200,dy:0),nil),
            ("different-column-version-rejected",headerTitle,headerVersion.offsetBy(dx:14,dy:0),headerToggle,nil),
            ("unrelated-lower-version-rejected",headerTitle,headerVersion.offsetBy(dx:0,dy:40),headerToggle,nil),
            ("nonfinite-header-toggle-rejected",headerTitle,headerVersion,CGRect(x:Double.nan,y:150,width:26,height:15),nil),
            ("oversized-header-control-rejected",headerTitle,headerVersion,CGRect(x:841,y:150,width:80,height:15),nil),
            ("foreign-header-title-rejected",headerTitle.offsetBy(dx:-500,dy:0),headerVersion,headerToggle,nil),
        ]
        for (name,title,version,toggle,wanted) in headerCases {
            let good=referenceOriginalHeaderPoint(title:title,version:version,toggle:toggle,window:win)==wanted
            print(good ? "PASS:" : "FAIL:",name);if !good { failures += 1 }
        }
        print("Reference action/row/geometry/window/event/popup/folder/prompt checks:", cases.count + rows.count + geometry.count + stacks.count + clickCases.count + popupCases.count + folderCases.count + promptCases.count + addGeometry.count + rowPoints.count + dashboardCases.count + wheelCases.count + scrollStatuses.count + welcomeCases.count + welcomeSelections.count + pageButtons.count + headerCases.count + 1 - failures, "pass;", failures, "fail")
        exit(failures == 0 ? 0 : 1)
    }
}
