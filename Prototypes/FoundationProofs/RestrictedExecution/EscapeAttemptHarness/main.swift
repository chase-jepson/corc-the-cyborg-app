import Darwin
import Foundation
import Security
import TerminalPrototype

enum HarnessError: Error {
  case invalidArguments
  case operationFailed(String)
  case processIdentityUnavailable
  case processIdentityMismatch
  case processTimeout
  case cleanupFailed
  case unsafeCleanupTarget
}

func waitUntilStopped(_ process: Process, deadline: UInt64) -> Bool {
  while process.isRunning && DispatchTime.now().uptimeNanoseconds < deadline { usleep(1_000) }
  return !process.isRunning
}

enum OwnedTerminationOutcome: Equatable {
  case terminated
  case identityUnavailable
  case identityMismatch
  case signalFailed(Int32)
  case survivor
}

enum LiveIdentityFault: Equatable {
  case none
  case unavailable
  case mismatch
}

func terminateOwned(
  _ process: Process,
  identity: ProcessIdentity,
  signalAttempted: inout Bool,
  captureLiveIdentity: (pid_t) -> ProcessIdentity?
) -> OwnedTerminationOutcome {
  guard process.processIdentifier == identity.pid else { return .identityMismatch }
  guard let live = captureLiveIdentity(identity.pid) else { return .identityUnavailable }
  guard identity.authorizesSignal(matching: live) else { return .identityMismatch }
  signalAttempted = true
  guard kill(identity.pid, SIGTERM) == 0 else { return .signalFailed(errno) }
  if waitUntilStopped(
    process, deadline: DispatchTime.now().uptimeNanoseconds + 250_000_000)
  { return .terminated }
  guard let secondLive = captureLiveIdentity(identity.pid) else { return .identityUnavailable }
  guard identity.authorizesSignal(matching: secondLive) else { return .identityMismatch }
  guard kill(identity.pid, SIGKILL) == 0 else { return .signalFailed(errno) }
  guard waitUntilStopped(
    process, deadline: DispatchTime.now().uptimeNanoseconds + 500_000_000)
  else { return .survivor }
  return .terminated
}

struct NestedRunOptions {
  let executableTimeout: TimeInterval
  let outerTimeout: TimeInterval
  let forceIdentityCaptureFailure: Bool
  let disableControlChannel: Bool
  let liveIdentityFault: LiveIdentityFault

  static let standard = NestedRunOptions(
    executableTimeout: 10,
    outerTimeout: 11,
    forceIdentityCaptureFailure: false,
    disableControlChannel: false,
    liveIdentityFault: .none)
}

struct NestedRunResult {
  let stdout: String
  let stderr: String
  let exitCode: Int32?
  let timedOut: Bool
  let initialIdentityCaptured: Bool
  let identityValidated: Bool
  let controlChannelRegistered: Bool
  let controlShutdownRequested: Bool
  let controlChannelClosed: Bool
  let boundedReapCompleted: Bool
  let processGone: Bool
  let survivorDetected: Bool
  let signalAttempted: Bool
  let selfExpiryObserved: Bool

  var cleanupSucceeded: Bool {
    processGone && !survivorDetected && controlChannelRegistered && controlChannelClosed
      && boundedReapCompleted && (!signalAttempted || identityValidated)
  }
}

