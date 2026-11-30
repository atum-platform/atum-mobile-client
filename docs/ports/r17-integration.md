# R17 iPhone integration

## 2026-12-01

- Base commit `22a70c6c` includes the r16 integration and the auth
  sign-out recovery changes.
- Merged `feat/r17-voice-note-copy` at `c4011128`. VN1 engine
  (`714f0cf3`) and VN2 UI (`78ed0716`) are ancestors of this commit.
  Kept both the auth fixture and voice-note build and file references in
  the Xcode project.
- Merged `feat/r17-t3-model-picker` at `271620c7`. Kept the voice audio
  and T3 Code notices in the app bundle. The shared chat UI test exercises
  the T3 Reasoning page. The picker copy test asserts the exact T3 words,
  including `None`. Package copy tests cover the designer export's `Off`
  and the level labels the two surfaces share.
