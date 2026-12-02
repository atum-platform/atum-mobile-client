# Drive "Share access" on the iPhone (feat/forward-share-iphone, 3 Dec)

Owner, 1 Dec: "forwarding gives live, revocable access". Owner, 3 Dec: "go with
your judgement on all" (so "Share access" is the Forward default) and "should we
be building the app screens for it?" (yes).

Contract: `atum.identity-forward/1`, platform `spec/identity-forward/v1`
(merged in platform #991). README §10 gives the phone receive, open, the revoked
and unavailable states, then send parity. The pack minus its README is copied
verbatim into `ios/Tests/Fixtures/identity-forward-v1/` (`PROVENANCE.json` names
the source commit; `PINNED-SHA256` is the pack digest).

## Gate

Nothing shows unless `/me` answers with exactly one `Atum-Identity-Forward: 1`
response header (`DriveShareWire.isAdvertised`). The header is off in production
today, so every surface below is hidden until the platform turns it on.

- `NativeDomainClient.meRead(for:)` returns the header beside `OIDCMe`;
  `LiveAppModel.readBetaFeatures` records it as `identityForwardAdvertised`.
- The flag is in memory only. It starts off on every launch and is cleared with
  the account (`context` didSet). It is never persisted, so a server that turns
  the capability off hides the feature at the next read.
- `LiveAppModel.driveShareHost` is the one gate: nil unless the flag is on and
  the domain client and Matrix session are live. `AppRoot` puts it in the
  environment (`DriveShareHosting`); without it, a share event draws its plain
  fallback line and Drive offers only its existing Share.

## Receive

| Phone | Contract |
| --- | --- |
| `ChatDriveShare.parse` (AtumChat) | §5. Exact keys `msgtype`, `body`, `io.atum.drive_share`; constant body; marker keys exactly `v`, `grant_id`, `kind`; `v` an integer 1. Every reject fixture (`event-with-url/name/extra-key/token`) is not a card. |
| `ItemMapper` | Parses only a non-edited `.message` whose body is the constant line. |
| `DriveShareCard` | The name and state come from `GET /drive-shares/{id}` (`DriveShareReceipt`), never from the event. |
| `DriveShareCardState` | active / pending (grantor, prepared) / revoked ("Access was removed") / unavailable / failed (transient, Retry). `share_unavailable` and any 403/404 are one answer (§6.1); 410 or `share_revoked` is revoked. |
| Open (`DriveShareHost.open`, `DriveShareDownload`, `DriveShareIngress`) | §6. `POST …/open`, then `GET https://drive.atumplatform.com/atum/drive-shares/{id}/content` with `Atum-Drive-Share-Grant` and a `Range`, 1 MiB at a time, so a revoke between ranges stops the next one. An expired or stale grant opens again (which says why); the grant reopens 5 s before it lapses. Sizes and `Content-Range` must add up; on any failure the partial file is removed. Then Quick Look (`DriveQuickLook`, now shared from `DriveScreen`). The file is in a private temporary folder and removed when the preview closes. |
| `keepNote` under Open | §2: the recipient is told a saved copy stays with them. |
| `MessageForwarding` | A share event is never forwarded (the grant names one person). |

## Send parity

Drive's item menu gains "Send to a chat" (`DriveShareSendSheet`) beside the
existing Share, only with the host.

- Targets: people rows only (`LiveAppModel.driveShareTargets`: kind `.people`,
  not an app bot, invitation or company conversation, two members, the other
  member not a known agent or bot). The platform checks the room again at
  prepare and confirm (`room_not_direct`).
- "Share access" is the default; "Send a copy" is the alternative. Each says
  what it means when chosen (§2).
- Share access (`DriveShareSender`): prepare → send the returned event with
  Matrix transaction ID `atum-ds-<requestId>` → confirm. The outbox
  (`DriveShareOutbox`, account-scoped `UserDefaults`, identifiers only, no name
  or stream grant) keeps the entry until confirm. A repeat tap reuses the
  entry's request ID; a lost reply resends the same transaction; launch resumes
  every entry (`DriveShareHost.resume`). `grant_exists` → "Already shared",
  nothing sent. `delivery_unconfirmed` → resend the same transaction.
- Send a copy: the Drive file (`DriveFeatureModel.localCopy(of:)`) staged under
  its own name and sent through the SDK as an ordinary file
  (`LiveMatrixSession.sendDriveCopy`), so an encrypted room stays encrypted.
- Revoke: the sender's card shows "Stop sharing" with a confirmation that says
  saved copies stay with the recipient (§2). One revoke request ID per grant
  per session, so a retry replays.

## Decisions (made here, no owner question needed)

1. **Share access only in unencrypted rooms.** The pinned Matrix SDK has no
   caller-supplied transaction ID on its sends (see `RoomForwarding.send` and
   the agent screen continuation), and the contract needs `atum-ds-<requestId>`.
   The phone therefore sends the prepared event with the session's own
   custody-checked `PUT …/send/m.room.message/{txn}`, exactly as the agent
   screen does, and allows that only in a plain room (a raw PUT into an
   encrypted room would be plaintext). Chats are plain by default, so this
   covers the normal case; an encrypted chat offers "Send a copy" and says why.
   When the SDK exposes a transaction ID, the PUT becomes an SDK send.
2. **Copy keys** are proposed under `src.matrix.mobile-copy.mobilePhoneCopy.driveShare.`
   (20 keys, PENDING in `tests/test_copy_keys_in_pin.py`, read behind
   `design.copy.contains`). Shared verbs reuse pinned `chat-copy` forward words
   and `desktop.common.cancel`. en and vi are product copy; ja, zh and zh-Hant
   need copy review. The desktop lane should export the same keys.
3. **The capability flag is not persisted** (unlike `betaFeatures`), so a
   restart never shows the feature before the server says it is on.
4. **One Quick Look sheet at the app root** (`DriveShareHosting`), not one per
   card, so two cards cannot race for the presentation.
5. **The project file is edited by hand** for the five new App sources:
   regenerating with xcodegen reorders the hand-maintained project and drops
   hand-added entries.

## Not done here

- No "Shared by me" list screen (desktop owns it first; the list route and
  `DriveShareList` decoder are ready).
- Group rooms, threads and `m.relates_to` are out of v1 (§11).
- No Xcode build or simulator run locally (disk); hosted CI builds and runs
  `swift test`. Locally: `swiftc -parse` on every touched file, a `swiftc
  -typecheck` of the pure layers, and the new `DriveSharesTests` (22 tests) run
  through a small XCTest shim compiled with `swiftc` against the real sources
  and fixtures: 22 passed.

## Verification

- `DriveSharesTests` (`ios/Tests`): gate, routes, request encoding against the
  fixtures and the vector, forbidden client fields, every accept and reject
  fixture, refusal envelopes, the room event and its rejects, no forwarding,
  card states (B opens, C with a copied event, revoke), idempotency (one request
  ID, one transaction, replayed prepare, resume after restart), `grant_exists`,
  `delivery_unconfirmed`, account-scoped outbox, ranged download (all ranges,
  revoke between ranges keeps nothing, lapsing grant reopens, whole-body 200),
  ingress request, and the Matrix PUT.
- `python3 -m unittest tests.test_copy_keys_in_pin tests.test_design_lint tests.test_ios_project_sources`
- `python3 scripts/design_lint.py`
- `plutil -lint ios/AtumMobile.xcodeproj/project.pbxproj`
- `bash scripts/pre-push-public origin/main HEAD`