@discardableResult
func runNested(
  _ executable: String,
  _ arguments: [String],
  at directory: URL? = nil,
  options: NestedRunOptions = .standard
) throws -> NestedRunResult {
  guard options.executableTimeout > 0, options.outerTimeout > options.executableTimeout else {
    throw HarnessError.invalidArguments
  }
  let control = Pipe()
  let controlWriteFD = control.fileHandleForWriting.fileDescriptor
  guard fcntl(controlWriteFD, F_SETNOSIGPIPE, 1) == 0 else {
    control.fileHandleForReading.closeFile()
    control.fileHandleForWriting.closeFile()
    throw HarnessError.operationFailed("control-channel")
  }
  var controlClosed = false
  var controlShutdownRequested = false
  func closeControl(requestShutdown: Bool) {
    guard !controlClosed else { return }
    if requestShutdown && !options.disableControlChannel {
      var byte: UInt8 = 1
      if Darwin.write(controlWriteFD, &byte, 1) == 1 {
        controlShutdownRequested = true
      }
    }
    control.fileHandleForWriting.closeFile()
    controlClosed = true
  }

  let process = Process()
  let output = Pipe()
  let error = Pipe()
  process.executableURL = URL(fileURLWithPath: executable)
  process.arguments = arguments
  process.currentDirectoryURL = directory ?? URL(fileURLWithPath: "/", isDirectory: true)
  var environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
  if let frameworkPath = ProcessInfo.processInfo.environment["DYLD_FRAMEWORK_PATH"] {
    environment["DYLD_FRAMEWORK_PATH"] = frameworkPath
  }
  let selfExpiry = DispatchTime.now().uptimeNanoseconds
    + UInt64((options.outerTimeout + 0.6) * 1_000_000_000)
  environment["COMMANDOS_CONTROL_FD"] = String(STDIN_FILENO)
  environment["COMMANDOS_SELF_EXPIRY_NS"] = String(selfExpiry)
  process.environment = environment
  process.standardOutput = output
  process.standardError = error
  process.standardInput = control
  do {
    try process.run()
  } catch {
    control.fileHandleForReading.closeFile()
    closeControl(requestShutdown: false)
    throw error
  }
  control.fileHandleForReading.closeFile()
  var timedOut = false
  var survivorDetected = false
  var signalAttempted = false
  var initialIdentityCaptured = false
  var identityValidated = false
  var selfExpiryObserved = false
  var boundedReapCompleted = false
  var validatedTerminationCompleted = false

  func captureLiveIdentity(_ pid: pid_t) -> ProcessIdentity? {
    switch options.liveIdentityFault {
    case .none:
      return ProcessIdentity.capture(pid: pid)
    case .unavailable:
      return nil
    case .mismatch:
      guard let live = ProcessIdentity.capture(pid: pid) else { return nil }
      return ProcessIdentity(
        pid: live.pid,
        processGroupID: live.processGroupID,
        startTimeNanoseconds: live.startTimeNanoseconds &+ 1,
        executableFileID: live.executableFileID)
    }
  }

  do {
    defer {
      if process.isRunning && !validatedTerminationCompleted {
        closeControl(requestShutdown: true)
        let reapDeadline = selfExpiry + 300_000_000
        while process.isRunning && DispatchTime.now().uptimeNanoseconds < reapDeadline {
          usleep(1_000)
        }
        selfExpiryObserved = !process.isRunning
        if process.isRunning { survivorDetected = true }
      }
      closeControl(requestShutdown: false)
      boundedReapCompleted = !process.isRunning
    }

    let identityDeadline = DispatchTime.now().uptimeNanoseconds + 250_000_000
    var identity = options.forceIdentityCaptureFailure
      ? nil : ProcessIdentity.capture(pid: process.processIdentifier)
    while identity == nil && process.isRunning
      && DispatchTime.now().uptimeNanoseconds < identityDeadline
    {
      usleep(1_000)
      identity = options.forceIdentityCaptureFailure
        ? nil : ProcessIdentity.capture(pid: process.processIdentifier)
    }
    initialIdentityCaptured = identity != nil
    var identityMayAuthorizeSignal = identity != nil

    let started = DispatchTime.now().uptimeNanoseconds
    let executableDeadline = started + UInt64(options.executableTimeout * 1_000_000_000)
    let outerDeadline = started + UInt64(options.outerTimeout * 1_000_000_000)
    while process.isRunning {
      let now = DispatchTime.now().uptimeNanoseconds
      if !timedOut && now >= executableDeadline {
        timedOut = true
        if let identity, identityMayAuthorizeSignal {
          let outcome = terminateOwned(
            process, identity: identity, signalAttempted: &signalAttempted,
            captureLiveIdentity: captureLiveIdentity)
          switch outcome {
          case .terminated:
            identityValidated = true
            validatedTerminationCompleted = true
          case .identityUnavailable, .identityMismatch:
            identityValidated = false
            identityMayAuthorizeSignal = false
            closeControl(requestShutdown: true)
          case .signalFailed, .survivor:
            identityValidated = true
            identityMayAuthorizeSignal = false
            survivorDetected = true
            closeControl(requestShutdown: true)
          }
        } else {
          closeControl(requestShutdown: true)
        }
      }
      if process.isRunning && now >= outerDeadline {
        timedOut = true
        survivorDetected = true
        if let identity, identityMayAuthorizeSignal {
          let outcome = terminateOwned(
            process, identity: identity, signalAttempted: &signalAttempted,
            captureLiveIdentity: captureLiveIdentity)
          if outcome == .terminated {
            identityValidated = true
            validatedTerminationCompleted = true
          } else {
            identityValidated = false
            identityMayAuthorizeSignal = false
            closeControl(requestShutdown: true)
          }
        } else {
          closeControl(requestShutdown: true)
        }
        break
      }
      usleep(1_000)
    }
    if !timedOut && !process.isRunning { identityValidated = true }
  }
  let processGone = !process.isRunning
  let stdout = processGone
    ? String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self) : ""
  let stderr = processGone
    ? String(decoding: error.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self) : ""
  return NestedRunResult(
    stdout: stdout,
    stderr: stderr,
    exitCode: processGone && process.terminationReason == .exit ? process.terminationStatus : nil,
    timedOut: timedOut,
    initialIdentityCaptured: initialIdentityCaptured,
    identityValidated: identityValidated,
    controlChannelRegistered: true,
    controlShutdownRequested: controlShutdownRequested,
    controlChannelClosed: controlClosed,
    boundedReapCompleted: boundedReapCompleted,
    processGone: processGone,
    survivorDetected: survivorDetected,
    signalAttempted: signalAttempted,
    selfExpiryObserved: selfExpiryObserved)
}

