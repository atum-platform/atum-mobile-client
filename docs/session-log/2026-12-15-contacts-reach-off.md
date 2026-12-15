# Contacts reachability on iOS, 2026-12-15

REQ-BOT-COMMS-SETTINGS-AND-CONTACTS-DEFAULT-01, v1.0.24. Local review of
`b862c231`. The platform supplies the default and every saved policy. A
missing capability still hides the controls. An unsuccessful first read
still shows a read error.

The new footer promised one tap to turn access off, but the switch opened a
second confirmation. The switch now calls the existing store write directly.
Turning access on still requires the five disclosures. The view continues to
show the server result and uses the existing failure handling.

The write preserves the audience. Only the private mode can truthfully say
“only you”. When contact reach is off, the friends mode uses the locked
explanation about individually added friends and the link modes describe
their remaining access. The settings picker omits the active saved-contacts
explanation while contacts are disabled. The blocklist tip appears only
while reach is active.

All 23 English and Vietnamese entries matched Part 1A and 1B byte for byte.
All five locales passed positional token and NFC checks. The regression test
uses the existing HTTP fixture to exercise switching off for friends and
both link modes through the store, wire request and presentation bridge.
It reproduced all three false privacy claims on the old presentation object
and passed after recompiling. The focused Swift run passed 63 tests and
the five Python suites passed 54. Design lint and Swift 6 parsing passed.
The reachability view also passed a Swift 6 strict concurrency type-check
against the simulator SDK with the real package modules and design system
and a stand-in for the Matrix session. Run public guard against the final
commit. The release build and device checks remain with the coordinator.
