# Mobile copy tables, Slice 5 Wave 1

Reviewed the 23 conversions in feccc21a against a00225a5 for
REQ-MOBILE-10X-LEANDOWN-01. The app and its three extensions already link
both SwiftPM products. SwiftPM processes the two resource directories into
AtumDesign_AtumChat.bundle and AtumDesign_AtumNativeAPI.bundle.

The generated Bundle.module accessor traps when its bundle is absent.
The copy loader now searches the same locations with optional Foundation
lookups, including the containing app for an extension. Bundle references
and typed dictionaries are immutable static values. Contact assistant,
company bot profile and Drive creation now return a raw key when both the
requested translation and English are unavailable.

Eight rows containing reviewed terms in their keys or values stay in Swift
to avoid repeating those terms in new resource bundles. The remaining
1,057 keys live in JSON. The App Review regression test scans both bundles
under the app and every extension. The camera purpose test compares the
JSON row directly to the locked translations.

The local Swift comparison checked 5,325 UTF-8 values, all 23 declaration
sets and 21,300 lookups over 20 locale spellings against the base. A second
run without bundles confirmed graceful fallback. The verifier found zero
hard or watch-list hits in an IPA fixture containing the SwiftPM-built JSON
in all four locations. Run the release scanner again on the signed IPA at
upload time. This review did not produce an archive.