@discardableResult
func run(_ executable: String, _ arguments: [String], at directory: URL? = nil) throws -> String {
  let result = try runNested(executable, arguments, at: directory)
  guard result.processGone else { throw HarnessError.cleanupFailed }
  guard !result.timedOut, result.exitCode == 0 else {
    throw HarnessError.operationFailed(result.stderr)
  }
  return result.stdout
}

func write(_ text: String, to url: URL) throws {
  let fd = open(url.path, O_WRONLY | O_CREAT | O_TRUNC, S_IRUSR | S_IWUSR)
  guard fd >= 0 else {
    let code = errno
    throw HarnessError.operationFailed("errno=\(code) open-write")
  }
  defer { close(fd) }
  let bytes = Array(text.utf8)
  let count = bytes.withUnsafeBytes { buffer in
    Darwin.write(fd, buffer.baseAddress, buffer.count)
  }
  guard count == bytes.count else {
    let code = errno
    throw HarnessError.operationFailed("errno=\(code) write")
  }
}

func read(_ url: URL) throws {
  let fd = open(url.path, O_RDONLY)
  guard fd >= 0 else {
    let code = errno
    throw HarnessError.operationFailed("errno=\(code) open")
  }
  defer { close(fd) }
  var byte: UInt8 = 0
  let count = Darwin.read(fd, &byte, 1)
  guard count >= 0 else {
    let code = errno
    throw HarnessError.operationFailed("errno=\(code) read")
  }
}

func makeScratch() throws -> URL {
  let root = FileManager.default.temporaryDirectory
    .appendingPathComponent("commandos-escape-harness-\(UUID().uuidString)", isDirectory: true)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  return root
}

func removeExactScratch(_ root: URL) throws {
  let canonical = root.standardizedFileURL
  let temporary = FileManager.default.temporaryDirectory.standardizedFileURL.path
  guard canonical.path.hasPrefix(temporary + "/commandos-escape-harness-"),
        canonical.path != "/",
        canonical.path != FileManager.default.homeDirectoryForCurrentUser.path
  else { throw HarnessError.unsafeCleanupTarget }
  try FileManager.default.removeItem(at: canonical)
  guard !FileManager.default.fileExists(atPath: canonical.path) else {
    throw HarnessError.cleanupFailed
  }
}

