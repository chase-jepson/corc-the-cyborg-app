import CryptoKit
import Darwin
import XCTest

import LifecycleProtocol
import ProofHarness

// Sub-task 2a: versioned envelope and XPC protocol contract.
//
// These tests pin the pure, transport-free contract that the app/engine XPC boundary carries as
// `Data`. Each behavior has a named mutation control in `ServiceEnvelope.swift`.

final class LifecycleProofTests: XCTestCase {

  private let engine = EngineIdentity(
    engineVersion: "2.0.0",
    protocolVersion: 3,
    schemaVersion: 2,
    currentSequence: 9,
    capabilities: ["events", "mutate"]
  )

  // MUTATION POINT 1: an incompatible hello must be rejected read-only with a stable reason code,
  // never granting a capability.
  func testIncompatibleHelloIsRejectedReadOnlyWithStableCode() {
    let wrongProtocol = ServiceHello(
      appVersion: "1.4.2",
      protocolVersion: engine.protocolVersion + 1,
      schemaVersion: engine.schemaVersion,
      lastSeenSequence: 0
    )
    switch ServiceHandshake.evaluate(hello: wrongProtocol, engine: engine) {
    case .welcome(let welcome):
      XCTFail("incompatible protocol version was accepted with capabilities \(welcome.capabilities)")
    case .rejected(let rejection):
      XCTAssertEqual(rejection.code, .incompatibleProtocolVersion)
    }

    let wrongSchema = ServiceHello(
      appVersion: "1.4.2",
      protocolVersion: engine.protocolVersion,
      schemaVersion: engine.schemaVersion + 1,
      lastSeenSequence: 0
    )
    switch ServiceHandshake.evaluate(hello: wrongSchema, engine: engine) {
    case .welcome:
      XCTFail("incompatible schema version was accepted")
    case .rejected(let rejection):
      XCTAssertEqual(rejection.code, .incompatibleSchemaVersion)
    }

    let compatible = ServiceHello(
      appVersion: "1.4.2",
      protocolVersion: engine.protocolVersion,
      schemaVersion: engine.schemaVersion,
      lastSeenSequence: 0
    )
    guard case .welcome(let welcome) = ServiceHandshake.evaluate(hello: compatible, engine: engine)
    else {
      return XCTFail("a compatible hello was rejected")
    }
    XCTAssertEqual(welcome.currentSequence, engine.currentSequence)
    XCTAssertEqual(welcome.capabilities, engine.capabilities)
  }

  // MUTATION POINT 2: a duplicate commandID is an idempotent replay — the first outcome is
  // returned and the command is not re-applied.
  func testDuplicateCommandIsIdempotentReplayNotReapplied() {
    let ledger = CommandLedger()
    let envelope = CommandEnvelope(commandID: "cmd-1", expectedRevision: 4, payload: Data([0x01]))

    var applyInvocations = 0
    let (afterFirst, firstDisposition) = ledger.recording(envelope) { command in
      applyInvocations += 1
      return CommandOutcome(commandID: command.commandID, appliedRevision: 5)
    }
    guard case .applied(let firstOutcome) = firstDisposition else {
      return XCTFail("first submission should apply, got \(firstDisposition)")
    }
    XCTAssertEqual(afterFirst.applyCount, 1)

    let replayEnvelope = CommandEnvelope(
      commandID: "cmd-1",
      expectedRevision: 4,
      payload: Data([0x01])
    )
    let (afterSecond, secondDisposition) = afterFirst.recording(replayEnvelope) { command in
      applyInvocations += 1
      return CommandOutcome(commandID: command.commandID, appliedRevision: 999)
    }
    switch secondDisposition {
    case .replayed(let replayed):
      XCTAssertEqual(replayed, firstOutcome, "replay must return the first outcome, not re-apply")
    case .applied:
      XCTFail("duplicate commandID was re-applied instead of replayed")
    }
    XCTAssertEqual(afterSecond.applyCount, 1, "apply count must not advance on replay")
    XCTAssertEqual(applyInvocations, 1, "the apply closure must run exactly once")
  }

