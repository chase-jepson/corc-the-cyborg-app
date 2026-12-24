import AgentStateCore
import Darwin
import Foundation
import XCTest

@testable import AgentBridgeCore

/// The bridge socket, for real, in /private/tmp (plan §3.7, §3.9, A14, Review Focus 5, S5 #3). The
/// client runs in this test process, which is also the stand-in pane root of agent A.
final class BridgeSocketTests: XCTestCase {
  /// Short request and client timeouts, so the timeout paths run quickly.
  static let shortTimeout: TimeInterval = 0.4

  private var scratch: Scratch!
  private var layout: AgentDataLayout!
  private var servers: [BridgeServer] = []
  private var probes: [Child] = []
  private let handler = CannedHandler()

  override func setUpWithError() throws {
    scratch = try Scratch()
    layout = try makeDataRoot(in: scratch)
  }

  override func tearDown() {
    servers.forEach { $0.stop() }
    probes.forEach { $0.closeStdin() }
    probes.forEach { _ = $0.wait(limit: 5) }
    XCTAssertEqual(ChildProcesses.killAll(), 0, "a probe was left running")
    scratch?.remove()
    super.tearDown()
  }

  /// This test process as agent A's pane root.
  private var thisProcessAsA: FakeDirectory {
    FakeDirectory([TestAgents.a: LiveProcessTable().record(of: getpid())!.identity])
  }

  private func serve(
    directory: FakeDirectory? = nil, processes: (any ProcessTable)? = nil, limiter: RequestRateLimiter = RequestRateLimiter(),
    requestTimeout: TimeInterval = BridgeServer.defaultRequestTimeout
  ) throws -> BridgeServer {
    let verifier = PeerVerifier(directory: directory ?? thisProcessAsA, processes: processes ?? LiveProcessTable())
    let start = try BridgeServer.start(
      layout: layout, verifier: verifier, handler: handler, limiter: limiter, requestTimeout: requestTimeout)
    guard case .serving(let server) = start else {
      XCTFail("another CommandOS serves")
      throw CancellationError()
    }
    servers.append(server)
    return server
  }

  private func call(
    _ operation: BridgeOperation, as agent: AgentRef = TestAgents.a, timeout: TimeInterval = 5, requestID: UUID = UUID()
  ) -> Result<BridgeResult, BridgeRefusal> {
    BridgeClient.callNow(operation, socketPath: layout.bridgeSocketPath().path, agent: agent, timeout: timeout, requestID: requestID)
  }

  func testACallRoundTripsAndTheHandlerSeesTheVerifiedCaller() throws {
    _ = try serve()
    let requestID = UUID()
    XCTAssertEqual(call(.sendMessage(to: "b", body: "hello"), requestID: requestID), .success(CannedHandler.answer))
    XCTAssertEqual(handler.calls.map(\.requestID), [requestID], "the request id reaches the handler")
    XCTAssertEqual(handler.calls.map(\.operation), [.sendMessage(to: "b", body: "hello")])
    XCTAssertEqual(handler.calls.map(\.caller), [TestAgents.a])
  }

  /// The socket is 0600; `stop()` removes it and gives the bridge lock up.
  func testTheSocketIsPrivateAndStopRemovesIt() throws {
    let server = try serve()
    var info = stat()
    XCTAssertEqual(lstat(server.socketPath, &info), 0)
    XCTAssertEqual(info.st_mode & S_IFMT, S_IFSOCK)
    XCTAssertEqual(info.st_mode & 0o777, 0o600)
    server.stop()
    XCTAssertNotEqual(lstat(server.socketPath, &info), 0, "the socket file stayed")
    XCTAssertEqual(call(.listSessions), .failure(.notReachable))
    _ = try serve()
    XCTAssertEqual(call(.listSessions), .success(CannedHandler.answer), "the lock was given up")
  }

