# W4-AK1 chat pet and agent place engine

## Existing seams

| Phone source | Reuse |
| --- | --- |
| `ios/Sources/AtumNativeAPI/NativeDomainClient.swift:1038,1045` | Owner-bearer pet selection and catalog reads by assistant ID. |
| `ios/Sources/AtumNativeAPI/AgentPet.swift:118` and `ios/App/LiveAppModel.swift:2185` | The bundled names, catalog-backed personal names and primary companion fallback used by the card. |
| `ios/App/Chat/Views/AssistantCard.swift:800,918` | The card's existing async name consumer. |
| `ios/App/LiveAppModel.swift:2631` and `ios/Sources/AtumNativeAPI/NativeDomainClient.swift:1344` | The authenticated assistant home snapshot and its reachability. |
| `ios/Sources/AtumNativeAPI/PhoneModelPickerWorkSelection.swift:23,81,139` | Work selection read state, in-flight save state, eligibility and owner-scoped calls. |
| `ios/Sources/AtumNativeAPI/AccountConnectionsView.swift:72` and `AccountConnections.swift:86` (same directory) | Settings already has plan-level Mac names and 24-hour staleness. |
| `ios/App/LiveAppModel.swift:367,4522,5634` | Client replacement, foreground refresh and account invalidation. |
| `ios/Vendor/AtumDesign/copy-contract.json:4496` | Exported `cloud`, `mac`, `macOff`, `aMac`, `macs` and `macsOff` keys. |

| Desktop source under `apps/desktop/` | Rule |
| --- | --- |
| `electron/matrix/pets.ts:30,224,316` and `electron/matrix/main.ts:18276,18292,18315` | Signed-in account owner fallback, scoped replies, explicit off and none, primary stand-in, and the content reference from the personal catalog. |
| `src/matrix/pet/selection.ts:26,115,144,162` and `src/matrix/pet/agent-pet.tsx:112,122` | Retry after 2, 5, 15 and then every 60 seconds. Reconcile on foreground and when a live visit ends. Draw only a resolved companion. |
| `src/matrix/agent-place.ts:40`, `src/matrix/agent-place-icon.tsx:47,78,127` and `src/matrix/agent-home-control.tsx:895,970` | One projection for roster, title and card. Mac home wins. Use the current plan and one serving Mac when identifiable. Multiple candidates use the generic glyph, dimmed when all are offline. |
| `electron/work/surface/relay.ts:31,34,64` and `electron/work/surface/plan-contract.ts:43` | Model-specific Mac facts, consented device filtering and the 90-minute freshness threshold. |

## Gap

Add an account-scoped in-memory reader for the pet and a shared place read for each agent. Keep the desktop's pet asset metadata and Work machine rules in small native projections. The Settings registry exposes only a plan-wide model list and a different freshness threshold. Shell's `apps/shell/src/lib/device-services.ts:129` dispatches the owner-authenticated `work_subscription_read` (`work-route.ts:269`) without an executor or device ID. The phone can use its existing device-services transport for that read. A failed machine read leaves a known Work selection on the generic Macs case. The iPhone never gets desktop's current-Mac tie-break.

## UI integration

- `LiveAppModel.assistantPet(roomID:)` returns the signed-in assistant's observable `AgentPetReader`. Await `refresh()` for the first result and read `value` for subsequent updates. `value?.companion` carries the typed ID, display name, scale and asset reference. Bundled assets use the known slug and personal assets use the fresh catalog's content digest and byte size. The existing card reads the companion's name through the same reader. The stage lane owns packaging bundled sprites and the authenticated retrieval and verification of personal bytes.
- The pet path uses the existing authenticated reads and checks each response's agent principal. Sign-out, account invalidation and client replacement retire the reader and its pending work. Explicit off, no companion and unavailable are separate states. A default agent can show Gigi when the catalog already grants her. A visiting companion refreshes from the reported server clock. The engine reads only and does not activate a visit. The Console category `agent-pet` records one closed state code per transition without IDs or content.
- Await `LiveAppModel.loadAssistantPlace(roomID:)` and observe `assistantPlace(roomID:)` in each surface. Pass `refresh: true` for an explicit reload. A known Mac home takes priority. A successful Work selection stays authoritative if it has stopped being eligible for new picks. Place refreshes after a confirmed Work save or when an open chat with a loaded place returns to the foreground. An in-flight picker choice leaves the last confirmed place visible. `AgentPlaceProjection.labelKey` and `isDimmed` are ready for the UI lane. A `.mac` with no name uses `.aMac` as the argument to its label key. Machine kinds let the UI use the existing `laptopcomputer` mapping and use the generic Mac glyph for `.macs`.

## Verification and handoff

- Package filter `AgentPetProjectionTests|AgentPlaceProjectionTests|AgentPetNameTests|PhoneWorkSelectionTests` passed 35 tests. Covers companion choices and asset metadata, the retry clock and visit recheck, account retirement, Mac home precedence and model-specific multi-Mac cases. The existing `NativeDomainClientTests/testAgentPetReadsUseOnlyThePetAndShelfRoutes` passed separately.
- `swiftc -parse` passed on the two edited app sources and the new AppTests file. The projection adapter also passed Swift 6 type checking against the built package modules.
- Hosted `app_tests` input `LiveAssistantProjectionsTests`. Covers signed-out gating, account-client use and retirement, and shared place projection through the native transport. The coordinator owns the hosted application build and test run.