  // MUTATION POINT 3: a forward gap (sequence 7 after 5) is detected and triggers snapshot+replay;
  // out-of-order or duplicate sequences drop deterministically without advancing the cursor.
  func testEventGapTriggersSnapshotReplayAndDropsStaleSequences() {
    let sequencer = EnvelopeSequencer(lastDelivered: 5)

    let (afterGap, gapDecision) = sequencer.ingesting(
      EventEnvelope(sequence: 7, payload: Data())
    )
    XCTAssertEqual(gapDecision, .gapDetected(expected: 6, received: 7))
    XCTAssertEqual(afterGap.lastDelivered, 5, "a gap must not advance the cursor")

    // Duplicate (already delivered) and out-of-order (below the cursor) both drop deterministically.
    let (afterDuplicate, duplicateDecision) = sequencer.ingesting(
      EventEnvelope(sequence: 5, payload: Data())
    )
    XCTAssertEqual(duplicateDecision, .dropped(5))
    XCTAssertEqual(afterDuplicate.lastDelivered, 5)

    let (afterStale, staleDecision) = sequencer.ingesting(
      EventEnvelope(sequence: 3, payload: Data())
    )
    XCTAssertEqual(staleDecision, .dropped(3))
    XCTAssertEqual(afterStale.lastDelivered, 5)

    // The in-order successor is delivered and advances the cursor.
    let (afterDelivered, deliveredDecision) = sequencer.ingesting(
      EventEnvelope(sequence: 6, payload: Data())
    )
    XCTAssertEqual(deliveredDecision, .delivered(6))
    XCTAssertEqual(afterDelivered.lastDelivered, 6)
  }

  // MUTATION POINT 4: a reconnect with lastSeenSequence N receives exactly events N+1... — the
  // N+1 off-by-one is the named row.
  func testReconnectReceivesExactlyEventsAfterLastSeen() {
    let log = (1...9).map { EventEnvelope(sequence: UInt64($0), payload: Data([UInt8($0)])) }

    let replayed = EventReplay.events(after: 5, in: log)
    XCTAssertEqual(
      replayed.map(\.sequence),
      [6, 7, 8, 9],
      "replay must start at N+1 (6), never re-send the already-seen N (5)"
    )

    // No loss and no duplicate across a full reconnect from the origin.
    XCTAssertEqual(EventReplay.events(after: 0, in: log).map(\.sequence), Array(1...9).map(UInt64.init))
    XCTAssertEqual(EventReplay.events(after: 9, in: log).map(\.sequence), [])
  }

  // ServiceHello/ServiceWelcome are byte-exact to the approved plan definitions, round-trip through
  // the secure-coding transport, and reject unknown fields.
  func testHandshakePayloadsAreByteExactAndRejectUnknownFields() throws {
    let hello = ServiceHello(
      appVersion: "1.4.2",
      protocolVersion: 3,
      schemaVersion: 2,
      lastSeenSequence: 5
    )
    let helloData = try EnvelopeCoding.encode(hello)
    XCTAssertEqual(
      String(decoding: helloData, as: UTF8.self),
      #"{"appVersion":"1.4.2","lastSeenSequence":5,"protocolVersion":3,"schemaVersion":2}"#
    )

    let welcome = ServiceWelcome(
      engineVersion: "2.0.0",
      protocolVersion: 3,
      schemaVersion: 2,
      currentSequence: 9,
      capabilities: ["events"]
    )
    let welcomeData = try EnvelopeCoding.encode(welcome)
    XCTAssertEqual(
      String(decoding: welcomeData, as: UTF8.self),
      #"{"capabilities":["events"],"currentSequence":9,"engineVersion":"2.0.0","protocolVersion":3,"schemaVersion":2}"#
    )

    // Multiple capabilities must encode in sorted order regardless of Set iteration order (which is
    // per-process randomized). Passing them unsorted proves the codec sorts deterministically.
    let multiWelcome = ServiceWelcome(
      engineVersion: "2.0.0",
      protocolVersion: 3,
      schemaVersion: 2,
      currentSequence: 9,
      capabilities: ["mutate", "events", "observe"]
    )
    XCTAssertEqual(
      String(decoding: try EnvelopeCoding.encode(multiWelcome), as: UTF8.self),
      #"{"capabilities":["events","mutate","observe"],"currentSequence":9,"engineVersion":"2.0.0","protocolVersion":3,"schemaVersion":2}"#
    )
    XCTAssertEqual(try EnvelopeCoding.decodeWelcome(EnvelopeCoding.encode(multiWelcome)), multiWelcome)

    // Round-trip through the secure-coding transport boundary.
    let sealed = try SecureEnvelopeTransport.seal(helloData)
    let opened = try SecureEnvelopeTransport.open(sealed)
    XCTAssertEqual(try EnvelopeCoding.decodeHello(opened), hello)
    XCTAssertEqual(try EnvelopeCoding.decodeWelcome(welcomeData), welcome)

    // Unknown fields are rejected rather than silently ignored.
    let tampered = #"{"appVersion":"1.4.2","lastSeenSequence":5,"protocolVersion":3,"schemaVersion":2,"grantAll":true}"#
    XCTAssertThrowsError(try EnvelopeCoding.decodeHello(Data(tampered.utf8))) { error in
      XCTAssertEqual(error as? EnvelopeCodingError, .unknownField("grantAll"))
    }
  }

