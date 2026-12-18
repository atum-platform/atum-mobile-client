import Foundation

// Slice T (`T-M`, render only): the company's logo-derived Team Space theme
// (Platform `0658_company_workspace_theme_v1.sql`).
//
//   GET /api/matrix/v1/companies/{companyId}/theme
//
// The server derives and persists every colour; the phone only parses six
// fixed `#RRGGBB` keys per appearance into validated RGB components. Every
// object is closed; anything unexpected fails the whole read, which renders
// as the neutral Atum Kit palette.

public enum CompanyWorkspaceThemeContract {
    public static let maximumResponseBodyBytes = 8_192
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

@MainActor public protocol CompanyWorkspaceThemeAPI: AnyObject {
    func companyWorkspaceTheme(companyID: NativeID,
                               isCurrent: @escaping NativeDispatchGate) async throws -> CompanyWorkspaceThemeView
}

extension NativeDomainClient: CompanyWorkspaceThemeAPI {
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
