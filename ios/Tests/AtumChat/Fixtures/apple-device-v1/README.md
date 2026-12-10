# `atum.apple-device/1`: iPhone Calendar, Reminders and Contacts over encrypted to-device events

- **Status:** frozen, 2026-12-10. An amendment is a new version directory beside this one.
- **Requirement:** `REQ-APPLE-INTEGRATIONS-01`, Wave 3 (iPhone `v1.0.8+`).
- **Sources:** the binding plan `plan-apple-integrations-20261208.md` Rev 2 (§7.1 P0-1 to P0-3, §7.2 P1-3 to P1-5,
  §7.4 OD-1 to OD-4), the audit `audit-f4-ios-todevice-apple-20261210.md` (§0 G1 to G4, §2.2, §2.3, F4-0 addendum),
  and the Sol-approved phone core `atum-mobile-client@907b9e73` (`AppleDeviceWire.swift`, `AppleDeviceGate.swift`,
  `AppleWriteLedger.swift`, `AppleSourcesPolicy.swift`). Where they differ, the phone core is what this pack locks.
- **Providers:** the iPhone bridge (S4m) and the platform Matrix adapter with its `apple_tools` plugin (S4p).
- **Consumers:** Swift (iPhone), Python (platform client), TypeScript (controller and desktop parsers).

This is the one fixture set every side tests against. `contract.json` holds the shapes, limits, state machines
and decision tables as data; `fixtures/` holds a worked example of each and the refusals each side must make.
Section 12 lists what this pack decided because no source document did.

## 1. Transport

Six event types travel as **encrypted Matrix to-device** messages. Nothing here is ever a room event, so
nothing enters room history, a notification or a preview.

| Event type | From → to | Content (exact keys) |
|---|---|---|
| `io.atum.origin` | phone → every device of the assistant user (`"*"`) | `{v, room_id, event_id, device_id, nonce, apple_capable, apple, fg}` |
| `io.atum.device.request` | assistant device → the exact phone device | `{v, id, effect_id?, op, args, room_id, owner_event_id, nonce, expires_at}` |
| `io.atum.device.progress` | phone → the requesting assistant device | `{v, id, waiting}` |
| `io.atum.device.response` | phone → the requesting assistant device | `{v, id, effect_id?, status, result?}` |
| `io.atum.device.presence` | phone → assistant devices with a turn in the last 10 minutes | `{v, device_id, state}` |
| `io.atum.device.cancel` | assistant device → the exact phone device | `{v, id}` |

- **`io.atum.origin`** is sent when the send queue reports `sentEvent` for an owner message in an assistant
  room, text or voice. It is sent **even when every source is off**: `apple_capable` is always `true` and
  `apple` lists the sources that are on and authorized, so it may be `[]`. While third-party AI consent is
  off, `apple` is always `[]`. `fg` is `true` when the app is in front; with `fg: false` the platform does
  not dispatch. The hint is a routing hint and the carrier of the nonce, never an authorization.
- **`io.atum.device.request`** goes to one device: the `device_id` of the origin hint for the turn being
  answered. It echoes that hint's `nonce` and names its `event_id` as `owner_event_id`.
- **`io.atum.device.progress`** says the phone is waiting on the person (`consent`, `confirm` or `picker`).
- **`io.atum.device.response`** answers one request `id`, once. `result` travels only with `status: "ok"`.
- **`io.atum.device.presence`** has one state, `background`, sent inside the 8 s background grace.
- **`io.atum.device.cancel`** is sent on Stop.

## 2. Field rules

