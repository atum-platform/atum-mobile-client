# `atum.contacts/1` — Personal Contacts Wire Contract (Frozen)

Frozen platform wire contract for `REQ-CONTACT-MANAGEMENT-01` Wave `P1`: personal contacts stored
under `/api/matrix/v1/contacts`.

## Scope and boundaries

- **Routes:**
  - `GET /api/matrix/v1/contacts`
  - `GET /api/matrix/v1/contacts/{contactId}`
  - `POST /api/matrix/v1/contacts`
  - `PATCH /api/matrix/v1/contacts/{contactId}`
  - `DELETE /api/matrix/v1/contacts/{contactId}`
- **Feature flag:** `ATUM_MATRIX_CONTACTS_ENABLED` (default OFF). When disabled, every route returns
  `404 { "schemaVersion": 1, "error": "not_found" }`.
- **Auth:** MAS human bearer through native domain admission (`desktop` and `ios` transports only).
  Requests carrying `cookie`, `origin`, `x-atum-principal`, `x-atum-controller`,
  `x-atum-runtime-credential`, or `x-atum-executor` receive `403 denied`. Browser tokens, runtime
  bearers, controller credentials, and executor credentials are refused.
- **Versioning:** Every request body and every JSON response carries `"schemaVersion": 1`. Bodies
  are strict; unknown fields or unknown schema versions return `400 invalid`.
- **No identity leakage:** Contact objects never expose internal principal UUIDs, handles, display
  names, or transport metadata. Subjects are addressed exclusively by `subject.matrixUser` and carry
  `subject.state` (`"active"` | `"unavailable"`).

## Text fields and canonical wire rules

Clients sanitize user input (NFC normalization, trim, collapse whitespace) before submission; both
requests and responses on the wire MUST satisfy the exact same canonical rules (`400 invalid`
otherwise):

- `alias`: `string | null`, `1..120` Unicode scalar values (code points), NFC-normalized, trimmed,
  internal whitespace collapsed to single ASCII spaces (`0x20`). Whitespace-only, untrimmed,
  non-NFC (e.g. NFD), non-ASCII whitespace, control characters, line breaks, and Unicode bidi
  controls/overrides are rejected (`400`). Owner-authored and frozen on the server.
- `relationship`: `string | null`, `1..64` Unicode scalar values (code points), free text in the
  owner's words (no server enum); identical canonical rules to `alias`.
- `note`: `string | null`, `1..1000` Unicode scalar values (code points, which guarantees at most
  `4000` UTF-8 bytes), NFC-normalized, trimmed of leading/trailing spaces and `\n`, internal
  horizontal spaces collapsed to single ASCII spaces with no spaces adjacent to `\n`. `\n` is
  permitted between non-empty tokens; all other control characters, non-ASCII whitespace, Unicode
  line/paragraph separators, and bidi controls/overrides are rejected (`400`).
- Empty or whitespace-only text is `400 invalid`; explicit `null` clears a field.

## Fencing, conflicts, and retry safety

- **`bookRevision`:** One monotonic integer counter per owner starting at `0`, incremented on every
  save, edit, removal, and S10 subject-erasure deletion affecting that owner.
- **Book-fenced saves (no replay key):** `POST /api/matrix/v1/contacts` requires
  `expectedBookRevision` to match the owner's current `bookRevision`. There is no `requestId` or
  replay receipt table.
  - If the book moved, `POST` creates nothing and returns `409` with `error: "conflict"`,
    `scope: "book"`, `current: Contact | null` (the server's present record for that subject), and
    the current `bookRevision`.
  - If `expectedBookRevision` matches and the subject is already saved, `POST` returns `409` with
    `error: "conflict"`, `scope: "contact"`, `current: Contact`, and `bookRevision`.
  - Cap is `500` contacts per owner; exceeding it returns `409` with `error: "limit_reached"`,
    `limit: 500`, and `bookRevision`.
- **Contact-fenced edits and removals:** `PATCH` and `DELETE` require `expectedRevision` matching
  the contact's own `revision` (`>= 1`) and succeed regardless of `subject.state`. Stale revisions
  return `409` with `error: "conflict"`, `scope: "contact"`, `current: Contact`, and `bookRevision`.
  `DELETE` is a hard delete; re-saving the same subject allocates a new `contactId` at `revision: 1`.
- **Uniform subject refusal:** Self, bots/agents, suspended, deleting, deleted, and unknown MXIDs
  all return the identical `404 { "schemaVersion": 1, "error": "subject_unavailable" }` on `POST`.
- **Error-as-empty prohibition:** Store or authority failures return `503 unavailable` (never
  `200 { contacts: [] }`). Clients replace cached state only from authoritative `200`/`201` bodies
  or `409 conflict` `current`.
