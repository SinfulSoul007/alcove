import Foundation
public enum PinnedTitleTidy {
    public struct Input: Codable, Equatable, Sendable { public let title: String; public let host: String }
    public struct Request: Sendable { public let input: Input }
    public static func request(tab: Tab, profileID: UUID, spaceID: UUID, epoch: UUID) -> Request? { nil }
    public static func applying(_ proposed: String, to tab: Tab, profileID: UUID, spaceID: UUID, epoch: UUID, request: Request) -> Tab? { nil }
    public static func restoring(_ tab: Tab) -> Tab? { nil }
}