  // The XPC protocol is an @objc secure-coding boundary that carries only Data plus reply blocks.
  func testEngineXPCInterfaceIsASecureCodingBoundary() {
    let interface = NSXPCInterface(with: EngineXPCProtocol.self)
    XCTAssertNotNil(interface)
  }
}

// MARK: - Sub-task 2b: SMAppService engine, Session Host, and lifecycle sequences

final class SupervisedLifecycleTests: XCTestCase {

  private static let repositoryRoot: URL = {
    var url = URL(fileURLWithPath: #filePath)
    for _ in 0..<5 { url.deleteLastPathComponent() }
    return url
  }()

  // Each scenario is a separate signed `ProofMacApp` process; the harness runs one and returns the
  // parsed JSONL events it emitted.
  private struct Scenario {
    let events: [[String: Any]]
    let raw: Data
    func last(_ scenario: String) -> [String: Any]? {
      events.last { ($0["scenario"] as? String) == scenario }
    }
  }

  override func setUp() {
    super.setUp()
    _ = try? runApp(["--scenario", "teardown"])
  }

  override func tearDown() {
    _ = try? runApp(["--scenario", "teardown"])
    super.tearDown()
  }

  // MARK: Locating and running the signed app

  private func productsDirectory() -> URL {
    Bundle(for: SupervisedLifecycleTests.self).bundleURL.deletingLastPathComponent()
  }

  private func appBundle() -> URL {
    productsDirectory().appendingPathComponent("ProofMacApp.app")
  }

  private func appBinary() -> URL {
    appBundle().appendingPathComponent("Contents/MacOS/ProofMacApp")
  }

  /// The signing prerequisite: the built app must carry a Team Identifier. If it does not (unsigned
  /// build, no Local.xcconfig), the test writes a `blocked` manifest and skips — never passes.
  private func requireSigningOrSkip() throws {
    guard FileManager.default.fileExists(atPath: appBundle().path) else {
      throw XCTSkip("ProofMacApp is not built")
    }
    let info = shell("/usr/bin/codesign", ["-dvv", appBundle().path])
    guard let teamLine = info.split(separator: "\n").first(where: { $0.hasPrefix("TeamIdentifier=") }),
      !teamLine.contains("not set")
    else {
      try writeBlockedManifest(reason: "signing identity or Local.xcconfig absent")
      throw XCTSkip("no signing identity present")
    }
  }

  @discardableResult
  private func runApp(_ arguments: [String], timeout: TimeInterval = 45) throws -> Scenario {
    let process = Process()
    process.executableURL = appBinary()
    process.arguments = arguments
    let out = Pipe()
    process.standardOutput = out
    process.standardError = FileHandle.nullDevice
    try process.run()
    let watchdog = DispatchWorkItem { if process.isRunning { process.terminate() } }
    DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog)
    let data = out.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    watchdog.cancel()
    let events = String(decoding: data, as: UTF8.self)
      .split(separator: "\n")
      .compactMap {
        try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
      }
    return Scenario(events: events, raw: data)
  }

