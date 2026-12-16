import Foundation
import CoreFoundation

/// Values authenticated against Chromium's media_cast_mode.h at the engine pin.
public enum EngineCastMode:Int32,CaseIterable,Sendable {
    case presentation=1,tab=2,desktop=4,remotePlayback=8
    public var title:String {
        switch self {
        case .presentation:return "Site presentation"
        case .tab:return "This tab"
        case .desktop:return "Entire screen"
        case .remotePlayback:return "Media playback"
        }
    }
}
public enum EngineCastSinkState:String,Sendable { case available,connecting,connected,disconnecting,unavailable }
public struct EngineCastSink:Equatable,Sendable {
    public let id:String,name:String,status:String,routeID:String,issue:String
    public let state:EngineCastSinkState
    public let icon:Int32,modes:Int32
    public var supportedModes:[EngineCastMode] { EngineCastMode.allCases.filter{modes & $0.rawValue != 0} }
}
public struct EngineCastDialogSnapshot:Equatable,Sendable {
    public let id:Int32,open:Bool,header:String,permissionRejected:Bool,castingStarted:Bool
    public let sinks:[EngineCastSink]
    public static func dialogID(_ payload:[String:Any])->Int32? {
        guard let id=integer(payload["id"]),id>0 else{return nil};return id
    }
    public init?(_ payload:[String:Any]) {
        guard let id=Self.dialogID(payload),let open=Self.boolean(payload["open"]),
              let header=Self.text(payload["header"]),let permissionRejected=Self.boolean(payload["permissionRejected"]),
              let castingStarted=Self.boolean(payload["castingStarted"]),
              let rows=payload["sinks"] as? [[String:Any]],rows.count<=512 else{return nil}
        var sinks:[EngineCastSink]=[],seen=Set<String>()
        for row in rows {
            guard let key=Self.text(row["id"]),!key.isEmpty,seen.insert(key).inserted,
                  let name=Self.text(row["name"]),let status=Self.text(row["status"]),
                  let rawState=row["state"] as? String,let state=EngineCastSinkState(rawValue:rawState),
                  let icon=Self.integer(row["icon"]),let modes=Self.integer(row["modes"]),modes>=0,modes & ~15 == 0,
                  let route=Self.text(row["routeId"]),let issue=Self.text(row["issue"]) else{return nil}
            sinks.append(EngineCastSink(id:key,name:name,status:status,routeID:route,issue:issue,state:state,icon:icon,modes:modes))
        }
        self.id=id;self.open=open;self.header=header;self.permissionRejected=permissionRejected
        self.castingStarted=castingStarted;self.sinks=sinks
    }
    private static func text(_ value:Any?)->String? {
        guard let text=value as? String,text.utf8.count<=16384,!text.contains("\0") else{return nil};return text
    }
    private static func integer(_ value:Any?)->Int32? {
        guard let number=value as? NSNumber,CFGetTypeID(number) != CFBooleanGetTypeID(),
              number.doubleValue.isFinite,number.doubleValue.rounded(.towardZero)==number.doubleValue,
              number.doubleValue>=Double(Int32.min),number.doubleValue<=Double(Int32.max) else{return nil}
        return number.int32Value
    }
    private static func boolean(_ value:Any?)->Bool? {
        guard let number=value as? NSNumber,CFGetTypeID(number)==CFBooleanGetTypeID() else{return nil};return number.boolValue
    }
}
public enum EngineCastDialogAction:Equatable,Sendable {
    case start(sinkID:String,mode:EngineCastMode)
    case stop(sinkID:String,routeID:String)
    public var sinkID:String {
        switch self {case let .start(id,_),let .stop(id,_):return id}
    }
}
public struct EngineCastDialogActionToken:Equatable,Sendable {
    public let revision:UInt64,action:EngineCastDialogAction
    public init(revision:UInt64,action:EngineCastDialogAction){self.revision=revision;self.action=action}
}
public struct EngineCastDialogViewState:Sendable {
    public let snapshot:EngineCastDialogSnapshot,revision:UInt64
    public let pending:[String:EngineCastDialogAction]
    public func permits(_ action:EngineCastDialogAction)->Bool {
        guard snapshot.open,pending[action.sinkID]==nil,
              let sink=snapshot.sinks.first(where:{$0.id==action.sinkID}) else{return false}
        switch action {
        case let .start(_,mode):
            return !snapshot.permissionRejected && sink.state == .available && sink.issue.isEmpty && sink.supportedModes.contains(mode) &&
                !pending.values.contains(where:{if case .start=$0{return true};return false})
        case let .stop(_,routeID):return sink.state == .connected && !routeID.isEmpty && sink.routeID==routeID
        }
    }
}
/// A full snapshot revokes every prior row action synchronously, before any UI
/// work is scheduled. Row positions and names never identify a cast destination.
@MainActor public final class EngineCastDialogState {
    private struct Pending {let action:EngineCastDialogAction,initialIssue:String;var sawProgress=false}
    private var pending:[String:Pending]=[:]
    private var requestedStart=false
    public private(set) var snapshot:EngineCastDialogSnapshot
    public private(set) var revision:UInt64=1
    public var shouldCloseAfterStart:Bool {requestedStart && snapshot.castingStarted}
    public var view:EngineCastDialogViewState {
        EngineCastDialogViewState(snapshot:snapshot,revision:revision,pending:pending.mapValues(\.action))
    }
    public init(_ snapshot:EngineCastDialogSnapshot){self.snapshot=snapshot}
    public func receive(_ snapshot:EngineCastDialogSnapshot) {
        guard snapshot.id==self.snapshot.id else{return}
        self.snapshot=snapshot;revision &+= 1
        for (key,var operation) in pending {
            guard snapshot.open,
                  let sink=snapshot.sinks.first(where:{$0.id==key}) else{pending[key]=nil;continue}
            switch operation.action {
            case .start:
                if snapshot.permissionRejected || !sink.issue.isEmpty {pending[key]=nil;continue}
                if sink.state == .connecting {operation.sawProgress=true}
                if sink.state == .connected || sink.state == .unavailable || (operation.sawProgress && sink.state == .available) {pending[key]=nil}
                else{pending[key]=operation}
            case let .stop(_,route):
                if !sink.issue.isEmpty && sink.issue != operation.initialIssue {pending[key]=nil;continue}
                if sink.state == .disconnecting {operation.sawProgress=true}
                if sink.routeID != route || sink.state == .available || sink.state == .unavailable || (operation.sawProgress && sink.state == .connected) {pending[key]=nil}
                else{pending[key]=operation}
            }
        }
    }
    @discardableResult public func claim(_ token:EngineCastDialogActionToken)->Bool {
        guard token.revision==revision,view.permits(token.action) else{return false}
        pending[token.action.sinkID]=Pending(action:token.action,initialIssue:snapshot.sinks.first(where:{$0.id==token.action.sinkID})?.issue ?? "")
        if case .start=token.action{requestedStart=true};return true
    }
}
