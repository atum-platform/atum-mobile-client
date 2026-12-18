# company-workspace-theme-v1

Frozen copy of the Platform Slice T fixture (`T-P`, migration
`0658_company_workspace_theme_v1.sql`, atum-platform PR #1315):
`apps/shell/src/lib/__fixtures__/company-workspace-theme-v1.json`.

The phone reads only `GET /api/matrix/v1/companies/{companyId}/theme`
(`derived`, `neutral`, `off`, `403`). The write shapes (`set`, `reset`, `409`)
and `neutralPalette` are kept byte-for-byte for parity but are not used by iOS.
Update only by re-copying the Platform file when the contract changes.