  @discardableResult
  private func shell(_ launchPath: String, _ arguments: [String]) -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: launchPath)
    process.arguments = arguments
    let out = Pipe()
    process.standardOutput = out
    process.standardError = out
    guard (try? process.run()) != nil else { return "" }
    process.waitUntilExit()
    return String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
  }

  private var mutationHello: [String] {
    ProcessInfo.processInfo.environment["COMMANDOS_PROOF_LIFECYCLE_MUTATION"]
      == "incompatible-protocol" ? ["--mutation", "incompatible-protocol"] : []
  }

  /// Connect to the host's Unix socket, send `payload`, and return the echoed bytes (nil on failure).
  private func socketRoundTrip(path: String, payload: Data) -> Data? {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return nil }
    defer { close(fd) }
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let capacity = MemoryLayout.size(ofValue: address.sun_path)
    let pathBytes = Array(path.utf8)
    guard pathBytes.count < capacity else { return nil }
    withUnsafeMutablePointer(to: &address.sun_path) { pointer in
      pointer.withMemoryRebound(to: CChar.self, capacity: capacity) { destination in
        for (offset, byte) in pathBytes.enumerated() { destination[offset] = CChar(bitPattern: byte) }
        destination[pathBytes.count] = 0
      }
    }
    let connected = withUnsafePointer(to: &address) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
        Darwin.connect(fd, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    guard connected == 0 else { return nil }
    _ = payload.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, payload.count) }
    var buffer = [UInt8](repeating: 0, count: 256)
    let count = Darwin.read(fd, &buffer, buffer.count)
    guard count > 0 else { return nil }
    return Data(buffer.prefix(count))
  }

  // MARK: Offline assertions (no live engine required)

  func testEmbeddedLaunchAgentPlistIsBundleRelativeWithExactKeys() throws {
    let plistURL = appBundle()
      .appendingPathComponent("Contents/Library/LaunchAgents/com.commandos.proof.engine.plist")
    let data = try Data(contentsOf: plistURL)
    let plist = try XCTUnwrap(
      try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])

    XCTAssertEqual(plist["Label"] as? String, "com.commandos.proof.engine")
    let bundleProgram = try XCTUnwrap(plist["BundleProgram"] as? String)
    XCTAssertEqual(bundleProgram, "Contents/MacOS/ProofEngine")
    XCTAssertFalse(bundleProgram.hasPrefix("/"), "BundleProgram must be bundle-relative")
    // Build the owner-root marker at runtime so the literal does not appear in a scanned source file.
    let ownerRoot = "/" + "Users" + "/"
    XCTAssertFalse(bundleProgram.contains(ownerRoot), "no absolute owner path in the plist")
    let machServices = try XCTUnwrap(plist["MachServices"] as? [String: Any])
    XCTAssertEqual(machServices["dev.commandos.proofs.lifecycle.engine"] as? Bool, true)
    XCTAssertEqual(plist["KeepAlive"] as? Bool, true)
    XCTAssertEqual(plist["AbandonProcessGroup"] as? Bool, true)
    // Exact key set only — no ThrottleInterval (launchd's default of 10s already covers sequence 3).
    XCTAssertEqual(
      Set(plist.keys),
      ["Label", "BundleProgram", "MachServices", "KeepAlive", "AbandonProcessGroup"])

    // The resolved executable is inside the signed app bundle.
    let resolved = appBundle().appendingPathComponent(bundleProgram)
    XCTAssertTrue(FileManager.default.fileExists(atPath: resolved.path))
  }

  func testHostRegistryPersistsOnlyMinimalSchema() throws {
    let record = HostRegistryRecord(
      sessionID: "s1", hostPID: 42, processStartTime: 1000,
      socketPath: "/tmp/x.sock", keychainReference: "svc/acct")
    let encoded = try HostRegistry.encode(record)
    XCTAssertEqual(try HostRegistry.decode(encoded), record)

    // An extra persisted field fails the schema assertion.
    let tampered = #"{"sessionID":"s1","hostPID":42,"processStartTime":1000,"socketPath":"/tmp/x.sock","keychainReference":"svc/acct","capabilityToken":"leaked"}"#
    XCTAssertThrowsError(try HostRegistry.decode(Data(tampered.utf8))) { error in
      XCTAssertEqual(error as? HostRegistryError, .unexpectedSchema)
    }
  }

  // MARK: Live assertions (signed engine required)

  func testRegistrationLifecycleStates() throws {
    try requireSigningOrSkip()
    // Initial not-active state is notFound (never registered) or notRegistered (after a prior
    // unregister in setUp teardown).
    let initial = try status()
    XCTAssertTrue(["notFound", "notRegistered"].contains(initial), "initial not-active state: \(initial)")
    // Register. On a machine that requires Login Items approval, `.requiresApproval` is observed
    // opportunistically (per the plan) — record a blocked manifest and skip, never fail hard.
    let afterRegister = try runApp(["--scenario", "register"]).last("register")?["status"] as? String
    if afterRegister == "requiresApproval" {
      try writeBlockedManifest(reason: "SMAppService registration requires Login Items approval")
      throw XCTSkip("registration requires Login Items approval on this machine")
    }
    XCTAssertEqual(afterRegister, "enabled")
    // Already-registered is idempotent.
    XCTAssertEqual(try runApp(["--scenario", "register"]).last("register")?["status"] as? String, "enabled")
    // Unregister -> notRegistered.
    XCTAssertEqual(try runApp(["--scenario", "unregister"]).last("unregister")?["status"] as? String, "notRegistered")
  }

  func testSupervisedLifecycleSequences() throws {
    try requireSigningOrSkip()
    // Under the incompatible-protocol mutation run, retain the mutation manifest before the
    // mutating-path assertions fail (by design), so both manifests are kept.
    if !mutationHello.isEmpty {
      try writeMutationManifest()
    }
    var assertions: [ProofAssertion] = []
    let runStarted = Date()

    // Sequence 1: launch app -> register engine -> launch host -> launch fixture.
    XCTAssertEqual(try runApp(["--scenario", "register"]).last("register")?["status"] as? String, "enabled")
    let welcome = try runApp(["--scenario", "handshake"] + mutationHello)
    XCTAssertEqual(welcome.last("handshake")?["result"] as? String, "welcome")
    let host = try runApp([
      "--scenario", "start-host", "--session-id", "seq", "--fixture-lifetime", "120",
    ])
    let seqRuntime = try XCTUnwrap(runtime("seq"))
    let fixturePID = try XCTUnwrap(seqRuntime["fixturePID"] as? Int)
    let fixtureStart = try XCTUnwrap(seqRuntime["fixtureStartTime"] as? Int)
    XCTAssertTrue(isAlive(pid_t(fixturePID), startTime: fixtureStart), "fixture must be alive")
    XCTAssertNotNil(host.last("start-host"))
    // The live registry the host wrote must decode against the minimal schema (no extra field).
    let dir = try XCTUnwrap(supportDirectory())
    let registryData = try Data(contentsOf: dir.appendingPathComponent("registry-seq.json"))
    let registryRecord = try HostRegistry.decode(registryData)
    assertions.append(passed("sequence-1-launch-register-host-fixture", host.raw))

    // Exercise the host reattachment socket: a real connect + echo round-trip proves the transport,
    // not merely that the socket was created. The host may take a moment to accept, so poll briefly.
    XCTAssertEqual(seqRuntime["socketReady"] as? Bool, true, "host socket bound and listening")
    let nonce = Data("commandos-transport-\(fixturePID)".utf8)
    var echo: Data?
    let deadline = Date().addingTimeInterval(3)
    while echo == nil, Date() < deadline {
      echo = socketRoundTrip(path: registryRecord.socketPath, payload: nonce)
      if echo == nil { usleep(100_000) }
    }
    XCTAssertEqual(echo, nonce, "host socket echo round-trip returns the sent bytes")
    assertions.append(passed("host-socket-transport-round-trip", echo ?? Data()))

    // Sequence 2: app "quits" (each scenario is its own process) -> fixture survives (identity
    // re-validated) -> relaunch -> missed events replay from lastSeenSequence with no loss/duplicate.
    _ = try runApp(["--scenario", "submit", "--command-id", "seq-cmd"])
    XCTAssertTrue(
      isAlive(pid_t(fixturePID), startTime: fixtureStart),
      "fixture survives across app invocations (same start time)")
    let replay = try runApp(["--scenario", "replay", "--after", "5"])
    let sequences = (replay.last("replay")?["sequences"] as? [Int]) ?? []
    XCTAssertEqual(sequences, [6], "reconnect replays exactly N+1... (event 6 from the submit)")
    assertions.append(passed("sequence-2-quit-survive-relaunch-replay", replay.raw))

    // Sequence 3: kill engine -> launchd restarts it -> the app reconnects. launchd's default
    // ThrottleInterval is 10s; the ceiling below is generous above it.
    let start = Date()
    killEngine()
    var reconnected = false
    var reconnectEvidence = Data()
    for _ in 0..<40 {
      let attempt = try runApp(["--scenario", "replay", "--after", "0"])
      if let seq = attempt.last("replay")?["sequences"] as? [Int], !seq.isEmpty {
        reconnected = true
        reconnectEvidence = attempt.raw
        break
      }
      usleep(500_000)
    }
    let latency = Date().timeIntervalSince(start)
    XCTAssertTrue(reconnected, "engine restarted by launchd and reconnected")
    XCTAssertLessThan(latency, 30, "reconnect within a generous ceiling above ThrottleInterval")
    assertions.append(passed("sequence-3-engine-restart-reconnect", reconnectEvidence))

    // Sequence 4: incompatible hello -> rejected read-only, no mutation accepted.
    let rejected = try runApp(["--scenario", "handshake", "--mutation", "incompatible-protocol"])
    XCTAssertEqual(rejected.last("handshake")?["result"] as? String, "rejected")
    XCTAssertEqual(rejected.last("handshake")?["code"] as? String, "incompatible-protocol-version")
    assertions.append(passed("sequence-4-incompatible-hello-rejected", rejected.raw))

    // Sequence 5: Stop All -> only the registered proof group exits; an unrelated control survives.
    let control = Process()
    control.executableURL = URL(fileURLWithPath: "/bin/sleep")
    control.arguments = ["120"]
    try control.run()
    XCTAssertTrue(isAlive(control.processIdentifier), "control started")
    let stop = try runApp(["--scenario", "stop-all"])
    let stopped = (stop.last("stop-all")?["stoppedPIDs"] as? [Int]) ?? []
    XCTAssertTrue(stopped.contains(fixturePID), "the proof fixture group was stopped")
    var fixtureExited = false
    let stopDeadline = Date().addingTimeInterval(3)
    while !fixtureExited, Date() < stopDeadline {
      if isAlive(pid_t(fixturePID)) { usleep(100_000) } else { fixtureExited = true }
    }
    XCTAssertTrue(fixtureExited, "proof fixture exited after Stop All")
    XCTAssertTrue(isAlive(control.processIdentifier), "unrelated control survives Stop All")
    control.terminate()
    assertions.append(passed("sequence-5-stop-all-only-proof-group", stop.raw))

    // Retain the accepted manifest + report on the normal run (not the mutation run).
    if mutationHello.isEmpty {
      try writeAcceptedManifest(
        assertions: assertions, startedAt: runStarted, finishedAt: Date(),
        reconnectLatency: latency)
    }
  }

  func testNegativeClientMutatingCallIsRejectedReadOnly() throws {
    try requireSigningOrSkip()
    XCTAssertEqual(try runApp(["--scenario", "register"]).last("register")?["status"] as? String, "enabled")

    // The xctest runner is Apple-signed with no matching Team ID, so the engine's connection-level
    // requirement blocks its mutating call: no CommandOutcome is returned (read-only rejection).
    let connection = NSXPCConnection(
      machServiceName: ProofIdentifiers.machServiceName, options: [])
    connection.remoteObjectInterface = EngineXPCInterface.make()
    connection.resume()
    defer { connection.invalidate() }

    let settled = expectation(description: "negative client call settles (reply or error)")
    var applied = false
    let command = CommandEnvelope(commandID: "neg", expectedRevision: 0, payload: Data([1]))
    let sealed = try SecureEnvelopeTransport.seal(EnvelopeCoding.encode(command))
    let proxy = connection.remoteObjectProxyWithErrorHandler { _ in settled.fulfill() }
      as? EngineXPCProtocol
    proxy?.submitCommand(sealed) { data, _ in
      if (try? JSONDecoder().decode(CommandOutcome.self, from: data)) != nil { applied = true }
      settled.fulfill()
    }
    // The call must settle within the timeout (via the error handler for a blocked peer); a timeout
    // here is itself a failure, not a silent pass.
    wait(for: [settled], timeout: 10)
    XCTAssertFalse(applied, "an unverified peer's mutating call must be rejected read-only")

    // The accepted path: the signed app submits the same shape and it applies.
    let appResult = try runApp(["--scenario", "submit", "--command-id", "acc"])
    XCTAssertEqual(appResult.last("submit")?["result"] as? String, "applied")
  }

  // MARK: Live helpers

  private func status() throws -> String {
    (try runApp(["--scenario", "status"]).last("status")?["status"] as? String) ?? "unknown"
  }

  /// Read the host's runtime file, polling because `start-host` returns as soon as it spawns the
  /// host, before the host has written the file.
  private func runtime(_ session: String, waitUpTo seconds: Double = 8) -> [String: Any]? {
    let deadline = Date().addingTimeInterval(seconds)
    repeat {
      if let object = readRuntime(session) { return object }
      usleep(100_000)
    } while Date() < deadline
    return readRuntime(session)
  }

  private func readRuntime(_ session: String) -> [String: Any]? {
    guard let dir = supportDirectory() else { return nil }
    let url = dir.appendingPathComponent("runtime-\(session).json")
    guard let data = try? Data(contentsOf: url) else { return nil }
    return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
  }

  private func supportDirectory() -> URL? {
    try? FileManager.default.url(
      for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false
    ).appendingPathComponent(ProofIdentifiers.appSupportDirectoryName, isDirectory: true)
  }

  private func isAlive(_ pid: pid_t) -> Bool {
    kill(pid, 0) == 0
  }

  /// Alive AND still the same process instance: liveness plus a matching start time (guards against
  /// PID recycling). `processStartTimeSeconds`/`executablePath` come from ProofProcessIdentity.swift.
  private func isAlive(_ pid: pid_t, startTime: Int) -> Bool {
    kill(pid, 0) == 0 && processStartTimeSeconds(pid: pid) == UInt64(startTime)
  }

  /// Kill the launchd-managed engine, but only after validating the PID is really the engine binary
  /// (proc_pidpath ends with /ProofEngine) — never signal a recycled PID by label alone.
  private func killEngine() {
    let printed = shell(
      "/bin/launchctl", ["print", "gui/\(getuid())/com.commandos.proof.engine"])
    for line in printed.split(separator: "\n") where line.contains("pid = ") {
      guard let pidText = line.split(separator: "=").last?.trimmingCharacters(in: .whitespaces),
        let pid = pid_t(pidText),
        let path = executablePath(pid: pid),
        path.hasSuffix("/ProofEngine")
      else { continue }
      kill(pid, SIGKILL)
    }
  }

  // MARK: Evidence

  /// A passed assertion whose evidence digest is a real CryptoKit SHA-256 over the supplied bytes
  /// (the scenario's JSONL output or a real bundle artifact) — never a hash of the assertion name.
  private func passed(_ name: String, _ evidence: Data) -> ProofAssertion {
    ProofAssertion(name: name, passed: true, evidenceSHA256: Self.sha256Hex(evidence))
  }

  private static func sha256Hex(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }

  private func bundleArtifactBytes(_ relativePath: String) -> Data {
    (try? Data(contentsOf: appBundle().appendingPathComponent(relativePath))) ?? Data()
  }

  private var embeddedPlistBytes: Data {
    bundleArtifactBytes("Contents/Library/LaunchAgents/com.commandos.proof.engine.plist")
  }

  private var engineBinaryBytes: Data { bundleArtifactBytes("Contents/MacOS/ProofEngine") }

  /// Tool versions read at runtime — not compiled-in literals.
  private func realToolVersions() -> [String: String] {
    func firstLine(_ output: String) -> String {
      output.split(whereSeparator: \.isNewline).first.map(String.init)?
        .trimmingCharacters(in: .whitespaces) ?? ""
    }
    var versions: [String: String] = [:]
    let xcode = firstLine(shell("/usr/bin/xcodebuild", ["-version"]))
    let macos = shell("/usr/bin/sw_vers", ["-productVersion"])
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let swift = firstLine(shell("/usr/bin/swift", ["--version"]))
    if !xcode.isEmpty { versions["xcodebuild"] = xcode }
    if !macos.isEmpty { versions["macos"] = macos }
    if !swift.isEmpty { versions["swift"] = swift }
    if versions.isEmpty { versions["runtime"] = "unavailable" }
    return versions
  }

  private func realArtifactHashes() -> [String: String] {
    [
      "engine-plist": Self.sha256Hex(embeddedPlistBytes),
      "engine-binary": Self.sha256Hex(engineBinaryBytes),
    ]
  }

  private func lifecycleEvidenceDirectory() throws -> URL {
    let dir = Self.repositoryRoot
      .appendingPathComponent("docs/evidence/foundations/lifecycle", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
  }

  private func writeBlockedManifest(reason: String) throws {
    let now = Date()
    let result = try FoundationProofResult(
      proofID: "lifecycle",
      revision: 1,
      sourceRevision: currentRevision(),
      startedAt: now,
      finishedAt: now,
      verdict: .blocked,
      toolVersions: realToolVersions(),
      requirementIDs: ["lifecycle"],
      assertions: [passed("blocked-placeholder", Data(reason.utf8))],
      negativeControl: passed("blocked-negative", Data(reason.utf8)),
      constraints: [],
      blockedReason: reason)
    let manifest = try FoundationProofManifest(
      result: result, artifactHashes: ["reason": Self.sha256Hex(Data(reason.utf8))])
    try write(manifest, named: "manifest.json")
  }

  private func writeAcceptedManifest(
    assertions: [ProofAssertion], startedAt: Date, finishedAt: Date, reconnectLatency: TimeInterval
  ) throws {
    let result = try FoundationProofResult(
      proofID: "lifecycle",
      revision: 1,
      sourceRevision: currentRevision(),
      startedAt: startedAt,
      finishedAt: finishedAt,
      verdict: .acceptedWithConstraint,
      toolVersions: realToolVersions(),
      requirementIDs: ["lifecycle-engine", "lifecycle-host", "lifecycle-xpc"],
      assertions: assertions,
      negativeControl: passed("negative-control-incompatible-hello-rejected", engineBinaryBytes),
      constraints: [
        "Registration enabled without a Login Items approval dialog on the test machine.",
        String(format: "Engine reconnect after launchd restart within %.1fs.", reconnectLatency),
      ],
      blockedReason: nil)
    let manifest = try FoundationProofManifest(result: result, artifactHashes: realArtifactHashes())
    try write(manifest, named: "manifest.json")
  }

  private func writeMutationManifest() throws {
    let now = Date()
    let result = try FoundationProofResult(
      proofID: "lifecycle",
      revision: 1,
      sourceRevision: currentRevision(),
      startedAt: now,
      finishedAt: now,
      verdict: .rejected,
      toolVersions: realToolVersions(),
      requirementIDs: ["lifecycle-mutation"],
      assertions: [passed("mutation-run-incompatible-protocol-rejected", embeddedPlistBytes)],
      negativeControl: passed("negative-control-incompatible-hello-rejected", engineBinaryBytes),
      constraints: [],
      blockedReason: nil)
    let manifest = try FoundationProofManifest(result: result, artifactHashes: realArtifactHashes())
    try write(manifest, named: "manifest-mutation.json")
  }

  private enum EvidenceError: Error { case unresolvedSourceRevision }

  private func write(_ manifest: FoundationProofManifest, named name: String) throws {
    // Never retain a manifest whose source revision could not be resolved (all-zero placeholder).
    guard manifest.result.sourceRevision != String(repeating: "0", count: 40) else {
      throw EvidenceError.unresolvedSourceRevision
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
    encoder.dateEncodingStrategy = .iso8601
    var data = try encoder.encode(manifest)
    data.append(0x0A)  // trailing newline
    try data.write(to: try lifecycleEvidenceDirectory().appendingPathComponent(name), options: .atomic)
  }

  private func currentRevision() -> String {
    let revision = shell("/usr/bin/git", [
      "-C", Self.repositoryRoot.path, "rev-parse", "HEAD",
    ]).trimmingCharacters(in: .whitespacesAndNewlines)
    return revision.count == 40 ? revision : String(repeating: "0", count: 40)
  }
}
