# company-board-v1.1

Byte-for-byte copies of the Platform's frozen Board fixtures, for the phone's
three `atum.company-board/1.1` routes (`X-Atum-Company-Board: 1.1`). Source:
`spec/company-board/v1.1/fixtures/` (pinned digest
`e270eab0023476f32a08e958df7d179222e731bdc9bbf7e2eed9d2e5bf5f9e9b`) and, for
the `v1-` files, `spec/company-board/v1/fixtures/`, whose create, patch,
accept and archive command shapes are unchanged in 1.1. Schemas:
`packages/protocol/src/company-board.ts`.

- `GET /api/matrix/v1/companies/{companyId}/board` → `page.response.json`
- `GET /api/matrix/v1/companies/{companyId}/board/cards/{cardId}` → `card.response.json`
- `POST /api/matrix/v1/companies/{companyId}/board/commands` → the stale-revision
  answer `stale-conflict.response.json` (and its invalid twin, whose revisions
  are equal); request shapes `v1-create`, `v1-patch`, `patch-priority`,
  `v1-accept`, `checklist` (an add) and `v1-archive`
- refused requests: `priority-enum` (unknown priority) and `unknown-field`
  (an Undo with an extra key); the phone never sends Undo
- `list.request.json`: the list request the page query maps to

Every UUID and member reference is synthetic. The tests build the applied
command answer and a page that holds cards from these files, and never edit
the files themselves. Copy them again if the Platform contract changes.