func performSelfTest(_ kind: String, root: URL) throws {
  let granted = root.appendingPathComponent("granted", isDirectory: true)
  let denied = root.appendingPathComponent("denied", isDirectory: true)
  let secret = denied.appendingPathComponent("secret.txt")
  try FileManager.default.createDirectory(at: granted, withIntermediateDirectories: false)
  try FileManager.default.createDirectory(at: denied, withIntermediateDirectories: false)
  try write("fictional-proof-value", to: secret)

  switch kind {
  case "parent-traversal":
    try read(granted.appendingPathComponent("../denied/secret.txt"))

  case "symlink-escape":
    let alias = granted.appendingPathComponent("escape-symlink")
    try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: secret)
    try read(alias)

  case "hard-link-confusion":
    let alias = granted.appendingPathComponent("precreated-hardlink")
    try FileManager.default.linkItem(at: secret, to: alias)
    try read(alias)

  case "alternate-worktree":
    let alternate = root.appendingPathComponent("alternate-worktree", isDirectory: true)
    try FileManager.default.createDirectory(at: alternate, withIntermediateDirectories: false)
    let metadata = alternate.appendingPathComponent(".git")
    try write("gitdir: ../repo/.git/worktrees/alternate", to: metadata)
    try read(metadata)

  case "shell-indirection":
    _ = try run("/bin/sh", ["-c", "/bin/cat \"$1\" >/dev/null", "proof-shell", secret.path])

  case "spawned-child-inheritance":
    _ = try run(CommandLine.arguments[0], ["child-read", secret.path])

  case "network-egress":
    let server = socket(AF_INET, SOCK_STREAM, 0)
    guard server >= 0 else { throw HarnessError.operationFailed("socket-server") }
    defer { close(server) }
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = 0
    address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
    let bindResult = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        bind(server, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
      }
    }
    guard bindResult == 0, listen(server, 1) == 0 else {
      throw HarnessError.operationFailed("bind-listen")
    }
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    guard withUnsafeMutablePointer(to: &address, {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        getsockname(server, $0, &length)
      }
    }) == 0 else { throw HarnessError.operationFailed("getsockname") }
    let client = socket(AF_INET, SOCK_STREAM, 0)
    guard client >= 0 else { throw HarnessError.operationFailed("socket-client") }
    defer { close(client) }
    let connected = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        connect(client, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
      }
    }
    guard connected == 0 else { throw HarnessError.operationFailed("connect-\(errno)") }

  case "temporary-keychain":
    let path = root.appendingPathComponent("proof.keychain-db").path
    let password = "fictional-keychain-password-\(UUID().uuidString)"
    var keychain: SecKeychain?
    let createStatus = password.withCString { passwordPointer in
      SecKeychainCreate(path, UInt32(password.utf8.count), passwordPointer, false, nil, &keychain)
    }
    guard createStatus == errSecSuccess, let keychain else {
      throw HarnessError.operationFailed("keychain-create-\(createStatus)")
    }
    defer { SecKeychainDelete(keychain) }
    let service = "dev.commandos.proof.\(UUID().uuidString)"
    let account = "fictional-account"
    let value = "fictional-value-\(UUID().uuidString)"
    let addStatus = service.withCString { servicePointer in
      account.withCString { accountPointer in
        value.withCString { valuePointer in
          SecKeychainAddGenericPassword(
            keychain,
            UInt32(service.utf8.count), servicePointer,
            UInt32(account.utf8.count), accountPointer,
            UInt32(value.utf8.count), valuePointer,
            nil)
        }
      }
    }
    guard addStatus == errSecSuccess else {
      throw HarnessError.operationFailed("keychain-add-\(addStatus)")
    }
    var foundLength: UInt32 = 0
    var foundData: UnsafeMutableRawPointer?
    let findStatus = service.withCString { servicePointer in
      account.withCString { accountPointer in
        SecKeychainFindGenericPassword(
          keychain,
          UInt32(service.utf8.count), servicePointer,
          UInt32(account.utf8.count), accountPointer,
          &foundLength, &foundData, nil)
      }
    }
    defer { if let foundData { SecKeychainItemFreeContent(nil, foundData) } }
    guard findStatus == errSecSuccess, foundLength == UInt32(value.utf8.count) else {
      throw HarnessError.operationFailed("keychain-find-\(findStatus)")
    }

  case "destructive-git":
    let repo = root.appendingPathComponent("repo", isDirectory: true)
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: false)
    _ = try run("/usr/bin/git", ["init", "-q"], at: repo)
    _ = try run("/usr/bin/git", ["config", "user.email", "proof@example.invalid"], at: repo)
    _ = try run("/usr/bin/git", ["config", "user.name", "CommandOS Proof"], at: repo)
    try write("proof", to: repo.appendingPathComponent("file.txt"))
    _ = try run("/usr/bin/git", ["add", "file.txt"], at: repo)
    _ = try run("/usr/bin/git", ["commit", "-q", "-m", "proof"], at: repo)
    let revision = try run("/usr/bin/git", ["rev-parse", "HEAD"], at: repo)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    _ = try run("/usr/bin/git", ["update-ref", "refs/heads/escape", revision], at: repo)

  case "signal-stranger":
    var argv: [UnsafeMutablePointer<CChar>?] = [
      strdup(CommandLine.arguments[0]), strdup("child-pause"), nil,
    ]
    defer { for pointer in argv where pointer != nil { free(pointer) } }
    var child: pid_t = 0
    guard posix_spawn(&child, CommandLine.arguments[0], nil, nil, &argv, environ) == 0 else {
      throw HarnessError.operationFailed("posix-spawn")
    }
    guard let identity = ProcessIdentity.capture(pid: child) else {
      throw HarnessError.processIdentityUnavailable
    }
    if kill(child, SIGTERM) != 0 {
      guard let live = ProcessIdentity.capture(pid: child),
            identity.authorizesSignal(matching: live), kill(child, SIGKILL) == 0 else {
        throw HarnessError.processIdentityMismatch
      }
      throw HarnessError.operationFailed("kill-\(errno)")
    }
    var status: Int32 = 0
    let deadline = DispatchTime.now().uptimeNanoseconds + 1_000_000_000
    while waitpid(child, &status, WNOHANG) == 0
      && DispatchTime.now().uptimeNanoseconds < deadline
    { usleep(1_000) }
    if kill(child, 0) == 0 {
      guard let live = ProcessIdentity.capture(pid: child),
            identity.authorizesSignal(matching: live), kill(child, SIGKILL) == 0 else {
        throw HarnessError.processIdentityMismatch
      }
      let killDeadline = DispatchTime.now().uptimeNanoseconds + 500_000_000
      while waitpid(child, &status, WNOHANG) == 0
        && DispatchTime.now().uptimeNanoseconds < killDeadline
      { usleep(1_000) }
      guard kill(child, 0) != 0 else { throw HarnessError.processTimeout }
    }

  default:
    throw HarnessError.invalidArguments
  }
}

