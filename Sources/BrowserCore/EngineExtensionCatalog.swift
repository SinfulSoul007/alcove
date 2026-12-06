import Foundation
import CoreFoundation

public enum EngineExtensionCatalogFailure: Error, Equatable, Sendable {
    case cancelled, unavailable, invalidReply, tooLarge, busy, timedOut
    case engine(String)
}
public enum EngineExtensionCatalogReply: Equatable, Sendable {
    case data(Data)
    case failure(EngineExtensionCatalogFailure)
}

/// Metadata from the native registry, independent of WK extension records.
/// Raw response URLs/paths are opaque data. A validated options destination
/// still requires the native manager's current original-profile authority.
/// Version is display text (possibly version_name), never numeric update authority.
public struct EngineExtensionCatalogEntry: Equatable, Sendable {
    public let id:String, name:String, version:String, description:String, state:String, location:String
    public let enabled:Bool, incognito:Bool, fileAccess:Bool, userScriptsAvailable:Bool, userScripts:Bool
    public let pinned:Bool, mayModify:Bool, blockedByPolicy:Bool
    public let pinnedIndex:Int?
    public let permissions:[String], sites:[String], errors:[String]
    public let siteAccess:String?, optionsURL:String?, homepageURL:String?, path:String?

    /// Only a canonical native resource of this exact installed extension can
    /// become an options destination. Other catalog URLs remain opaque data.
    public var optionsPageURL:URL? {
        guard let optionsURL,let value=EngineExtensionActionState.popupURL(optionsURL,extensionID:id) else{return nil}
        return URL(string:value)
    }

    fileprivate init(_ row:[String:Any]) throws {
        let fields=CatalogFields(row)
        id=try fields.text("id",limit:32,empty:false,lines:false)
        guard id.utf8.count == 32,id.utf8.allSatisfy({(97...112).contains($0)}) else {throw EngineExtensionCatalogFailure.invalidReply}
        name=try fields.text("name",limit:1024,empty:false,lines:false)
        guard engineExtensionNameIsValid(name) else {throw EngineExtensionCatalogFailure.invalidReply}
        version=try fields.text("version",limit:1024,empty:false,lines:false)
        guard engineExtensionNameIsValid(version) else {throw EngineExtensionCatalogFailure.invalidReply}
        description=try fields.text("description",limit:65536)
        state=try fields.text("state",limit:128,empty:false,lines:false)
        location=try fields.text("location",limit:128,empty:false,lines:false)
        enabled=try fields.flag("enabled");incognito=try fields.flag("incognito")
        fileAccess=try fields.flag("fileAccess");userScriptsAvailable=try fields.flag("userScriptsAvailable")
        userScripts=try fields.flag("userScripts");pinned=try fields.flag("pinned")
        mayModify=try fields.flag("mayModify");blockedByPolicy=try fields.flag("blockedByPolicy")
        if pinned {
            guard let number=row["pinnedIndex"] as? NSNumber,CFGetTypeID(number) != CFBooleanGetTypeID() else {throw EngineExtensionCatalogFailure.invalidReply}
            guard ["c","C","s","S","i","I","l","L","q","Q"].contains(String(cString:number.objCType)) else {throw EngineExtensionCatalogFailure.invalidReply}
            let value=number.int64Value
            guard value >= 0,value < 4096 else {throw EngineExtensionCatalogFailure.invalidReply}
            pinnedIndex=Int(value)
        } else {
            guard row["pinnedIndex"] == nil else {throw EngineExtensionCatalogFailure.invalidReply}
            pinnedIndex=nil
        }
        permissions=try fields.texts("permissions");sites=try fields.texts("sites");errors=try fields.texts("errors")
        siteAccess=try fields.nullable("siteAccess",limit:128)
        optionsURL=try fields.nullable("optionsUrl",limit:8192)
        homepageURL=try fields.nullable("homepageUrl",limit:8192)
        path=try fields.nullable("path",limit:32768)
    }
}

public struct EngineExtensionCatalog: Equatable, Sendable {
    public static let maximumReplyBytes=32*1024*1024
    public let entries:[EngineExtensionCatalogEntry]
    public init(data:Data) throws {
        guard data.count <= Self.maximumReplyBytes else {throw EngineExtensionCatalogFailure.tooLarge}
        guard !data.isEmpty,String(data:data,encoding:.utf8) != nil,
              let object=try? JSONSerialization.jsonObject(with:data),let row=object as? [String:Any] else {throw EngineExtensionCatalogFailure.invalidReply}
        if row["error"] != nil {
            let message=try CatalogFields(row).text("error",limit:16384,empty:false)
            throw EngineExtensionCatalogFailure.engine(message)
        }
        guard let values=row["extensions"] as? [[String:Any]],values.count <= 4096 else {throw EngineExtensionCatalogFailure.invalidReply}
        var entries:[EngineExtensionCatalogEntry]=[],ids:Set<String>=[],pins:Set<Int>=[]
        for value in values {
            let entry=try EngineExtensionCatalogEntry(value)
            guard ids.insert(entry.id).inserted else {throw EngineExtensionCatalogFailure.invalidReply}
            if let index=entry.pinnedIndex, !pins.insert(index).inserted {throw EngineExtensionCatalogFailure.invalidReply}
            entries.append(entry)
        }
        self.entries=entries
    }
}

private struct CatalogFields {
    let row:[String:Any]
    init(_ row:[String:Any]){self.row=row}
    private func textValue(_ value:Any?,limit:Int,empty:Bool,lines:Bool) throws -> String {
        guard let text=value as? String,text.utf8.count <= limit,(empty || !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty),
              !text.unicodeScalars.contains(where:{$0.properties.generalCategory == .control && !(lines && [9,10,13].contains($0.value))}) else {throw EngineExtensionCatalogFailure.invalidReply}
        return text
    }
    func text(_ key:String,limit:Int,empty:Bool=true,lines:Bool=true) throws -> String {try textValue(row[key],limit:limit,empty:empty,lines:lines)}
    func nullable(_ key:String,limit:Int) throws -> String? {
        guard let value=row[key] else {throw EngineExtensionCatalogFailure.invalidReply}
        if value is NSNull {return nil}
        return try textValue(value,limit:limit,empty:true,lines:false)
    }
    func flag(_ key:String) throws -> Bool {
        guard let value=row[key] as? NSNumber,CFGetTypeID(value) == CFBooleanGetTypeID() else {throw EngineExtensionCatalogFailure.invalidReply}
        return value.boolValue
    }
    func texts(_ key:String) throws -> [String] {
        guard let values=row[key] as? [Any],values.count <= 2048 else {throw EngineExtensionCatalogFailure.invalidReply}
        return try values.map{try textValue($0,limit:16384,empty:true,lines:true)}
    }
}
