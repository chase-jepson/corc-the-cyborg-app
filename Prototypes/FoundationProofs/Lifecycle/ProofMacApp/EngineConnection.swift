import Foundation
import LifecycleProtocol
import ServiceManagement

// The app's view of the engine: register/unregister the LaunchAgent through `SMAppService.agent`,
// open an XPC connection to the Mach service, perform the versioned handshake, submit commands, and
// replay events after a cursor. Reconnect is a fresh connection plus a replay from `lastSeenSequence`.

enum EngineConnectionError: Error {
  case handshakeMalformed
  case notConnected
  case timedOut
}

final class EngineConnection {

  private var connection: NSXPCConnection?

  // MARK: - LaunchAgent registration

  static func agent() -> SMAppService {
    SMAppService.agent(plistName: ProofIdentifiers.launchAgentPlistName)
  }

  static func registrationStatus() -> SMAppService.Status {
    agent().status
  }

  static func register() throws {
    try agent().register()
  }

  static func unregister() throws {
    try agent().unregister()
  }

  // MARK: - XPC

  func connect() {
    let connection = NSXPCConnection(machServiceName: ProofIdentifiers.machServiceName, options: [])
    connection.remoteObjectInterface = EngineXPCInterface.make()
    connection.resume()
    self.connection = connection
  }

  func invalidate() {
    connection?.invalidate()
    connection = nil
  }

  private func proxy(
    errorHandler: @escaping (Error) -> Void
  ) throws -> EngineXPCProtocol {
    guard let connection else { throw EngineConnectionError.notConnected }
    guard
      let proxy = connection.remoteObjectProxyWithErrorHandler(errorHandler) as? EngineXPCProtocol
    else {
      throw EngineConnectionError.notConnected
    }
    return proxy
  }

  /// Perform the handshake. Returns the decoded welcome, or throws with the rejection reason.
  func handshake(_ hello: ServiceHello) throws -> HandshakeReply {
    let helloData = try SecureEnvelopeTransport.seal(EnvelopeCoding.encode(hello))
    let semaphore = DispatchSemaphore(value: 0)
    var reply: HandshakeReply = .failed(EngineConnectionError.notConnected)
    let proxy = try proxy { error in
      reply = .failed(error)
      semaphore.signal()
    }
    proxy.performHandshake(helloData) { data in
      reply = HandshakeReply.decode(data)
      semaphore.signal()
    }
    if semaphore.wait(timeout: .now() + 10) == .timedOut {
      return .failed(EngineConnectionError.timedOut)
    }
    return reply
  }

  /// Submit a mutating command. Returns the outcome plus whether the engine treated it as a replay,
  /// or throws on a rejected/failed call.
  func submit(_ command: CommandEnvelope) throws -> (outcome: CommandOutcome, replay: Bool) {
    let commandData = try SecureEnvelopeTransport.seal(EnvelopeCoding.encode(command))
    let semaphore = DispatchSemaphore(value: 0)
    var result: Result<(CommandOutcome, Bool), Error> = .failure(EngineConnectionError.notConnected)
    let proxy = try proxy { error in
      result = .failure(error)
      semaphore.signal()
    }
    proxy.submitCommand(commandData) { data, replayed in
      if let outcome = try? JSONDecoder().decode(CommandOutcome.self, from: data) {
        result = .success((outcome, replayed))
      } else {
        result = .failure(EngineConnectionError.handshakeMalformed)
      }
      semaphore.signal()
    }
    guard semaphore.wait(timeout: .now() + 10) == .success else {
      throw EngineConnectionError.timedOut
    }
    return try result.get()
  }

  /// Replay events strictly after `lastSeenSequence`.
  func replay(afterSequence lastSeenSequence: UInt64) throws -> [EventEnvelope] {
    let semaphore = DispatchSemaphore(value: 0)
    var events: [EventEnvelope] = []
    let proxy = try proxy { _ in semaphore.signal() }
    proxy.fetchEvents(afterSequence: lastSeenSequence) { data in
      events = (try? JSONDecoder().decode([EventEnvelope].self, from: data)) ?? []
      semaphore.signal()
    }
    guard semaphore.wait(timeout: .now() + 10) == .success else {
      throw EngineConnectionError.timedOut
    }
    return events
  }
}

enum HandshakeReply {
  case welcome(ServiceWelcome)
  case rejected(Rejection)
  case failed(Error)

  static func decode(_ data: Data) -> HandshakeReply {
    if let welcome = try? EnvelopeCoding.decodeWelcome(data) {
      return .welcome(welcome)
    }
    if let rejection = try? JSONDecoder().decode(Rejection.self, from: data) {
      return .rejected(rejection)
    }
    return .failed(EngineConnectionError.handshakeMalformed)
  }
}
