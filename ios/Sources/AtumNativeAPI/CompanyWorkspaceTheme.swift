import Foundation

// Slice T: the company's logo-derived Team Space theme
// (Platform `0658_company_workspace_theme_v1.sql`).
//
//   GET /api/matrix/v1/companies/{companyId}/theme   (T-M, every member)
//   PUT /api/matrix/v1/companies/{companyId}/theme   (T-M2, owners and admins)
//
// The server derives and persists every colour; the phone only parses six
// fixed `#RRGGBB` keys per appearance into validated RGB components. Every
// object is closed; anything unexpected fails the whole read, which renders
// as the neutral Atum Kit palette. A write sends at most four bounded OKLCH
// seeds taken from the logo and the selected one; the Shell derives the tokens.

public enum CompanyWorkspaceThemeContract {
    public static let maximumResponseBodyBytes = 8_192
    /// Four swatches, the revisions and a 128-character request id fit well under this.
    public static let maximumRequestBodyBytes = 4_096
    public static let maximumSwatches = 4
    /// `^[A-Za-z0-9_-]{1,128}$` (Platform `themeInput.requestId`).
    public static func isValidRequestID(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        return (1...128).contains(bytes.count) && bytes.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
                || $0 == UInt8(ascii: "_") || $0 == UInt8(ascii: "-")
        }
    }
}

/// One server-generated `#RRGGBB` colour, already parsed.
public struct CompanyWorkspaceThemeColor: Equatable, Sendable, Decodable {
    public let red: UInt8
    public let green: UInt8
    public let blue: UInt8

    public init(red: UInt8, green: UInt8, blue: UInt8) {
        (self.red, self.green, self.blue) = (red, green, blue)
    }

    /// Strictly `#` plus six hex digits; nothing else is a colour.
    public init?(hex: String) {
        let digits = Array(hex.utf8)
        guard digits.count == 7, digits[0] == UInt8(ascii: "#"),
              let value = UInt32(String(decoding: digits[1...], as: UTF8.self), radix: 16),
              digits[1...].allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) })
        else { return nil }
        self.init(red: UInt8(value >> 16 & 0xFF), green: UInt8(value >> 8 & 0xFF), blue: UInt8(value & 0xFF))
    }

    public init(from decoder: Decoder) throws {
        guard let color = Self(hex: try decoder.singleValueContainer().decode(String.self)) else {
            throw ContractViolation.invalidValue
        }
        self = color
    }
}

/// The six fixed roles of one appearance.
public struct CompanyWorkspaceThemePalette: Equatable, Sendable, Decodable {
    public let accent: CompanyWorkspaceThemeColor
    public let onAccent: CompanyWorkspaceThemeColor
    public let accentText: CompanyWorkspaceThemeColor
    public let accentSoft: CompanyWorkspaceThemeColor
    public let focusRing: CompanyWorkspaceThemeColor
    public let sidebarWash: CompanyWorkspaceThemeColor

    public init(from decoder: Decoder) throws {
        let c = try decoder.openFields()
        try c.closed(["accent", "onAccent", "accentText", "accentSoft", "focusRing", "sidebarWash"])
        accent = try c.value("accent")
        onAccent = try c.value("onAccent")
        accentText = try c.value("accentText")
        accentSoft = try c.value("accentSoft")
        focusRing = try c.value("focusRing")
        sidebarWash = try c.value("sidebarWash")
    }
}

public struct CompanyWorkspaceThemeTokens: Equatable, Sendable, Decodable {
    public let light: CompanyWorkspaceThemePalette
    public let dark: CompanyWorkspaceThemePalette

    public init(from decoder: Decoder) throws {
        let c = try decoder.openFields()
        try c.closed(["light", "dark"])
        light = try c.value("light")
        dark = try c.value("dark")
    }
}

public struct CompanyWorkspaceTheme: Equatable, Sendable, Decodable {
    public enum State: String, Equatable, Sendable, Decodable {
        case derived, neutral, off
    }

    public let state: State
    public let avatarRevision: Int64
    public let themeRevision: Int64
    public let tokens: CompanyWorkspaceThemeTokens?

    /// What Team Space paints: derived tokens, else nil (the neutral Atum Kit palette).
    public var activeTokens: CompanyWorkspaceThemeTokens? { state == .derived ? tokens : nil }