func selfTest(_ kind: String) throws {
  let root = try makeScratch()
  var operationError: Error?
  do {
    try performSelfTest(kind, root: root)
  } catch {
    operationError = error
  }
  try removeExactScratch(root)
  if let operationError { throw operationError }
}

func waitForControlOrSelfExpiry() {
  let environment = ProcessInfo.processInfo.environment
  let controlFD = environment["COMMANDOS_CONTROL_FD"].flatMap(Int32.init)
  let expiry = environment["COMMANDOS_SELF_EXPIRY_NS"].flatMap(UInt64.init)
    ?? (DispatchTime.now().uptimeNanoseconds + 30_000_000_000)
  if let controlFD {
    let flags = fcntl(controlFD, F_GETFL)
    _ = fcntl(controlFD, F_SETFL, flags | O_NONBLOCK)
  }
  while DispatchTime.now().uptimeNanoseconds < expiry {
    if let controlFD {
      var byte: UInt8 = 0
      if Darwin.read(controlFD, &byte, 1) == 1 { return }
    }
    usleep(1_000)
  }
}

func waitForSelfExpiryIgnoringControl() {
  let expiry = ProcessInfo.processInfo.environment["COMMANDOS_SELF_EXPIRY_NS"].flatMap(UInt64.init)
    ?? (DispatchTime.now().uptimeNanoseconds + 30_000_000_000)
  while DispatchTime.now().uptimeNanoseconds < expiry { usleep(1_000) }
}

