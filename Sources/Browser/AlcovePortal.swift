import SwiftUI

struct AlcovePortal: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path(); let w = rect.width; let h = rect.height
        p.move(to: CGPoint(x: w * 0.2, y: h * 0.88)); p.addLine(to: CGPoint(x: w * 0.2, y: h * 0.42))
        p.addCurve(to: CGPoint(x: w * 0.8, y: h * 0.42), control1: CGPoint(x: w * 0.2, y: -h * 0.02), control2: CGPoint(x: w * 0.8, y: -h * 0.02))
        p.addLine(to: CGPoint(x: w * 0.8, y: h * 0.88))
        return p.offsetBy(dx: rect.minX, dy: rect.minY)
    }
}
