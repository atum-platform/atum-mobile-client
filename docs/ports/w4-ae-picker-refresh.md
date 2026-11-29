# Work model picker refresh on iPhone

The composer refreshes its model when the chat appears, when a covering sheet
or presentation closes, and when the visible chat returns to the foreground.
Both picker sheets keep their existing on-appearance reads and reread the Work
selection and eligible model catalog when their scene becomes active. The
covered composer waits for the chat to return before it refreshes.

Each Work selection engine shares an in-flight selection and eligibility
refresh. An acknowledged phone pick invalidates older in-flight reads. The
engine keeps the last accepted revision and discards regressing or inconsistent
selection payloads. A cloud save clears the displayed Work selection at its
acknowledged revision, and Cloud Thinking still waits for Work readback.

The shared heavy-build lock covered both checks with two jobs. The focused
Swift package run passed 68 tests, including foreground, uncover, coalescing,
and stale-response coverage. The arm64 Debug simulator `build-for-testing`
also passed. Hosted CI owns UI test execution.