| Field | Rule |
|---|---|
| `v` | The integer `1`. Anything else does not parse. |
| Unknown keys | Refused at every level. Senders omit an absent optional field; `null` is not a wire value. |
| `id`, `effect_id`, `device_id`, reminder and event ids | 1 to 255 printable ASCII characters, no space. |
| `room_id`, `event_id`, `owner_event_id` | As above, starting `!` and `$`. |
| `nonce` | Opaque, 1 to 128 printable ASCII characters. The phone writes 32 random bytes as 64 lowercase hex. Compared byte for byte, in constant time. |
| `expires_at` | Integer milliseconds since 1970 (the Matrix timestamp convention). |
| Instants | ISO 8601 with an explicit offset, `Z` or `±hh:mm`, with no fraction or exactly three fractional digits: `2026-12-12T09:30:00+07:00`, `2026-12-12T02:30:00.250Z`. The pattern is necessary, not sufficient: the value must also be a real instant. |
| Reminder `due` | An instant, or a date-only `YYYY-MM-DD`. |
| Text | Sent trimmed. Bounds are in Unicode code points; the phone counts user-perceived characters after trimming, which is never more. A title that is empty after trimming does not parse. |
| Request size | At most 4,096 bytes. Applies to every event type except the response. |
| Response size | At most 65,536 bytes. A response that would be larger is sent as the same `id` and `effect_id` with `status: "unavailable"` and no result. Nothing is truncated. |

**Names refused at any depth**, in this and every later minor version:

- in every direction, identity the receiver takes from attestation instead: `sender`, `sender_id`,
  `sender_device_id`, `user_id`;
- in requests and in everything the phone sends to an assistant device, other people: `attendees`,
  `invitees`, `organizer`;
- in everything the phone sends to an assistant device, the contact fields this integration never reads:
  `note`, `birthday`, `postal_addresses`, `image_data`, `thumbnail_image_data`.

**`nonce`** is required on `io.atum.origin` and `io.atum.device.request`, and must not appear on
`io.atum.device.progress`, `io.atum.device.response`, `io.atum.device.presence` or `io.atum.device.cancel`.

Sizes are UTF-8 bytes of the content as compact JSON. The checkers measure the form with sorted keys and
no insignificant whitespace; a sender whose serializer escapes more than that (for example `\/`) measures
its own output, which is never smaller.

## 3. Operations

The operation map is closed. Both sides hold it: the platform never sends another name, and the phone
refuses any it receives. There is no delete operation, no Notes operation on iPhone, no `calendar.update`
in this version, no contact write, and no way for a request to name attendees or a destination calendar
or list: new items go to the owner's OS default.

| `op` | Source | Kind | `args` | `result` when `ok` |
|---|---|---|---|---|
| `calendar.events` | calendar | read | `{start, end, limit?}`: `end > start`, span ≤ 31 days, `limit` 1–50 (default 50) | `{events, more}` |
| `calendar.create` | calendar | create | `{title, start, end, all_day?, location?, notes?, external_content_read_in_turn}`: `end ≥ start`, span ≤ 31 days | `{id, saved, destination, confirmed}` |
| `reminders.list` | reminders | read | `{scope, days?, limit?}`: `scope` `open` or `due`, `days` 1–30, `limit` 1–50 (default 50) | `{reminders, more}` |
| `reminders.create` | reminders | create | `{title, due?, notes?, repeat?, external_content_read_in_turn}`: `repeat` `daily`, `weekly`, `monthly` or `yearly` | `{id, saved, destination, confirmed}` |
| `reminders.complete` | reminders | completion | `{id, external_content_read_in_turn}`: one reminder per request | `{id, title, destination, confirmed}` |
| `contacts.search` | contacts | read | `{query, limit?}`: `query` 2–80 characters, `limit` 1–10 (default 10) | `{contacts, picked}` |
| `status` | none | read | `{}` | `{calendar, reminders, contacts}` |

- **`effect_id`** is required on the three writes and optional on reads. A response repeats the request's
  `effect_id` when it had one.
- **`external_content_read_in_turn`** is required on every write. A write without it does not parse, so a
  missing flag never reads as "no external content". The platform sets it to `true` when any untrusted
  external content (email, web page, external document) was read earlier in the turn.
