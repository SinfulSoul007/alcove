import Foundation
import CoreGraphics
func referenceCustomButtonMayPress(enabledStatus: Int32, enabledValue: Bool?, supportedPress: Bool, enabledValueAbsent: Bool) -> Bool {
    guard supportedPress else { return false }
    if enabledStatus == 0 { return !enabledValueAbsent && enabledValue == true }
    return [-25200, -25205].contains(enabledStatus) && enabledValueAbsent && enabledValue == nil
}

func referenceOriginalRowMatches(textValues: [String], toggleValues: [Int]) -> Bool {
    let values = Set(textValues.map { $0.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ") })
    return toggleValues == [1] && (values.contains("uBlock Origin 1.77.4 · Developer") ||
        values.contains("uBlock Origin") && values.contains("1.77.4 · Developer"))
}

func referenceOwnedButtonCenter(button: CGRect, window: CGRect) -> CGPoint? {
    let values = [button.origin.x,button.origin.y,button.size.width,button.size.height,window.origin.x,window.origin.y,window.size.width,window.size.height]
    guard values.allSatisfy({$0.isFinite}),window.size.width>=400,window.size.height>=300,
          button.size.width>=12,button.size.width<=48,button.size.height>=12,button.size.height<=48,
          window.insetBy(dx:2,dy:2).contains(button) else { return nil }
    return CGPoint(x:button.midX,y:button.midY)
}

struct ReferenceWindowCandidate {
    let layer: Int
    let pid: Int32
    let windowID: UInt32
    let frame: CGRect
    let alpha: Double
}
func referenceNormalWindowAtPoint(_ windows: [ReferenceWindowCandidate], point: CGPoint) -> ReferenceWindowCandidate? {
    for window in windows where window.layer == 0 && window.alpha > 0 && window.frame.size.width > 0 && window.frame.size.height > 0 && window.frame.contains(point) {
        return window
    }
    return nil
}

func referenceSingleClickEvent(type: CGEventType, point: CGPoint) -> CGEvent? {
    guard let event=CGEvent(mouseEventSource:nil,mouseType:type,mouseCursorPosition:point,mouseButton:.left) else { return nil }
    event.setIntegerValueField(.mouseEventClickState,value:1)
    return event
}
