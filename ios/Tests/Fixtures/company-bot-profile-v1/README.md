# `atum.company-bot-profile/1`: canonical owner-managed company bot profile

Status: frozen additive contract (`REQ-TEAMSPACE-SLACK-UX-NAMED-BOT-01`, migration `0648_company_bot_profile.sql`).

## Scope

One workspace-keyed canonical company bot profile per Team Space:

- **Read** (`GET /api/matrix/v1/companies/{companyId}/bot-profile`): every active workspace member reads the effective display name, handle, avatar (`mxc://`), model alias, agent state, and `profileRevision`. Only the current workspace owner receives `canEdit: true` and the `definition` object (`soul`, `model_alias`, `reasoning`, `skills`). Admins and members never receive owner instructions.
- **Write** (`POST /api/matrix/v1/companies/{companyId}/bot-profile`): owner-only, checked under the workspace row lock before receipt replay. Single CAS counter `profileRevision` shared with frozen `atum.company-cos-profile/1.1`. `avatarMxc` accepts only `mxc://` on the workspace's homeserver (or `null` to clear); HTTPS URLs are rejected.
- **Handle** (`POST /api/matrix/v1/companies/{companyId}/bot-profile/handle`): owner-only `@*_bot` handle assignment, rename (30-day voluntary cooldown), or pre-binding single pending company hold.
- **Handle check** (`GET /api/matrix/v1/companies/{companyId}/bot-profile/handle/check?handle=...`): owner-only advisory availability check against the company's own hold state.
- **Controller definition head/body read** (`POST /api/matrix/v1/cloud/controller/{company-ai|company-private-cos}/executors/{executorId}/bot-definition`): re-authorizes the executor's current company binding and returns `(companyId, definitionRevision)` head or full `definition` body.
- **Controller profile reconcile** (`POST /api/matrix/v1/cloud/controller/company-ai/bot-profile-reconcile`): revision-ordered, idempotent reconciliation of pending company holds and backing Matrix agent profiles after binding.

## Compatibility

Frozen `atum.company-cos-profile/1.1` remains served with unchanged wire shapes, narrowed to owner-only writes backed by the same canonical profile row and `profileRevision` counter.