- **Titles** are 1–200 characters, **locations** 1–200, **notes** 1–2,000 in a request.
- **Rows.** An event row is `{id, title, start, end, all_day, calendar, location?, notes?}`; a reminder row is
  `{id, title, list, due?, notes?}`. Row notes are cut by the phone to 500 characters and a row title may be
  empty. `more` is `true` when rows were left out. Events never carry attendees or an organizer.
- **Write results** echo what was saved (`saved`), where (`destination: {name, verified_personal}`) and how
  it was authorized (`confirmed`: the person tapped Save on the exact preview). The assistant's reply states
  these values, never its own.
- **Contacts.** The result is `{contacts, picked}`. At most **one contact** leaves the phone, as
  `{name, organization?, phones, emails}` with labelled values, and **an unselected value never leaves it**:
  - The person chooses on the phone (`progress` `picker`) in both ambiguous cases: more than one contact
    matches, **or** the one match has more than one phone or more than one email. They pick one person and
    one value. The result then has `picked: true` and exactly that one value: one phone and no email, or one
    email and no phone. "None of these" is `cancelled`.
  - With nothing to choose (one match with at most one phone and at most one email), the result has
    `picked: false` and those values.
  - No match is `{"contacts": [], "picked": false}`.

  `limit` bounds how many matches the phone lists locally. There is no notes, birthday, address or photo field.
- **`status`** reports each source as `ready`, `off`, `needs_permission` or `restricted`; contacts may also be
  `limited` (iOS limited access: search sees only what the person shared). It never prompts.

## 4. Status vocabulary

Closed. A phone response carries exactly one; the platform also uses the same words for outcomes it
decides itself (section 9).

| `status` | Meaning | Saved anything? |
|---|---|---|
| `ok` | Done; `result` is present. | Writes: yes |
| `source_off` | The source switch is off, or third-party AI consent is off, at admission or when rechecked before release. | No |
| `needs_permission` | The switch is on but iOS has not granted, has denied, or restricts access. | No |
| `phone_not_open` | The app is not in front or the session is not current; or the platform never dispatched. | No |
| `outcome_unknown` | A write may or may not have been saved. Includes a write stopped after dispatch that the phone did not answer, and a refused repeat of a write the phone has on record (section 5.2). Terminal: never retried anywhere. | Unknown |
| `cancelled` | The person cancelled or chose "None of these"; or the turn was stopped and nothing can have been saved. | No |
| `confirm_required` | An exact-preview confirmation was needed and was not given in time. | No |
| `limit_reached` | The 21st request for one owner message, or the 4th reminder completion. | No |
| `unavailable` | The answer would exceed 64 KiB, or the phone could not safely record the request. | No |
| `conflict` | The `effect_id` was already used for a different write, or the reminder to complete is gone. | No |

## 5. The phone's execution gate

Every check must pass or there is no EventKit or Contacts call. The checks keep the audit's numbers and
run in this order; the first failure decides the outcome.

| # | Check | On failure |
|---|---|---|
| 1 | The message arrived encrypted (`encryptionInfo != nil`). | drop |
| 2 | The **attested** sender (`encryptionInfo.senderId`, never the outer sender) is one of the owner's own assistants. | drop |
| 3 | A sender device is present and `shieldStateStrict` is not red for `unknownDevice` or `mismatchedSender`. | drop |
| 9 | The content parses: exact keys, bounds, closed operation map. It runs here because checks 4–7 read its fields. | drop |
| 4 | `room_id` is proven a two-member private Megolm assistant room with that exact assistant. | drop |
| 5 | `owner_event_id` is in **this phone's** own-send log for that room and assistant, sent less than 10 minutes ago, and `nonce` equals the nonce this phone put in that turn's origin hint. | drop |
| 6 | `now < min(expires_at, own send + 10 min)` on the phone's own clock. | drop |
| 7 | `id` has not been admitted before, and fewer than 20 requests were admitted for that owner message. | replay: drop. 21st: `limit_reached` |
| 8 | The app is in front and the session is current; third-party AI consent is on; the source switch is on; iOS has granted access. | `phone_not_open`; `source_off`; `source_off`; `needs_permission` |

