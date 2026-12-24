import AgentStateCore
import Darwin
import Foundation

/// The app's answer to one verified call. F2 implements it over the message ledger (S2): the address
/// book, the loop guard, sends from a non-active generation refused (I3), a repeated `requestID`
/// answered from the ledger instead of stored twice.
///
/// The helper resends a call whose answer never came (`BridgeClient.retriesAfterNoAnswer`), with the
/// same request id — and the resend can arrive while the first attempt is still in `handle`. So
/// anything `handle` does before the ledger's own request-id dedupe must be safe to run twice, at
/// the same time (see README.md).
public protocol BridgeRequestHandling: Sendable {
  func handle(_ call: BridgeCall) async -> Result<BridgeResult, BridgeRefusal>
}

/// The app's side of the bridge socket (plan §3.7, §3.9, A12, A14, S5 #3–4). Only the Corc that
/// holds `run/agent.lock` serves; it removes a socket file only when nobody serves it, binds its own
/// (0600, in a 0700 folder) and removes it again on `stop()`. A second Corc gets
/// `.anotherCommandOSServes`, never touches the socket, and runs with messages off.
///
/// Each connection carries one request line and gets one response line within `requestTimeout`. A
/// request is served only after its claimed agent generation is proved against the socket peer's
/// process tree (`PeerVerifier`) and the same user id, then rate-limited per generation.
public final class BridgeServer: @unchecked Sendable {
  public static let defaultRequestTimeout: TimeInterval = 5
  /// Calls served at once; more get "busy".
  public static let maximumConnections = 32
  static let listenBacklog: Int32 = 128

  public enum Start: @unchecked Sendable {
    case serving(BridgeServer)
    /// Another Corc holds the bridge lock: messages are off in this one.
    case anotherCommandOSServes
  }

  public var socketPath: String { claim.socketPath.path }

  private let claim: BridgeSocketClaim
  private let listener: Int32
  private let socketFileID: ino_t
  private let verifier: PeerVerifier
  private let handler: any BridgeRequestHandling
  private let limiter: RequestRateLimiter
  private let requestTimeout: TimeInterval
  private let ioQueue = DispatchQueue(label: "commandos.bridge.io", attributes: .concurrent)
  private let acceptQueue = DispatchQueue(label: "commandos.bridge.accept")
  private let lock = NSLock()
  private var source: DispatchSourceRead?
  private var openConnections = 0
  private var isStopped = false
  private let stopped = DispatchSemaphore(value: 0)

  /// Claims the bridge for this process and starts serving, or reports that another Corc does.
  public static func start(
    layout: AgentDataLayout, verifier: PeerVerifier, handler: any BridgeRequestHandling,
    limiter: RequestRateLimiter = RequestRateLimiter(), requestTimeout: TimeInterval = defaultRequestTimeout
  ) throws -> Start {
    guard let claim = try layout.claimBridgeSocket() else { return .anotherCommandOSServes }
    do {
      try claim.removeStaleSocket()
      let (listener, fileID) = try listen(at: claim.socketPath.path)
      let server = BridgeServer(
        claim: claim, listener: listener, socketFileID: fileID, verifier: verifier, handler: handler, limiter: limiter,
        requestTimeout: requestTimeout)
      server.startAccepting()
      return .serving(server)
    } catch {
      claim.release()
      throw error
    }
  }

  private init(
    claim: BridgeSocketClaim, listener: Int32, socketFileID: ino_t, verifier: PeerVerifier,
    handler: any BridgeRequestHandling, limiter: RequestRateLimiter, requestTimeout: TimeInterval
  ) {
    self.claim = claim
    self.listener = listener
    self.socketFileID = socketFileID
    self.verifier = verifier
    self.handler = handler
    self.limiter = limiter
    self.requestTimeout = requestTimeout
  }

  deinit { stop() }

  /// Binds `path` (0600) and listens. Returns the listener and the socket file's inode.
  private static func listen(at path: String) throws -> (Int32, ino_t) {
    let descriptor: Int32
    do {
      descriptor = try SocketIO.makeSocket()
    } catch {
      throw AgentDataError.writeFailed(path, EIO)
    }
    let bound = SocketIO.withAddress(path) { bind(descriptor, $0, $1) }
    var info = stat()
    guard bound == 0, chmod(path, 0o600) == 0, Darwin.listen(descriptor, listenBacklog) == 0, lstat(path, &info) == 0 else {
      let code = bound == nil ? ENAMETOOLONG : errno
      close(descriptor)
      if bound == 0 { unlink(path) }
      throw AgentDataError.writeFailed(path, code)
    }
    return (descriptor, info.st_ino)
  }

  // MARK: Accepting

  private func startAccepting() {
    let source = DispatchSource.makeReadSource(fileDescriptor: listener, queue: acceptQueue)
    source.setEventHandler { [weak self] in self?.acceptPending() }
    source.setCancelHandler { [listener, claim, socketFileID, stopped] in
      close(listener)
      Self.removeSocketFile(claim.socketPath.path, ifInode: socketFileID)
      claim.release()
      stopped.signal()
    }
    lock.withLock { self.source = source }
    source.resume()
  }

  private func acceptPending() {
    while true {
      let client = accept(listener, nil, nil)
      // Nothing pending (EAGAIN), or no descriptor left (EMFILE): stop until the next event. Measured
      // on macOS (review-s5 F7): a failed accept drops that connection — its client reads end of file
      // at once — and the read source does not fire again for it, so this neither spins nor strands.
      guard client >= 0 else { return }
      let connectedAt = Self.nowMicroseconds()
      var on: Int32 = 1
      _ = fcntl(client, F_SETFD, FD_CLOEXEC)
      _ = fcntl(client, F_SETFL, fcntl(client, F_GETFL) | O_NONBLOCK)
      _ = setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
      let isAdmitted = lock.withLock {
        guard !isStopped, openConnections < Self.maximumConnections else { return false }
        openConnections += 1
        return true
      }
      guard isAdmitted else {
        ioQueue.async { self.answer(client, .failure(BridgeRefusal(.rateLimited, "Corc is busy. Try again in a moment.")), counted: false) }
        continue
      }
      let peer = Self.peer(of: client)
      ioQueue.async { self.serve(client, peer: peer, connectedAt: connectedAt) }
    }
  }

