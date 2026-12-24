import Foundation

// The versioned XPC boundary for the CommandOS lifecycle proof.
//
// The interface carries only opaque `Data` envelopes plus reply blocks. There is exactly one
// secure-coding boundary and no object graphs: every payload is an encoded value type from
// `ServiceEnvelope.swift`, sealed as `Data`. This keeps the attack surface a single primitive type.

@objc public protocol EngineXPCProtocol {
  /// Perform the versioned handshake. `helloEnvelope` is a sealed `ServiceHello`; the reply is a
  /// sealed `ServiceWelcome` or `Rejection`.
  func performHandshake(_ helloEnvelope: Data, reply: @escaping (Data) -> Void)

  /// Submit a mutating command. `commandEnvelope` is a sealed `CommandEnvelope`; the reply carries
  /// a sealed `CommandOutcome` and whether it was an idempotent replay.
  func submitCommand(_ commandEnvelope: Data, reply: @escaping (Data, Bool) -> Void)

  /// Fetch events after a cursor for reconnect replay. The reply carries a sealed array of
  /// `EventEnvelope` values.
  func fetchEvents(afterSequence lastSeenSequence: UInt64, reply: @escaping (Data) -> Void)
}

/// The versioned compatibility contract shared by the app (client) and the engine (server). The
/// single source of truth for the handshake versions.
public enum ProofContractVersion {
  public static let protocolVersion = 3
  public static let schemaVersion = 2
}

/// The stable, redacted identifiers for the lifecycle proof. No Team ID, home path, or Keychain
/// content appears here — only the fixed bundle identifiers, Mach service, LaunchAgent label, and
/// directory names from the approved plan.
public enum ProofIdentifiers {
  public static let appBundleID = "dev.commandos.proofs.lifecycle.app"
  public static let engineBundleID = "dev.commandos.proofs.lifecycle.engine"
  public static let sessionHostBundleID = "dev.commandos.proofs.lifecycle.sessionhost"
  public static let machServiceName = "dev.commandos.proofs.lifecycle.engine"
  public static let launchAgentLabel = "com.commandos.proof.engine"
  public static let launchAgentPlistName = "com.commandos.proof.engine.plist"
  public static let keychainService = "dev.commandos.proofs.lifecycle"
  public static let appSupportDirectoryName = "dev.commandos.proofs.lifecycle"
}

/// The single pinned XPC interface shape. Both peers build the interface here so the boundary
/// carries only `Data` (and primitive reply arguments), never an object graph.
public enum EngineXPCInterface {
  public static func make() -> NSXPCInterface {
    NSXPCInterface(with: EngineXPCProtocol.self)
  }
}