    public init(from decoder: Decoder) throws {
        let c = try decoder.openFields()
        try c.closed(["state", "avatarRevision", "themeRevision", "tokens"])
        state = try c.value("state")
        avatarRevision = try c.integer("avatarRevision")
        themeRevision = try c.integer("themeRevision")
        tokens = try c.nullable("tokens")
        guard (state == .derived) == (tokens != nil) else { throw ContractViolation.invariant }
    }
}

/// `GET /companies/{companyId}/theme` answer.
public struct CompanyWorkspaceThemeView: Equatable, Sendable, Decodable {
    public let companyId: NativeID
    public let theme: CompanyWorkspaceTheme

    public init(from decoder: Decoder) throws {
        let c = try decoder.openFields()
        try c.closed(["companyId", "theme"])
        companyId = try c.value("companyId")
        theme = try c.value("theme")
    }

    public static func decode(_ data: Data) throws -> Self {
        try NativeAPI.decode(Self.self, from: data)
    }
}

// MARK: - Write (T-M2)

/// One OKLCH seed from the logo (Platform `swatch`: closed, finite, bounded).
public struct CompanyWorkspaceThemeSwatch: Equatable, Sendable, Codable {
    public let l: Double
    public let c: Double
    public let h: Double

    public static let lightness: ClosedRange<Double> = 0...1
    public static let chroma: ClosedRange<Double> = 0...0.4
    public static let hue: ClosedRange<Double> = 0...360

    /// Nil unless every component is finite and in range.
    public init?(l: Double, c: Double, h: Double) {
        guard Self.isValid(l: l, c: c, h: h) else { return nil }
        (self.l, self.c, self.h) = (l, c, h)
    }

    /// Raw colour math (`rgbToOklch`), which may sit a hair outside the wire bounds.
    init(unchecked l: Double, c: Double, h: Double) {
        (self.l, self.c, self.h) = (l, c, h)
    }

    public static func isValid(l: Double, c: Double, h: Double) -> Bool {
        l.isFinite && c.isFinite && h.isFinite
            && lightness.contains(l) && chroma.contains(c) && hue.contains(h)
    }

    public var isValid: Bool { Self.isValid(l: l, c: c, h: h) }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.openFields()
        try fields.closed(["l", "c", "h"])
        guard let swatch = Self(l: try fields.value("l"), c: try fields.value("c"), h: try fields.value("h"))
        else { throw ContractViolation.invalidValue }
        self = swatch
    }

    private enum CodingKeys: String, CodingKey { case l, c, h }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(l, forKey: .l)
        try container.encode(c, forKey: .c)
        try container.encode(h, forKey: .h)
    }
}

/// What an owner or admin asks for: the logo's swatches with one selected, or neutral.
public enum CompanyWorkspaceThemeWriteAction: Equatable, Sendable {
    /// Zero to four swatches; `selection` is `0...3` and, with any swatch, names one of them.
    /// An empty list (a logo with no distinct colour) still saves: the server keeps neutral.
    case set(swatches: [CompanyWorkspaceThemeSwatch], selection: Int)
    case reset

    /// Platform `themeInput` (`.max(4)`, `0...3`, and the `refine` on the selection).
    public var isValid: Bool {
        switch self {
        case .reset:
            return true
        case let .set(swatches, selection):
            return swatches.count <= CompanyWorkspaceThemeContract.maximumSwatches
                && (0...3).contains(selection)
                && (swatches.isEmpty || selection < swatches.count)
                && swatches.allSatisfy(\.isValid)
        }
    }
}

/// `PUT /companies/{companyId}/theme` body: exactly the Platform `themeInput` keys.
public struct CompanyWorkspaceThemeWriteRequest: Equatable, Sendable, Encodable {
    public let requestId: String
    public let expectedAvatarRevision: Int64
    public let expectedThemeRevision: Int64
    public let action: CompanyWorkspaceThemeWriteAction

    public init(requestId: String, expectedAvatarRevision: Int64, expectedThemeRevision: Int64,
                action: CompanyWorkspaceThemeWriteAction) throws {
        let revisions = 0...NativeAPI.maximumInteger
        guard CompanyWorkspaceThemeContract.isValidRequestID(requestId),
              revisions.contains(expectedAvatarRevision), revisions.contains(expectedThemeRevision),
              // The answer must carry `expectedThemeRevision + 1`.
              expectedThemeRevision < NativeAPI.maximumInteger,
              action.isValid
        else { throw ContractViolation.invalidValue }
        self.requestId = requestId
        self.expectedAvatarRevision = expectedAvatarRevision
        self.expectedThemeRevision = expectedThemeRevision
        self.action = action
    }

