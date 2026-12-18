import AtumNativeAPI
import SwiftUI

// Slice T (`T-M`, render only): the open company's logo-derived theme on the
// Team Space root. The server derives every colour and guarantees the painted
// pairs' contrast in both appearances (`onAccent` on `accent`, `accentText` on
// surface, ground and `accentSoft`, ink and muted ink on `sidebarWash`); the
// phone only paints those pairs and never derives a colour. Danger, warning
// and every other Atum Kit role stay neutral.

extension EnvironmentValues {
    /// Set by `companyWorkspaceTheme(_:design:)` on the Team Space root only.
    /// Nil everywhere else (Personal, Account, the space switcher), which is the
    /// neutral Atum Kit palette.
    @Entry var companyWorkspaceTheme: CompanyWorkspaceThemeTokens? = nil
}

extension CompanyWorkspaceThemeTokens {
    func palette(_ scheme: ColorScheme) -> CompanyWorkspaceThemePalette {
        scheme == .dark ? dark : light
    }
}

extension CompanyWorkspaceThemeColor {
    /// Opaque sRGB, exactly the server's 8-bit value.
    var color: Color {
        Color(.sRGB, red: Double(red) / 255, green: Double(green) / 255, blue: Double(blue) / 255)
    }
}

extension View {
    /// Team Space root only: installs the company theme and tints native controls
    /// with its accent. Without a theme it keeps the shell's neutral ink tint, and
    /// the view's identity never changes when a theme arrives or leaves.
    func companyWorkspaceTheme(_ tokens: CompanyWorkspaceThemeTokens?, design: LiveDesign) -> some View {
        modifier(CompanyWorkspaceThemeRoot(tokens: tokens, design: design))
    }
}

private struct CompanyWorkspaceThemeRoot: ViewModifier {
    let tokens: CompanyWorkspaceThemeTokens?
    let design: LiveDesign
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        content
            .tint(tokens?.palette(scheme).accent.color ?? design.color("ink", scheme: scheme))
            .environment(\.companyWorkspaceTheme, tokens)
    }
}
