# Home roster time contrast

The time on a Home row uses the Kit's `ink-2` (`soft`) at medium weight.
The roster accessibility audit failed contrast on a regular-weight time drawn
in `ink-3`, and later on one drawn in `ink-2`. Both flat colours have a ratio
above 4.5 to 1. The antialiased strokes of the small digits appear lighter on
screen, and a darker colour does not make them thicker.

| Time on the Home ground | Light | Dark |
| --- | --- | --- |
| `ink-3` (first) | 5.45:1 | 6.92:1 |
| `ink-2` (now) | 9.68:1 | 11.02:1 |

On macOS, a Core Text sample drew all 1,440 times from 0:00 through 23:59
at 13 pt and 3× scale. Draw the system font with monospaced digits in white
on an 8-bit black ground with font smoothing off. Count pixels brighter than
8 and report the share of those pixels at 242 or above.

| Weight | Lowest share | Highest share |
| --- | --- | --- |
| Regular (before) | 47.7% | 58.5% |
| Medium (now) | 57.0% | 62.4% |

The sample compares weights. It does not reproduce the audit's own measure.
Medium keeps the line height and adds about 1 pt of width. Semibold stays with
unread names and section labels.

`HomeRowView` draws the roster, request and matching-chat rows at regular and
accessibility text sizes, so they all share this style. Previews, section
labels and message search results keep `ink-3`. The palette and the audit's
rules are unchanged.

`HomeShellUITests/testRosterAccessibilityAudit` checks the drawn rows in the
simulator's current appearance. `AvatarArtTests` holds the Kit text roles to
4.5:1 on their grounds in both appearances.