- **Drop** means no answer at all. A malformed request or an unknown `op` is dropped, not answered.
- **Check 3 is not "any red shield".** The assistant's device is unsigned, which the strict shield shows as
  red `unsignedDevice`; that must pass. Only the two codes above drop. The nonce echo of check 5 is what
  binds the device (audit G1).
- **Check 8 with AI consent off** answers `source_off` for every operation, `status` included, so no source
  state leaves the phone without consent. With consent on, `status` needs no switch and no grant.
- **Counting.** A request dropped at checks 1–6 does not consume its `id`. An admitted request counts toward
  the 20 even if check 8 then refuses it. A `limit_reached` request is not remembered.
- **Prompts.** A request that reaches `source_off` or `needs_permission` at check 8 was typed on this phone
  and the app is in front, so the phone may first show the AI-consent prerequisite, the consent card or the
  OS dialog (never while "Not now" suppresses the card or iOS restricts the source). It sends `progress`
  `consent` before showing any of them. If the person allows, the request runs and is answered normally;
  otherwise the status stands.
- A phone that cannot remember another request `id` without forgetting a live one answers `unavailable`.
- The answer goes only to the attested sender and sender device of the request.

`vector.gate.*` fixtures give the facts and the verdict for each row, including the edges: the last
millisecond of the window, the 20th and 21st request, and which refusal wins when two apply.

### 5.1 Recheck before release

Passing the gate is not enough to release content. The phone **must** read third-party AI consent, the
source switch and the OS grant again, in that order:

- **for a read**, after the device work and before it sends the response;
- **for a write**, after any consent card or exact preview and immediately before the save.

| Found at the recheck | The phone does | Answers |
|---|---|---|
| AI consent off (any operation, `status` included) | discards the result, or does not save | `source_off` |
| The source switch off | discards the result, or does not save | `source_off` |
| The OS grant gone or restricted | discards the result, or does not save | `needs_permission` |
| All still hold | sends the response, or saves | as normal |

So a switch turned off, or consent withdrawn, while a request is pending stops it at once: no Apple content
leaves the phone on a consent that no longer holds, and nothing fetched is kept. A write refused here saved
nothing; its ledger record becomes `done` with that answer. Once a save has committed, the phone never
answers `source_off` for that write again (section 5.2). `vector.release.*` gives each row, with
`holding: "result"` for a read and `holding: "save"` for a write.

### 5.2 A refusal never denies a recorded write

`limit_reached`, `unavailable`, `phone_not_open`, `source_off` and `needs_permission` all mean "nothing was
saved". That is true for a request the phone has never run. It is not true for a **repeat of a write the
phone already has on record**: for example the phone saved a reminder, its response was lost, the owner
turned Reminders off, and the retransmit then reached check 8.

So, when check 7 or check 8 would answer a write with one of those five statuses, the phone first looks up
the request's `effect_id` in the ledger:

| Ledger | The phone answers |
|---|---|
| A record for the **same write** (same owner message, operation and arguments), in any state: `pending`, `done` or `outcome_unknown` | **`outcome_unknown`**, with no result |
| No record, or a record for a different write | the gate's status |

A read has no record, so its refusal always stands.

`outcome_unknown` is chosen over repeating the stored answer on purpose. It never says "nothing was saved",
and it releases none of the stored echo after the switch or consent was withdrawn, so both the honesty rule
and the withdrawal rule hold. The cost is that a saved write is reported as "could not confirm"; the reply
asks the owner to check. With the source on and consent given, the same repeat passes the gate and gets
the stored answer as section 7 describes. `vector.recorded-write.*` gives every row.

## 6. Cancel