  // MARK: Serving one call

  private func serve(_ client: Int32, peer: Peer, connectedAt: UInt64) {
    let deadline = Date().addingTimeInterval(requestTimeout)
    let line: Data
    do throws(SocketIO.Failure) {
      line = try SocketIO.readLine(from: client, cap: BridgeWire.maximumRequestBytes, deadline: deadline)
    } catch {
      if error == .tooLarge {
        answer(client, .failure(BridgeRefusal(.badRequest, "The request is too large.")), counted: true, deadline: deadline)
      } else {
        finish(client, counted: true)
      }
      return
    }
    // The first of the answer and the deadline closes the call, so a handler that hangs never holds
    // a connection slot past the timeout.
    let gate = FirstAnswer()
    Task.detached { [self] in
      let response = await respond(to: line, peer: peer, connectedAt: connectedAt)
      guard gate.take() else { return }
      ioQueue.async { self.answer(client, response, counted: true, deadline: deadline) }
    }
    ioQueue.asyncAfter(deadline: .now() + max(0, deadline.timeIntervalSinceNow)) { [self] in
      guard gate.take() else { return }
      answer(client, .failure(.timedOut), counted: true)
    }
  }

  /// The answer to one request line from `peer`.
  func respond(to line: Data, peer: Peer, connectedAt: UInt64) async -> Result<BridgeResult, BridgeRefusal> {
    let request: BridgeRequest
    do {
      request = try BridgeWire.decodeRequest(line)
    } catch {
      return .failure(Self.refusal(for: error))
    }
    guard peer.isSameUser, let pid = peer.pid,
      await verifier.verify(peer: pid, connectedAt: connectedAt, claimed: request.claimed) == .verified
    else { return .failure(.unknownCaller) }
    guard limiter.admit(request.claimed) else { return .failure(.rateLimited) }
    return await handler.handle(BridgeCall(operation: request.operation, caller: request.claimed, requestID: request.requestID))
  }

  /// Writes the answer — or, when it would pass the response cap, a plain refusal the helper can read
  /// — then closes the call.
  private func answer(
    _ client: Int32, _ response: Result<BridgeResult, BridgeRefusal>, counted: Bool,
    deadline: Date = Date().addingTimeInterval(1)
  ) {
    var line = BridgeWire.encodeResponse(response)
    if line.count - 1 > BridgeWire.maximumResponseBytes { line = BridgeWire.encodeResponse(.failure(.tooMuchToReturn)) }
    try? SocketIO.write(line, to: client, deadline: deadline)
    finish(client, counted: counted)
  }

  private func finish(_ client: Int32, counted: Bool) {
    close(client)
    if counted { lock.withLock { openConnections -= 1 } }
  }

  static func refusal(for error: BridgeWire.DecodeError) -> BridgeRefusal {
    switch error {
    case .otherVersion:
      BridgeRefusal(.badRequest, "This session's Corc helper is a different version. Start a new session.")
    case .tooLarge: BridgeRefusal(.badRequest, "The request is too large.")
    case .notJSON, .tooDeep, .unknownOperation: BridgeRefusal(.badRequest, "Corc could not read the request.")
    case .badField(let name): BridgeRefusal(.badRequest, "The request's \(name) is missing or too long.")
    }
  }

  // MARK: Stopping

  /// Stops accepting, closes the listener, removes the socket file and gives the bridge lock up, in
  /// that order. Calls already accepted still get their answers.
  public func stop() {
    let source: DispatchSourceRead? = lock.withLock {
      guard !isStopped else { return nil }
      isStopped = true
      return self.source
    }
    guard let source else { return }
    source.cancel()
    _ = stopped.wait(timeout: .now() + 2)
  }

  /// Removes the socket file only if it is still the one this server bound.
  private static func removeSocketFile(_ path: String, ifInode inode: ino_t) {
    var info = stat()
    guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFSOCK, info.st_ino == inode else { return }
    unlink(path)
  }

  // MARK: Peer

  struct Peer: Sendable {
    let pid: Int32?
    let isSameUser: Bool
  }

  /// The connecting process (`LOCAL_PEERPID`) and whether it runs as this user (`getpeereid`).
  static func peer(of client: Int32) -> Peer {
    var pid: pid_t = 0
    var size = socklen_t(MemoryLayout<pid_t>.size)
    let hasPID = getsockopt(client, SOL_LOCAL, LOCAL_PEERPID, &pid, &size) == 0 && pid > 0
    var uid: uid_t = 0
    var gid: gid_t = 0
    let isSameUser = getpeereid(client, &uid, &gid) == 0 && uid == getuid()
    return Peer(pid: hasPID ? pid : nil, isSameUser: isSameUser)
  }

  static func nowMicroseconds() -> UInt64 {
    var time = timeval()
    gettimeofday(&time, nil)
    return UInt64(time.tv_sec) &* 1_000_000 &+ UInt64(time.tv_usec)
  }
}

/// Lets exactly one of several racing paths through.
private final class FirstAnswer: @unchecked Sendable {
  private let lock = NSLock()
  private var isTaken = false

  /// True the first time only.
  func take() -> Bool {
    lock.withLock {
      defer { isTaken = true }
      return !isTaken
    }
  }
}
