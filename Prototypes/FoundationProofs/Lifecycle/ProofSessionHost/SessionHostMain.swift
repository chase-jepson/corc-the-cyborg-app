import Darwin
import Foundation
import LifecycleProtocol
import Security

// The Session Host runs detached from the app. It calls `setsid()` so it survives the app quitting,
// reads its capability token from an inherited protected file descriptor (never argv/env), spawns a
// harmless long-running fixture in its OWN process group, records a Keychain reference, and writes a
// minimal reattachment registry. Fixture identity (for validated Stop All) is written to a separate
// runtime file so the registry stays minimal.

struct HostArguments {
  var sessionID: String
  var tokenFD: Int32
  var fixtureLifetimeSeconds: Int
}

func parseHostArguments(_ argv: [String]) -> HostArguments? {
  var sessionID: String?
  var tokenFD: Int32?
  var lifetime = 3_600
  var index = 1
  while index < argv.count {
    switch argv[index] {
    case "--session-id" where index + 1 < argv.count:
      sessionID = argv[index + 1]
      index += 2
    case "--token-fd" where index + 1 < argv.count:
      tokenFD = Int32(argv[index + 1])
      index += 2
    case "--fixture-lifetime" where index + 1 < argv.count:
      lifetime = Int(argv[index + 1]) ?? lifetime
      index += 2
    default:
      index += 1
    }
  }
  guard let sessionID, let tokenFD else { return nil }
  return HostArguments(sessionID: sessionID, tokenFD: tokenFD, fixtureLifetimeSeconds: lifetime)
}

/// Read the capability token from the inherited protected fd, then close it.
func readToken(fromFD fd: Int32) -> Data {
  var data = Data()
  var buffer = [UInt8](repeating: 0, count: 4_096)
  while true {
    let count = read(fd, &buffer, buffer.count)
    if count <= 0 { break }
    data.append(contentsOf: buffer[0..<count])
  }
  close(fd)
  return data
}

/// Spawn the harmless fixture in its OWN process group (pgid == child pid) so Stop All can target
/// exactly that group and an unrelated control survives.
func spawnFixture(lifetimeSeconds: Int) -> pid_t? {
  var fileActions: posix_spawn_file_actions_t?
  posix_spawn_file_actions_init(&fileActions)
  defer { posix_spawn_file_actions_destroy(&fileActions) }

  var attributes: posix_spawnattr_t?
  posix_spawnattr_init(&attributes)
  defer { posix_spawnattr_destroy(&attributes) }
  // New process group led by the child itself.
  posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP))
  posix_spawnattr_setpgroup(&attributes, 0)

  let script = "trap '' HUP; end=$((SECONDS+\(lifetimeSeconds))); while [ $SECONDS -lt $end ]; do sleep 1; done"
  let path = "/bin/sh"
  let args = [path, "-c", script]
  var pid: pid_t = 0
  let cArgs = args.map { strdup($0) } + [nil]
  defer { cArgs.forEach { free($0) } }
  let result = posix_spawn(&pid, path, &fileActions, &attributes, cArgs, environ)
  return result == 0 ? pid : nil
}

/// Store the capability token in the Keychain under the proof service, returning a stable reference.
@discardableResult
func storeToken(_ token: Data, sessionID: String) -> String {
  let account = "session-" + sessionID
  let delete: [String: Any] = [
    kSecClass as String: kSecClassGenericPassword,
    kSecAttrService as String: ProofIdentifiers.keychainService,
    kSecAttrAccount as String: account,
  ]
  SecItemDelete(delete as CFDictionary)
  var add = delete
  add[kSecValueData as String] = token
  SecItemAdd(add as CFDictionary, nil)
  return ProofIdentifiers.keychainService + "/" + account
}

func writeJSON(_ object: [String: Any], to url: URL) throws {
  let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
  try data.write(to: url, options: .atomic)
}

