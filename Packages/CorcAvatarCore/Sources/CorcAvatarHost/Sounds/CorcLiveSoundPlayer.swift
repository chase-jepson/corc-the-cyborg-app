import AVFoundation
import Foundation

/// The live player. It uses AVAudioPlayer (AVFoundation) over the bundled WAV files: it plays a file at a set
/// volume without touching the system alert sound, and the player object stays alive until the tone ends.
/// Nothing in a test target may use this type (`CorcSoundGuardTests` fails if one does).
public final class CorcLiveSoundPlayer: CorcSoundPlaying, @unchecked Sendable {
  public static let volume: Float = 0.8

  private let audioFolder: URL?
  private let lock = NSLock()
  private var playing = [AVAudioPlayer]()

  /// `audioFolder` is the bundle's `Audio/` folder. Nil, or a missing file, means silence, never a throw.
  public init(audioFolder: URL? = try? CorcSoundFiles.audioFolder()) {
    self.audioFolder = audioFolder
  }

  public func play(_ cue: CorcSoundCue) {
    guard let url = audioFolder?.appendingPathComponent(cue.fileName),
      let player = try? AVAudioPlayer(contentsOf: url)
    else { return }
    player.volume = Self.volume
    // play() runs inside the lock, and the player is kept only when it started: a failed start is not retained.
    lock.withLock {
      playing.removeAll { !$0.isPlaying }
      if player.play() { playing.append(player) }
    }
  }
}
