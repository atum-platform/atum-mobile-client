# Wave 4k agent-place export repin (W4-D10)

2026-11-29. The iPhone now pins atum-desktop main
`a2f13858413c9e76ce41f5847b75e2cccae41802` (desktop PR #185), with
manifest SHA-256 `ce15ade70cddafe5fea8f98d75088802d5f8940393022602f88cb7c3e0698a37`.
This follows the W4-D9 pin to `80c6be063967bb4f622620bfa464605f14684dc9`
from client PR #118, with manifest
`9cad63984f16550400f3477ec99399f4f581b2b695f4d46f53d0216ffc275c3e`.

The existing importer updated `atum-design.lock` and the vendored String
Catalog, copy contract, copy inventory, glyph aliases, and manifest. The
catalog and contract each grow from 4,225 to 4,229 entries. All four new
`src.matrix.agent-place-copy.COPY` keys ship in en, vi, ja, zh, and zh-Hant.
`cloud` and `aMac` take no arguments. `mac` and `macOff` each take one
required string for the Mac name. The inventory records the desktop
`agent-place-copy.ts` source, and the `Laptop` alias resolves to
`laptopcomputer`. The Kit token file retains its SHA-256
`71aaba3863620a2e758cad6e6981fd5fa164691679e25c768f0b983f9f6edc50`.

## Verification

- `scripts/import-design-exports --verify` passed. All 45 vendored files
  match the pinned desktop export byte for byte. The catalog and contract
  audit confirmed four additions and identical retained entries.
- The importer, native catalog, copy pin, and Xcode project-source suites
  passed 25 Python tests. `scripts/design_lint.py` and `git diff --check`
  passed.
- The filtered Swift package test run exited 0 with 1,101 tests passed,
  including `AtumCopyTests`, `AtumDesignTests`, and `ChatCopyContractTests`.
  Matching `AtumDesignTests` selected the full design test target.
- Swift tests and the arm64 Debug simulator `build-for-testing` shared one
  heavy-build lock with two jobs. Scratch and DerivedData were under
  `/Volumes/AtumTestFlight/w4-d10`. The coordinator interrupted Xcode during
  test-target compilation after host swapping stalled the build. Xcode
  exited 143. Hosted CI will build the test bundle.

The phone UI follow-up owns placement, state resolution, and accessibility
for the roster, chat title, and assistant card. Its reference is
`docs/mobile-export-wave4k-agent-place.md` at the pinned desktop revision.
