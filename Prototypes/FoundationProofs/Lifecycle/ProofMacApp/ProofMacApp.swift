import Darwin
import Foundation
import LifecycleProtocol
import ServiceManagement

// Headless proof app. The harness runs it as `ProofMacApp --scenario <name> [...]`; it performs one
// scenario action, emits JSONL to stdout, and exits. Without `--scenario` it exits cleanly (the app
// exists to host the signed engine/host helpers and the LaunchAgent plist for SMAppService).

@main
enum ProofMacApp {
  static func main() {
    // A broken pipe or socket should surface as an error return, never a fatal SIGPIPE.
    signal(SIGPIPE, SIG_IGN)
    let arguments = CommandLine.arguments
    guard let scenario = value(for: "--scenario", in: arguments) else {
      exit(0)
    }
    do {
      switch scenario {
      case "register":
        try EngineConnection.register()
        emit(["scenario": "register", "status": statusText()])
      case "status":
        emit(["scenario": "status", "status": statusText()])
      case "unregister":
        try EngineConnection.unregister()
        emit(["scenario": "unregister", "status": statusText()])
      case "handshake":
        try runHandshake(arguments)
      case "submit":
        try runSubmit(arguments)
      case "start-host":
        try runStartHost(arguments)
      case "replay":
        try runReplay(arguments)
      case "stop-all":
        try runStopAll(arguments)
      case "stage-update":
        runStageUpdate(arguments)
      case "version":
        emit(["scenario": "version", "version": appVersion()])
      case "teardown":
        try runTeardown()
      default:
        emit(["scenario": scenario, "error": "unknown-scenario"])
        exit(64)
      }
    } catch {
      emit(["scenario": scenario, "error": "\(error)"])
      exit(70)
    }
  }

  // MARK: - Scenarios

  static func runHandshake(_ arguments: [String]) throws {
    let mutation = value(for: "--mutation", in: arguments)
    let protocolVersion =
      mutation == "incompatible-protocol"
      ? ProofContractVersion.protocolVersion + 1 : ProofContractVersion.protocolVersion
    let connection = EngineConnection()
    connection.connect()
    defer { connection.invalidate() }
    let hello = ServiceHello(
      appVersion: "1.0.0",
      protocolVersion: protocolVersion,
      schemaVersion: ProofContractVersion.schemaVersion,
      lastSeenSequence: 0
    )
    switch try connection.handshake(hello) {
    case .welcome(let welcome):
      emit([
        "scenario": "handshake", "result": "welcome",
        "currentSequence": Int(welcome.currentSequence),
        "capabilities": welcome.capabilities.sorted().joined(separator: ","),
      ])
    case .rejected(let rejection):
      emit(["scenario": "handshake", "result": "rejected", "code": rejection.code.rawValue])
    case .failed(let error):
      emit(["scenario": "handshake", "result": "failed", "error": "\(error)"])
    }
  }

  static func runSubmit(_ arguments: [String]) throws {
    let commandID = value(for: "--command-id", in: arguments) ?? "command-1"
    let connection = EngineConnection()
    connection.connect()
    defer { connection.invalidate() }
    let command = CommandEnvelope(commandID: commandID, expectedRevision: 0, payload: Data([0x2a]))
    do {
      let (outcome, replay) = try connection.submit(command)
      emit([
        "scenario": "submit", "result": "applied",
        "appliedRevision": outcome.appliedRevision, "replay": replay,
      ])
    } catch {
      emit(["scenario": "submit", "result": "rejected", "error": "\(error)"])
    }
  }

  static func runStartHost(_ arguments: [String]) throws {
    let sessionID = value(for: "--session-id", in: arguments) ?? "session-1"
    let lifetime = value(for: "--fixture-lifetime", in: arguments) ?? "3600"
    guard let hostURL = helperURL(named: "ProofSessionHost") else {
      throw ProofAppError.helperMissing
    }

    // Protected fd: write the capability token to a pipe, hand the read end to the host as fd 3.
    var fds: [Int32] = [0, 0]
    guard pipe(&fds) == 0 else { throw ProofAppError.pipeFailed }
    let readFD = fds[0]
    let writeFD = fds[1]
    let token = Data((0..<32).map { _ in UInt8.random(in: 0...255) })

    var fileActions: posix_spawn_file_actions_t?
    posix_spawn_file_actions_init(&fileActions)
    defer { posix_spawn_file_actions_destroy(&fileActions) }
    // Detach the host's stdio from the app's inherited pipes; otherwise the long-lived host keeps the
    // app's stdout open and a reader waiting on it blocks until the host exits.
    posix_spawn_file_actions_addopen(&fileActions, 0, "/dev/null", O_RDONLY, 0)
    posix_spawn_file_actions_addopen(&fileActions, 1, "/dev/null", O_WRONLY, 0)
    posix_spawn_file_actions_addopen(&fileActions, 2, "/dev/null", O_WRONLY, 0)
    posix_spawn_file_actions_adddup2(&fileActions, readFD, 3)
    // The child keeps only fd 3 for the token; close its inherited copies of both pipe ends. Skip
    // closing readFD when it already IS fd 3 (the dup2 is a no-op there — closing it would leave the
    // child with no read end and the parent's write would raise SIGPIPE).
    if readFD != 3 { posix_spawn_file_actions_addclose(&fileActions, readFD) }
    posix_spawn_file_actions_addclose(&fileActions, writeFD)

    let args = [
      hostURL.path, "--session-id", sessionID, "--token-fd", "3",
      "--fixture-lifetime", lifetime,
    ]
    let cArgs = args.map { strdup($0) } + [nil]
    defer { cArgs.forEach { free($0) } }
    var pid: pid_t = 0
    let result = posix_spawn(&pid, hostURL.path, &fileActions, nil, cArgs, environ)
    close(readFD)
    let written = token.withUnsafeBytes { write(writeFD, $0.baseAddress, $0.count) }
    close(writeFD)
    guard result == 0 else { throw ProofAppError.spawnFailed }
    guard written == token.count else { throw ProofAppError.tokenWriteFailed }

    emit(["scenario": "start-host", "sessionID": sessionID, "hostPID": Int(pid)])
  }

