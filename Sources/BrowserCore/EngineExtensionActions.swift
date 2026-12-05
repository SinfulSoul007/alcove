import Foundation
import CoreFoundation

/// Actual per-tab action metadata, never an installed-extension registry.
/// An absent row means the native extension has no enabled action for this tab.
public struct EngineExtensionActionState: Equatable, Sendable {
    public let extensionID:String,title:String,badgeText:String,popupURL:String?
    public let enabled:Bool
    private static func validID(_ id:String)->Bool {
        id.utf8.count==32 && id.utf8.allSatisfy{(97...112).contains($0)}
    }
    public static func decode(_ values:[String:Any],extensionIDs:[String]) throws -> [String:Self] {
        guard extensionIDs.count<=4096,extensionIDs.allSatisfy(validID),Set(extensionIDs).count==extensionIDs.count,
              values.count<=extensionIDs.count else {throw EngineExtensionCatalogFailure.invalidReply}
        let allowed=Set(extensionIDs)
        var result:[String:Self]=[:]
        for (id,value) in values {
            guard allowed.contains(id),let row=value as? [String:Any],
                  let title=text(row["title"],limit:16384,lines:true),
                  let badge=text(row["badgeText"],limit:1024,lines:false),
                  let popup=text(row["popup"],limit:8192,lines:false),
                  let flag=row["enabled"] as? NSNumber,CFGetTypeID(flag)==CFBooleanGetTypeID() else {throw EngineExtensionCatalogFailure.invalidReply}
            let url=popup.isEmpty ? nil : popupURL(popup,extensionID:id)
            guard popup.isEmpty || url != nil else {throw EngineExtensionCatalogFailure.invalidReply}
            result[id]=Self(extensionID:id,title:title,badgeText:badge,popupURL:url,enabled:flag.boolValue)
        }
        return result
    }
    private static func text(_ value:Any?,limit:Int,lines:Bool)->String? {
        guard let text=value as? String,text.utf8.count<=limit,
              !text.unicodeScalars.contains(where:{$0.properties.generalCategory == .control && !(lines && [9,10,13].contains($0.value))}) else {return nil}
        return text
    }
    /// GURL's canonical resource URL must already belong to this exact ID.
    /// Do not repair/normalize an escaped authority or a foreign scheme.
    public static func popupURL(_ value:String,extensionID:String)->String? {
        guard validID(extensionID),value.utf8.count<=8192,
              value.hasPrefix("chrome-extension://"+extensionID+"/"),!value.contains("\\"),
              !value.unicodeScalars.contains(where:{$0.properties.generalCategory == .control}),
              let parts=URLComponents(string:value),parts.scheme=="chrome-extension",parts.host==extensionID,
              parts.user==nil,parts.password==nil,parts.port==nil,
              parts.url?.absoluteString==value else {return nil}
        return value
    }
    public func menuTitle(fallback:String)->String {
        let candidate=title.split(whereSeparator:{$0.isWhitespace}).joined(separator:" ")
        let text=candidate.isEmpty ? fallback.split(whereSeparator:{$0.isWhitespace}).joined(separator:" ") : candidate
        let label=text.isEmpty ? "Extension" : text
        return label.count>128 ? String(label.prefix(128))+"…" : label
    }
}

public struct EngineExtensionPopupSize: Equatable, Sendable {
    public let width:Double,height:Double
    public init(preferredWidth:Double,preferredHeight:Double,availableWidth:Double=800,availableHeight:Double=600) {
        func dimension(_ preferred:Double,_ available:Double,_ fallback:Double,_ maximum:Double)->Double {
            let cap=available.isFinite && available>0 ? min(maximum,available) : maximum
            let size=preferred.isFinite && preferred>0 ? preferred : fallback
            return min(cap,max(min(25,cap),size))
        }
        width=dimension(preferredWidth,availableWidth,360,800)
        height=dimension(preferredHeight,availableHeight,420,600)
    }
}

/// The engine's programmatic popup waits10s. Stop queued host work earlier;
/// after presentation succeeds, the popup has its own source-bound lifetime.
public struct EngineExtensionPopupDeadline: Sendable {
    public let expiresAt:ContinuousClock.Instant
    private var presented=false
    public init(startedAt:ContinuousClock.Instant=ContinuousClock.now){expiresAt=startedAt.advanced(by:.seconds(8))}
    public func allows(at now:ContinuousClock.Instant=ContinuousClock.now)->Bool{presented || now < expiresAt}
    @discardableResult public mutating func markPresented(at now:ContinuousClock.Instant=ContinuousClock.now)->Bool {
        guard !presented,allows(at:now) else{return false};presented=true;return true
    }
}
