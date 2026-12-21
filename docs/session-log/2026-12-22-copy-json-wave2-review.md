# Mobile copy tables, Slice 5 Wave 2

Reviewed d3600775 against 1212628c for REQ-MOBILE-10X-LEANDOWN-01.
SwiftPM already processes the AtumChat resources. The eight app files use
the existing optional bundle lookup and immutable tables. The company and
conversation readers project the JSON into locale-first dictionaries.

The initial pin test retained the full-key rows but skipped the other five
tables and both retired-copy checks missed all nine. An in-memory mutation
of CompanyPendingCopy introduced an unpinned literal, a retired suffix and
a retired model label without tripping the checks. The tests now scan the
decoded keys and values of all nine tables alongside Swift. All three
mutations failed as expected after the fix. The pending allowlist and
reader checks remain in place.

Compiled the original Swift tables and compared all 444 keys and 2,181
localized UTF-8 strings, including 12 sparse Team Space rows. A temporary
Swift harness exercised the fallback readers with the export unavailable.
All 4,884 lookups passed in each run with normal resources, no bundle and
no English entries. The repository scanner found zero hard or watch hits
in the nine resources. Swift 6 parsing and the focused Simulator typecheck
passed. Use the signed IPA for the release scan.