`io.atum.device.cancel` passes checks 1–3 and must come from the **same attested sender and device** as the
pending request it names. Anything else is dropped (`vector.cancel.*`). An accepted cancel dismisses any
prompt; if nothing was saved yet the phone answers `cancelled` and saves nothing. If the save had already
committed, the phone's answer is `ok`: a cancel never undoes a save and never hides one. A cancel for an
`id` the phone never received is dropped. A local Stop tap on the
phone does the same for that owner message.

## 7. The write ledger

Each write has one **stable `effect_id`**, made once by the platform and carried unchanged through every
hop and every retransmit. The phone keeps a durable record per `effect_id`:

```
pending ──saved──────────────▶ done             (answer stored: ok and the echo)
pending ──not_saved──────────▶ done             (answer stored: cancelled, confirm_required, conflict,
                                                 or source_off / needs_permission from the recheck)
pending ──save_threw─────────▶ outcome_unknown
pending ──launch_found_pending▶ outcome_unknown (the app died between record and save)
```

`done` and `outcome_unknown` are terminal. The order on the phone is: write `pending` durably, show the
exact preview if section 8 asks for it, recheck (section 5.1), save, write `done`.

When a write request passes the gate, the ledger answers before anything else runs (`vector.ledger-begin.*`):

| Ledger state for this `effect_id` | Answer |
|---|---|
| A record exists for a **different** owner message, operation or arguments | `conflict`; nothing runs |
| `done`, same write | the stored answer again; nothing runs |
| `pending` or `outcome_unknown`, same write | `outcome_unknown`; nothing runs |
| No record, a completion, and three completions already begun for this owner message | `limit_reached` |
| No record, and the ledger cannot take another record without dropping a live one | `unavailable` |
| No record otherwise | record `pending`, then run |

- "Same write" means the same `owner_event_id`, the same `op`, and the same SHA-256 of the canonical
  (sorted-key) JSON of `{args, op}` built from the validated arguments. The digest never leaves the phone;
  a retransmit must simply repeat `op`, `args` and `owner_event_id` unchanged.
- The completion cap (W2) counts completions **begun** for the owner message in any state: one that is
  pending or unknown may have saved.
- `outcome_unknown` is never re-executed: not by the phone, not by the platform, not on another device.
- This table applies to a request that **passed** the gate. A repeat that the gate refuses at check 7 or 8
  is answered by section 5.2, never with a status that means "nothing was saved".

## 8. OD-2: when a write saves without a dialog

A write auto-saves only when **all** of these hold; otherwise the phone shows the exact preview (operation,
destination name, every value) and saves only on the person's tap (`vector.od2.*`):

1. it is a live owner turn (on the phone, checks 5 and 6 establish this);
2. `external_content_read_in_turn` is `false`;
3. it creates or completes, never changes or removes;
4. the destination is **verified personal**.

On iOS, verified personal means exactly `EKCalendar.type == .local && !isSubscribed`. EventKit has no public
sharing API (audit G4), so an iCloud, CalDAV or Exchange calendar or list is never verified and always
confirms. A result with `confirmed: false` therefore always has `destination.verified_personal: true`; the
checkers enforce this as an invariant and the platform refuses a response that breaks it.

The preview sends `progress` `confirm` first. No tap within 90 s is `confirm_required`; Cancel is `cancelled`.

## 9. Platform rules (S4p)

**Attestation of everything the phone sends.** The platform acts on a phone event only when mautrix
delivered it as a `DecryptedOlmEvent` and all of these hold (`vector.attestation.*`):

1. the sender is the assistant's owner;
2. the crypto store holds a device for `(sender, sender_key)`
   (`crypto_store.find_device_by_key`); `sender_device` inside the payload is a claim and is not used;
3. that attested device is the expected one: `content.device_id` for `io.atum.origin` and
   `io.atum.device.presence`, and the device the request was sent to for `io.atum.device.progress` and
   `io.atum.device.response`;
4. a progress or response names a pending request `id`.

Otherwise the event is ignored. None of the six types ever starts a turn.

**The waiter** (`request_waiter`). One per tool call:

