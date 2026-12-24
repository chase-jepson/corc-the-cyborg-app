# Sounds — Corc's sound seam (SFX1)

Three short tones (`Audio/`, made by `Scripts/make-corc-sounds.swift`, deterministic) and the code that plays them.

## Contract for U2 and U4

- `CorcSoundPlaying.play(_:)` is the only way to make a sound. `CorcCuePolicy` decides WHEN, and it is pure.
- **The caller owns what is new.** The policy keeps no state. On each ask snapshot, U2 reads
  `book.unseen(asks).count` from that snapshot BEFORE calling `book.updated(with:)`, then calls
  `policy.newAsksAppeared(count:isEnabled:)` once. It plays at most ONE chirp per call, however many asks are new.
  A pane that waits a second time is new again, because the book forgets an ask when it leaves.
- At launch the book starts empty, so asks already waiting count as new: one chirp at launch (corc's call).
- `answerReady(isEnabled:)` and `callFailed(isEnabled:)` play one cue per event.
- `isEnabled` comes from Settings (U4's key; off by default). Off means the player is never called.
- Only `App/` builds `CorcLiveSoundPlayer` (U4 glue). It plays with AVAudioPlayer. A missing file is silence.
- Tests use `FakeCorcSoundPlayer` (test target). No test makes real sound.

## The guard

`CorcSoundGuardTests` scans every `Packages/*/Tests` and `Packages/*/Sources` Swift file. It fails when one names
`CorcLiveSoundPlayer`, `AVAudioPlayer`, `AVPlayer`, `AVQueuePlayer`, `AVAudioEngine`, `AVSpeechSynthesizer`,
`NSSpeechSynthesizer`, `NSSound` or `AudioServicesPlay`. Allow-list (exact repo-relative paths): this folder's
`CorcLiveSoundPlayer.swift` and the guard test itself. A file that cannot be read as UTF-8 fails the scan.
`App/` is not scanned. Change the allow-list only on purpose.

## Changing a tone

Edit the script, run `swift Scripts/make-corc-sounds.swift`, update the pinned SHA-256 and duration in
`CorcSoundFilesTests`. Chase approves tones by ear.