/// Bind and listen on a Unix socket at `path`, then serve a simple echo round-trip on a background
/// thread until the host exits. Returns false (fail loudly) if the path overflows `sun_path` or if
/// bind/listen fails.
func startEchoSocket(path: String) -> Bool {
  let listener = socket(AF_UNIX, SOCK_STREAM, 0)
  guard listener >= 0 else { return false }

  var address = sockaddr_un()
  address.sun_family = sa_family_t(AF_UNIX)
  let capacity = MemoryLayout.size(ofValue: address.sun_path)
  let pathBytes = Array(path.utf8)
  guard pathBytes.count < capacity else {
    close(listener)
    return false
  }
  unlink(path)
  withUnsafeMutablePointer(to: &address.sun_path) { pointer in
    pointer.withMemoryRebound(to: CChar.self, capacity: capacity) { destination in
      for (offset, byte) in pathBytes.enumerated() {
        destination[offset] = CChar(bitPattern: byte)
      }
      destination[pathBytes.count] = 0
    }
  }
  let bound = withUnsafePointer(to: &address) { pointer in
    pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
      Darwin.bind(listener, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_un>.size))
    }
  }
  guard bound == 0, Darwin.listen(listener, 4) == 0 else {
    close(listener)
    return false
  }

  Thread.detachNewThread {
    while true {
      let client = accept(listener, nil, nil)
      if client < 0 { break }
      var buffer = [UInt8](repeating: 0, count: 256)
      let count = read(client, &buffer, buffer.count)
      if count > 0 {
        buffer.withUnsafeBytes { _ = write(client, $0.baseAddress, count) }
      }
      close(client)
    }
  }
  return true
}

// MARK: - Main

@main
enum SessionHostMain {
  static func main() {
    let argv = CommandLine.arguments
    guard let hostArguments = parseHostArguments(argv) else {
      FileHandle.standardError.write(Data("session host: missing --session-id/--token-fd\n".utf8))
      exit(64)
    }

    // Detach into a new session so the host and fixture survive the app quitting.
    setsid()

    let token = readToken(fromFD: hostArguments.tokenFD)

    do {
      let directory = try proofSupportDirectory()
      let socketPath = directory.appendingPathComponent("host-\(hostArguments.sessionID).sock").path

      guard let fixturePID = spawnFixture(lifetimeSeconds: hostArguments.fixtureLifetimeSeconds)
      else {
        FileHandle.standardError.write(Data("session host: fixture spawn failed\n".utf8))
        exit(70)
      }
      let fixturePGID = getpgid(fixturePID)

      let keychainReference = storeToken(token, sessionID: hostArguments.sessionID)
      let hostPID = getpid()

      // Bind the reattachment socket and serve an echo round-trip so the transport is exercised, not
      // just created. Fail loudly (recorded as socketReady:false) if bind/listen fails.
      let socketReady = startEchoSocket(path: socketPath)
      if !socketReady {
        FileHandle.standardError.write(Data("session host: socket bind/listen failed\n".utf8))
      }

      let record = HostRegistryRecord(
        sessionID: hostArguments.sessionID,
        hostPID: hostPID,
        processStartTime: processStartTimeSeconds(pid: hostPID),
        socketPath: socketPath,
        keychainReference: keychainReference
      )
      try HostRegistry.encode(record).write(
        to: directory.appendingPathComponent("registry-\(hostArguments.sessionID).json"),
        options: .atomic
      )

      // Fixture identity for validated Stop All lives OUTSIDE the minimal registry.
      try writeJSON(
        [
          "sessionID": hostArguments.sessionID,
          "hostPID": Int(hostPID),
          "fixturePID": Int(fixturePID),
          "fixturePGID": Int(fixturePGID),
          "fixtureStartTime": Int(processStartTimeSeconds(pid: fixturePID)),
          "fixtureExecutable": executablePath(pid: fixturePID) ?? "/bin/sh",
          "socketReady": socketReady,
        ],
        to: directory.appendingPathComponent("runtime-\(hostArguments.sessionID).json")
      )

      FileHandle.standardOutput.write(
        Data(
          "{\"host\":\"ready\",\"sessionID\":\"\(hostArguments.sessionID)\",\"fixturePID\":\(fixturePID)}\n"
            .utf8)
      )

      // Supervise the fixture: the host outlives the app (setsid) but exits once its fixture is
      // stopped (for example by validated Stop All), so hosts never linger.
      var status: Int32 = 0
      waitpid(fixturePID, &status, 0)
      exit(0)
    } catch {
      FileHandle.standardError.write(Data("session host: setup failed: \(error)\n".utf8))
      exit(71)
    }
  }
}