| State | Leaves on | To |
|---|---|---|
| `awaiting_hint` (at most 2 s) | a fresh hint for this owner message with `fg: true` | `dispatched` |
| | no hint in time, or the phone last said `background` | `not_dispatched` |
| `dispatched` (15 s silent window) | `response` | `answered` |
| | `progress` | `prompting` |
| | one retransmit | `retransmitted` |
| | the window ends | `unanswered` |
| `retransmitted` | as `dispatched`, but no further retransmit | |
| `prompting` (90 s) | `progress` (restarts the 90 s) / `response` / the window ends | `prompting` / `answered` / `unanswered` |
| `awaiting_hint` | Stop (nothing was dispatched) | `stopped` |
| `dispatched`, `retransmitted`, `prompting` | Stop on a **read**: send the cancels | `stopped` |
| | Stop on a **write**: send the cancels | `cancelling` |
| `cancelling` (15 s) | `response` | `answered` |
| | the wait ends | `unanswered` |

What the tool then reports (`vector.waiter-outcome.*`): `answered` gives the response's status;
`not_dispatched` gives `phone_not_open`; `unanswered` gives `unavailable` for a read and **`outcome_unknown`
for a write**; `stopped` gives `cancelled`. A response that arrives after a terminal state is ignored.

- **Stop never claims a write was not saved unless the phone says so.** `stopped`, and so `cancelled` from
  the platform alone, is reachable only when nothing was dispatched or the request was a read. A write
  that was dispatched and not yet answered may already have been saved when Stop arrives. The waiter sends
  the cancels and waits up to 15 s for the phone's answer: `cancelled` confirms nothing was saved, `ok` means
  the save had already committed, and no answer is `outcome_unknown`.
- **Stop cancels every dispatched, unanswered request `id` of the effect** (`vector.stop-cancel.*`): the
  original `id` and, after a retransmit, the retransmitted `id` as well, each as its own
  `io.atum.device.cancel` to the same device (`cancel.json`, `cancel.retransmit.json`). The phone cancels by
  exact `id`, so cancelling only one would leave the other able to run. A response or progress naming either
  `id` belongs to the same waiter.

- **Honesty.** `phone_not_open` is reported by the platform only when nothing was dispatched. Transport
  acceptance is never treated as a save.
- **One device.** After dispatch the platform never sends the same effect to another phone or to a Mac.
- **One retransmit.** At most one, to the same device, with the same `effect_id`, `op`, `args`, `owner_event_id`
  and `nonce`, a **new `id`**, and an `expires_at` no later than the first. It exists because the phone's
  notification extension can consume a to-device message before the app sees it (audit G3); the ledger
  makes it safe.
- **Each `waiting` value at most once per request.** A repeat does not restart the prompt window.
- **Scheduled and delegated runs never dispatch a write** (plan W1). The phone cannot see this; the platform
  enforces it before the waiter starts.

**Zero Apple bytes in receipts and logs (P0-1).** A host effect receipt, a status endpoint and every log
line on every runtime may carry only the facts of `receipt.metadata`: `op`, `source`, `status`, a drop code,
`id`, `effect_id`, a row `count`, a byte count and a duration. Never `args`, `result`, the nonce, a title,
a name, a number, a query, a time or a destination. Restart, Stop, sign-out and source revocation must not
be able to recover Apple content from a receipt, because none was written.

## 10. State machines and limits

Both machines are in `contract.json` with their legal sequences and one illegal sequence per rule. The
limits are `parameters` there:

| Parameter | Value |
|---|---|
| Hint wait / silent window / prompt window / cancel confirmation wait | 2 s / 15 s / 90 s / 15 s |
| Own-send window; presence "recent turn" | 10 min |
| Background grace | 8 s |
| Requests per owner message | 20 |
| Reminder completions per owner message | 3 |
| Same-device retransmits | 1 |
| Request / response size | 4,096 / 65,536 bytes |
| Calendar window | 31 days |
| Rows; reminder look-ahead days; contact matches listed | 50; 30; 10 |
| Contacts per response; phones per contact; emails per contact | 1; 1; 1 |

