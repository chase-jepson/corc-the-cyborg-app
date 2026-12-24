import Foundation

@testable import CorcAvatarHost

/// Records cues instead of making sound. The only player a test may use.
final class FakeCorcSoundPlayer: CorcSoundPlaying, @unchecked Sendable {
  private let lock = NSLock()
  private var recorded = [CorcSoundCue]()
  var cues: [CorcSoundCue] { lock.withLock { recorded } }
  func play(_ cue: CorcSoundCue) { lock.withLock { recorded.append(cue) } }
}
