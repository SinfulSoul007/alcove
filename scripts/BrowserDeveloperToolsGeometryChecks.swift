import Foundation
import CoreGraphics

@main struct BrowserDeveloperToolsGeometryChecks {
    static func main() {
        var checks=0,failures=0
        func check(_ condition:Bool,_ name:String){checks+=1;if !condition{failures+=1};print("\(condition ? "PASS":"FAIL"): \(name)")}
        let bounds=CGRect(x:10,y:20,width:800,height:600)
        let page=CGRect(x:0,y:0,width:800,height:400), tools=CGRect(x:0,y:0,width:800,height:600)
        let bottom=BrowserDeveloperToolsGeometry.frames(page:page,tools:tools,in:bounds,flipped:false)
        check(bottom?.page==CGRect(x:10,y:220,width:800,height:400),"A bottom dock preserves the website above it in AppKit coordinates")
        check(bottom?.tools==bounds,"A bottom dock keeps the full native developer viewport behind the page")
        let right=BrowserDeveloperToolsGeometry.frames(page:CGRect(x:0,y:0,width:500,height:600),tools:CGRect(x:0,y:0,width:800,height:600),in:bounds,flipped:false)
        check(right?.page==CGRect(x:10,y:20,width:500,height:600) && right?.tools==bounds,"A right dock leaves both views inside their original pane")
        let flipped=BrowserDeveloperToolsGeometry.frames(page:page,tools:tools,in:bounds,flipped:true)
        check(flipped?.page==CGRect(x:10,y:20,width:800,height:400) && flipped?.tools==bounds,"A flipped host retains the SDK's top-left convention")
        check(BrowserDeveloperToolsGeometry.frames(page:page,tools:CGRect(x:0,y:400,width:CGFloat.infinity,height:200),in:bounds,flipped:false)==nil,"Nonfinite SDK rectangles cannot reach native frame setters")
        check(BrowserDeveloperToolsGeometry.frames(page:CGRect(x:-1,y:0,width:800,height:400),tools:tools,in:bounds,flipped:false)==nil,"A page outside its original pane is refused")
        check(BrowserDeveloperToolsGeometry.frames(page:page,tools:CGRect(x:0,y:400,width:801,height:200),in:bounds,flipped:false)==nil,"Developer Tools cannot extend beyond its original pane")
        check(BrowserDeveloperToolsGeometry.frames(page:page,tools:CGRect(x:0,y:300,width:800,height:300),in:bounds,flipped:false)==nil,"A cropped developer viewport is refused rather than given incorrect frontend coordinates")
        check(BrowserDeveloperToolsGeometry.frames(page:page,tools:tools,in:.zero,flipped:false)==nil,"An empty unmounted host has no layout")
        check(BrowserDeveloperToolsGeometry.frames(page:page,tools:.zero,in:bounds,flipped:false)==nil,"An absent developer surface cannot shrink the website")
        check(BrowserDeveloperToolsGeometry.frames(page:CGRect(x:0,y:0,width:0,height:600),tools:CGRect(origin:.zero,size:bounds.size),in:bounds,flipped:false)?.page.width==0,"A narrow native dock may legitimately hide the page's width")
        check(BrowserDeveloperToolsGeometry.frames(page:CGRect(x:0,y:0,width:800,height:0),tools:CGRect(origin:.zero,size:bounds.size),in:bounds,flipped:false)?.page.height==0,"A short native dock may legitimately hide the page's height")
        check(BrowserDeveloperToolsGeometry.frames(page:.zero,tools:CGRect(origin:.zero,size:bounds.size),in:bounds,flipped:false)?.page.size == CGSize.zero,"The SDK may explicitly hide the inspected content while retaining Developer Tools")
        let fractional=BrowserDeveloperToolsGeometry.frames(page:page,tools:CGRect(x:0,y:0,width:800,height:600),in:CGRect(x:10,y:20,width:800.75,height:600.5),flipped:false)
        check(fractional?.tools==CGRect(x:10,y:20.5,width:800,height:600) && fractional?.page==CGRect(x:10,y:220.5,width:800,height:400),"Fractional host dimensions preserve the SDK's truncated full viewport and top alignment")
        print("Developer Tools geometry: \(checks) checks, \(failures) failures")
        exit(failures==0 ? 0:1)
    }
}