  /// ⟲ CommandOS down: no socket, or a socket file nobody serves — "CommandOS is not reachable".
  func testCommandOSDownReadsNotReachable() throws {
    XCTAssertEqual(call(.listSessions), .failure(.notReachable))
    XCTAssertEqual(BridgeRefusal.notReachable.message, "Corc is not reachable.")
    try layout.makeRunFolder()
    let stale = try SocketIO.makeSocket()
    XCTAssertEqual(SocketIO.withAddress(layout.bridgeSocketPath().path) { Darwin.bind(stale, $0, $1) }, 0)
    close(stale)
    XCTAssertEqual(call(.listSessions), .failure(.notReachable))
    // The next server removes the stale file and serves.
    _ = try serve()
    XCTAssertEqual(call(.listSessions), .success(CannedHandler.answer))
  }

  /// ⟲ 5 s request timeout (short here): a slow answer reads "did not answer in time", and a client
  /// that never sends is closed by the server.
  func testTimeoutsOnBothSides() throws {
    handler.delay = 2
    _ = try serve(requestTimeout: Self.shortTimeout)
    let started = Date()
    XCTAssertEqual(call(.listSessions, timeout: Self.shortTimeout), .failure(.timedOut))
    XCTAssertLessThan(Date().timeIntervalSince(started), 1.5)
    // The server closes a hung call at its own deadline, before a patient client gives up.
    let patient = Date()
    XCTAssertEqual(call(.listSessions, timeout: 5), .failure(.timedOut))
    XCTAssertLessThan(Date().timeIntervalSince(patient), 1.5, "the server held a hung call")

    let silent = try SocketIO.connect(to: layout.bridgeSocketPath().path, deadline: Date().addingTimeInterval(1))
    defer { close(silent) }
    let closedAt = Date()
    XCTAssertThrowsError(try SocketIO.readLine(from: silent, cap: 1024, deadline: Date().addingTimeInterval(3))) {
      XCTAssertEqual($0 as? SocketIO.Failure, .closed, "the server kept a silent client open")
    }
    XCTAssertLessThan(Date().timeIntervalSince(closedAt), 2)
  }

  /// ⟲ A12, A14: a caller this CommandOS can't prove is refused before the handler sees anything.
  func testAnUnprovedCallerIsRefused() throws {
    _ = try serve(directory: FakeDirectory([:]))
    XCTAssertEqual(call(.listSessions), .failure(.unknownCaller))
    XCTAssertEqual(handler.calls.count, 0)
  }

  func testCallsPastTheBurstAreRateLimited() throws {
    _ = try serve(limiter: RequestRateLimiter(burst: 2, refillInterval: 3600))
    XCTAssertEqual((0..<3).map { _ in call(.listSessions) }, [.success(CannedHandler.answer), .success(CannedHandler.answer), .failure(.rateLimited)])
  }

