import AtumNativeAPI
import CoreGraphics
import Foundation
import ImageIO
import SwiftUI

// Slice T (`T-M2`, REQ-TEAMSPACE-SLICE-T-SETTINGS-01): Team Space › Workspace,
// the owner/admin workspace accent (Desktop `0.20.87` `company-theme-settings.tsx`).
// The phone extracts at most four bounded OKLCH seeds from the logo it already
// shows; the Shell derives and stores the tokens, and Team Space re-tints from
// the saved answer at once.

/// Bridge handed from `TeamSpaceTabHost` into the company sheet's Workspace tab.
struct CompanyWorkspaceThemeActions {
    let store: CompanyWorkspaceThemeStore
    let generation: UInt64

    @MainActor init(store: CompanyWorkspaceThemeStore) {
        self.store = store
        generation = store.generation
    }
}

/// The logo, downsampled to a 64×64 sRGB straight-alpha RGBA buffer off the
/// main actor (the desktop's canvas `getImageData`), then ranked into swatches.
enum CompanyLogoSwatchExtractor {
    /// Requested thumbnail side; the buffer is always `CompanyWorkspaceThemeSwatches.side`.
    static let thumbnailPixelSide = 128

    static func rgba(from data: Data, side: Int = CompanyWorkspaceThemeSwatches.side) -> [UInt8]? {
        guard side > 0, let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var bytes = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: side, height: side,
                                          bitsPerComponent: 8, bytesPerRow: side * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return nil }
        // Core Graphics keeps premultiplied colour; the extractor reads straight colour.
        var index = 0
        while index + 3 < bytes.count {
            let alpha = Int(bytes[index + 3])
            if alpha > 0, alpha < 255 {
                for channel in index..<(index + 3) {
                    bytes[channel] = UInt8(min(255, (Int(bytes[channel]) * 255 + alpha / 2) / alpha))
                }
            }
            index += 4
        }
        return bytes
    }

    /// Nil when the bytes are not an image; `[]` when the logo has no distinct colour.
    static func swatches(from data: Data) async -> [CompanyWorkspaceThemeSwatch]? {
        await Task.detached(priority: .userInitiated) {
            rgba(from: data).map { CompanyWorkspaceThemeSwatches.extractLogoSwatches(rgba: $0) }
        }.value
    }
}

/// Swatches per (company, logo URI) for this run, so reopening the sheet does not
/// decode the same logo again. A logo change is a new URI, so a new entry.
@MainActor
final class CompanyLogoSwatchCache {
    static let shared = CompanyLogoSwatchCache()
    private static let limit = 16
    private var entries = [String: [CompanyWorkspaceThemeSwatch]]()
    private var order = [String]()

    static func key(companyID: String, logoURI: String) -> String { companyID + "\n" + logoURI }

    subscript(key: String) -> [CompanyWorkspaceThemeSwatch]? {
        get { entries[key] }
        set {
            order.removeAll { $0 == key }
            entries[key] = newValue
            guard newValue != nil else { return }
            order.append(key)
            while order.count > Self.limit { entries[order.removeFirst()] = nil }
        }
    }
}

/// Owner/admin only (the company menu gates the Workspace tab on the theme read):
/// the current accent, the logo's colours, Match company logo and Reset to neutral.
struct CompanyWorkspaceThemeSettingsSection: View {
    let design: LiveDesign
    let companyID: String
    let logoURI: String?
    let actions: CompanyWorkspaceThemeActions
    @ObservedObject var store: CompanyWorkspaceThemeStore
    let loadMatrixThumbnail: ((String, Int) async -> Data?)?

    private struct LogoSwatches: Equatable {
        let key: String
        /// Nil when the logo could not be read.
        let swatches: [CompanyWorkspaceThemeSwatch]?
    }

    private enum Notice: Equatable {
        case saved(CompanyWorkspaceTheme.State), forbidden, conflict, failed

        var key: CompanyWorkspaceThemeCopy.Key {
            switch self {
            case let .saved(state): CompanyWorkspaceThemeCopy.savedNotice(for: state)
            case .forbidden: .forbiddenNotice
            case .conflict: .conflictNotice
            case .failed: .failedNotice
            }
        }

        var isAlert: Bool {
            if case .saved = self { return false }
            return true
        }
    }

    private enum Command { case apply, reset }

    @State private var logo: LogoSwatches?
    @State private var selectedIndex = 0
    @State private var running: Command?
    @State private var notice: Notice?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var theme: CompanyWorkspaceTheme? { store.theme(for: companyID) }
    private var isCurrent: Bool {
        !Task.isCancelled && store.isCurrent(companyID: companyID, generation: actions.generation)
    }
    private var busy: Bool { running != nil || store.writingCompanyID != nil }
    private var logoKey: String? { logoURI.map { CompanyLogoSwatchCache.key(companyID: companyID, logoURI: $0) } }
    private var swatches: [CompanyWorkspaceThemeSwatch] {
        guard let logo, logo.key == logoKey else { return [] }
        return logo.swatches ?? []
    }

