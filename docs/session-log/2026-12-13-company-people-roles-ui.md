# 2026-12-13: Team Space People & roles UI on iOS (`REQ-CONTACT-MANAGEMENT-01` Slice 3B)

- **What changed:** the company overview's People section becomes People &
  roles once the service answers for the open company. Each person shows their
  Owner, Admin or Member role, Channel lead badges, job title and reporting
  line. A person sheet shows the full detail. Owners and admins get an editor
  for the job title and manager, with a searchable manager picker and `409`
  conflict handling that keeps the draft. Design and wiring are in
  `docs/ports/company-people-roles-ui.md`.
- **Why:** Slice 3A landed the wire and store with no UI.
- **Decisions:**
  - The pure layer (copy, projection, editor session, save) lives in
    AtumNativeAPI beside the Slice 3A store, so `swift test` covers it on the
    Air. The App keeps only views and wiring.
  - Fail closed: an unanswered or `404` service keeps the existing People list
    untouched, including its row title.
  - "Keep my changes" rebases onto the latest revision and keeps only the
    fields the person changed, so an untouched field never overwrites another
    device's edit.
  - The lock has no "Keep my changes", "Use latest" or removed-member read
    words, so the views reuse locked keys instead of inventing copy. The
    follow-up for Neon is listed in the port note.
  - `xcodegen generate` re-IDs three earlier hand-added project entries
    (`AccountHandleChanges`, its tests and `LICENSE`). They are the same files,
    and the project is now in sync with `project.yml`.
- **Verified:** `swift test` filter
  `CompanyPeopleRolesTests|CompanyPeopleRolesPresentationTests|NativeDomainClientTests`;
  the project, seam and hygiene unittests; design lint (no new findings);
  `swiftc -parse` on every touched App file; `git diff --check`; and the
  public guard.
- **Not run:** the App target build (no `xcodebuild` on the Air), and
  simulator or device QA with the service on and off. Both go to the
  coordinator and the Mac mini lane.
- **Next:** a cross-family review of Slices 3A and 3B together, then the App
  build and simulator QA, then the PR.
