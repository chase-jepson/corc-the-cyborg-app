import Foundation
import LifecycleProtocol
import Security

// The engine's XPC service. It validates every peer before honoring a mutating call, performs the
// versioned handshake, keeps an ordered event log, and supervises one Session Host. All state is
// serialized on a single queue; the XPC boundary carries only sealed `Data`.

final class EngineService: NSObject, NSXPCListenerDelegate, EngineXPCProtocol {

  static let engineVersion = "1.0.0"
  static var protocolVersion: Int { ProofContractVersion.protocolVersion }
  static var schemaVersion: Int { ProofContractVersion.schemaVersion }

  private let queue = DispatchQueue(label: "dev.commandos.proofs.lifecycle.engine.state")
  private var ledger = CommandLedger()
  private var eventLog: [EventEnvelope]
  private var nextSequence: UInt64
  private let enforcePeerIdentity: Bool

  init(enforcePeerIdentity: Bool) {
    self.enforcePeerIdentity = enforcePeerIdentity
    // Seed a small event log so reconnect/replay has content to prove against.
    var log: [EventEnvelope] = []
    for sequence in UInt64(1)...UInt64(5) {
      log.append(EventEnvelope(sequence: sequence, payload: Data([UInt8(sequence)])))
    }
    self.eventLog = log
    self.nextSequence = 6
  }

  // MARK: - NSXPCListenerDelegate

  func listener(
    _ listener: NSXPCListener,
    shouldAcceptNewConnection newConnection: NSXPCConnection
  ) -> Bool {
    if enforcePeerIdentity {
      // Same-user gate (public API).
      guard newConnection.effectiveUserIdentifier == getuid() else {
        return false
      }
      // Team-ID / designated-requirement gate, anchored on the engine's OWN Team ID so no Team ID
      // literal is ever compiled into a tracked file.
      guard let requirement = Self.ownTeamRequirement() else {
        return false
      }
      do {
        try newConnection.setCodeSigningRequirement(requirement)
      } catch {
        return false
      }
    }
    newConnection.exportedInterface = EngineXPCInterface.make()
    newConnection.exportedObject = self
    newConnection.resume()
    return true
  }

  /// Build `anchor apple generic and certificate leaf[subject.OU] = "<own team id>"` from this
  /// process's signing information. Returns nil if the engine is unsigned or has no Team ID.
  static func ownTeamRequirement() -> String? {
    var code: SecCode?
    guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
    var staticCode: SecStaticCode?
    guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else {
      return nil
    }
    var info: CFDictionary?
    guard
      SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info)
        == errSecSuccess,
      let dictionary = info as? [String: Any],
      let teamID = dictionary[kSecCodeInfoTeamIdentifier as String] as? String,
      !teamID.isEmpty
    else {
      return nil
    }
    return "anchor apple generic and certificate leaf[subject.OU] = \"\(teamID)\""
  }

  // MARK: - EngineXPCProtocol

  func performHandshake(_ helloEnvelope: Data, reply: @escaping (Data) -> Void) {
    queue.sync {
      let outcome: HandshakeOutcome
      do {
        let opened = try SecureEnvelopeTransport.open(helloEnvelope)
        let hello = try EnvelopeCoding.decodeHello(opened)
        let engine = EngineIdentity(
          engineVersion: Self.engineVersion,
          protocolVersion: Self.protocolVersion,
          schemaVersion: Self.schemaVersion,
          currentSequence: nextSequence - 1,
          capabilities: ["events", "mutate"]
        )
        outcome = ServiceHandshake.evaluate(hello: hello, engine: engine)
      } catch {
        outcome = .rejected(Rejection(code: .unknownField))
      }
      reply(Self.seal(outcome))
    }
  }

  func submitCommand(_ commandEnvelope: Data, reply: @escaping (Data, Bool) -> Void) {
    // Read-only rejection when the peer is not verified: never apply a mutation for an unverified
    // caller. The connection-level requirement already blocks a wrong-Team peer; this is a
    // defense-in-depth same-user re-check for the mutating path.
    if enforcePeerIdentity, let current = NSXPCConnection.current(),
      current.effectiveUserIdentifier != getuid()
    {
      reply(Self.sealRejection(.unauthorizedPeer), false)
      return
    }
    queue.sync {
      do {
        let opened = try SecureEnvelopeTransport.open(commandEnvelope)
        let command = try JSONDecoder().decode(CommandEnvelope.self, from: opened)
        let (updated, disposition) = ledger.recording(command) { envelope in
          let sequence = nextSequence
          nextSequence += 1
          eventLog.append(EventEnvelope(sequence: sequence, payload: envelope.payload))
          return CommandOutcome(commandID: envelope.commandID, appliedRevision: Int(sequence))
        }
        ledger = updated
        switch disposition {
        case .applied(let outcome):
          reply((try? EnvelopeCoding.encode(outcome)) ?? Data(), false)
        case .replayed(let outcome):
          reply((try? EnvelopeCoding.encode(outcome)) ?? Data(), true)
        }
      } catch {
        // A malformed command envelope is rejected read-only with a stable code, never applied.
        reply(Self.sealRejection(.unknownField), false)
      }
    }
  }

  func fetchEvents(afterSequence lastSeenSequence: UInt64, reply: @escaping (Data) -> Void) {
    queue.sync {
      let events = EventReplay.events(after: lastSeenSequence, in: eventLog)
      reply((try? EnvelopeCoding.encode(events)) ?? Data())
    }
  }

  // MARK: - Sealing helpers

  private static func seal(_ outcome: HandshakeOutcome) -> Data {
    switch outcome {
    case .welcome(let welcome):
      return (try? EnvelopeCoding.encode(welcome)) ?? Data()
    case .rejected(let rejection):
      return (try? EnvelopeCoding.encode(rejection)) ?? Data()
    }
  }

  private static func sealRejection(_ code: Rejection.Code) -> Data {
    (try? EnvelopeCoding.encode(Rejection(code: code))) ?? Data()
  }
}
