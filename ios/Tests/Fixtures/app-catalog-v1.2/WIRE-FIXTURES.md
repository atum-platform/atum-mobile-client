# Slice 2 Catalog About Wire Fixtures (`atum.app-catalog/1`, v1.2)

Status: **PENDING** — captured against the cloned local Supabase database on the Mac mini
(not fabricated on the MacBook Air, which does not run Docker/Colima). Both wire fixture
files below are declared in `spec/app-catalog/v1.2/contract.json` (`pack_files` and
`fixtures`), so both contract-pack validators (`contract_pack.py` / `contract_pack.mjs`),
`packages/protocol/test/app-manage-pins.test.ts`, and the CI wire seam fail closed until
the Mac mini capture lands and updates `spec/app-catalog/v1.2/PINNED-SHA256`.

## Mac mini capture command (with local Supabase running)

```bash
node scripts/run-app-manage-wire-seam.mjs --write
```

Running with `--write` clones the local Supabase database, seeds the deterministic Slice 2
apps (`wiremanaged`, `wire-plain`, `wiresessionfree`, `wirebotv1`, `wirebotv1hidden`,
`wirebotv2`) through the canonical SQL registrars (`atum.app_launch_declaration_digest`,
`atum.register_app_launch_endpoint`, `atum.register_bot_panel_launch`,
`atum.register_app_panel`, `atum.configure_app_launch_eligibility` with `cohort_gated = false`,
`atum.set_app_launch_endpoint_enabled`, `atum.app_bot_enroll`, `atum.app_bot_provision`,
`atum.bot_api_app_register`) with explicit `launch_policy = 'linked_only'` and
`connection_required = true`, executes the real HTTP Matrix domain handlers for desktop and
iOS, writes the **exact raw response bytes** from `Response.arrayBuffer()` (no
re-serialization, no pretty-printing, no appended newline), updates
`spec/app-catalog/v1.2/PINNED-SHA256` and `spec/app-manage/v1/PINNED-SHA256`, and verifies
both packs with `spec/_tools/contract_pack.py` and `spec/_tools/contract_pack.mjs`.

Normal verify runs (`node scripts/run-app-manage-wire-seam.mjs`, invoked in CI via
`SUPABASE_TEST_WORKDIR="$CI_SUPABASE_WORKDIR" pnpm test:app-manage-wire-seam`) never write
or re-pin fixtures; they require every declared fixture file to exist on disk, compare live
HTTP bytes against committed fixtures, and verify both frozen pack digests.

## Volatile fields normalized in verify mode

`SLICE2_VOLATILE_FIELDS = []` (none). Every field in the Slice 2 catalog responses is
deterministic across runs (no timestamps, random UUIDs, or host-dependent values), so
verify mode compares live HTTP bytes directly against committed bytes with
`Buffer.compare(liveBytes, committedBytes) === 0`.

## Declared wire fixture files (2 files)

- `desktop-catalog-about.json` — desktop `GET /api/matrix/v1/apps` with `wiremanaged` (About declared, `bot.transport_mode = "legacy_turn"`), `wire-plain` (no About, `bot = null`), `wiresessionfree` (`bot.transport_mode = "legacy_turn"`), `wirebotv1` (`bot.transport_mode = "bot_api"`), `wirebotv1hidden` (`bot = null`), and `wirebotv2` (`bot.transport_mode = "bot_api"`).
- `ios-catalog-about.json` — iOS domain client `GET /api/matrix/v1/apps` over the same seeded apps.
