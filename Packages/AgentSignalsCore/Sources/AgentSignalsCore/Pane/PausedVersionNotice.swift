import Foundation
import SessionAllocation

/// What one pane's "Automation paused" banner says (§3.11, A17, core-three I1b #5): the pause and its words. Nothing on
/// it can lift the pause: writes run on every version Corc can read, and what holds them clears by itself, in Chase's
/// own settings, or with a code fix.
public struct PausedVersionNotice: Sendable, Equatable {
  public let provider: Provider
  /// Why the writes are paused, as the gate says it: for a surface that words the pause on its own (step 6 A0),
  /// never by reading `text`.
  public let pause: WritePause
  public let text: String

  /// nil when writes are allowed.
  public init?(_ gate: WriteGate, provider: Provider) {
    guard case .paused(let pause) = gate else { return nil }
    self.provider = provider
    self.pause = pause
    text = pause.text
  }
}
