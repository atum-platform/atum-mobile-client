import Foundation

public struct MatrixRoomID: Codable, Hashable, Sendable {
    public let rawValue: String
    public init(_ value: String) throws { rawValue = try checkedString(value, minimum: 2, maximum: 1024, pattern: "![!-~]+") }
    public init(from decoder: Decoder) throws { try self.init(decoder.singleValueContainer().decode(String.self)) }
    public func encode(to encoder: Encoder) throws { var c = encoder.singleValueContainer(); try c.encode(rawValue) }
}

public struct MatrixEventID: Codable, Hashable, Sendable {
    public let rawValue: String
    public init(_ value: String) throws { rawValue = try checkedString(value, minimum: 2, maximum: 1024, pattern: "[$][!-~]+") }
    public init(from decoder: Decoder) throws { try self.init(decoder.singleValueContainer().decode(String.self)) }
    public func encode(to encoder: Encoder) throws { var c = encoder.singleValueContainer(); try c.encode(rawValue) }
}
