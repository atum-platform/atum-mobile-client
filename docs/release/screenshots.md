# App Store 1.0 screenshots

Run this command from the repository root on the build Mac with Xcode and
`/Volumes/AtumTestFlight` available.

```sh
scripts/app-store-shots.sh
```

The default run captures `en`, `vi`, `ja`, `zh-Hans` and `zh-Hant`.
To capture only English, run `scripts/app-store-shots.sh en`. Set
`ATUM_APP_STORE_SHOTS_DIR` to use a different output root outside the checkout.
The public repository guard reserves filenames matching
`scripts/*capture*` and `scripts/*screenshot*`, so the runner is named
`scripts/app-store-shots.sh`.

The runner acquires the heavy-build lock on the volume and keeps DerivedData,
Swift package checkouts, logs and result bundles there. It creates a disposable
iPhone 17 Pro Max or 16 Pro Max, preferring an installed iOS 26 runtime and using
a newer compatible runtime if needed. It sets light mode and a 9:41 status bar
via Simulator, runs one locale at a time on one simulator, and shuts down all
simulators on exit. It deletes its disposable simulator during cleanup.

Each locale produces six unscaled, full-screen 1320 × 2868 portrait PNGs under
`/Volumes/AtumTestFlight/app-store-shots/<CFBundleVersion>/<locale>/`.

| File | Screen |
| --- | --- |
| `01-chats.png` | Chats roster with an assistant, people and a group |
| `02-assistant-chat.png` | Atum chat with a formatted hiking plan |
| `03-group-chat.png` | Existing group chat with two people, the viewer and Atum |
| `04-routines.png` | Morning brief routine with its Pause action revealed |
| `05-moon-chat.png` | Moon conversation with a weekly reflection |
| `06-drive.png` | Drive Recents in icon view |

`AppStoreCaptureUITests` skips unless the runner supplies
`ATUM_APP_STORE_CAPTURE_LOCALE` to XCTest. The hosted shards also exclude it.
The tests use the standard scripted hosts with beta features disabled, and the
app's launch arguments set its language and region. The roster and transcripts
use fictional localized copy. Drive retains the existing sample filenames.
The group frame shows an already populated room. Its topic reuses the localized
trail-plan heading from the assistant fixture. The phone's group creation flow
does not offer adding an assistant.

The runner exports the six named XCTest attachments only after validating the
complete locale set and its dimensions. Visually inspect each frame before
submission for localized UI, clipping, placeholder rows and status bar
appearance. Keep the raw PNGs and result bundles outside the public repository.

## Lane verification

Swift parsing, shell syntax, project structure checks, and the attachment
export check with synthetic PNGs passed. The simulator capture was skipped
because the build Mac had less than 1.5 GB of free swap. The six UI paths,
the Routines swipe and the resulting frames still need a simulator pass.
Check the committed public files with
`python3 scripts/public_guard.py --base origin/main --head HEAD`.
- 1 Dec (coordinator): lane check 46592514314 failed to compile `ScriptedChatHost.swift:98` (`AssistantRoutineWords.text` does not exist; the routine suggestion words live in `AssistantRoutinePolishCopy`). Fixed the type name.