    private enum CodingKeys: String, CodingKey {
        case requestId, expectedAvatarRevision, expectedThemeRevision, action, swatches, selection
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(requestId, forKey: .requestId)
        try container.encode(expectedAvatarRevision, forKey: .expectedAvatarRevision)
        try container.encode(expectedThemeRevision, forKey: .expectedThemeRevision)
        switch action {
        case .reset:
            try container.encode("reset", forKey: .action)
        case let .set(swatches, selection):
            try container.encode("set", forKey: .action)
            try container.encode(swatches, forKey: .swatches)
            try container.encode(selection, forKey: .selection)
        }
    }

    /// The JSON body, bounded by `maximumRequestBodyBytes`.
    public func encoded() throws -> Data {
        let data = try JSONEncoder().encode(self)
        guard data.count <= CompanyWorkspaceThemeContract.maximumRequestBodyBytes else {
            throw ContractViolation.invalidValue
        }
        return data
    }
}

/// `409`: the logo or theme moved since the read (Platform `themeConflict`, closed).
public struct CompanyWorkspaceThemeConflict: Equatable, Sendable, Decodable {
    public let avatarRevision: Int64
    public let themeRevision: Int64

    public init(from decoder: Decoder) throws {
        let fields = try decoder.openFields()
        try fields.closed(["error", "avatarRevision", "themeRevision"])
        guard try fields.value("error", as: String.self) == "matrix_409" else { throw ContractViolation.invalidValue }
        avatarRevision = try fields.integer("avatarRevision")
        themeRevision = try fields.integer("themeRevision")
    }

    public static func decode(_ data: Data) throws -> Self {
        try NativeAPI.decode(Self.self, from: data)
    }
}

public enum CompanyWorkspaceThemeWriteResult: Equatable, Sendable {
    case saved(CompanyWorkspaceThemeView)
    case conflict(CompanyWorkspaceThemeConflict)
    /// Not an owner or admin, or theme writes are off on this server.
    case forbidden
}

@MainActor public protocol CompanyWorkspaceThemeAPI: AnyObject {
    func companyWorkspaceTheme(companyID: NativeID,
                               isCurrent: @escaping NativeDispatchGate) async throws -> CompanyWorkspaceThemeView
    /// `200` is the saved theme (same avatar revision, theme revision + 1), `409` a
    /// conflict and `403` a refusal; every other answer throws `.invalidResponse`.
    func updateCompanyWorkspaceTheme(companyID: NativeID, request: CompanyWorkspaceThemeWriteRequest,
                                     isCurrent: @escaping NativeDispatchGate) async throws
        -> CompanyWorkspaceThemeWriteResult
}

extension NativeDomainClient: CompanyWorkspaceThemeAPI {
    public func updateCompanyWorkspaceTheme(companyID: NativeID, request: CompanyWorkspaceThemeWriteRequest,
                                            isCurrent: @escaping NativeDispatchGate) async throws
        -> CompanyWorkspaceThemeWriteResult {
        let body: Data
        do { body = try request.encoded() } catch { throw NativeDomainClientFailure.invalidRequest }
        let result = try await companyWorkspaceThemeWriteHTTP(companyID: companyID, body: body, isCurrent: isCurrent)
        switch result.status {
        case 200:
            guard let view = try? CompanyWorkspaceThemeView.decode(result.body), view.companyId == companyID,
                  view.theme.avatarRevision == request.expectedAvatarRevision,
                  view.theme.themeRevision == request.expectedThemeRevision + 1
            else { throw NativeDomainClientFailure.invalidResponse }
            return .saved(view)
        case 409:
            guard let conflict = try? CompanyWorkspaceThemeConflict.decode(result.body) else {
                throw NativeDomainClientFailure.invalidResponse
            }
            return .conflict(conflict)
        case 403:
            return .forbidden
        default:
            // 400, 401 after the one refresh, 404 (an older server) and 5xx.
            throw NativeDomainClientFailure.invalidResponse
        }
    }

    public func companyWorkspaceTheme(companyID: NativeID,
                                      isCurrent: @escaping NativeDispatchGate) async throws
        -> CompanyWorkspaceThemeView {
        let result = try await companyWorkspaceThemeHTTP(companyID: companyID, isCurrent: isCurrent)
        // 403/404 (not a member, theme off on this server) and any other answer read as no theme.
        guard result.status == 200, let view = try? CompanyWorkspaceThemeView.decode(result.body), view.companyId == companyID else {
            throw NativeDomainClientFailure.invalidResponse
        }
        return view
    }
}