  static func appVersion() -> String {
    (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "unknown"
  }

  static func runStageUpdate(_ arguments: [String]) {
    guard let appcast = value(for: "--appcast", in: arguments),
      let appcastURL = URL(string: appcast),
      let installDir = value(for: "--install-dir", in: arguments)
    else {
      emit(["scenario": "stage-update", "outcome": "failed", "reason": "arguments"])
      return
    }
    let pending = Int(value(for: "--pending", in: arguments) ?? "0") ?? 0
    let safePoint = value(for: "--safe-point", in: arguments) != "false"
    let publicKey =
      (Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String) ?? ""
    let result = SparkleUpdateDriver.stageUpdate(
      appcastURL: appcastURL,
      installDirectory: URL(fileURLWithPath: installDir),
      publicKeyBase64: publicKey,
      hostAtSafePoint: safePoint,
      pendingMutations: pending)
    var event: [String: Any] = ["scenario": "stage-update", "outcome": result.outcome]
    if let reason = result.reason { event["reason"] = reason }
    if let version = result.installedVersion { event["installedVersion"] = version }
    emit(event)
  }

  static func runReplay(_ arguments: [String]) throws {
    let after = UInt64(value(for: "--after", in: arguments) ?? "0") ?? 0
    let connection = EngineConnection()
    connection.connect()
    defer { connection.invalidate() }
    let events = try connection.replay(afterSequence: after)
    emit([
      "scenario": "replay", "after": Int(after),
      "sequences": events.map { Int($0.sequence) },
    ])
  }

  static func runStopAll(_ arguments: [String]) throws {
    let directory = try proofSupportDirectory()
    let runtimeFiles = (try? FileManager.default.contentsOfDirectory(
      at: directory, includingPropertiesForKeys: nil
    )) ?? []
    var stopped: [Int] = []
    for file in runtimeFiles where file.lastPathComponent.hasPrefix("runtime-") {
      guard let data = try? Data(contentsOf: file),
        let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        let fixturePID = object["fixturePID"] as? Int,
        let fixturePGID = object["fixturePGID"] as? Int,
        let startTime = object["fixtureStartTime"] as? Int,
        let executable = object["fixtureExecutable"] as? String
      else { continue }
      // Validate identity before signaling: the LIVE executable (proc_pidpath) still matches the
      // recorded one, the start time matches, and the PID leads its own group. Comparing the live
      // executable (not the recorded field against a constant) fails closed if the PID was recycled.
      guard let livePath = executablePath(pid: pid_t(fixturePID)),
        livePath == executable,
        processStartTimeSeconds(pid: pid_t(fixturePID)) == UInt64(startTime),
        getpgid(pid_t(fixturePID)) == pid_t(fixturePGID),
        fixturePID == fixturePGID
      else { continue }
      kill(pid_t(-fixturePGID), SIGTERM)
      stopped.append(fixturePID)
    }
    emit(["scenario": "stop-all", "stoppedPIDs": stopped])
  }

  static func runTeardown() throws {
    try? EngineConnection.unregister()
    try runStopAll([])
    // Delete every proof-service Keychain item. Items are created by the detached Session Host, whose
    // default access group (<team>.<host bundle id>) differs from the app's, so a same-process
    // SecItemDelete cannot see them. The `security` tool operates on the login keychain across access
    // groups, so it removes them all. No Team ID or token value is passed on the command line.
    deleteProofKeychainItems()
    if let directory = try? proofSupportDirectory() {
      try? FileManager.default.removeItem(at: directory)
    }
    emit(["scenario": "teardown", "status": statusText()])
  }

  /// Loop `security delete-generic-password -s <service>` until no proof item remains.
  static func deleteProofKeychainItems() {
    for _ in 0..<64 {
      let process = Process()
      process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
      process.arguments = ["delete-generic-password", "-s", ProofIdentifiers.keychainService]
      process.standardOutput = FileHandle.nullDevice
      process.standardError = FileHandle.nullDevice
      guard (try? process.run()) != nil else { return }
      process.waitUntilExit()
      if process.terminationStatus != 0 { return }
    }
  }

  // MARK: - Helpers

  static func statusText() -> String {
    switch EngineConnection.registrationStatus() {
    case .notRegistered: return "notRegistered"
    case .enabled: return "enabled"
    case .requiresApproval: return "requiresApproval"
    case .notFound: return "notFound"
    @unknown default: return "unknown"
    }
  }

  static func helperURL(named name: String) -> URL? {
    let executable = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
    return executable.deletingLastPathComponent().appendingPathComponent(name)
  }

  static func value(for flag: String, in arguments: [String]) -> String? {
    guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else {
      return nil
    }
    return arguments[index + 1]
  }

  static func emit(_ object: [String: Any]) {
    guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    else { return }
    FileHandle.standardOutput.write(data)
    FileHandle.standardOutput.write(Data("\n".utf8))
  }
}

enum ProofAppError: Error {
  case helperMissing
  case pipeFailed
  case spawnFailed
  case tokenWriteFailed
}
