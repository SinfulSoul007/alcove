import Foundation
import CoreGraphics

/// The SDK returns Chromium rectangles relative to a top-left origin.
/// Keep both native surfaces inside the existing pane, including after resize.
enum BrowserDeveloperToolsGeometry {
    static func frames(page:CGRect,tools:CGRect,in bounds:CGRect,flipped:Bool)->(page:CGRect,tools:CGRect)? {
        func finite(_ r:CGRect)->Bool {
            [r.origin.x,r.origin.y,r.size.width,r.size.height].allSatisfy(\.isFinite) && r.width>=0 && r.height>=0
        }
        guard finite(bounds),bounds.width>0,bounds.height>0,finite(page),finite(tools) else{return nil}
        // The public adapter constructs gfx::Rect from NSSize: positive
        // fractional point dimensions truncate to the integral SDK viewport.
        let container=CGRect(x:0,y:0,width:bounds.width.rounded(.towardZero),height:bounds.height.rounded(.towardZero))
        // Chromium158 ApplyDevToolsContentsResizingStrategy deliberately gives
        // DevTools the entire viewport; the smaller inspected page overlays it.
        // Cropping this native view would break its internal pane coordinates.
        guard container.width>0,container.height>0,page.minX>=0,page.minY>=0,page.maxX<=container.maxX,page.maxY<=container.maxY,
              tools==container else{return nil}
        func convert(_ r:CGRect)->CGRect {
            CGRect(x:bounds.minX+r.minX,y:flipped ? bounds.minY+r.minY : bounds.maxY-r.maxY,width:r.width,height:r.height)
        }
        return (convert(page),convert(tools))
    }
}
