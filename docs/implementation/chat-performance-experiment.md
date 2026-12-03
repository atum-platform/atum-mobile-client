# Chat performance experiment

The experiment compares `c38ef94f` with changes on `t3/orient-repo-t3-playbook`. It keeps the Matrix SDK responsible for sync, encryption, sends and local search. Local release measurements cover timeline CPU and memory. The hosted comparisons run real iOS screens with scripted room data and exclude live homeserver and network latency.

## Results by user interaction

With Swift optimization enabled, chat opening took 21% less time and tap to local echo took 31% less time. Total roster startup varied across hosted comparisons. The dedicated repeat measured faster design loading and first roster preparation in all four blocks. All 22 measured accessibility frames matched exactly, and the latest hosted suite passed 708 app tests plus the separate queue-recovery probe. Several local component workloads exceeded 10×. A whole-app 10× improvement, physical-device frame pacing and production crash rates remain unverified.

| Interaction or cost | Evidence on the experiment branch |
| --- | --- |
| Start the app to ready roster | The first optimized run was 499 ms slower. A dedicated four-block repeat was 276 ms faster at the pooled median, with three blocks faster and one slower. Total roster startup has no consistent direction across runs. [Initial run](#swift-optimized-simulator-comparison) · [Startup phases](#optimized-roster-startup-repeat) |
| Open a chat | Median time from store creation to first published rows fell from 1,826.5 to 1,435 ms with optimization. Both blocks improved. [Optimized simulator results](#swift-optimized-simulator-comparison) |
| Tap Send | Median tap to local-echo publication fell from 254 to 174 ms with optimization, with both blocks faster. The branch retains the original task scheduling. [Optimized simulator results](#swift-optimized-simulator-comparison) · [Scheduling trial](https://github.com/atum-platform/atum-mobile-client/actions/runs/46968999532) |
| Prepare the live Home roster and Store room choices | Local processing at `1fa5a8f9` was 2.03× faster for 40 rooms and two bots, 6.07× for 4,000 rooms and 20 bots, and 21.13× at the 100-bot catalog limit. [Fixture sizes and scope](#live-home-roster-and-store-room-selection) |
| Display long histories and photos | At `70ef4b3a`, projecting 10,000 messages was 3.43× faster than the original baseline and peak process footprint during replacement fell from 82.08 to 25.53 MiB. A separate simulator comparison measured photo memory at 147,260 and 143,581 kB. [Integrated timeline measurements](#integrated-timeline-measurements) · [Photo measurements](#recovered-hosted-measurements-from-the-timed-out-comparison) |
| Keep the reading position while scrolling | In a stable 2,200-row transcript, locating the reading anchor across 120 nearby offsets took 14.44 ms on the parent and 0.13 ms on the branch. This isolates CPU spent finding the row. [Scroll-anchor workload](#finding-the-reading-position-while-scrolling) |
| Package the app | The unsigned arm64 archive at `4def383e` measured 176.07 MiB with the optional Matrix symbol override versus 193.70 MiB for the standard baseline. The earlier standard experiment archive measured 195.46 MiB. [Archive settings and scope](#iphone-archive-size-and-matrix-symbols) |
| Recover sends and drafts | All 708 hosted app tests passed at `cc6c9c60`, including lost-acknowledgment retry, rapid-send order after Back, thread drafts, and caption recovery on a refused attachment. A fresh client delivered both queued messages after abrupt process exit, in order and in exactly two requests. [Verified recovery run](https://github.com/atum-platform/atum-mobile-client/actions/runs/47009301287) |

## Which layer owns the work?

| Path inspected | Existing implementation | Branch decision |
| --- | --- | --- |
| Timeline, sends, edits, receipts, pagination | `SDKTimelineSource.swift` calls the pinned Matrix Swift binding for all five. The SDK streams batches of indexed changes. | Keep the SDK as the source of truth. The display buffer preserves SDK indices. Grouping, hidden Atum progress notices and receipt targets for hidden rows are phone/desktop product rules. Simplify the projection of these values. |
| Room roster and search | `RoomListController.swift` applies SDK updates and fences stale asynchronous room reads. `LocalSearchSource.swift` uses the SDK search service and foreground backfill and filters results to the current user's eligible rooms. | Retain ordering and visibility checks. A direct lookup for every displayed row would repeat SDK work. |
| Thread drafts | The pinned SDK exposes room-level `saveComposerDraft`, `loadComposerDraft` and `clearComposerDraft`, each accepting a thread root. They use the SDK state store, which is SQLite in this app. | Keep one shared in-memory owner for group and company threads. Back and reopen restore the draft during this account session, and account retirement clears it. Using the SDK's draft storage would extend its lifetime across process restarts. [Pinned binding](https://github.com/atum-platform/atum-matrix-rust-components-swift/blob/60db161abd5fce4c768dcdec2881db1a16c87dce/Sources/MatrixRustSDK/matrix_sdk_ffi.swift#L11259) · [Phone thread behavior](../ports/team-space-threads.md) |
| Media thumbnails | `LiveMatrixSession.mediaThumbnail` goes through the current client's media repository, with session checks before and after the read. The row also had a global byte cache keyed by handle and dimensions, ahead of those checks. | Remove the additional 128-entry, 32 MiB byte cache. Keep the account-scoped decoded-image memo for synchronous first paint. The 32 MiB figure is a former capacity limit. Actual memory savings depend on the images viewed. |
| Room and member avatars | Avatar lookup checks the session before consulting an account-scoped Foundation `NSCache`. A miss uses Matrix's media repository. The same cache implementation handles look-pack art in a separate instance. | Retain the avatar scope checks and memory hits. Existing callers can reuse bytes when a repeat fetch would return nothing, while a retired scope rejects even a matching URI. The SDK remains responsible for persistent Matrix media. |
| Photo viewer | ImageIO already decodes and downsamples. SwiftUI formerly requested another decode when zoom or toolbar state updated. The UIKit bridge resets zoom when the UIImage identity changes. | Reuse the viewer's last decoded result for the same bytes and motion mode. New bytes or a new animation decision replace it. PNG/JPEG/GIF decoding and existing size limits stay with ImageIO/UIKit. |
| Roster preview and shared links | Foundation's regular expressions already implement matching. The app constructed the same expressions once per message and once per line of fenced Markdown. | Compile each fixed expression once. Skip the Markdown-link match when the opening bracket is absent and skip URL extraction when neither HTTP scheme is possible. Keep the desktop rules for reply fallbacks, fenced code and punctuation. |
| Rich text | Foundation parses transcript markup. `NativeRichText.swift` documents the previous scrolling regression with Textual's layout. The selection sheet and message menu still import Textual. | Retain both rendering paths. Removing Textual would change text selection. |
| Voice and reporting | `VoiceNoteAudio.swift` uses SwiftOGG and the Opus bridge calls the pinned Ogg/Opus libraries. `LiveReporting.swift` uses Sentry. | No timing evidence in this pass puts codecs or reporting on the critical path. |

The SDK patch packs serve different purposes. The selected phone source pack adds Atum room state, a cached account-data accessor and retry classification for proxy errors. The separate custody and lease packs describe historical or experimental work. Treat the Xcode dependency pin as the runtime inventory. Replacing the fork requires equivalence for those behaviors and an encrypted-store compatibility test.

The app pins the [Atum Swift SDK distribution](https://github.com/atum-platform/atum-matrix-rust-components-swift/tree/60db161abd5fce4c768dcdec2881db1a16c87dce). Its generated Swift API and the app's direct call sites establish what this build can use. The [upstream timeline API](https://docs.rs/matrix-sdk-ui/0.20.0/matrix_sdk_ui/timeline/struct.Timeline.html) also describes ordered batched updates, native sends, pagination and receipts.

## Local timings for the first optimization

Release builds on the same Apple Silicon Mac, Swift 6.4.2. Each timing is the median of three process medians, each containing nine timed operations after one warm-up. Baseline and candidate processes ran in alternating order. Checksums matched for every workload. Host load affects absolute times.

| Workload | Baseline ms | Branch ms | Speedup |
| --- | ---: | ---: | ---: |
| Group 200 messages | 0.514 | 0.108 | 4.77× |
| Project 200 messages into display rows | 1.744 | 0.769 | 2.27× |
| Group 2,200 messages | 6.944 | 1.191 | 5.83× |
| Project 2,200 messages into display rows | 25.549 | 8.238 | 3.10× |
| Group 10,000 messages | 72.145 | 5.431 | 13.28× |
| Project 10,000 messages into display rows | 123.430 | 53.741 | 2.30× |
| Format 500 plain roster previews | 10.421 | 5.967 | 1.75× |
| Extract links from 200 messages, all containing links | 8.743 | 3.193 | 2.74× |
| Extract links from 200 messages, one in ten containing links | 6.847 | 0.243 | 28.14× |

The group fixture has two senders, changing every two messages, to exercise many short runs. Grouping used to scan the full transcript whenever it closed a multi-message run. Each bubble now updates at most its own and the preceding bubble's position. Day boundaries come from the supplied calendar. Projection also avoids copying the timeline when visibility, empty-day, company-marker or fallback rules have nothing to change.

Reproduce the candidate with `swift run --package-path benchmarks/chat -c release ChatBench`. For the baseline, run the same benchmark package beside a copy of the base revision's `ios` directory. Compare release builds with the same Swift version and check the printed checksums.

## Peak memory during timeline replacement

The local release benchmark held the previous display snapshot while building its replacement eight times. Each trial started a fresh process with the same group-chat fixture and compiler, and Darwin's `/usr/bin/time -l` supplied peak physical footprint. These are medians from six trials, using all six orders of the three builds. Checksums matched at each history size.

| Input messages | Base `c38ef94f` (MiB) | Before storage change (MiB) | Compact storage (MiB) |
| --- | ---: | ---: | ---: |
| 200 | 4.28 | 3.28 | 2.60 |
| 2,200 | 20.19 | 14.66 | 8.38 |
| 10,000 | 82.14 | 58.44 | 25.59 |

At 10,000 messages the projection process peaked 56.55 MiB lower than the original base (69%). The benchmark excludes the Matrix client, SwiftUI rendering, decoded media and unrelated app memory. To reproduce it, build `ChatBench` in release mode and run its binary under `/usr/bin/time -l` with `--projection-memory N`, choosing 200, 2,200 or 10,000 rows and passing the integer without separators. Use a fresh process for each trial and the same benchmark sources on each library revision.

Six large optional fields previously occupied space in every timeline entry, including plain messages. Media, thread summaries, bot metadata, progress, company turn markers and company greetings now use private immutable payloads allocated only when present. Public properties still expose ordinary values. Editing a copied item replaces its payload without modifying another snapshot. On arm64 the item stride fell from 1,104 to 416 bytes, and the display row from 1,208 to 520 bytes. The storage is owned by the timeline values and introduces no shared cache.

Four alternating pairs of additional release trials compared compact storage with the preceding implementation at 200, 2,200 and 10,000 items. Fixtures covered ordinary text, mixed histories, all-media histories, and images carrying bot metadata, a thread summary and progress on every item. All twelve cases used less peak memory and took less time to project. In the densest 10,000-item case, constructing items rose from 3.207 to 3.453 ms, while a projection fell from 24.873 to 17.449 ms. All 2,389 package tests passed, including independent allocation equality, hashing, mutation and clearing of copied payloads. The 1,800-timeline display parity comparison still matched the original base.

## Viewer redraws

The exact baseline and candidate ImageIO decoder code ran under UIKit on Mac Catalyst, using the same generated 2,048 × 1,536 JPEG and twelve successive view evaluations. Each evaluation consumed the decoded image width. Across three trials the median total was 199.10 ms on the base and 16.78 ms on the branch (11.86×), including the first decode in both cases. The focused UIKit check also verified object identity for repeated evaluations, replacement when bytes or motion mode change, and invalid input. This measures the work called by the viewer, separate from gesture latency or frame pacing on a phone.

## Verification and outstanding measurements

All 2,387 Swift package tests passed, including a new case covering exact midnight after both DST transitions and a backwards timestamp. The original standalone Vietnamese date assertion also failed against the unmodified base on this macOS release. The test now accepts the two Foundation spellings of the initial letter while still checking the whole date. Design lint, the desktop design pin verifier, and Xcode project syntax checks passed.

The remaining user-facing measures are cold launch to usable roster, warm chat open to first rows, send to local echo, missed frames during long-history scrolling, and memory during photo reopen and zoom. These need app-level measurements on identical fixtures and comparable devices. The result above does not establish a whole-app speedup.

### Paired simulator run

The branch's manually dispatched lane check accepts `chat_baseline`, a full commit SHA. It builds both revisions in disposable directories on the same hosted iPhone simulator and appends an identical XCTest driver to each UI test target. The installed products use the same scripted input, locale and Dynamic Type settings, with animations enabled. Regular lane checks omit this input.

The driver records responsive roster launch and scrolling/deceleration using XCTest metrics. It separately opens the scripted keyboard chat five times, checks that an accessible message is present, types and sends a new message, and verifies the accessible echo. The existing Debug probes measure store creation to first snapshot publication and send handling to local-echo publication. Those timestamps precede final screen rendering. The scripted roster's chat destination is a placeholder, so this test launches the real chat view directly to exercise its store and renderer. These are unsigned simulator measurements. The test driver type-checked against the installed iOS Simulator SDK, and synthetic probe data verified the summary and its missing-sample check.

### Catalog setup and formatted edits

At app initialization both `LiveDesign` and `LiveAppModel` decoded the same bundled 3.8 MiB String Catalog, copy contract and locale manifest. The root now passes the already-loaded immutable catalog to the model. The scripted roster uses the same ownership pattern. Independent model and fixture constructors still load the bundle themselves when needed. In an optimized local executable using the vendored assets, two loads and a validated English and Vietnamese lookup took a median 117.39 ms. One shared load and the same lookups took 58.74 ms (nine trials after warm-up with alternating order). These figures cover catalog setup only.

To assess a native replacement, Apple's `xcstringstool compile --serialization-format binary` compiled the pinned catalog to five language bundles. A local Foundation comparison selected the existing contract's exact-value branches, then used the compiled strings and `String(format:arguments:)`. Across 25,915 successful reference lookups, all 61 differences were English plural formatting at negative one. For example, the native path rendered an upload of -1% as 1%. Passing an explicit formatting locale also introduced number grouping at 12,345, which the desktop contract excludes. This ruled out a direct substitution. The compiled-table trial below addresses those cases.

The timeline store previously mapped both parse dictionaries to plain text on every publication. That comparison missed a change to bot HTML when both versions shared the same plain text. The store now compares the native dictionaries directly, and parsing and lookup use the same check for body, projected Markdown, bot HTML and parser mode. A held row can no longer borrow a different version's link. A focused local check reproduced the old comparison and verified that both the new dictionary comparison and row lookup distinguish the edit. A store-level regression sends the edit through the timeline source and checks each link destination.

### Transcript output equivalence

The same deterministic fixture generator ran against the base and optimized AtumChat libraries, compiled in release mode with Swift 6.4.2. All 1,800 ordered row-array hashes matched across 144,820 input items and 118,248 projected rows. The fixtures exercise four room kinds, duplicate IDs, local echoes, receipts, hidden notices, day dividers, and nonmonotonic timestamps across four calendars and five time zones. This compares the values handed to the UI. Pixel layout and interactions are covered separately by the hosted UI tests.

Run `SWIFT_DETERMINISTIC_HASHING=1 swift run --package-path benchmarks/chat -c release ChatBench --projection-parity` with the same benchmark source, machine and compiler against each revision. Compare the outputs directly. Swift hash values are toolchain-specific and are not stored as long-lived golden fixtures.

### Hosted simulator results for the first optimization

The [paired run](https://github.com/atum-platform/atum-mobile-client/actions/runs/46819295894) tested base `c38ef94f` and candidate `67e25f54` on the same simulator, baseline first. Each value below is the median of five samples. This candidate has the first chat changes and benchmark driver. It predates the catalog-sharing and formatted-edit changes.

| Measurement | Base | Candidate |
| --- | ---: | ---: |
| Store creation to first published chat snapshot | 2,370 ms | 1,713 ms |
| Send handling to local-echo publication | 325 ms | 292 ms |
| Roster launch to responsive first frame | 4.614 s | 5.043 s |
| Scroll drag and deceleration duration | 2.645 s | 2.656 s |

The app tests verified that the chat and sent message were accessible. Store and send probes measure publication. Responsive launch was 429 ms slower at the median, with overlapping ranges (base 3.984–5.864 s, candidate 4.829–6.526 s). Scroll duration differed by 11 ms. The hosted XCTest metric returned duration only, so no conclusion about dropped frames follows from it. The repeat on the catalog-sharing revision is reported below.

The [public checks](https://github.com/atum-platform/atum-mobile-client/actions/runs/46818201213) passed for the first implementation, including 693 app tests and an unsigned device Release build. The [focused UI run](https://github.com/atum-platform/atum-mobile-client/actions/runs/46818506796) passed four first-paint and nine media/bot tests. The [subsequent focused build](https://github.com/atum-platform/atum-mobile-client/actions/runs/46820426602) passed 112 app tests against `092cb906`, including replacement of a bot link without changing its visible words.

### Dead code and duplicate implementations

The experiment now includes removing unused code and consolidating duplicate implementations while preserving layout, account scope, and behavior. The first cleanup scanned private Swift declarations in the app, shared code, extensions and packages, then checked references in tests, generated files and scripts. A single spelling in source is only a candidate: for example, `ChatListSnapshotSession.Scope.generation` participates in synthesized equality and distinguishes two sessions for the same account and installation.

* Removed the unused runtime `LiveDesign.Glyphs` decoder, stored value and startup read. The generated `PhosphorSymbols.aliases` resolves icons. The source design export and its pinned manifest remain available to the importer.
* Removed four private declarations with no call or implicit use: the old recovery-journal logging helper, Matrix availability mapper, raw request wrapper and sign-out service constant. Recovery, request dispatch, and sign-out paths still use their existing implementations.
* Normal chats, group threads and company threads now construct media access through one adapter. Each owner keeps its existing strong or weak model capture. Shared Collections still applies its separate item authorization and size checks.
* Chat sends and share-queue delivery now use one Matrix SDK adapter for prepared file/image upload. The old adapter bodies matched after substituting their two inputs: chat sends pass the reply and nil mentions; the share queue passes no reply and an explicit empty mentions object. Each caller retains its original join, cleanup and retry behavior.
* Replaced manual grapheme-distance calculations per detected web link with Foundation's attributed-substring range conversion. Retained the original grapheme-boundary check and reused the system link detector. A new Unicode regression checks exact linked text in separate Markdown paragraphs, including a link-looking code span.

An optimized local comparison of 120 messages containing web links took 20.25 ms before and 6.13 ms after (3.30×). For 120 plain messages the medians were 1.37 and 1.36 ms. Three alternating process pairs each used nine timed iterations after warm-up. Linked text, targets and run counts matched across the fixtures. The integrated Swift package suite passed 2,388 tests; design lint and the desktop export verifier passed.

### Native eclipse mark

The same eclipse appears on Home, in the account and sign-in flow, and on assistant brand tiles. Its Canvas renderer compiled three regular expressions, extracted numeric SVG attributes and rebuilt circle paths and gradient stops on each draw. The design importer now extracts the exact SVG bytes from the pinned desktop mark into a vector-preserving Xcode image set. SwiftUI uses the compiled asset at the existing frame sizes. An interrupted import restores the earlier pin, resources and image together, and offline verification checks the image bytes.

The asset compiled with both the macOS and iPhone Simulator asset compilers. Local SwiftUI pixel comparisons covered 16, 32, 44 and 76 points at 1×, 2× and 3×. Across those twelve renders, the largest channel difference was 1 on a 0–255 scale; the geometry and canvas dimensions matched. One hundred 32-point redraws at 3× took a median 20.98 ms with the parser and 13.86 ms with the native asset (optimized macOS build, nine paired trials after warm-up). This measures drawing work, not overall launch duration.

The hosted lane now accepts an optional `profile_chat` flag. After building, it samples the scripted roster and chat processes on a disposable simulator using macOS `sample`, reporting the largest inclusive stack counts for application symbols. Profiling is independent of the paired timing measurements and uses the existing Debug fixtures.

### Catalog-sharing revision on the simulator

The [second paired run](https://github.com/atum-platform/atum-mobile-client/actions/runs/46823532293) compared base `c38ef94f` and `330eea20` on one hosted simulator, with five samples per revision. These results cover the catalog-sharing and formatting changes. They predate the media adapter cleanup and compiled eclipse asset.

| Measurement | Base | Candidate |
| --- | ---: | ---: |
| Store creation to first published chat snapshot | 2,499 ms | 2,223 ms |
| Send handling to local-echo publication | 229 ms | 339 ms |
| Roster launch to responsive first frame | 4.586 s | 5.524 s |
| Scroll drag and deceleration duration | 2.652 s | 2.626 s |

Both paired runs found a shorter first-snapshot interval and a longer responsive launch. Send latency changed direction between runs. A lower cost for catalog setup in isolation did not translate into a demonstrated launch improvement. Both runs built and tested the base first. For subsequent comparisons the driver builds both products first, then alternates the order over two blocks (base/candidate, candidate/base). It reports pooled medians and both block medians. Three observations per block give six per revision. Ambiguous probe pairs fail explicitly. The XCTest driver also requests application hitch metrics for transcript scrolling and photo viewer zoom, and a memory metric for the viewer. Those additional metrics have been type-checked against the iOS Simulator SDK; measured values still require a hosted run.

### Shared message layout work

A text bubble previously converted the same attributed Markdown into blocks separately for the corner timestamp and the renderer. On a fold-measurement cache miss it could also convert the message for TextKit. The row now supplies its displayed blocks to those consumers. Search painting precedes conversion, own messages still render literally, and the original-body fallback remains available to the fold estimator during a handover. The existing short-message rule now runs before asking UIKit for window width. The fold modifier requests its font line height only when it clips a folded message.

A local release comparison prepared blocks and classified the corner for 120 already-parsed messages containing plain text, headings, lists, links, quotes, code, rules and tables. Ordered blocks and corner decisions matched; median time was 1.61 ms on the old path and 0.81 ms with reuse. A separate UIKit/Mac Catalyst comparison used the old and new fold estimators with the same source inputs. All 88 combinations of content, ownership, standard/flat layout and normal/accessibility text size agreed. With a warm measurement cache, 120 checks on a long Unicode string took 10.00 ms before and 2.87 ms after. These component measurements use a windowless 390-point fallback and do not establish iPhone scroll frame rates.

An additional local SwiftUI visual comparison rendered the complete rich-text subtree from the prior and optimized sources with the same BubbleStack and CornerRoomText layouts. All 48 image buffers and their dimensions were identical: six content fixtures (including a linked quote, code block, table and list), two widths, light/dark and standard/accessibility text sizes. This was a windowless Mac Catalyst render with the default test theme.

The [hosted native mark and startup check](https://github.com/atum-platform/atum-mobile-client/actions/runs/46828347848) completed successfully. The five-second roster sample attributed application frames only to the executable entry and SwiftUI app main. The chat sample caught fixture creation and reporting configuration, with only a few samples each. These overlapping stack counts do not isolate a dominant production launch function or explain the earlier roster timing. The [counterbalanced comparison](https://github.com/atum-platform/atum-mobile-client/actions/runs/46834232071) was dispatched for the revision that shares Markdown blocks, comparing it against the original base.

### Device search result refresh

When refreshing an existing page or subscribing to redactions, the app previously asked the Matrix SDK about every visible room. It now intersects the current visibility set with the room IDs on that page before reading membership and encryption state. Full searches still count all eligible rooms. No eligibility decision is cached between refreshes.

A local fixture executed the old and new retained-result methods with counted room lookups, 1,000 visible rooms and six hits. It produced the same ordered hits and reduced joined-room lookups from 1,000 to four. It also checked duplicate hits, removed access, non-encrypted and departed rooms, unavailable history, empty results and one redaction subscription per eligible hit room. This is a count of adapter calls using a test double, not measured SDK latency.

### Counterbalanced simulator results before compact storage

The [resumed comparison](https://github.com/atum-platform/atum-mobile-client/actions/runs/46834232071/attempts/2) completed on one hosted simulator. It compared base `c38ef94f` with candidate `4d096b9c`, using first base/candidate and then candidate/base. The candidate included shared Markdown blocks and the compiled eclipse, and predates the search and compact-storage changes. Each median pools six measurements.

| Measurement | Base | Candidate |
| --- | ---: | ---: |
| Store creation to first published chat snapshot | 1,108.5 ms | 1,051 ms |
| Send handling to local-echo publication | 209.5 ms | 189.5 ms |
| Roster launch to responsive first frame | 2.873 s | 2.930 s |
| Scroll gesture duration | 2.916 s | 3.118 s |
| Photo-viewer peak physical memory | 148,857 kB | 148,480 kB |

First-snapshot and send medians improved by 5% and 10%, respectively. Launch was 2% slower at the pooled median: the candidate's two block medians were 3.524 and 2.830 s, against 2.896 and 2.867 s for the base. Scroll duration was 7% longer. XCTest did not export a hitch measurement for either scrolling or photo zoom, so duration alone cannot establish a frame-pacing change. The photo memory measurement covers a small scripted image and differed by less than 1%.

The run at the compact-storage revision should be evaluated separately. The lane can reuse the candidate test products from its paired comparison for subsequent app tests and explicitly reports when a requested hitch measurement is absent.

### Upstream SDK compatibility check

The official Swift distribution's November 23 release, `26.11.23`, points to Rust SDK commit `f4a94ad6`. Comparing its generated Swift API against the app's pinned `60db161a` fork and checking actual phone call sites identified four required methods absent from that release:

| Pinned API used by the phone | Why the nearby upstream API differs |
| --- | --- |
| `Room.accountDataRaw` | The phone performs one-shot, room-scoped reads, including custom Atum keys for titles, look selection, and thread attention. Upstream's room account-data observer handles a limited set of event types. |
| `Room.fetchGlobalAccountDataRaw` | The phone requests authoritative server data for post-write reconciliation. Upstream Swift `Client.accountData` reads from the local state store. A server fetch exists in Rust, but the generated Swift binding lacks this one-shot fetch. |
| `Client.loginWithOauthCallbackWithJournal` | The phone stages newly issued credentials and records exchange progress. Upstream's regular callback completes SDK login without the phone's journal/custody parameters. |
| `Client.recoverLostOauthExchange` | The phone uses its pending exchange during interrupted sign-in recovery. The official Swift API does not expose this recovery method. |

The upstream room-list defaults also omit the app-specific Atum state requests, and its proxy-error classifier singles out HTTP 520 where the phone patch covers 520–529. A dependency-only switch to this official release would lose behavior. This source comparison did not measure performance of either binary. [Official Swift release](https://github.com/matrix-org/matrix-rust-components-swift/releases/tag/26.11.23) · [Released Swift API](https://github.com/matrix-org/matrix-rust-components-swift/blob/73da84886b8858695e579b6d50d5c845704dc11f/Sources/MatrixRustSDK/matrix_sdk_ffi.swift) · [Upstream room observers](https://github.com/matrix-org/matrix-rust-sdk/blob/f4a94ad6141846f9ddaa8be5117260d1311196b9/bindings/matrix-sdk-ffi/src/client.rs#L1047) · [Upstream cached and server account reads](https://github.com/matrix-org/matrix-rust-sdk/blob/f4a94ad6141846f9ddaa8be5117260d1311196b9/crates/matrix-sdk/src/account.rs#L986) · [Upstream proxy retry classification](https://github.com/matrix-org/matrix-rust-sdk/blob/f4a94ad6141846f9ddaa8be5117260d1311196b9/crates/matrix-sdk/src/error.rs#L264)

The 66 files under `sdk/` occupy 1,022,748 bytes of tracked source and provenance data. The app and extension project inputs and Swift package resource declarations do not package those patch packs. Removing them would discard reproducibility records without reducing the shipped client.

### Dependency inventory reconciliation

The Xcode project, resolved package lock and bundled app notice selected Matrix distribution `26.10.15-atum.3-rc2`. The source inventory and selection tests still named `26.10.15-atum.2`. The producer’s rc2 tag resolved to the exact app pin `60db161a`. The cached XCFramework ZIP matched the checksum in both the pinned producer manifest and build receipt. Both producer patches matched the receipt, and the phone patch matched the tracked source pack byte for byte. The source inventory now matches the entire Xcode lock. The root notice also includes the T3 Code picker attribution already present in the shipped notice. [Pinned producer manifest](https://github.com/atum-platform/atum-matrix-rust-components-swift/blob/60db161abd5fce4c768dcdec2881db1a16c87dce/Package.swift) · [Producer build receipt](https://github.com/atum-platform/atum-matrix-rust-components-swift/blob/60db161abd5fce4c768dcdec2881db1a16c87dce/patches/atum-oauth-custody-build-receipt.json)

The selection test owns the exact runtime revision. Historical source-pack tests check their patch inputs and upstream lineage. All 25 SDK selection, source-pack and project-source tests passed. Two isolated negative checks rejected the stale inventory revision and an altered phone patch. The desktop design import, copy-key checks, design lint, push fixtures and purchase-contract checks also passed, along with provenance checks on 24 auth fixture responses. These changes affect repository verification and source documentation only.

The public `resources` job runs the six offline SDK selection checks on its existing Ubuntu runner. A local XcodeGen regeneration also matched the committed project’s 22 target build phases, 16 target configurations, package references and target dependencies after resolving object references. The public Megolm fixtures imported with the locked libolm and produced their expected session IDs.

## Integrated simulator result

The [integrated run](https://github.com/atum-platform/atum-mobile-client/actions/runs/46848203032) built `c38ef94f` and `bdcfa058` before measuring either one. It ran base/candidate and then candidate/base on a single hosted iPhone simulator, with three measurements per block. All 694 app tests passed using that same candidate build. The exact production sources also passed 2,389 local Swift package tests. A separate Swift 6 strict-concurrency executable edited 16,000 independent copies of a populated message across 32 tasks and verified that the original values survived.

| Measurement | Base median | Candidate median | Change |
| --- | ---: | ---: | ---: |
| Store creation to first published chat snapshot | 2,437 ms | 2,220.5 ms | 8.9% shorter |
| Send handling to local-echo publication | 299.5 ms | 298.5 ms | 0.3% shorter |
| Roster launch to responsive first frame | 4.630 s | 5.323 s | 15.0% longer |
| Scroll gesture duration | 2.657 s | 2.719 s | 2.3% longer |
| Photo-viewer peak physical memory | 148,521 kB | 146,973 kB | 1.0% lower |

Launch was slower in both blocks: 4.222 versus 4.600 s in the first and 4.944 versus 5.915 s in the second (base then candidate in each numerical pair). The UIKit automation log includes process startup, establishing an automation session and waiting for idle; its stage timings do not attribute the difference to a specific app function. XCTest exported duration and memory values, but no hitch count for either variant. Scroll duration alone cannot establish a frame-pacing regression or improvement.

A local release recheck with the integrated AtumChat sources (six process pairs, alternating order) gave 58.50 versus 16.70 ms for a 10,000-row full projection (3.50× faster). Grouping those rows was 13.29× faster and the shared-link workload with one link per ten messages was 27.58× faster. These gains and the memory reduction coexist with the measured roster-launch regression. The next diagnostic should isolate process launch to the existing nonempty-roster probe from time spent reaching XCTest's responsive-frame endpoint, on the same account-free fixtures.

The optional `roster_timing_only` comparison uses macOS `proc_pidinfo` to read the simulator app process's kernel start timestamp and the existing `launch.home_first_frame` marker written after the roster has ready, nonempty rows. Both timestamps use the same host clock. It starts the same scripted app directly through `simctl`, skips one warm-up per installation, and records six launches per revision in the same reversed block order. It uses ordinary Debug app builds when app tests are not requested. The timestamp reader was checked locally against a live process with a stale probe line followed by a fresh record. This diagnostic measures app readiness separately from XCTest's responsive-first-frame endpoint.


### Process start to usable roster

The [direct launch diagnostic](https://github.com/atum-platform/atum-mobile-client/actions/runs/46863517756) completed for `70d0ccf2`, whose app sources match `bdcfa058`. Kernel process start to the existing ready, nonempty Home marker took a median **3,352 ms on the base and 3,020 ms on the branch** (six measurements each). Base block medians were 3,819 and 3,338 ms; candidate block medians were 3,188 and 2,712 ms. Both blocks favored the candidate. This finding and the slower XCTest responsive-frame result were measured in separate jobs and describe different endpoints. They do not isolate the cause of the XCTest delay.

### Xcode-compiled localization trial

The experiment now includes a resource-only `AtumCopyTables.bundle`. Xcode compiles the original vendored String Catalog directly, separately from the push notification string table. At launch `LiveDesign` can use these binary tables, preload the selected language's strings and retain Foundation's plural formats. Other languages remain available. The existing raw parser serves package callers, explicit data initializers and the app fallback. The contract still selects exact-value branches and validates argument types. For English with a sole numeric argument of -1, formatting uses the root locale's “other” category while keeping the translated English format; this preserves the desktop's positive-one-only rule.

The prototype preserved all 31,495 reference lookups across the five shipped locales, including signed 64-bit bounds and independently varied arguments for two-number keys. An iPhone resource-bundle build confirmed the localized resource layout. The bundle has no executable and requires no separate signing identity. It adds approximately **2.1 MiB installed**. The source catalog remains bundled for compatibility.

In eight alternating pairs of fresh optimized UIKit/Mac Catalyst processes, loading the catalog and resolving a Vietnamese plural took a median **63.28 ms from source and 15.83 ms from compiled tables**. Peak process footprint was **22.44 and 6.62 MiB**, respectively. In a warm 1,000-lookup check, repeated plain English strings took 0.365 and 0.376 ms, while formatted English routine counts took 2.61 and 3.21 ms. The compiled Vietnamese formatted case took 1.75 versus 2.14 ms. These are catalog measurements. The hosted comparison now measures direct process-to-ready-roster launches alongside XCTest's interactive metrics in the same run, followed by candidate app tests including compiled-table parity.

### Compiled-catalog integrated result

The [combined verification run](https://github.com/atum-platform/atum-mobile-client/actions/runs/46889267203) passed on `9671a062` against base `c38ef94f`. It measured process-to-ready roster, XCTest interactions and app-test behavior using the same candidate build. Each median contains six observations per revision; each revision ran once early and once late. This compares the complete branch with its base and does not isolate the catalog change by itself.

| Measurement | Base | Candidate | Change |
| --- | ---: | ---: | ---: |
| Process start to ready, nonempty roster | 3,017.8 ms | 2,859.2 ms | 5.3% shorter |
| Responsive first frame (XCTest) | 4.729 s | 4.166 s | 11.9% shorter |
| Store creation to first published chat snapshot | 2,085 ms | 1,687 ms | 19.1% shorter |
| Send handling to local-echo publication | 283.5 ms | 293.0 ms | 3.4% longer |
| Scroll gesture duration | 2.605 s | 2.677 s | 2.8% longer |
| Photo-viewer peak physical memory | 147,473 kB | 143,778 kB | 2.5% lower |

Both roster endpoints favored the candidate in both blocks. The chat snapshot block medians were 2,863 / 1,710 ms on the base and 1,657 / 1,717 ms on the candidate; the pooled chat improvement was not consistent in magnitude between blocks. Send-to-echo was slightly longer in both blocks. XCTest again exported no hitch count. Gesture duration measures time spent on the gesture and deceleration, not missed display updates.

All 695 hosted app tests passed, including the comparison of the compiled and source catalogs for every shipped key and locale. The local Swift package suite passed 2,389 tests. A separate incremental unsigned iPhone build changed a plural to plain text and confirmed Xcode removed the obsolete plural entry. Verification uses synthetic accounts and room fixtures. It excludes live homeserver latency, device radio behavior and App Store signing or distribution.

The same production sources subsequently built locally in Release for a generic arm64 iPhone with signing disabled. The app contained its privacy manifest, both extensions, one copy of the Matrix framework and all five language tables. The resource-only catalog bundle contained 2,134,855 bytes and declared no executable. Reading that Release bundle reproduced all 31,495 tested source outputs. This checked packaging without installing or distributing the app.

Reliability coverage in the hosted suite included 41 Matrix security/session tests, eight timeline pagination/publication tests, four pinned-SDK chat-action tests, and the formatting-only link-edit regression. These exercise recovery, overlapping operations and content updates under controlled conditions. Production crash frequency, message-delivery failure rate and recovery rates have not been measured on this experimental branch.

### Lost send acknowledgment

A focused loopback test accepts the first of two Matrix messages, then closes the connection before returning its event ID. Both messages go through the app's send rules and pinned SDK adapter. On the hosted iPhone simulator, the SDK retried the first PUT with the same transaction ID before sending the second. The test server recorded one copy of each message in the original order. All five chat-action SDK tests passed on `6c1b8a7b`. This result covers an interrupted acknowledgment within one running app session. [Hosted test run](https://github.com/atum-platform/atum-mobile-client/actions/runs/46913138679)

### Local echo and send-state updates

The SDK delivers local echoes and subsequent send-state changes as timeline diffs. The buffer can apply a single in-bounds replacement directly. For a single event appended at the tail, it checks for an existing display ID before appending. Duplicate IDs, hidden thread replies and compound batches still use the general ordering rules. Swift array value semantics preserve earlier copies of the buffer. This change adds no persistent index.

The release benchmark applies a local echo and then its accepted state to retained history. The full projection also builds the display rows for both updates. Run `swift run --package-path benchmarks/chat -c release ChatBench --send-update`. Each result below is the median of six process medians of nine iterations, reversing process order on alternating pairs. The comparison uses the same benchmark and compiler for the previous branch revision (`110867b3`) and the candidate.

| Loaded messages | Buffer before → after | Full projection before → after |
| ---: | ---: | ---: |
| 40 | 0.022 → 0.007 ms | 0.174 → 0.163 ms |
| 2,200 | 1.058 → 0.343 ms | 8.531 → 7.969 ms |
| 10,000 | 4.734 → 1.437 ms | 39.472 → 35.721 ms |

All 2,390 Swift package tests passed, including single-operation equivalence with compound batches, retained-buffer isolation and invalid-index rollback. The 40-message UI fixture previously measured about 293 ms from send to echo. These local measurements cover only buffer updates and row projection. The simulator benchmark can now split the send interval at the existing echo-batch probe when it can match one append to each send.

A separate differential replay compared the parent and candidate reducers across 512 deterministic histories of 96 updates each. All 49,152 operations matched on change classification or error, prior-buffer contents and resulting items.

The hosted comparison of the reducer change (`110867b3` versus `c1c1c89a`) passed all 696 candidate app tests. The six-sample median from send tap to published echo was 244.5 ms before and 249 ms after. The early block favored the candidate (295 versus 267 ms), and the late block favored the parent (210 versus 232 ms). Most elapsed time preceded the projected-batch marker: 233.5 versus 239.5 ms. The remaining batch-to-publication medians were 10.5 and 7.5 ms. Each interval's median is calculated independently. This fixture uses the scripted message source, so the long interval includes no homeserver round trip. [Hosted send comparison](https://github.com/atum-platform/atum-mobile-client/actions/runs/46917804134)

In the same run, process start to ready roster took 2.348 versus 2.013 s, XCTest responsive first frame 4.762 versus 3.689 s, first chat snapshot 1.542 versus 1.572 s, scroll gesture 2.807 versus 2.961 s and peak viewer memory 144,933 versus 144,646 kB. XCTest supplied no hitch count. The comparison predates the bot notice and lazy receipt changes. Subsequent diagnostic builds also timestamp entry to the controller's send rules and the start of echo projection, to distinguish waiting to dispatch, delivery to the projector, and the projection work itself.

### Restoring queued messages without reopening the chat

The app builds the Matrix client with a passphrase-protected SQLite store. On entering the foreground with a current session it calls `enableAllSendQueues(enable: true)`. The pinned SDK implementation loads room IDs with pending requests from its state store and resumes their queues. Its upstream recovery test creates two clients sharing a memory store. [SDK queue recovery](https://github.com/matrix-org/matrix-rust-sdk/blob/97a1589b70bd122c1d66e0d68ea008d8554076a5/crates/matrix-sdk/src/send_queue/mod.rs#L225) · [Upstream test](https://github.com/matrix-org/matrix-rust-sdk/blob/97a1589b70bd122c1d66e0d68ea008d8554076a5/crates/matrix-sdk/tests/integration/send_queue.rs#L2209)

On the hosted iPhone simulator, two messages queued with delivery disabled survived pausing and releasing the first client. A fresh SDK client reopened the encrypted SQLite store and received the foreground wake. Without opening the room or resubmitting either message, that client delivered both in order. The loopback server verified the restored client's fixture credential and two distinct transactions. All six pinned-SDK chat-action tests passed at `e193708d`. The two clients ran in one XCTest process. The [later process-exit check](#abrupt-process-exit-with-queued-messages) exercised a terminated writer and a fresh reader process. [Hosted recovery test](https://github.com/atum-platform/atum-mobile-client/actions/runs/46919756235)

### Bot notice buttons in long chats

The chat screen determines which bot notices can offer an action, such as opening setup. Previously this calculation sorted every displayed row by timestamp and ID, including in ordinary conversations with zero authenticated notices. It now returns immediately for an empty bot catalog, skips sorting if the parser accepted no notices and otherwise sorts only rows with accepted notice IDs. The existing catalog, sender and encryption checks and the timestamp/ID ordering still decide which button appears.

A local optimized Swift comparison used chronologically ordered rows and a populated catalog. With 10,000 ordinary messages, computing notice displays took 7.96 ms before and 0.136 ms after. With one valid notice per 100 messages it took 12.84 ms before and 5.04 ms after. The 40-message ordinary case fell from 0.023 ms to less than 0.001 ms. All four alternating process pairs favored the candidate. Old and new display dictionaries matched across 504 fixtures covering reordered rows, timestamp ties, duplicate IDs, varying notice densities, an empty catalog and all three encryption states. The measurements cover the notice calculation on its background task.

### Receipt selection on the main thread

The conversation core checks its receipt target when receiving a projection or when the bottom of the transcript becomes visible. It formerly copied the item from every display row before searching backward for the latest settled event. A lazy mapping now lets the same search stop at the first eligible row. It still reads through pending sends, virtual items and, when marking the room’s main timeline as read, thread replies.

The `--send-update` benchmark also times the conversation core receiving a projected local echo immediately after an accepted send. At 40, 2,200 and 10,000 loaded messages the median fell from 0.0064 to 0.0006 ms, 0.299 to 0.0034 ms and 1.366 to 0.0137 ms respectively. All six alternating process pairs improved at every size. The timing starts after row projection and ends before the view updates. A separate 10,000-row check with no eligible event exercised a full reverse scan for both all-pending and all-thread-reply histories.

All 2,390 package tests passed. For 1,200 generated histories, the parent and candidate returned identical receipt targets and conversation effects, including the timed receipt action. Fixtures included accepted and failed sends, virtual rows, folded notice IDs and main-timeline filtering.

### iPhone archive size and Matrix symbols

Xcode 27.2 built unsigned Release archives for a generic arm64 iPhone from the original experiment baseline and the branch at `fac99cf3`. Both used the same package lock. The figures count regular file bytes in the archived application, including its extensions and frameworks. They exclude the separate crash-symbol files and do not estimate an App Store download.

| Archived app | Bytes | MiB | Change from baseline |
| --- | ---: | ---: | ---: |
| Original baseline, standard archive | 203,107,010 | 193.70 | — |
| Experiment, standard archive | 204,956,633 | 195.46 | +0.91% |
| Experiment, Matrix symbol override | 184,623,329 | 176.07 | −9.10% |

The compiled language tables added 2,134,855 bytes in the standard archive. The app executable shrank by 244,288 bytes, the extensions together shrank by 63,040 bytes and the asset catalog grew by 22,096 bytes. An exact-content comparison found 35,638 bytes of duplicate files in each standard app bundle. The largest duplicate was the 16,010-byte design-token file used by both the app and its Share extension.

The optional archive configuration passes `-x` to Xcode’s existing strip step for the Matrix framework product. It removes local symbol names from the shipped library after Xcode generates the dSYM. To reproduce the unsigned local archive, run this command from the repository root.

```sh
xcodebuild -project ios/AtumMobile.xcodeproj -scheme AtumMobile \
  -configuration Release -destination 'generic/platform=iOS' \
  -disableAutomaticPackageResolution -archivePath "$TMPDIR/AtumMobile.xcarchive" \
  -xcconfig benchmarks/ios/MatrixArchive.xcconfig CODE_SIGNING_ALLOWED=NO archive
```

The resulting framework shrank from 138,415,200 to 118,081,896 bytes. Every other installed file retained its size. Comparing the framework in the two branch archives found identical bytes and virtual addresses for all 35 file-backed sections, including code, Swift metadata and unwind information. The export and chained-fixup tables, function starts, data-in-code table, imports, linked libraries and all 190,201 external text symbols in the Mach-O symbol table matched. All 84,486 removed local code symbols matched the compact archive’s dSYM by name and address. Its framework and dSYM UUIDs matched, and Apple’s symbolication tool resolved a sampled Rust function. Crash analysis using those local names requires the matching dSYM.

All three archives contained the notification and Share extensions and one Matrix framework. All 31,495 localization comparisons passed against both branch archives. This verifies unsigned packaging and binary equivalence of the loaded code and data sections. Signed distribution and execution of the compact archive on a physical phone remain unverified. [Apple build settings reference](https://developer.apple.com/documentation/xcode/build-settings-reference)

### Live Home roster and Store room selection

The signed-in shell used to project every Matrix room once for Home and again to determine which rooms Store could open. Two routing paths also built the entire Store presentation to obtain the roster. Home and Store now share one projected row array for that update, and routing reads the roster directly. Rows pass through unchanged when there are no pending room overrides or suppressed invitations. Each projection reads the current private company bindings once.

The catalog previously scanned all rooms and invitations for every bot. The bulk lookup now groups rooms by the SDK-derived bot identity and invitations by sender for the duration of the call. Home and Store supply their original candidate scopes separately. The single-app action and bulk lookup share the existing chooser, including its encryption, conversation-type, pointer and retired-room rules.

Local optimized Swift measurements compared the parent at `87d2dbfa` with the candidate. The timed portion covers actual roster projection, room-state overrides, Store’s set of openable rooms and its bot-room choices. Each fixture contained eight additional invitations. Each value is the median of six process medians of nine iterations, with the process order reversed on alternating pairs. This measures synchronous preparation from in-memory inputs. It excludes the SDK fetch, rendering, unrelated Store products and end-to-end launch.

| Joined rooms | Catalog bots | Private company bindings | Before | After | Speedup |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 40 | 2 | 0 | 0.382 ms | 0.188 ms | 2.03× |
| 1,000 | 2 | 0 | 8.987 ms | 3.960 ms | 2.27× |
| 1,000 | 20 | 0 | 25.391 ms | 4.190 ms | 6.06× |
| 4,000 | 20 | 0 | 102.587 ms | 16.891 ms | 6.07× |
| 4,000 | 20 | 8 | 118.588 ms | 17.932 ms | 6.61× |
| 4,000 | 100 | 0 | 380.361 ms | 18.003 ms | 21.13× |

The 100-bot fixture exercises the decoded catalog’s maximum size. Small fixtures with zero or one bot also improved in every pair. Across 1,000 generated snapshots, both implementations produced identical ordered Home rows, agent choices, duplicate-room counts and per-app room choices. Cases included missing and cross-bot pointers, tied timestamps, duplicate room IDs, private bindings, invitations, retired rooms, hidden rows and unknown encryption. Separate checks compared all four room-override types with and without suppressed invitations. Ten focused roster XCTest methods passed against the SDK-neutral production Swift sources on macOS, including the two-bot invitation and pointer regression.

Xcode 27.2 successfully built the app, both extensions and the test bundles for a generic arm64 iPhone simulator at `1fa5a8f9`. The focused hosted run for that revision was canceled before receiving a runner. The full app suite at `17c9b25e` subsequently passed both requested test classes. [Full app regression run](https://github.com/atum-platform/atum-mobile-client/actions/runs/46938042452)

### Live Home status and cached delivery previews

After all roster sources settled, Home rebuilt every live row using the disk snapshot format. That format clears transient send state for a cold launch and does not store the live Low Priority tag. Replaying the old path showed both a pending send and a failed send as sent, and switched an enabled Low Priority indicator off. The authoritative path now keeps the original Home rows. It consults the eligible cache only when a suppressed delivery notice has an empty preview, and replaces only that preview. Private-company and exited-room filtering still applies before reading cached previews. A fresh launch continues to clear transient state from disk.

The on-disk snapshot accepts at most 500 rows. The earlier large-roster comparison supplied 4,000 cached rows in memory, exceeding that bound. The corrected benchmark saves and reopens a valid prior snapshot of up to 500 rooms, then applies it to a larger live roster. With 4,000 live rooms, median preview merge time fell from 1.441 ms to 0.0026 ms with ordinary messages, from 1.430 ms to 0.286 ms with one suppressed notice per 100 rooms, and from 1.576 ms to 0.478 ms when every room had a suppressed notice. Rows without an eligible cached preview kept their live values. At 40 live and cached rooms without notices it fell from 0.024 ms to below 0.001 ms. All six alternating process pairs improved in all nine scenarios, using nine timed calls per process. These timings cover the Home-row conversion and merge with prepared rows. Disk loading, cache eligibility filtering, room projection, layout and launch are outside the timer. The package portion can be measured with `swift run --package-path benchmarks/chat -c release ChatBench --roster-previews`.

A separate two-process macOS check exercised Home presentation across sending, failure, retry and acceptance using the production row model, merge and snapshot store. Live updates kept their send state and Low Priority flag. A refused 501-row write preserved the previously saved file byte for byte. A fresh process reopened that file, restored the last accepted preview for a suppressed notice, then displayed the next live message without consulting the cache again. This tests the Home display cache. Matrix send-queue recovery is covered separately above.

The package suite passed 2,391 tests. Five focused Home XCTest methods passed on macOS against the production Home-row code, including the live send-state and Low Priority regression and cached-preview fallback. All 1,600 generated disk-snapshot merge outputs matched their pre-change equivalents. The complete chat package, app and app-test Swift sources type-checked for arm64 iOS Simulator using the earlier verified build’s dependency products. This was a compiler check without a simulator launch.


### Compact archive including the Home fixes

Xcode 27.2 archived the experiment at `4def383e` for a generic arm64 iPhone with the checked-in Matrix archive configuration and signing disabled. Its app sources match `17c9b25e`. The archived application contains 165 regular files totaling **184,624,441 bytes (176.07 MiB)**, 17.63 MiB or 9.10% below the original standard archive. This build was 1,112 bytes larger than the earlier compact archive. The app’s symbol file contains both the bulk bot-room selection and the live-preview merge.

The app, Share extension, notification extension and single embedded Matrix framework all have matching arm64 dSYM UUIDs. All 31,495 localization comparisons passed against the archived bundle. The Matrix framework matched the standard branch framework on all 35 file-backed sections, four loader/function tables, imports, linked libraries and 190,201 external text symbols. Its dSYM retained every one of the 84,486 removed local code symbols by name and address. This check used pinned package ZIPs verified against their manifest checksums. The disposable package cache omitted non-iOS slices and extra debug files for Sentry variants outside the app’s build graph to fit the build disk. The linked Sentry and Matrix targets were complete.


### Hosted verification of current app sources

All 700 tests in the iPhone simulator app suite passed at `17c9b25e`. The archived revision `4def383e` has the same iOS sources and tests. The execution log recorded passing cases for live Home send state and Low Priority, the delivery-notice preview fallback, per-bot room and invitation selection, lost-acknowledgment retry ordering, and restoration of queued messages from an encrypted SQLite store. The test accounts and homeservers were synthetic. [Hosted app test log](https://github.com/atum-platform/atum-mobile-client/actions/runs/46938042452)

### Recovered hosted measurements from the timed-out comparison

The simulator run comparing `c38ef94f` and `fac99cf3` reached its 90-minute job limit during the final baseline scroll test. The runner completed all four open-and-send blocks, but the original driver aggregated their probe files only after the remaining UI tests finished. Those files were unavailable after cancellation. The run supplies no tap-to-echo or chat-open duration. The full app suite for the later Home changes passed independently. [Timed-out comparison](https://github.com/atum-platform/atum-mobile-client/actions/runs/46927449654)

The log preserved all six observations per revision for three endpoints. We assigned XCTest’s raw values to their installation block and computed the medians in the original baseline/candidate and candidate/baseline order.

| Measurement | Baseline median | Candidate median | Block medians, baseline / candidate |
| --- | ---: | ---: | --- |
| Process start to usable roster | 3,598 ms | 3,332 ms | 3,514 / 3,573 ms early, 3,765 / 3,295 ms late |
| XCTest responsive first frame | 7.508 s | 6.824 s | 7.406 / 6.658 s early, 7.611 / 7.022 s late |
| Photo viewer peak physical memory | 147,260 kB | 143,581 kB | 148,300 / 143,532 kB early, 147,202 / 143,631 kB late |

The first-frame and photo-memory measurements favored the candidate in both blocks. The direct roster result varied by block. The final baseline scroll block did not finish, so the scroll comparison is incomplete. These measurements predate the live Home roster and preview fixes.

The driver now writes validated numeric open-and-send samples to the log after every block. A `send_timing_only` dispatch retains the same direct roster warmups, open-and-send test and reversed installation order, and skips the separate photo, responsive launch and scroll tests. Either focused mode can be selected independently. Missing or ambiguous optional stage matches are reported as counts.

### Incomplete compiled language tables

The app already selects its bundled source catalog when the compiled catalog initializer throws. In a copy of the verified archive, removing a single required English string left a valid property list, so the old initializer succeeded. Reading the startup display name then returned a missing-key error that the production UI treats as a precondition failure. The initializer now checks the selected language’s loaded keys against the copy contract before offering the compiled table. Normal compiled lookups can therefore skip the redundant initial key lookup. The source parser keeps its original missing-key and argument error ordering.

Removing the startup string separately in each of the five shipped languages selected the source fallback and produced the startup word and formatted text. Removing the English plural table also selected the fallback. On the intact archive, all 31,495 source and compiled lookup results matched. The package suite passed 2,392 tests, including an incomplete table with the correct number of entries but one obsolete key. The affected package type-checked for arm64 iPhone.

Across 12 alternating pairs of fresh optimized Mac Catalyst processes, initializing the complete English table and looking up the startup word took a median 17.88 ms before and 18.17 ms after. The median paired increase was 0.36 ms. A warm batch of 1,000 plain lookups fell from 0.221 to 0.176 ms. A batch of 1,000 formatted counts fell from 3.372 to 3.245 ms. These timings isolate the catalog. The hosted send comparison and the existing compact archive predate this validation change.

### Focused send dispatch results

The [focused simulator run](https://github.com/atum-platform/atum-mobile-client/actions/runs/46960695140) completed all four open-and-send blocks at `db872bb5` against the original `c38ef94f` baseline. Each revision had six samples. The candidate’s first chat snapshot took a median 1,603.5 ms versus 2,015 ms on the baseline, with both blocks favoring the candidate. Tap to local echo took 298 versus 289.5 ms. The first block favored the candidate (293 versus 349 ms), and the second favored the baseline (327 versus 271 ms). Direct launch to usable roster took 2,759 versus 2,890 ms, also with opposite directions across blocks.

All six candidate sends matched every timing probe. Median tap to entry into the controller’s send rules was 229.5 ms; dispatch to the start of projection was 13.5 ms, preparing the projected batch took 53 ms, and final publication took 9 ms. The stage durations sum to the total in each sample, and their medians are computed independently. The median fraction of each send spent before dispatch was 72%. The original baseline predates the dispatch probe.

The isolated [scheduling comparison](https://github.com/atum-platform/atum-mobile-client/actions/runs/46968999532) measured `79bc79ad` against its parent `44eb0b76` on the same iPhone simulator. The trial used Swift’s `Task.immediate` for text sends after the controller had published a snapshot. Both variants used the same ordered Matrix send queue and the same fixture. Three sends per block ran in each of two reversed-order blocks.

| Median time in ms | Existing scheduling | Immediate task |
| --- | ---: | ---: |
| Tap to local-echo publication | 281.5 | 316 |
| Tap to dispatch | 215 | 13.5 |
| Dispatch to projection start | 13.5 | 245 |
| Projection start to prepared batch | 45 | 49.5 |
| Prepared batch to row publication | 7 | 9 |

In each of the twelve samples the four stage durations summed to the total. Pooled medians are calculated separately. Tap-to-publication block medians were 292 and 271 ms for the parent, 290 and 322 ms for the trial. Earlier dispatch did not produce a consistent earlier local echo, so the branch restored the parent’s text-submission method. The 701 app tests in that run passed, including the retained regression that sends twice and closes the chat before either submission finishes. XCTest required the sent text to become accessible in every sample. The timed endpoint is store publication.

### Late refused-send draft recovery

A closed conversation store can finish a submission after the person leaves the room. Its draft-recovery callback previously looked up the destination by room ID alone. It now captures the model’s existing account-scope generation when the chat opens. A refusal still appends to the room’s saved draft, or restores the text to that room’s composer if reopened in the same scope. A callback from a retired scope returns before either write.

An isolated Swift check ran the production restorer through 100 synthetic scope rotations, including closed, reopened and unrelated rooms. The app and app-test sources type-checked for arm64 iOS Simulator. The sign-out fixtures now also check a current recovery callback before sign-out and invoke it again after the account scope has retired. This change is separate from the send-dispatch timing trial.

### Group and company thread draft recovery

Both thread screens previously copied composer text before closing the conversation store. Closing a detached store returns its held replies to the composer, so those replies could be left out of the saved draft. The two coordinators also kept separate dictionaries and the thread stores had no handler for a send refused after Back.

The model now owns thread drafts keyed by room ID and thread root. The owner closes the store before saving its final text, and a reopened thread receives that text without generating a typing notice. On group-thread session replacement the draft is taken when the replacement is ready, including edits made during the asynchronous open. A delayed refusal can append to the closed draft or its current composer. Account retirement and explicit room-draft removal release the recovery entry. A stale close cannot overwrite the active entry.

Three app regressions cover held replies followed by newly typed text, a gated refused reply on both sides of reopening, and a late callback or close after retirement. An isolated Swift replay using the production draft owner, conversation core and refused-send policy passed 100 lifecycle sequences, including independent room/root pairs and per-room discard. The complete app and app-test Swift sources type-checked for arm64 iOS Simulator. The local replay exercised in-memory state transitions without an SDK network request.

### Unused recovery scan during chat updates

The conversation store used to scan person and group transcripts for undecryptable messages whenever it synchronized with the conversation core and the account offered history recovery. No app view or action read the result. Removing the store flag and its two account-model assignments also removes a chat synchronization triggered by a change in recovery eligibility. Account Settings reads eligibility from the account model and opens the existing recovery sheet. The public AtumChat policy remains available to package clients.

On an optimized local Mac build, one scan of an eligible room with readable messages took 1.14 µs for 200 rows, 12.47 µs for 2,200 rows and 56.72 µs for 10,000 rows (median of nine batches of 200 calls). The store now makes zero such calls. The measurement isolates the removed scan. All 29 focused recovery and account-policy tests passed, and the app and app-test sources type-checked for arm64 iOS Simulator.

### Restarting sync when the foreground overtakes a stop callback

After the background grace period, the app queues a Matrix sync stop. If the person returned while the last SDK callback still said `running`, the previous policy woke the send queues and skipped the sync start. The queued stop could therefore leave the foreground app without incoming updates. The lifecycle now remembers that it issued a stop and queues a start before waking sends on the next eligible activation. Returning within the grace period still cancels the stop. An expired session waits for a current session.

The regression failed on the parent for both a direct return and a second background trip before activation. The fixed branch passed all 2,394 package tests, including 13 lifecycle cases. A separate replay held the last SDK observation at `running` and drained the policy's ordered actions across synthetic sequences of up to nine phase and timer events. It found 23,140 missed restarts in 58,248 foreground transitions before the change and zero afterward. These counts exercise event orderings and do not estimate how often the race occurs on devices.

### Session retirement between foreground activation and SDK dispatch

Foreground activation and network recovery schedule SDK work in order. Previously a sync start or send-queue wake could execute after the session expired or teardown began. The lifecycle now checks that it is still started and the session is still current immediately before each start and wake. Teardown drains pending work and stops sync.

A local XCTest replay used the app's lifecycle, policy and scene relay with stand-ins recording SDK calls. On the parent, both start and wake ran after expiration and after retirement. With the fix a current session started and woke its queues once, expiration before dispatch suppressed both calls, and expiration during start suppressed the subsequent wake. Retirement before dispatch suppressed both calls and completed the stop. The app and app-test sources also type-checked for arm64 iOS Simulator against the pinned Matrix binding. The replay covers local dispatch ordering without a homeserver.

### Repeated Keychain reads in Matrix session checks

Each live runtime check read the current Keychain ticket, then the SDK delegate read the same ticket again. Both reads queried the inventory and the exact device-only record. The runtime now performs one fresh ticket validation per check. The delegate checks activation and unexpected SDK session changes under its lock. Sign-in uses the validation performed during activation, resume rechecks the stored ticket after asynchronous SDK work, and the SDK's own credential retrieval still validates its ticket.

In 12 alternating pairs of optimized Mac processes, 100 warmed checks made 400 Keychain copy requests on the parent and 200 on the candidate. Median time fell from 3.74 to 1.86 ms, with all pairs favoring the candidate. The fixture used the production reader and record codec against synthetic in-memory Keychain records. Device Keychain latency and the end-to-end cost of live room operations were outside this measurement.

Fourteen differential cases matched for valid, replaced, expired, refreshing, malformed, locked and missing records, each with and without an unexpected SDK mutation. The original failure priority held when two conditions coincided. All 2,394 Swift package tests passed. The complete app and app-test sources type-checked for the arm64 simulator, including a focused app regression that counts the two queries on successive checks and removes the stored record before checking again.

The [hosted iPhone simulator suite at `a3a87c9e`](https://github.com/atum-platform/atum-mobile-client/actions/runs/46981741244) executed all 706 app tests with zero failures. Its log confirms both the stored-ticket query regression and the queued foreground work regression ran. This run predates the scroll-anchor change.

The [earlier draft suite at `5192b352`](https://github.com/atum-platform/atum-mobile-client/actions/runs/46974839730) passed all three thread-draft cases. One of its 704 tests failed: the bot-link edit fixture exceeded its two-second polling deadline before its initial message appeared. The same case passed in the 706-test run. The fixture now subscribes to the store's parsed-body publications before attaching the source and before sending the edit, with a bounded XCTest wait for each. It still verifies the original URL, the new URL with unchanged words, and rejection of the old row's cached parse.

### Finding the reading position while scrolling

The transcript walked from its first loaded row on each offset change to find the row whose position it should preserve. It now remembers one index up to which every eligible measured row started above a known offset, along with the preceding measured row for tall-message fallback. Nearby scrolls in either direction can skip that part of the transcript. Any measurement or change in row order clears the saved index. The lookup follows display order even while row measurements arrive out of order.

The original and revised selectors agreed on row ID, content offset and viewport offset for 80,000 synthetic placements with missing measurements, virtual rows, reordering, height changes and viewport resizing. The focused app regression also exercises a half-point boundary and a tall row extending across the viewport.

The following times are medians of ten alternating batches in an optimized, whole-module Swift build on Mac. Each batch contains 120 scroll callbacks moving up and back near the bottom. The changing-layout case updates one row's measured top before every callback.

| Loaded rows | Stable layout, parent → branch | Changing layout, parent → branch |
| ---: | ---: | ---: |
| 40 | 0.123 → 0.047 ms | 0.129 → 0.083 ms |
| 200 | 1.155 → 0.057 ms | 1.156 → 0.709 ms |
| 2,200 | 14.444 → 0.131 ms | 14.550 → 9.309 ms |
| 10,000 | 69.238 → 0.450 ms | 70.076 → 47.229 ms |

These timings measure anchor selection, excluding SwiftUI layout, drawing and display frame pacing.

The [hosted transcript UI tests at `8703a10b`](https://github.com/atum-platform/atum-mobile-client/actions/runs/46983662135) passed all three cases. They covered opening a folded answer in place, expanding an answer after streaming finished, and dismissing the keyboard while preserving the draft and bottom-following state.

### Companion activity during composer edits

The assistant chat used to read the draft length, row count and typing state when constructing its companion stage. These reads made edits invalidate the surrounding composer area even when no companion could appear. The visible companion lane now reads those inputs where it updates its driver. Hidden and unavailable companions also skip the stage's request for animation tuning.

A native macOS SwiftUI hosting fixture exercised the production stage and lane view code with stand-ins for the store, art, animation driver and button. After initial display it applied 12 draft-length changes, a same-length replacement, two appended rows and two typing-state changes. Across absent, hidden, unavailable-art and visible cases, composer-area body evaluations fell from 17 to zero and companion-reader lookups fell from 16 to zero. Both versions delivered all 14 expected activity signals and the same idle/working/idle transitions to the visible companion. A second sequence hid and restored the companion during editing, and both versions delivered the same 15 total activity signals and five work states. These are dependency and behavior measurements. The fixture does not measure end-to-end iPhone keystroke latency.

All six [hosted companion UI tests](https://github.com/atum-platform/atum-mobile-client/actions/runs/46987086928) passed at `db5f9704`. They verified hiding and restoring the companion, waiting for its assets, placement beside the composer, and access to the newest message and Send control above the keyboard.

### Same-simulator layout comparison

The paired benchmark accepts `compare_layout=true` with a `chat_baseline` and UI test products. After the timing blocks it installs each revision separately on the same simulator and runs the same Vietnamese, standard-text-size fixtures. It records 22 accessibility frames across Home, a folded chat and a chat with a draft and the keyboard visible. The comparison checks each element's x and y position, width and height in points. A difference greater than one point fails the check. The tolerance matches the existing folded-message placement test. These checks cover geometry at the sampled states. Colors, pixels and other screens require separate evidence.

### Source footprint

Between `c38ef94f` and `cc6c9c60`, Git reports 461 added and 504 removed lines of Swift under `ios/App` (43 fewer). Shared Swift sources under `ios/Sources` gained 303 lines and lost 155 (148 more), including compiled localization support and session reliability work. Together these two source directories grew by 105 lines. The component CPU, memory and archive measurements above quantify the runtime and packaging changes separately.

### Integrated timeline measurements

The original `c38ef94f` and assembled `70ef4b3a` sources were rebuilt on one Apple Silicon Mac with Swift 6.4.2, whole-module optimization and the same checked-in ChatBench driver. All 1,800 timeline parity records matched byte for byte. The timing runs used six alternating process pairs. Each process reported the median of nine timed operations after warm-up. All 30 timing workloads produced matching checksums and favored the candidate in every pair.

| Workload | Baseline median | Branch median | Median paired speedup |
| --- | ---: | ---: | ---: |
| Group 10,000 messages | 30.846 ms | 2.323 ms | 12.95× |
| Project 200 messages | 0.825 ms | 0.352 ms | 2.36× |
| Project 10,000 messages | 59.876 ms | 17.551 ms | 3.43× |
| Project a send and its acceptance in a 40-message chat | 0.377 ms | 0.162 ms | 2.32× |
| Project a send and its acceptance in a 10,000-message chat | 124.417 ms | 36.976 ms | 3.37× |
| Extract shared links from 200 messages, one in ten containing a link | 3.507 ms | 0.122 ms | 29.07× |

Separate fresh processes held a previous snapshot during eight replacements. Median peak footprint fell from 4.27 to 2.57 MiB at 200 messages, 20.16 to 8.34 MiB at 2,200, and 82.08 to 25.53 MiB at 10,000. These figures cover projection and the benchmark process. The hosted comparisons measure interactive iPhone behavior separately.

### Integrated simulator run after restoring send scheduling

The [paired run at `8220e580`](https://github.com/atum-platform/atum-mobile-client/actions/runs/46985705662) compared the assembled branch, including the scroll-anchor change, with `c38ef94f`. Each revision ran three samples per block, with the installation order reversed in the second block. The companion observation change came later.

| Median interval in ms | Baseline | Branch | First block, baseline → branch | Second block, baseline → branch |
| --- | ---: | ---: | ---: | ---: |
| Process start to ready roster | 3,295.2 | 2,909.9 | 2,983.0 → 2,997.7 | 3,356.4 → 2,805.6 |
| Chat store creation to first published snapshot | 2,711.5 | 2,186.5 | 3,636 → 2,144 | 1,793 → 2,229 |
| Tap to published local echo | 324 | 297 | 425 → 313 | 304 → 263 |

The scripted message became accessible in every send. All 707 app tests passed, including the observation-based bot-link edit test, rapid send order after Back, anchor invalidation after a row moves, and the live runtime's stored-session check. The suite exercised a hosted simulator and loopback or scripted fixtures.

### Integrated simulator run with layout verification

The [paired test of `70ef4b3a` against `c38ef94f`](https://github.com/atum-platform/atum-mobile-client/actions/runs/46988639948) included the companion observation change. It used the same 40-message chat fixture, six samples per revision and reversed block order. The build configuration was Debug.

| Median interval in ms | Baseline | Branch | First block, baseline → branch | Second block, baseline → branch |
| --- | ---: | ---: | ---: | ---: |
| Process start to ready roster | 2,662.3 | 2,612.2 | 2,909.9 → 2,582.1 | 2,234.8 → 2,642.4 |
| Chat store creation to first published snapshot | 2,005.5 | 1,509.5 | 2,254 → 1,651 | 1,757 → 1,368 |
| Tap to published local echo | 297.5 | 144.5 | 323 → 121 | 229 → 152 |

The published echo arrived in 51.4% less time at the pooled median and XCTest found the outgoing text in every send. Chat opening took 24.7% less time. The ready-roster difference was 1.9%, with opposite directions in the two blocks. The comparison measures the whole branch against the original baseline and cannot attribute a latency change to an individual commit.

All 707 app tests passed. Both UI runs recorded the same 22 distinct elements. Each of the 88 x, y, width and height values matched exactly, with a maximum difference of zero points. This covers the scripted Home roster, the folded chat, and the keyboard-open composer at standard text size on this simulator.

The paired runner also accepts `optimize_swift=true` to measure both builds with `-O` and whole-module optimization. It checks the Swift driver invocations for the app and AtumChat before timing. The simulator still uses the Debug configuration to enable the scripted room and timing probes. A signed production build and live network delivery are outside this benchmark.

### Abrupt process exit with queued messages

The full hosted app-test lane now runs `benchmarks/ios/check-queue-restart.sh` after XCTest. Its simulator executable links the same Matrix framework as the app and shares the chat-action tests' loopback server and client builder. One client disables delivery, queues two messages in passphrase-protected SQLite, and calls `_exit` while the client, room and timeline are still live. Once that process exits, a fresh client opens the store and wakes the queues without opening a room. The server stays alive across both clients and checks the message bodies, order, fixture credential, exact number of PUT attempts and distinct transaction IDs.

The probe linked locally for arm64 iOS Simulator. In a separate Mac check using synthetic HTTP requests, the fixture accepted two ordered sends from the restored client and rejected duplicated attempts, a writer delivery and reversed order. The [hosted simulator run at `8de15fc1`](https://github.com/atum-platform/atum-mobile-client/actions/runs/46996090245) passed all 707 app tests and the separate process-exit probe. Its loopback server recorded both bodies in order from the restored client and exactly two PUT attempts with two distinct transaction IDs. This exercises the pinned SDK's on-disk queue and the foreground wake after abrupt process exit. Physical-device suspension and live homeserver behavior remain unmeasured.

### Swift-optimized simulator comparison

The [hosted comparison at `f98e2af6`](https://github.com/atum-platform/atum-mobile-client/actions/runs/46994697893) verified `-O`, whole-module optimization and the Debug fixture definition for both AtumMobile and AtumChat on both revisions. The baseline was `c38ef94f`. Each revision had six samples across two reversed-order blocks.

| Median interval in ms | Baseline | Branch | First block, baseline → branch | Second block, baseline → branch |
| --- | ---: | ---: | ---: | ---: |
| Process start to ready roster | 2,379.0 | 2,877.6 | 2,263.3 → 2,455.0 | 2,412.1 → 2,897.5 |
| Chat store creation to first published snapshot | 1,826.5 | 1,435.0 | 1,759 → 1,420 | 1,894 → 1,446 |
| Tap to published local echo | 254 | 174 | 241 → 174 | 266 → 178 |

The branch took 21.4% less time to open the chat and 31.5% less time to publish the echo. Process start to ready roster took 21.0% longer. This last interval begins at the host kernel's simulator process start timestamp and ends at the app's nonempty-ready-roster marker. It includes process and framework startup, app initialization, fixture construction and Home presentation. This run does not identify which part caused the increase. All 707 optimized app tests passed, all outgoing test messages appeared, and all 88 coordinates and sizes across the 22 layout elements matched exactly.

The dedicated `roster_timing_only` diagnostic now timestamps entry and exit of the app initializer, entry to the first scripted Home initializer, completion of design loading, and completion of roster preparation. The existing ready marker closes the final interval. The extra marks exist only in disposable benchmark checkouts. It records the number of Home initializations so repeated initialization is visible. Four counterbalanced blocks provide twelve measured launches per revision, after one warm-up per installation. The reader checks stage order and local fixtures confirmed the six intervals reproduce the process-to-roster total.

An isolated Mac Catalyst check compiled each revision's production `LiveDesign` initializer, design-package reader, token decoder and name configuration. It used Vietnamese and the archived resource bundles. The seven source resources read by the two initializers matched the original baseline and branch byte for byte. Across twelve alternating pairs of fresh optimized processes, median time for `LiveDesign()` fell from 137.03 to 26.57 ms. All twelve pairs favored the branch. Loading the separate source catalog formerly constructed by the scripted roster took a further median 258.99 ms on this host; the branch reused the existing catalog. The check verified matching localized output and availability of the compiled table. It covers resource initialization on Mac Catalyst, not process launch or Home layout on an iPhone simulator.

### Captions on a refused attachment after leaving a chat

Personal chats keep their attachment composer with the room during navigation. A late refusal restored the files there, but merged the caption into the closed conversation store after its draft had already been saved. The closed store now passes the caption to its existing account-scoped unsent-text callback. An open store still merges the caption into its current draft. The refusal path also removes pending attachment IDs once.

An isolated replay of the production restoration method covered open and closed stores, active and retired callbacks, and nil, empty and nonempty captions. The parent missed both closed, nonempty-caption expectations. The branch matched all twelve cases. A simulator app regression sends a prepared file, immediately leaves, and types a new draft in a reopened store sharing the room's composer. It checks both the recovered file and the order of the new draft and original caption.

The [hosted simulator run at `cc6c9c60`](https://github.com/atum-platform/atum-mobile-client/actions/runs/47009301287) executed the refused-attachment regression and passed all 708 app tests. The separate abrupt-exit queue probe passed again.

### Optimized roster startup repeat

The [dedicated roster run at `b44fa98c`](https://github.com/atum-platform/atum-mobile-client/actions/runs/47005095312) compared the same app sources as the earlier optimized run against the original `c38ef94f`. Both binaries verified `-O` and whole-module optimization for AtumMobile and AtumChat. Each revision contributed 12 measured launches across four counterbalanced blocks. Both builds carried identical startup probes, every launch initialized the Home host once, and each launch's six intervals summed to its process-to-ready total.

| Median interval in ms | Baseline | Branch | Blocks faster on branch |
| --- | ---: | ---: | ---: |
| Process start to ready roster | 2,895.7 | 2,620.0 | 3 of 4 |
| App initializer entry to ready roster | 1,700.0 | 1,431.4 | 4 of 4 |
| Process start to app initializer entry | 1,196.6 | 1,158.9 | 1 of 4 |
| App initializer body | 13.7 | 14.9 | 2 of 4 |
| App initializer exit to first Home initializer | 255.5 | 281.7 | 1 of 4 |
| First Home design load | 240.1 | 120.9 | 4 of 4 |
| First roster preparation | 152.3 | 58.2 | 4 of 4 |
| First roster prepared to ready marker | 1,016.9 | 972.9 | 2 of 4 |

The total block medians were 3,315.0 → 2,894.1, 2,653.8 → 2,554.7, 2,893.4 → 2,421.8 and 2,628.6 → 2,685.3 ms. The branch used 9.5% less time at the pooled median. From app initializer entry to ready roster it used 15.8% less time. The mean total difference was 300.1 ms faster, of which design loading accounted for 125.9 ms and roster preparation for 98.6 ms. The phase means add to the total mean. The medians summarize each interval independently.

The earlier 499 ms slowdown did not reproduce. This independent run identifies two consistently faster app phases. It cannot retrospectively identify which phase caused the earlier slowdown, since that run recorded only the total. The later caption fix changes attachment refusal after sending and has separate hosted coverage.

The final source check at `cc6c9c60` passed 2,394 Swift package tests, 25 SDK selection and project-source tests, design-export verification and design lint. The tested app can be evaluated on the experiment branch without a merge or release.
