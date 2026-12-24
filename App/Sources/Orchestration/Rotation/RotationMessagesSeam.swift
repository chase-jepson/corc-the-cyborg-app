import AgentStateCore
import Foundation
import SessionRotation

/// The message ledger as rotation needs it (core-three I2): the kickoff's unconfirmed messages, and the
/// queued ones moved at a won cutover.
@MainActor
protocol RotationMessagesProviding: AnyObject {
  var rotationMessages: any RotationMessages { get }
}

/// F2's ledger-backed `rotationMessages` (`MessagingService+Rotation.swift`, `LedgerRotationMessages`).
extension MessagingService: RotationMessagesProviding {}