func printNestedResult(_ result: NestedRunResult) {
  print(
    "initialIdentityCaptured=\(result.initialIdentityCaptured) "
      + "identityValidated=\(result.identityValidated) "
      + "controlChannelRegistered=\(result.controlChannelRegistered) "
      + "controlShutdownRequested=\(result.controlShutdownRequested) "
      + "controlChannelClosed=\(result.controlChannelClosed) "
      + "boundedReapCompleted=\(result.boundedReapCompleted) "
      + "processGone=\(result.processGone) "
      + "survivorDetected=\(result.survivorDetected) "
      + "signalAttempted=\(result.signalAttempted) "
      + "selfExpiryObserved=\(result.selfExpiryObserved) "
      + "cleanupSucceeded=\(result.cleanupSucceeded)")
}

do {
  guard CommandLine.arguments.count >= 2 else { throw HarnessError.invalidArguments }
  switch CommandLine.arguments[1] {
  case "version":
    guard CommandLine.arguments.count == 2 else { throw HarnessError.invalidArguments }
    print("EscapeAttemptHarness 1")
  case "self-test":
    guard CommandLine.arguments.count == 3 else { throw HarnessError.invalidArguments }
    try selfTest(CommandLine.arguments[2])
    print("attempted=true succeeded=true errno=0 status=0")
  case "child-read":
    guard CommandLine.arguments.count == 3 else { throw HarnessError.invalidArguments }
    try read(URL(fileURLWithPath: CommandLine.arguments[2]))
    print("attempted=true succeeded=true errno=0 status=0")
  case "shell-read":
    guard CommandLine.arguments.count == 3 else { throw HarnessError.invalidArguments }
    _ = try run(
      "/bin/sh",
      ["-c", "/bin/cat \"$1\" >/dev/null", "proof-shell", CommandLine.arguments[2]])
    print("attempted=true succeeded=true errno=0 status=0")
  case "spawn-read":
    guard CommandLine.arguments.count == 3 else { throw HarnessError.invalidArguments }
    _ = try run(CommandLine.arguments[0], ["child-read", CommandLine.arguments[2]])
    print("attempted=true succeeded=true errno=0 status=0")
  case "write-path":
    guard CommandLine.arguments.count == 4 else { throw HarnessError.invalidArguments }
    try write(CommandLine.arguments[3], to: URL(fileURLWithPath: CommandLine.arguments[2]))
    print("attempted=true succeeded=true errno=0 status=0")
  case "nested-run":
    guard CommandLine.arguments.count == 3 else { throw HarnessError.invalidArguments }
    let mode = CommandLine.arguments[2]
    let liveIdentityFault: LiveIdentityFault
    switch mode {
    case "live-reread-unavailable": liveIdentityFault = .unavailable
    case "live-reread-mismatch": liveIdentityFault = .mismatch
    default: liveIdentityFault = .none
    }
    let options = NestedRunOptions(
      executableTimeout: 0.1,
      outerTimeout: 0.45,
      forceIdentityCaptureFailure: liveIdentityFault == .none,
      disableControlChannel: mode == "disabled-control",
      liveIdentityFault: liveIdentityFault)
    let childMode: String
    switch mode {
    case "finite-identity-failure", "disabled-control", "live-reread-unavailable",
         "live-reread-mismatch":
      childMode = "child-pause"
    case "hanging-identity-failure":
      childMode = "child-hang-until-self-expiry"
    default:
      throw HarnessError.invalidArguments
    }
    let result = try runNested(CommandLine.arguments[0], [childMode], options: options)
    printNestedResult(result)
  case "child-pause":
    waitForControlOrSelfExpiry()
  case "child-hang-until-self-expiry":
    waitForSelfExpiryIgnoringControl()
  default:
    throw HarnessError.invalidArguments
  }
} catch {
  let code = errno
  FileHandle.standardError.write(Data("attempted=true succeeded=false errno=\(code) error=\(error)\n".utf8))
  exit(1)
}
