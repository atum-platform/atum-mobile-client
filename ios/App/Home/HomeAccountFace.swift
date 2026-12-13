import AtumChat
import AtumDesign
import SwiftUI

/// Home's account face, which also carries what needs the person (P6, owner
/// decision 6, 28 Nov 2026). Desktop removed its bell (owner, 2026-11-24): what
/// waits sits at the top of the rail's account face, which wears a red dot
/// meanwhile (`rail-account.tsx`, `attention-indicator.tsx`). The phone does
/// the same with the causes it knows (`AttentionBellPolicy`):
///
/// - Nothing waits: the face opens Settings, as before.
/// - Something waits: the face wears the dot. It opens the old bell's short
///   list (a popover, as desktop's menu), whose rows act from themselves,
///   with Settings as its last row, desktop's attention-then-account order.
///
/// It never opens by itself; a new item is announced once to VoiceOver.
///
/// RD-5: with avatar space switching on (`SpaceSwitchContext` in the
/// environment) the face opens the space switcher, whose first row is
/// Settings; with something waiting, its list gains "Switch space" above
/// Settings. A confirmed company member's face wears the switch mark.
struct HomeAccountFace: View {
    let design: LiveDesign
    let name: String
    let art: AtumAvatarArt?
    let items: [AttentionBellPolicy.Kind]
    /// Settings, which this face opens, is showing.
    var settingsOpen = false
    let openSettings: () -> Void
    let open: (AttentionBellPolicy.Kind) -> Void

    /// The face at r15's 44 pt size, its own tap target. Desktop #190's rail
    /// foot draws the avatar and every utility control there as one circle
    /// size (`rail-account.tsx:176`, `styles.css:4441`); on the phone the
    /// face and the plus are both this 44 pt circle.
    static let size: CGFloat = 44
    /// Desktop's open face: `0 0 0 2px` of ink at 22 % outside the circle
    /// (`.atum-rail-account[data-state='open']`, `styles.css:4472`).
    static let ringWidth: CGFloat = 2
    static let ringInkOpacity: Double = 0.22

    @Environment(\.colorScheme) private var scheme
    @Environment(\.spaceSwitch) private var spaceSwitch
    @State private var presented = false
    @State private var announced: Set<AttentionBellPolicy.Kind>?

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var kit: AtumKit { design.kit }

