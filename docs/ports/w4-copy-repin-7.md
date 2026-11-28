# Waves 4g through 4j and own-bubble token repin

The iPhone pins atum-desktop main `80c6be063967bb4f622620bfa464605f14684dc9`,
manifest SHA-256 `9cad63984f16550400f3477ec99399f4f581b2b695f4d46f53d0216ffc275c3e`.
The previous branch pin was `ec9e90041e4f5dbacfe4be72d00bd330ab508bbf`
(desktop PR #135 head), manifest `e9136dc388da23f8c88fddfff22d9b63db60abd53023182d8ee6e450bc874c39`.
That earlier pin added waves 4g and 4h on top of client main's design pin
`a13e7275f88d12b9011b646303a05437a582d739` (wave 4f).

The existing `scripts/import-design-exports` imported the committed desktop
export and updated the lock and six vendored files. The manifest covers 44
resources. The phone copy map is byte-identical to the previous pin.

## Catalog and consumers

From the previous branch pin, the catalog and contract each grew from 4,187
to 4,225 entries, with 38 additions and zero removals. Wave 4i adds 37 keys
for room upgrades, notification modes, threads, roster filtering, the agent
panel, composer skills, paid hire and first-run Connections. Wave 4j adds
`src.matrix.mobile-copy.mobileScreensCopy.connections.needsRenew` (English
“Connect again”). The inventory adds the room-upgrade and first-run
Connections source rows and records the `matrixShell` scope. The glyph count
goes from 245 to 246 with `Funnel` → `line.3.horizontal.decrease`. The UI lanes
own adoption of the new keys and glyph.

The one catalog refresh changes the English zero-count branch of
`assistantCardCopies.routineCount` to “None yet”. Its argument contract and
other locale values are unchanged. The phone's existing exact-branch
reader and compatibility fallback agree on that wording. The copy tests
exercise both paths.

The phone still reads `assistantCardCopies.petChoose`, `purposeLabel` and
`setupRow`. Desktop retired them from its source and retained their
last-exported entries byte for byte. A future phone card cleanup can
remove those readers before a later desktop export drops the entries.

## Own bubbles

Three existing dark Kit roles changed: `bubble-own` is `#ecedf0`,
`bubble-own-hover` is `#d6d8dd` and `on-bubble-own` is `#17181c`.
The light values remain `#1b1d22`, `#2c2f36` and `#ffffff`, respectively.
The phone resolves the bubble fill and text from `AtumKit.vendored()`. Message text,
captions, quote ink, search highlights and menu previews already follow
the Kit bubble pair in both appearances. Quote ink now checks whether its
container is an own bubble so own messages in flat Team Space channels
use the channel's quiet ink. On iPhone, own text is plain, file cards
have their own surface and time and delivery stay below the bubble.
`AtumKitTests` checks the fill and text role pairing in both appearances.

## Earlier change from wave 4f through waves 4g and 4h

The catalog and copy contract each grew from 4,138 to 4,187 entries,
with 52 additions, three removals, and zero refreshes. All 4,135 retained
entries are byte-identical in both files. Every addition takes zero arguments.

- Wave 4g adds `desktop.surfaces.{comingSoon,comingSoonHelp}` for the beta
  gate from desktop PR #132. Both keys have desktop wording in all five locales.
- Wave 4h adds 36 keys from desktop PR #134 under
  `src.matrix.google-write-card-copy.copies.`.
  Their suffixes are `approve`, `approved`, `approving`, `changed`, `closed`,
  `decline`, `declined`, `declining`, `retry`, `superseded`,
  `labels.{appliesTo,conversation,labels,name,oneEmail,quote,truncated}`,
  `mailbox.{add_labels,archive,mark_read,mark_unread,remove_labels,star,trash,unarchive,unstar,untrash}`,
  `question.{create_draft,create_label,update_draft}`, and
  `work.{approved,changed,declined,expired,source,superseded}`. Desktop writes
  these in English and Vietnamese and uses English for Japanese, Simplified
  Chinese, and Traditional Chinese.
- Wave 4h also adds 14 keys under
  `shared.matrix-google-write-copy.MATRIX_GOOGLE_WRITE_COPY.`. Their suffixes
  are `labels.{attachments,bcc,cc,end,forwarded,inReplyTo,location,start,subject,title,to}`
  and `message.{create-event,send-email,update-event}`. Desktop supplies all
  five locales for these keys.

The copy inventory adds the `surfaces` scope to each locale, records the
English fallback for Google write cards, and lists the desktop rail-badge
source.

Desktop's disk-alert retirement (`e8ce4357`) removed three keys.

- `src.matrix.attention-copy.copies.items.disk_critical`
- `src.matrix.attention-copy.copies.items.disk_low`
- `src.matrix.attention-copy.copies.snooze`

The phone has no readers for those keys. The attention bell builds item keys
only for `sign_in` and `protons`. The retired-copy scan now checks the three
removals alongside the earlier retired keys.

`AtumCopyTests` checks the zero-argument contract and desktop wording for
both gate keys and three Google write keys in all five locales. The gate
and Work UI lanes own adoption.

## Verification

- The existing importer and its offline `--verify` passed. All vendored files
  match the committed desktop export byte for byte. The copy scanner
  checked 1,090 Swift literals, found zero missing keys and verified all
  68 pending-key guards. The importer, native catalog, copy pin and Xcode
  project source suites passed 25 Python tests.
- The shared-lock run on implementation commit `dfadb28` started with
  18.6 GB free and exited 0. All 821 Swift package tests passed. The Debug
  build-for-testing and the non-UI AppTests passed on iPhone 18 Pro
  simulator, including the Kit tests. AppTests ran 511 tests. `lipo -archs`
  reported `arm64` for the app executable. All stages used two jobs, and
  Swift scratch, Xcode DerivedData and package checkouts stayed under
  `/Volumes/AtumTestFlight/w4-d9`. Zero UI tests ran locally.
- `python3 scripts/design_lint.py` exited 0. The outbound guard exited 1
  because Gitleaks 8.30.1 flagged the Kit file's public SHA-256 in
  `ios/Vendor/AtumDesign/manifest.json` line 8 as `generic-api-key`.
  The digest was verified directly against the vendored Kit file and the
  approved desktop export. The trusted base guard scans full history with
  default rules, so the finding blocks publication of this exact pin.
  The canonical export and guard policy retain their original bytes.
- Run the hosted `ChatKindsUITests` quote contrast case in light and dark
  and `TranscriptUITests` and `MessageMenuUITests` for bubbles and previews.
  Use `TeamSpaceRevampUITests` for flat channel rows, `HomeShellUITests` for
  the personal roster, `ChatInfoUITests` and `AssistantsWave3UITests` for
  the assistant card and routines, and `AccountConnectionsUITests` and
  `AccountConnectionsPickerUITests` for Connections. The roster-filter UI
  has its own lane.
