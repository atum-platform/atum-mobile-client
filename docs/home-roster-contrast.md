# Home roster time contrast

The time on a Home row uses the Kit's `ink-2` (`soft`).
The roster accessibility audit failed contrast on a time drawn in `ink-3`.
The original flat colour has a ratio above 4.5 to 1. The antialiased strokes
of the small digits appear lighter on screen.

| Time on the Home ground | Light | Dark |
| --- | --- | --- |
| `ink-3` (before) | 5.45:1 | 6.92:1 |
| `ink-2` (now) | 9.68:1 | 11.02:1 |

`HomeRowView` draws the roster, request and matching-chat rows at regular and
accessibility text sizes, so they all share this colour. Previews, section
labels and message search results keep `ink-3`. The palette and the audit's
rules are unchanged.

`HomeShellUITests/testRosterAccessibilityAudit` checks the drawn rows in the
simulator's current appearance. `AvatarArtTests` holds the Kit text roles to
4.5:1 on their grounds in both appearances.