    private func text(_ key: CompanyWorkspaceThemeCopy.Key) -> String {
        CompanyWorkspaceThemeCopy.text(key, locale: design.locale)
    }

    var body: some View {
        // An older server (no theme route) or an unread theme shows nothing to change.
        if let theme {
            Section {
                header(theme)
                    .listRowBackground(atum.color(.cell, scheme: scheme))
                    // One read per logo; the header row is always there.
                    .task(id: logoKey) { await loadSwatches() }
                if swatches.count > 0 {
                    swatchSelector
                        .listRowBackground(atum.color(.cell, scheme: scheme))
                }
                commands(theme)
                    .listRowBackground(atum.color(.cell, scheme: scheme))
                if let notice {
                    Text(verbatim: text(notice.key))
                        .font(.footnote)
                        .foregroundStyle(atum.color(notice.isAlert ? .danger : .soft, scheme: scheme))
                        .fixedSize(horizontal: false, vertical: true)
                        .listRowBackground(Color.clear)
                        .accessibilityIdentifier("company.workspace.theme.notice")
                }
            }
        }
    }

    // MARK: Header

    private func header(_ theme: CompanyWorkspaceTheme) -> some View {
        let palette = theme.activeTokens?.palette(scheme)
        return HStack(alignment: .top, spacing: atum.kit.space(.s3)) {
            preview(palette)
            VStack(alignment: .leading, spacing: atum.kit.space(.s1)) {
                Text(verbatim: text(.title))
                    .font(.headline)
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                Text(verbatim: CompanyWorkspaceThemeCopy.state(theme.state, locale: design.locale))
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(palette?.accentText.color ?? atum.color(.soft, scheme: scheme))
                    .padding(.horizontal, atum.kit.space(.s2))
                    .padding(.vertical, atum.kit.space(.s1))
                    .background(Capsule().fill(palette?.accentSoft.color ?? atum.color(.ground, scheme: scheme)))
                    .accessibilityIdentifier("company.workspace.theme.state")
                Text(verbatim: text(.body))
                    .font(.subheadline)
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
                    .fixedSize(horizontal: false, vertical: true)
                if logoURI == nil {
                    Text(verbatim: text(.noLogoHint))
                        .font(.footnote)
                        .foregroundStyle(atum.color(.soft, scheme: scheme))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("company.workspace.theme.noLogo")
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, atum.kit.space(.s1))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("company.workspace.theme.section")
    }

    /// The painted accent on its soft ring, or the neutral face.
    private func preview(_ palette: CompanyWorkspaceThemePalette?) -> some View {
        Circle()
            .fill(palette?.accentSoft.color ?? atum.color(.ground, scheme: scheme))
            .overlay(
                Circle()
                    .fill(palette?.accent.color ?? atum.color(.soft, scheme: scheme).opacity(0.35))
                    .padding(atum.kit.space(.s1))
            )
            .overlay(Circle().strokeBorder(atum.color(.frame, scheme: scheme), lineWidth: palette == nil ? 1 : 0))
            .frame(width: 32, height: 32)
            .accessibilityHidden(true)
    }

    // MARK: Swatches

    private var swatchSelector: some View {
        let total = swatches.count
        let selected = min(selectedIndex, max(0, total - 1))
        return VStack(alignment: .leading, spacing: atum.kit.space(.s2)) {
            Text(verbatim: text(.swatchesLabel))
                .font(.footnote)
                .foregroundStyle(atum.color(.soft, scheme: scheme))
            HStack(spacing: atum.kit.space(.s2)) {
                ForEach(Array(swatches.enumerated()), id: \.offset) { index, swatch in
                    swatchButton(swatch, index: index, total: total, isSelected: index == selected)
                }
            }
        }
        .padding(.vertical, atum.kit.space(.s1))
        .accessibilityElement(children: .contain)
    }

    private func swatchButton(_ swatch: CompanyWorkspaceThemeSwatch, index: Int, total: Int,
                              isSelected: Bool) -> some View {
        let color = CompanyWorkspaceThemeSwatches.oklchToSRGB(swatch)
        return Button {
            selectedIndex = index
        } label: {
            ZStack {
                Circle()
                    .strokeBorder(atum.color(.ink, scheme: scheme), lineWidth: isSelected ? 2 : 0)
                Circle()
                    .fill(color.color)
                    .overlay(Circle().strokeBorder(atum.color(.frame, scheme: scheme), lineWidth: 1))
                    .frame(width: 32, height: 32)
                if isSelected {
                    Image(atum.symbol(.check))
                        .renderingMode(.template)
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(Self.checkColor(on: color))
                }
            }
            .frame(width: 44, height: 44)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(busy)
        .accessibilityLabel(CompanyWorkspaceThemeCopy.swatchAccessibility(index: index + 1, total: total,
                                                                          locale: design.locale))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("company.workspace.theme.swatch.\(index)")
    }

    /// Black or white, whichever reads on the swatch (WCAG relative luminance).
    private static func checkColor(on color: CompanyWorkspaceThemeColor) -> Color {
        func channel(_ byte: UInt8) -> Double {
            let value = Double(byte) / 255
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        let luminance = 0.2126 * channel(color.red) + 0.7152 * channel(color.green) + 0.0722 * channel(color.blue)
        return luminance > 0.179 ? .black : .white
    }

    // MARK: Commands

    private func commands(_ theme: CompanyWorkspaceTheme) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: atum.kit.space(.s2)))
            : AnyLayout(HStackLayout(spacing: atum.kit.space(.s2)))
        return ViewThatFits(in: .horizontal) {
            layout { applyButton; resetButton(theme) }
            VStackLayout(spacing: atum.kit.space(.s2)) { applyButton; resetButton(theme) }
        }
        .padding(.vertical, atum.kit.space(.s1))
    }

    private var applyButton: some View {
        Button {
            start(.apply)
        } label: {
            HStack(spacing: atum.kit.space(.s2)) {
                if running == .apply { ProgressView().controlSize(.small) }
                Text(verbatim: text(.applyAction)).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, minHeight: 36)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .disabled(busy || logoURI == nil)
        .accessibilityIdentifier("company.workspace.theme.apply")
    }

    private func resetButton(_ theme: CompanyWorkspaceTheme) -> some View {
        Button {
            start(.reset)
        } label: {
            HStack(spacing: atum.kit.space(.s2)) {
                if running == .reset { ProgressView().controlSize(.small) }
                Text(verbatim: text(.resetAction)).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, minHeight: 36)
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
        .disabled(busy || theme.state == .off)
        .accessibilityIdentifier("company.workspace.theme.reset")
    }

    private func start(_ command: Command) {
        guard isCurrent, !busy, let theme, let company = try? NativeID(companyID) else { return }
        running = command
        notice = nil
        Task { await run(command, company: company, original: theme) }
    }

    private func run(_ command: Command, company: NativeID, original: CompanyWorkspaceTheme) async {
        defer { running = nil }
        let action: CompanyWorkspaceThemeWriteAction
        guard isCurrent else { return }
        switch command {
        case .reset:
            action = .reset
        case .apply:
            // A logo with no distinct colour still saves: the server keeps the workspace neutral.
            guard let found = await currentSwatches() else {
                if isCurrent { show(.failed) }
                return
            }
            action = .set(swatches: found, selection: min(selectedIndex, max(0, found.count - 1)))
        }
        // A slow logo read must never borrow a new session or newer revisions.
        guard isCurrent else { return }
        guard theme == original else { show(.conflict); return }
        let outcome = await store.write(companyID: company, action: action)
        guard isCurrent else { return }
        switch outcome {
        case let .saved(saved):
            show(.saved(saved.state))
        case .forbidden: show(.forbidden)
        case .conflict: show(.conflict)
        case .failed: show(.failed)
        }
    }

    private func show(_ next: Notice) {
        notice = next
        AccessibilityNotification.Announcement(text(next.key)).post()
    }

    // MARK: Logo

    /// The open logo's swatches, decoding it now when it has not been read yet.
    private func currentSwatches() async -> [CompanyWorkspaceThemeSwatch]? {
        if let logo, logo.key != logoKey { return nil }
        if let swatches = logo?.swatches { return swatches }
        await loadSwatches()
        guard let logo, logo.key == logoKey else { return nil }
        return logo.swatches
    }

    private func loadSwatches() async {
        guard isCurrent else { return }
        guard let logoURI, let key = logoKey else {
            logo = nil
            return
        }
        if logo?.key != key {
            selectedIndex = 0
            logo = LogoSwatches(key: key, swatches: nil)
        }
        if let cached = CompanyLogoSwatchCache.shared[key] {
            logo = LogoSwatches(key: key, swatches: cached)
            return
        }
        var found: [CompanyWorkspaceThemeSwatch]?
        if let loadMatrixThumbnail,
           let data = await loadMatrixThumbnail(logoURI, CompanyLogoSwatchExtractor.thumbnailPixelSide) {
            guard isCurrent, logo?.key == key else { return }
            found = await CompanyLogoSwatchExtractor.swatches(from: data)
        }
        guard isCurrent, logo?.key == key else { return }
        if let found { CompanyLogoSwatchCache.shared[key] = found }
        logo = LogoSwatches(key: key, swatches: found)
    }
}