    var body: some View {
        Button {
            if !items.isEmpty {
                presented = true
            } else if let spaceSwitch {
                spaceSwitch.open()
            } else {
                openSettings()
            }
        } label: {
            AtumAvatar(kind: .person, name: name, art: art, size: Self.size)
                .overlay {
                    // The soft ring while what the face opens is showing: it
                    // sits just outside the circle, so the face's size and its
                    // neighbours' spacing never change.
                    if isOpen {
                        Circle()
                            .inset(by: -Self.ringWidth / 2)
                            .stroke(atum.color(.ink, scheme: scheme).opacity(Self.ringInkOpacity),
                                    lineWidth: Self.ringWidth)
                            .allowsHitTesting(false)
                            .transition(.opacity)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if spaceSwitch?.showsSwitchMark == true {
                        SpaceSwitchMark(design: design)
                            .offset(x: 3, y: 3)
                            .accessibilityIdentifier("home.account.switchMark")
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if !items.isEmpty {
                        // Desktop's face badge: a red dot with a ground ring.
                        Circle()
                            .fill(badgeColor)
                            .frame(width: 10, height: 10)
                            .overlay(Circle().stroke(atum.color(.ground, scheme: scheme), lineWidth: 2))
                            .transition(.opacity)
                            .accessibilityIdentifier("home.account.badge")
                    }
                }
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(isOpen ? [.isButton, .isSelected] : [.isButton])
        .accessibilityLabel(Text(verbatim: spokenLabel))
        .accessibilityValue(Text(verbatim: spokenValue))
        .accessibilityIdentifier("home.account")
        .popover(isPresented: $presented, arrowEdge: .top) {
            list
                .presentationCompactAdaptation(.popover)
        }
        .motion(.quick, value: isOpen)
        #if DEBUG
        .onChange(of: isOpen) { _, open in
            UITestProbe.append("account.face ring=\(open)", to: "home-actions.txt")
        }
        #endif
        .onChange(of: items, initial: true) { _, current in
            let now = Set(current)
            defer { announced = now }
            guard let previous = announced, let added = current.first(where: { !previous.contains($0) }) else {
                if current.isEmpty { presented = false }
                return
            }
            AccessibilityNotification.Announcement(
                design.text(AttentionBellPolicy.prefixKey) + " " + label(added)).post()
        }
    }

    /// Open: its attention list or Settings is up (desktop `data-state=open`).
    private var isOpen: Bool { presented || settingsOpen }

    private var badgeColor: Color {
        kit.color(.danger, scheme: scheme)
    }

    private var settingsTitle: String { design.text("desktop.atum.settings.title") }

    private func label(_ kind: AttentionBellPolicy.Kind) -> String {
        design.text(AttentionBellPolicy.labelKey(kind))
    }

    /// One item says itself; several say how many (desktop `count`).
    private var summary: String {
        items.count == 1 ? label(items[0])
            : design.text(AttentionBellPolicy.countKey, arguments: [.number(Int64(items.count))])
    }

    /// Settings, then what waits (desktop `Account: name · attention`). With
    /// space switching: "{name}, switch space", then what waits.
    private var spokenLabel: String {
        let base = spaceSwitch == nil ? settingsTitle
            : RedesignCopy.text(.spaceAvatarSwitchLabel, design: design, values: ["name": name])
        return items.isEmpty ? base
            : base + ", " + design.text(AttentionBellPolicy.prefixKey) + " " + summary
    }

    /// The count of what waits; with space switching, the space first.
    private var spokenValue: String {
        var parts: [String] = []
        if spaceSwitch != nil { parts.append(design.text("shared.matrix-company-copy.copy.personal")) }
        if !items.isEmpty { parts.append(String(items.count)) }
        return parts.joined(separator: ", ")
    }

    /// Desktop's account menu (`rail-account.tsx`, `attention-indicator.tsx`):
    /// the attention rows first, on a sunk rounded ground and named
    /// "Notifications" only to assistive tech (no visible heading), each with
    /// its item's tone dot; then the account's Settings row.
    private var list: some View {
        VStack(alignment: .leading, spacing: kit.space(.s1)) {
            VStack(alignment: .leading, spacing: kit.space(.s1) / 2) { // desktop gap-0.5
                ForEach(items, id: \.self) { kind in
                    row(title: label(kind), dot: dotColor(kind)) {
                        presented = false
                        open(kind)
                    }
                    .accessibilityIdentifier("home.account.attention." + kind.rawValue)
                }
            }
            .padding(kit.space(.s1))
            .background(RoundedRectangle(cornerRadius: kit.phoneRadius(.sm), style: .continuous)
                .fill(kit.color(.sunk, scheme: scheme)))
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text(verbatim: design.text(AttentionBellPolicy.notificationsKey)))
            .accessibilityIdentifier("home.account.attention.list")
            Divider()
                .padding(.horizontal, kit.space(.s3))
            if let spaceSwitch {
                row(title: RedesignCopy.text(.spaceSwitcherTitle, design: design), dot: nil) {
                    presented = false
                    spaceSwitch.open()
                }
                .accessibilityIdentifier("home.account.switchSpace")
            }
            row(title: settingsTitle, dot: nil) {
                presented = false
                openSettings()
            }
            .accessibilityIdentifier("home.account.settings")
        }
        .padding(kit.space(.s1))
        .frame(width: 300, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("home.account.attention")
    }

    /// Desktop's row `Dot`: warn for every cause the phone knows
    /// (`agent-attention.ts`: only a damaged device is danger). The face's
    /// own badge stays red, as desktop's face does.
    private func dotColor(_ kind: AttentionBellPolicy.Kind) -> Color {
        switch AttentionBellPolicy.tone([kind]) {
        case .danger?: kit.color(.danger, scheme: scheme)
        case .warn?, nil: kit.color(.warn, scheme: scheme)
        }
    }

    private func row(title: String, dot: Color?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: kit.space(.s2)) {
                if let dot {
                    Circle().fill(dot).frame(width: 8, height: 8).accessibilityHidden(true)
                }
                Text(verbatim: title)
                    .font(.subheadline)
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                    .lineLimit(2)
                Spacer(minLength: kit.space(.s2))
                Image(atum.symbol(.chevronRight))
                    .font(.caption)
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, kit.space(.s3))
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