  func testAnOversizedOrOtherVersionRequestIsRefused() throws {
    _ = try serve()
    let huge = Data(repeating: 0x20, count: BridgeWire.maximumRequestBytes + 10) + Data("\n".utf8)
    let other = Data(#"{"v":9,"agent":"x","gen":1,"op":"list_sessions"}"#.utf8) + Data("\n".utf8)
    for request in [huge, other] {
      let descriptor = try SocketIO.connect(to: layout.bridgeSocketPath().path, deadline: Date().addingTimeInterval(1))
      defer { close(descriptor) }
      try? SocketIO.write(request, to: descriptor, deadline: Date().addingTimeInterval(2))
      let line = try SocketIO.readLine(from: descriptor, cap: 4096, deadline: Date().addingTimeInterval(3))
      guard case .failure(let refusal) = try BridgeWire.decodeResponse(line) else { return XCTFail("served") }
      XCTAssertEqual(refusal.code, .badRequest)
    }
    XCTAssertEqual(handler.calls.count, 0)
  }

  /// ⟲ Review Focus 5, A14: while this process serves, a second CommandOS (spawned) gets "messages are
  /// off", never touches the socket, and this one still answers on the same socket file.
  func testASecondCommandOSLeavesTheSocketAlone() throws {
    let server = try serve()
    var before = stat()
    XCTAssertEqual(lstat(server.socketPath, &before), 0)
    let probe = try startProbe(["serve", layout.dataFolder.path])
    XCTAssertEqual(try probe.nextLine(), "bridge=off")
    var after = stat()
    XCTAssertEqual(lstat(server.socketPath, &after), 0, "the second process removed the socket")
    XCTAssertEqual(after.st_ino, before.st_ino)
    XCTAssertEqual(call(.listSessions), .success(CannedHandler.answer))
  }

  /// ⟲ And the other way: while a second CommandOS serves, this one gets `.anotherCommandOSServes` and
  /// its socket stays.
  func testWhileAnotherCommandOSServesThisOneRunsWithoutTheBridge() throws {
    let probe = try startProbe(["serve", layout.dataFolder.path])
    XCTAssertEqual(try probe.nextLine(), "bridge=serving")
    let socketPath = layout.bridgeSocketPath().path
    var before = stat()
    XCTAssertEqual(lstat(socketPath, &before), 0)
    let start = try BridgeServer.start(layout: layout, verifier: PeerVerifier(directory: thisProcessAsA), handler: handler)
    guard case .anotherCommandOSServes = start else { return XCTFail("took the bridge from a live CommandOS") }
    var after = stat()
    XCTAssertEqual(lstat(socketPath, &after), 0)
    XCTAssertEqual(after.st_ino, before.st_ino)
    // The probe owns no panes, so it refuses this process — but it answers.
    XCTAssertEqual(call(.listSessions), .failure(.unknownCaller))
  }

  /// ⟲ F8: a send whose answer never comes may still have been stored; the agent is told to check
  /// before it sends again. Other calls keep the plain timeout sentence.
  func testATimedOutSendSaysItMayHaveBeenSent() throws {
    handler.delay = 2
    _ = try serve(requestTimeout: Self.shortTimeout)
    let requestID = UUID()
    let send = call(.sendMessage(to: "b", body: "x"), timeout: 5, requestID: requestID)
    XCTAssertEqual(send, .failure(BridgeRefusal(
      .timedOut,
      "Corc did not answer in time. The message may have been sent — check message_status \(requestID.uuidString.lowercased()) before sending again.")))
    XCTAssertEqual(call(.listSessions, timeout: 5), .failure(.timedOut))
  }

  /// ⟲ The "may have been sent" warning is sticky across the resend: the first attempt went out (the
  /// stand-in app read it, then died — socket closed and removed), the resend can't even connect, and
  /// the agent still hears the message may have been sent, with the request id.
  func testTheWarningSurvivesAResendThatCannotConnect() throws {
    try layout.makeRunFolder()
    let stub = try StubApp(path: layout.bridgeSocketPath().path, reply: nil, servesOnce: true)
    defer { stub.stop() }
    let requestID = UUID()
    XCTAssertEqual(
      call(.sendMessage(to: "b", body: "x"), timeout: 2, requestID: requestID),
      .failure(BridgeRefusal(
        .notReachable,
        "Corc stopped answering. The message may have been sent — check message_status \(requestID.uuidString.lowercased()) before sending again.")))
    XCTAssertEqual(stub.requestsRead, 1)
  }

  /// ⟲ Only a call with no answer is resent. A refusal is an answer, and so is a reply that can't be
  /// read (another version, too deep, too large): each reaches the app once.
  func testAnAnsweredCallIsNeverResent() throws {
    handler.answer = .failure(BridgeRefusal(.refused, "No agent named b in this project."))
    let server = try serve()
    XCTAssertEqual(call(.sendMessage(to: "b", body: "x")), .failure(BridgeRefusal(.refused, "No agent named b in this project.")))
    XCTAssertEqual(handler.calls.count, 1, "a refused call was sent again")
    server.stop()

    let stub = try StubApp(path: layout.bridgeSocketPath().path, reply: Data("{\"v\":9}\n".utf8), servesOnce: false)
    defer { stub.stop() }
    XCTAssertEqual(call(.listSessions, timeout: 2), .failure(.badReply))
    XCTAssertEqual(stub.requestsRead, 1, "an unreadable reply was answered with a resend")
  }

  /// ⟲ M2, end to end through the MCP server: a send that got no answer names its request id, and
  /// `message_status` with that id asks CommandOS about exactly that send of this caller.
  func testTheTimeoutSentenceNamesAnIDThatMessageStatusTakes() async throws {
    handler.delay = 2
    _ = try serve(requestTimeout: Self.shortTimeout)
    let mcp = MCPServer(bridge: BridgeClient(socketPath: layout.bridgeSocketPath().path, agent: TestAgents.a, timeout: 2))
    let sent = try toolText(await mcp.handle(line: Data(
      #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"send_message","arguments":{"to":"b","body":"hi"}}}"#.utf8)))
    let named = try XCTUnwrap(sent.range(of: #"message_status ([0-9a-f-]{36}) "#, options: .regularExpression), sent)
    let requestID = try XCTUnwrap(UUID(uuidString: String(sent[named].dropFirst("message_status ".count).dropLast())))
    XCTAssertEqual(Set(handler.calls.map(\.requestID)), [requestID], "the sentence names another id than the send carried")

    handler.delay = 0
    _ = try toolText(await mcp.handle(line: Data(
      #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"message_status","arguments":{"id":"\#(requestID.uuidString.lowercased())"}}}"#.utf8)))
    let status = try XCTUnwrap(handler.calls.last)
    XCTAssertEqual(status.operation, .sendStatus(requestID: requestID))
    XCTAssertEqual(status.caller, TestAgents.a)
  }

  /// The text of a tool result.
  private func toolText(_ reply: Data?) throws -> String {
    let object = try JSONSerialization.jsonObject(with: try XCTUnwrap(reply)) as? [String: Any]
    let result = try XCTUnwrap(object?["result"] as? [String: Any])
    return try XCTUnwrap((result["content"] as? [[String: Any]])?.first?["text"] as? String)
  }

  /// ⟲ S2's dedupe rule, end to end through the MCP server: each send_message tool call mints a fresh
  /// random UUID — two calls carrying the same JSON-RPC id still get different request ids — and the
  /// resend of one call whose first attempt went unanswered carries that call's own id again.
  func testEachToolCallMintsItsRequestIDAndItsResendReusesIt() async throws {
    handler.nextDelays = [1]
    _ = try serve(requestTimeout: Self.shortTimeout)
    let mcp = MCPServer(bridge: BridgeClient(socketPath: layout.bridgeSocketPath().path, agent: TestAgents.a, timeout: 2))
    let send = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"send_message","arguments":{"to":"b","body":"hi"}}}"#
    for _ in 0..<2 {
      let answer = await mcp.handle(line: Data(send.utf8))
      let reply = try XCTUnwrap(answer)
      let result = try XCTUnwrap((try JSONSerialization.jsonObject(with: reply) as? [String: Any])?["result"] as? [String: Any])
      XCTAssertEqual(result["isError"] as? Bool, false, "\(result)")
    }
    let ids = handler.calls.map(\.requestID)
    XCTAssertEqual(ids.count, 3, "the first call's first attempt went unanswered, so it was sent twice")
    guard ids.count == 3 else { return }
    XCTAssertEqual(ids[0], ids[1], "a resend minted a new id")
    XCTAssertNotEqual(ids[1], ids[2], "two tool calls shared a request id")
    XCTAssertTrue(ids.allSatisfy { $0.uuidString.dropFirst(14).first == "4" }, "not random (version 4) UUIDs")
  }

  /// ⟲ F9: an answer over the 2 MB response cap becomes a plain refusal the helper can read, never a
  /// reply it must reject.
  func testAnAnswerOverTheCapIsRefusedPlainly() throws {
    let body = String(repeating: "m", count: BridgeWire.maximumBodyBytes)
    let many = (0..<200).map { InboxMessage(id: "\($0)", from: "b", sentAt: Date(timeIntervalSince1970: 0), state: .delivered, body: body) }
    handler.answer = .success(.messages(many))
    _ = try serve()
    XCTAssertEqual(call(.readMessages), .failure(.tooMuchToReturn))
  }

  /// ⟲ F6: the server checks a peer's start time against the moment it accepted the connection: a
  /// "peer" newer than its own connection is a reused pid and is refused.
  func testAPeerNewerThanItsConnectionIsRefused() throws {
    let me = getpid()
    let future = BridgeServer.nowMicroseconds() + 3_600_000_000
    let newer = FakeProcessTable([(me, getppid(), future)])
    let server = try serve(
      directory: FakeDirectory([TestAgents.a: AgentProcessIdentity(pid: me, startMicroseconds: future)]), processes: newer)
    XCTAssertEqual(call(.listSessions), .failure(.unknownCaller))
    server.stop()

    let past: UInt64 = 1_000
    _ = try serve(
      directory: FakeDirectory([TestAgents.a: AgentProcessIdentity(pid: me, startMicroseconds: past)]),
      processes: FakeProcessTable([(me, getppid(), past)]))
    XCTAssertEqual(call(.listSessions), .success(CannedHandler.answer), "the same peer, started earlier, is served")
  }

  /// ⟲ F6: at most 32 calls at once; the next is told CommandOS is busy, and a freed slot serves again.
  func testCallsPastTheConnectionCapAreToldBusy() throws {
    _ = try serve()
    let path = layout.bridgeSocketPath().path
    var held = try (0..<BridgeServer.maximumConnections).map { _ in try SocketIO.connect(to: path, deadline: Date().addingTimeInterval(1)) }
    defer { held.forEach { close($0) } }
    XCTAssertEqual(call(.listSessions, timeout: 3), .failure(BridgeRefusal(.rateLimited, "Corc is busy. Try again in a moment.")))
    held.forEach { close($0) }
    held = []
    let deadline = Date().addingTimeInterval(3)
    var result = call(.listSessions)
    while result != .success(CannedHandler.answer), Date() < deadline {
      usleep(20_000)
      result = call(.listSessions)
    }
    XCTAssertEqual(result, .success(CannedHandler.answer), "a freed slot never served again")
  }

  /// ⟲ F7: out of file descriptors, `accept` fails with EMFILE. Measured on macOS: the kernel drops
  /// that pending connection (its client reads end of file at once) and the listener's source does not
  /// fire again for it. So the server neither spins nor leaves a call hanging, and once descriptors are
  /// back the next call is served.
  func testAServerOutOfDescriptorsNeitherSpinsNorHangsACall() throws {
    let probe = try startProbe(["serve-starved", layout.dataFolder.path])
    XCTAssertEqual(try probe.nextLine(), "bridge=starved")
    let started = Date()
    XCTAssertEqual(call(.listSessions), .failure(.notReachable))
    XCTAssertLessThan(Date().timeIntervalSince(started), 1, "the call hung on a starved server")
    let before = cpuSeconds(of: probe.pid)
    usleep(700_000)
    let used = cpuSeconds(of: probe.pid) - before
    XCTAssertLessThan(used, 0.2, "the server spun: \(used) s of CPU in 0.7 s")

    probe.send("free\n")
    XCTAssertEqual(try probe.nextLine(), "bridge=freed")
    // The probe owns no panes, so its answer is a refusal — but an answer.
    XCTAssertEqual(call(.listSessions), .failure(.unknownCaller), "the server stopped serving after EMFILE")
  }

  private func startProbe(_ arguments: [String]) throws -> ProbeLines {
    let child = Child(probeURL, arguments, collectsOutput: false)
    let lines = ProbeLines(child)
    try child.start()
    probes.append(child)
    return lines
  }
}

/// Answers every call with `answer` after `delay`, and records it.
final class CannedHandler: BridgeRequestHandling, @unchecked Sendable {
  static let answer = BridgeResult.sessions(caller: "claude·personal·opus 1", others: [])

  private let lock = NSLock()
  private var recorded: [BridgeCall] = []
  private var pause: TimeInterval = 0
  private var reply: Result<BridgeResult, BridgeRefusal> = .success(CannedHandler.answer)
  private var oneOffDelays: [TimeInterval] = []

  /// Delays for the next calls, one each, before `delay` applies again.
  var nextDelays: [TimeInterval] {
    get { lock.withLock { oneOffDelays } }
    set { lock.withLock { oneOffDelays = newValue } }
  }

  var answer: Result<BridgeResult, BridgeRefusal> {
    get { lock.withLock { reply } }
    set { lock.withLock { reply = newValue } }
  }

  var calls: [BridgeCall] { lock.withLock { recorded } }

  var delay: TimeInterval {
    get { lock.withLock { pause } }
    set { lock.withLock { pause = newValue } }
  }

  func handle(_ call: BridgeCall) async -> Result<BridgeResult, BridgeRefusal> {
    let pause = lock.withLock {
      recorded.append(call)
      return oneOffDelays.isEmpty ? self.pause : oneOffDelays.removeFirst()
    }
    if pause > 0 { try? await Task.sleep(for: .seconds(pause)) }
    return answer
  }
}

/// The lines a probe prints, each read as it comes.
final class ProbeLines {
  private let child: Child

  init(_ child: Child) {
    self.child = child
  }

  var pid: Int32 { child.pid }

  func send(_ text: String) {
    child.write(Data(text.utf8))
  }

  func nextLine(timeout: TimeInterval = 10) throws -> String {
    let reader = try XCTUnwrap(child.process.standardOutput as? Pipe).fileHandleForReading
    let deadline = Date().addingTimeInterval(timeout)
    var line = Data()
    while Date() < deadline {
      var entry = pollfd(fd: reader.fileDescriptor, events: Int16(POLLIN), revents: 0)
      guard poll(&entry, 1, 100) > 0 else { continue }
      var byte: UInt8 = 0
      guard read(reader.fileDescriptor, &byte, 1) == 1 else { break }
      if byte == 0x0A { return text(line) }
      line.append(byte)
    }
    throw CancellationError()
  }
}

/// CPU time `pid` has used, user plus system, in seconds.
func cpuSeconds(of pid: Int32) -> Double {
  var info = proc_taskinfo()
  let size = Int32(MemoryLayout<proc_taskinfo>.size)
  guard proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, size) == size else { return 0 }
  var timebase = mach_timebase_info_data_t()
  mach_timebase_info(&timebase)
  let ticks = Double(info.pti_total_user + info.pti_total_system)
  return ticks * Double(timebase.numer) / Double(timebase.denom) / 1_000_000_000
}

/// A stand-in for the app on the bridge socket: it reads each request line and answers with `reply`
/// (or with nothing). With `servesOnce` it then dies like a crashed app: socket file removed, listener
/// closed, and only then the connection.
final class StubApp: @unchecked Sendable {
  private let path: String
  private let listener: Int32
  private let lock = NSLock()
  private var count = 0
  private var isStopped = false
  private let done = DispatchSemaphore(value: 0)

  var requestsRead: Int { lock.withLock { count } }

  init(path: String, reply: Data?, servesOnce: Bool) throws {
    self.path = path
    listener = socket(AF_UNIX, SOCK_STREAM, 0)
    let bound = SocketIO.withAddress(path) { Darwin.bind(listener, $0, $1) }
    guard bound == 0, listen(listener, 8) == 0 else { throw CancellationError() }
    Thread.detachNewThread { [self] in
      serve(reply: reply, servesOnce: servesOnce)
      done.signal()
    }
  }

  private func serve(reply: Data?, servesOnce: Bool) {
    while !lock.withLock({ isStopped }) {
      var entry = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
      guard poll(&entry, 1, 50) > 0 else { continue }
      let client = accept(listener, nil, nil)
      guard client >= 0 else { return }
      _ = try? SocketIO.readLine(from: client, cap: BridgeWire.maximumRequestBytes, deadline: Date().addingTimeInterval(3))
      lock.withLock { count += 1 }
      if let reply { _ = reply.withUnsafeBytes { write(client, $0.baseAddress, $0.count) } }
      if servesOnce {
        unlink(path)
        close(listener)
        close(client)
        return
      }
      close(client)
    }
    close(listener)
    unlink(path)
  }

  func stop() {
    let isRunning = lock.withLock {
      defer { isStopped = true }
      return !isStopped
    }
    if isRunning { _ = done.wait(timeout: .now() + 2) }
  }
}
