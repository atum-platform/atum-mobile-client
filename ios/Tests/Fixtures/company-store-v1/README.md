# company-store-v1

Frozen phone fixtures for the two read-only routes of the Platform company Store
profile `atum.company-store/1` (`spec/company-store/v1`, `packages/protocol/src/company-store.ts`):

- `GET /api/matrix/v1/companies/{companyId}/store/catalog` → `catalog`, `emptyCatalog`
- `GET /api/matrix/v1/companies/{companyId}/agents` → `agents`, `emptyAgents`
- the unsupported-profile refusal → `404`

Every UUID and identity is synthetic. Items carry the shared Store item shape
(offers included, validated but never drawn by the phone), the profile's required
`deliverable` and `ownership`, and one additive key (`audiences`). The visible,
sorted catalog is `agent/researcher`, `agent/planner`, `skill/notes`,
`skill/summarize`; `pet/otter` (available, not deliverable) is hidden.
The phone never sends a purchase, cancel or renewal and reads no receipts.
