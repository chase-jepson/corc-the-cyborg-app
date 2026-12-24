import AgentStateCore
import Darwin
import Foundation

/// Something that carries one operation to Corc and brings back its answer.
public protocol BridgeCalling: Sendable {
  func call(_ operation: BridgeOperation) async -> Result<BridgeResult, BridgeRefusal>
}

/// The helper's side of the bridge socket (plan §3.9, S5 #3): one connection per attempt, the request
/// line, the response line, then close — each attempt within `timeout` (5 s). With its one resend, a
/// tool call can take up to about twice that (10 s). Corc down, or a
/// socket it does not serve, reads "Corc is not reachable"; a Codex sandbox that blocks the socket
/// reads the same, and that agent can still receive messages — delivery types into its pane (R16).
///
/// Request ids (S2's ledger dedupe keys a send by sender and request id): every tool call mints a
/// fresh random UUID — never one derived from the JSON-RPC id or any counter that restarts with the
/// helper, or a new send could match an old one and be dropped. The id is reused only when the same
/// call is resent: one transport retry, after a request went out and no answer came back.
public struct BridgeClient: BridgeCalling {
  public static let defaultTimeout: TimeInterval = 5
  /// Resends of one call, with its own request id, after a request went out unanswered.
  public static let retriesAfterNoAnswer = 1

  public let socketPath: String
  /// Who calls — the claim the server checks against this process's tree.
  public let agent: AgentRef
  public let timeout: TimeInterval

  public init(socketPath: String, agent: AgentRef, timeout: TimeInterval = BridgeClient.defaultTimeout) {
    self.socketPath = socketPath
    self.agent = agent
    self.timeout = timeout
  }

  /// One tool call: a fresh request id, then `callNow`.
  public func call(_ operation: BridgeOperation) async -> Result<BridgeResult, BridgeRefusal> {
    let (socketPath, agent, timeout) = (self.socketPath, self.agent, self.timeout)
    let requestID = UUID()
    return await withCheckedContinuation { continuation in
      Thread.detachNewThread {
        continuation.resume(
          returning: Self.callNow(operation, socketPath: socketPath, agent: agent, timeout: timeout, requestID: requestID))
      }
    }
  }

  /// The blocking call, on the caller's thread: an attempt, and — when its request went out but no
  /// answer came — one resend with the same `requestID`. Whether a request ever went out is sticky: if
  /// the first attempt was sent (and may have been stored) and the resend can't even connect, the
  /// answer still says the message may have been sent.
  public static func callNow(
    _ operation: BridgeOperation, socketPath: String, agent: AgentRef, timeout: TimeInterval, requestID: UUID
  ) -> Result<BridgeResult, BridgeRefusal> {
    let request = BridgeRequest(claimed: agent, operation: operation, requestID: requestID)
    var attempt = send(request, socketPath: socketPath, timeout: timeout)
    var isAnySent = attempt.isSent
    var resends = 0
    while attempt.isUnanswered, resends < retriesAfterNoAnswer {
      resends += 1
      attempt = send(request, socketPath: socketPath, timeout: timeout)
      isAnySent = isAnySent || attempt.isSent
    }
    return isAnySent ? sendAware(attempt.result, operation, requestID: requestID) : attempt.result
  }

  /// One attempt's outcome.
  struct Attempt {
    let result: Result<BridgeResult, BridgeRefusal>
    /// The request line was written in full.
    let isSent: Bool

    /// The request went out and no answer came: a timeout (the helper's or the app's own `timed_out`
    /// deadline), or a connection broken before a full reply line. A refusal is an answer, and so is a
    /// reply that can't be read (another version, too deep, too large): resending would only repeat it.
    var isUnanswered: Bool {
      guard isSent, case .failure(let refusal) = result else { return false }
      return [.timedOut, .notReachable].contains(refusal.code)
    }
  }

  /// Connect, write the request, read the response line — all before `timeout`.
  static func send(_ request: BridgeRequest, socketPath: String, timeout: TimeInterval) -> Attempt {
    let deadline = Date().addingTimeInterval(timeout)
    var isSent = false
    do throws(SocketIO.Failure) {
      let descriptor = try SocketIO.connect(to: socketPath, deadline: deadline)
      defer { close(descriptor) }
      try SocketIO.write(BridgeWire.encodeRequest(request), to: descriptor, deadline: deadline)
      isSent = true
      let line = try SocketIO.readLine(from: descriptor, cap: BridgeWire.maximumResponseBytes, deadline: deadline)
      do {
        return Attempt(result: try BridgeWire.decodeResponse(line), isSent: true)
      } catch {
        return Attempt(result: .failure(.badReply), isSent: true)
      }
    } catch {
      switch error {
      case .notReachable: return Attempt(result: .failure(.notReachable), isSent: isSent)
      case .timedOut: return Attempt(result: .failure(.timedOut), isSent: isSent)
      case .tooLarge: return Attempt(result: .failure(.badReply), isSent: isSent)
      // The app closed the call without an answer, or the socket broke: it is not serving us.
      case .closed, .failed: return Attempt(result: .failure(.notReachable), isSent: isSent)
      }
    }
  }

  /// A send that went out but got no answer — after its resend too — may have been stored: say so, with
  /// the call's request id, so the agent checks with `message_status` before it sends the message twice.
  private static func sendAware(
    _ result: Result<BridgeResult, BridgeRefusal>, _ operation: BridgeOperation, requestID: UUID
  ) -> Result<BridgeResult, BridgeRefusal> {
    guard case .sendMessage = operation, case .failure(let refusal) = result,
      [.timedOut, .notReachable, .badReply].contains(refusal.code)
    else { return result }
    return .failure(.sendMayHaveSucceeded(refusal.code == .timedOut ? .timedOut : .notReachable, requestID: requestID))
  }
}
