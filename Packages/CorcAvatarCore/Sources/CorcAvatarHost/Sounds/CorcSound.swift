import Foundation

/// The three sounds Corc can make (step 6 plan §4.10). The tones are rendered by `Scripts/make-corc-sounds.swift`.
public enum CorcSoundCue: String, CaseIterable, Equatable, Sendable {
  /// A new ask arrived: a short rising chirp.
  case newAsk
  /// An answer is ready: one soft high blip.
  case answerReady
  /// A call failed: a low tone that sags a little.
  case failed

  /// The file in the resource bundle's `Audio/` folder.
  public var fileName: String {
    switch self {
    case .newAsk: "corc-ask.wav"
    case .answerReady: "corc-answer.wav"
    case .failed: "corc-failed.wav"
    }
  }
}

/// The one seam through which the app makes a sound. Tests use `FakeCorcSoundPlayer`; no test plays real sound.
public protocol CorcSoundPlaying: AnyObject, Sendable {
  func play(_ cue: CorcSoundCue)
}

/// The pure cue policy. Off by default: while `isEnabled` is false it never calls the player.
///
/// The caller owns what is "new" (U2 reads `book.unseen(asks).count` from the snapshot BEFORE `updated(with:)`).
/// `newAsksAppeared` plays at most ONE chirp per call, however many asks are new. Answer-ready and failed
/// events play one cue each. The policy keeps no state.
public final class CorcCuePolicy: Sendable {
  private let player: any CorcSoundPlaying

  public init(player: any CorcSoundPlaying) {
    self.player = player
  }

  public func newAsksAppeared(count: Int, isEnabled: Bool) {
    if isEnabled && count >= 1 { player.play(.newAsk) }
  }

  public func answerReady(isEnabled: Bool) {
    if isEnabled { player.play(.answerReady) }
  }

  public func callFailed(isEnabled: Bool) {
    if isEnabled { player.play(.failed) }
  }
}