## 11. Using the fixtures

- Files without `.reject` must be produced or accepted by the side that owns the message. Files ending
  `.reject.json` must be refused. For a request or cancel, "refused" means dropped with no answer.
- `request.<op>.json`, `response.ok.<op>.json`, `args.<op>.json` and `result.<op>.json` are one conversation:
  every request echoes the nonce and event of `origin.all-sources.json`, and each response answers the
  request of the same operation. `request.reminders.create.retransmit.json` is the one legal retransmit;
  `cancel.json` and `cancel.retransmit.json` are the two cancels Stop sends for that effect.
- `response.oversize.reject.json` is within every field bound and over 64 KiB (multi-byte text); the phone
  must send `response.unavailable.oversize.json` in its place. It exists to catch a byte count taken in
  UTF-16 units or characters.
- `vector.*` files are decision vectors: feed `facts` to your implementation and compare the rest. A
  `vector.*.reject.json` states a wrong outcome for its facts; your implementation must not produce it.
- The checker's violation category for a refusal under a union type (`io.atum.device.request`,
  `io.atum.device.response`, `result.contacts.search`, every `vector.*`) is `variant`; the other `args.<op>`
  and `result.<op>` fixtures name the precise fault.
- Every title, name, number, query and note in the fixtures is invented, and doubles as a canary: a log
  or receipt test greps for them and must find none.

## 12. Decisions this pack locks

The source documents did not fix these. They are binding from this version on; changing one is a new
version.

1. **Results.** The shapes in section 3, including `saved`, `destination` and `confirmed` on writes, row
   notes cut to 500 characters, and `status` values.
2. **Contacts.** The request names no kind of value, so "more than one value of the needed kind" (audit §3.2)
   is read as more than one phone or more than one email. `picked` says whether the person chose on the
   phone; `limit` bounds the local list (plan §7.2 P1-5).
3. **`fg` is a boolean**, as the phone core encodes it; `fg: false` means do not dispatch.
4. **`reminders.list` defaults.** `open` is every incomplete reminder. `due` is incomplete reminders due on or
   before the end of the day `days − 1` days from today in the phone's time zone, overdue included; `days`
   defaults to 1. Rows are ordered by due time, undated last. The platform should send `days` and `limit`
   explicitly.
5. **Instants have zero or exactly three fractional digits.** The phone core accepts more; senders write this.
6. **Result instants** should carry the phone's current UTC offset so the local day is readable; `Z` is valid.
7. **The waiter**: `progress` restarts the 90 s window, each `waiting` value counts once, a retransmit uses a
   new `id`, `unanswered` maps to `unavailable` (read) or `outcome_unknown` (write), and a stopped write waits
   15 s (the silent window's length) for the phone's answer before it reports `outcome_unknown`.
8. **`conflict`** also covers a reminder that no longer exists or is already completed.
9. **`unavailable`** also covers a phone that cannot record a request or an effect without forgetting a
   live one (the phone core fails closed there).
10. **The record allow-list** of `receipt.metadata` for receipts and logs.
11. **The recheck point for a write** is immediately before the save (plan §7.1 P0-2). The response to that
    save follows at once, from the ledger.
12. **A refused repeat of a recorded write answers `outcome_unknown`** (section 5.2), in every record state
    and for every "nothing saved" refusal, not only `source_off`. Repeating a stored no-save answer such as
    `cancelled` would be more precise; one rule for all cases was preferred.

Not part of the wire: the phone core tolerates `null` for an absent optional field and an empty optional
text. Senders must not rely on either.

## 13. Verification

```bash
pnpm verify:apple-device-contract
```

runs `node spec/apple-device/author-pack.mjs --check` (the pack is byte-identical to what its author script
derives, and every decision vector agrees with the script's reference functions) and then both pack
checkers, `spec/_tools/contract_pack.py` and `spec/_tools/contract_pack.mjs`.
