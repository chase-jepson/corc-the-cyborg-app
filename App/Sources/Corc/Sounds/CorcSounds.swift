import CorcAvatarHost
import SettingsCore

/// Corc's sound cues (plan §4.10). The tones and the cue policy live in `CorcAvatarCore` (`Sounds/`, tested there
/// with a fake player); this class only joins them to Settings ▸ Corc ▸ Sounds and builds the one live player.
/// This file is the only one in `App/` that names the live player (`CorcSoundsStubPinTests` pins it).
///
/// Nothing here plays by itself. The asks service (U2) and the answers service (U3) call `policy` with
/// `isEnabled`, and neither runs in a snapshot run, so a snapshot makes no sound.
@MainActor
final class CorcSounds {
  /// The cue policy U2 calls (`newAsksAppeared`) and U3 calls (`answerReady`, `callFailed`).
  let policy: CorcCuePolicy
  private let settings: SettingsStore

  /// Whether Settings ▸ Corc ▸ Sounds is on (off by default). Read at each call, so a change applies at once.
  var isEnabled: Bool { settings.corcSoundsEnabled }

  init(settings: SettingsStore) {
    self.settings = settings
    policy = CorcCuePolicy(player: CorcLiveSoundPlayer())
  }
}
