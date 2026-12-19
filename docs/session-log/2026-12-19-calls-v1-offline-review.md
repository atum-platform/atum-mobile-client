# Calls v1 offline contract review

The repository ignores filenames matching `*token*.json`. The original
checkout had all four token vectors on disk, but a clean checkout of
`7fe784e4` would omit them and fail the pack digest and fixture tests.
Track those four frozen synthetic vectors explicitly. The ignore rule
still covers other files. No application or runtime change is needed.

Compared the staged Git blobs with all 31 Platform files, including
`PINNED-SHA256`. The 30 declared paths and bodies reproduce the pin
`a06f86abeb9cf3b0b0d57eea820d15c05ae549849ea415c3b15f0144f518d50e`.
The pack has no T7i, F11-i or rtc-status surface.

Publication remains gated. The two identifier approvals cover only the
frozen README and contract. Gitleaks 8.30.1 also reports the synthetic JWT
in `fixtures/token.ok.json` (file SHA-256
`8f700125897ca8edc369ba989bbd39bbf99907a27c7caaf63bfd8ed273f221a3`).
The coordinator needs trusted-base review of the fixture digests before
publication. The guard also flags the subject of `7fe784e4`. Use a clean
integration message and rerun the trusted guard on the assembled history.
