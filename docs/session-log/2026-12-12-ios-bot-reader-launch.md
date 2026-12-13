# Signed reader pages in private app chats

The app profile could list a page but disable its button for a person
already signed in to the bot. The client required a separate specialist
link before asking for a signed page. A bot can hold its own binding
while the catalog still reports `never_linked` for that specialist.

The client requests the reviewed iOS route list and version 2 launch
profile on manifest reads and launch requests. It uses the returned route
IDs unchanged. The platform chooses the routes and the app verifies its
own signed binding during redemption. Older launches keep their existing
specialist-link requirement.

The menu, composer chips, rich route buttons and browser sheet use the
same launch eligibility checks. Consent, current version, availability,
explicit unlink, required session and purchase exclusions still apply.
A failed signed route launch leaves the fallback URL closed. Ordinary
URL buttons continue through the chat link policy.

This change incorporates the route negotiation and rich button work from
2935b3a1 and 4a441942. Tests exercise menu and chat entry, mismatched
versions, missing consent, revoked links, older profiles, undeclared pages,
header scope, empty route sets and rich button refusal.

Local verification passed 197 focused Swift tests, 26 review and copy
checks, design lint, Swift parsing and project file lint. Hosted CI owns
app-target compilation. Device acceptance follows the installed build.

The combined reader and contrast branch passed 3,228 Swift package tests
before integration with ecd8dee1. Release requires current consent checks
on the server at launch issuance, redemption and activation. A cached
catalog entry alone cannot establish current consent.

## Hosted UI follow-up

UI shard 2 on c59f6bcd failed while locating the name field in New Assistant at
the largest accessibility text size. The test had tapped the navigation
link and allowed three seconds for the field to exist. It never reached
the Create-button reachability assertion. The log did not establish
whether the transition was still in progress or the field was offscreen.

The test now waits for the form's pinned Create button, uses the existing
scroll helper above that button to reveal the text field, and returns the
same hittable field for typing. The largest-size reachability check and
the other form assertions still run. Swift parsing and whitespace checks
passed. Simulator verification runs in hosted CI.

## Hire sheet dismissal in hosted UI tests

On 80c3bee3 the assistant creation shard passed. Shard 3 passed the
seven chat appearance cases, then failed the English light-appearance
hire flow. After Done, Home's Create button existed while the sheet's
status still appeared in the accessibility tree. The original test read
that status once. The log cannot tell whether the sheet later closed.

Both Done paths now use the existing bounded wait for the status to
disappear and the Home button to become tappable. An undismissed sheet
fails with a bounded hierarchy. The test still taps Done once and keeps
the same twenty-second limit. Swift parsing and a focused typecheck of
the helper with its inherited XCTest utilities passed against the iOS
simulator SDK. Hosted UI execution remains the runtime check.
