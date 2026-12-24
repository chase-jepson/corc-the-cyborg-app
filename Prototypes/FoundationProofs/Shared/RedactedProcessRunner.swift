import Foundation

public struct RedactedProcessRequest: Sendable, Equatable {
  public let executable: String
  public let arguments: [String]
  public let environment: [String: String]
  public let workingDirectory: String?
  /// A wall-clock bound. If the child is still running after this many seconds it is force-killed
  /// (SIGKILL) so a hung child can never block the caller (and any repeat gate) forever. `nil`
  /// (default) waits indefinitely, preserving the original behavior.
  public let timeout: TimeInterval?

  public init(
    executable: String,
    arguments: [String],
    environment: [String: String],
    workingDirectory: String?,
    timeout: TimeInterval? = nil
  ) {
    self.executable = executable
    self.arguments = arguments
    self.environment = environment
    self.workingDirectory = workingDirectory
    self.timeout = timeout
  }
}

public struct RedactedProcessRecord: Sendable, Equatable {
  public let executable: String
  public let arguments: [String]
  public let environmentNames: [String]
  public let workingDirectory: String?
}

/// Why a spawned process ended: a normal `exit(code)` or an uncaught signal. Distinguishing these
/// lets a caller confirm a process was signalled (e.g. SIGKILL) rather than merely exiting with a
/// status that happens to equal a signal number.
public enum ProcessTerminationReason: Sendable, Equatable {
  case exit
  case uncaughtSignal
}

public struct RedactedProcessResult: Sendable, Equatable {
  public let terminationStatus: Int32
  public let terminationReason: ProcessTerminationReason
  public let standardOutput: String
  public let standardError: String
  public let record: RedactedProcessRecord
}

public enum RedactedProcessRunnerError: Error, Equatable, Sendable {
  case environmentNameNotAllowed
  case invalidWorkingDirectory(String)
  case processFailedToLaunch(String)
  case undecodableOutput
  case protectedOutput
}

public struct RedactedProcessRunner: Sendable {
  private let allowedEnvironmentNames: Set<String>
  private let pathReplacements: [String: String]

  public init(
    allowedEnvironmentNames: Set<String>,
    pathReplacements: [String: String]
  ) {
    self.allowedEnvironmentNames = allowedEnvironmentNames
    self.pathReplacements = pathReplacements
  }

  public func redactedRecord(for request: RedactedProcessRequest) throws -> RedactedProcessRecord {
    if let disallowedName = request.environment.keys
      .filter({ !allowedEnvironmentNames.contains($0) })
      .sorted()
      .first
    {
      _ = disallowedName
      throw RedactedProcessRunnerError.environmentNameNotAllowed
    }

    let record = RedactedProcessRecord(
      executable: redact(request.executable),
      arguments: request.arguments.map(redact),
      environmentNames: request.environment.keys.sorted(),
      workingDirectory: request.workingDirectory.map(redact)
    )
    guard !containsProtectedValue(record.executable),
      record.arguments.allSatisfy({ !containsProtectedValue($0) }),
      record.environmentNames.allSatisfy({ !containsProtectedValue($0) }),
      !(record.workingDirectory.map(containsProtectedValue) ?? false)
    else {
      throw RedactedProcessRunnerError.protectedOutput
    }
    return record
  }

  public func run(_ request: RedactedProcessRequest) throws -> RedactedProcessResult {
    let record = try redactedRecord(for: request)
    let process = Process()
    let standardOutputPipe = Pipe()
    let standardErrorPipe = Pipe()

    process.executableURL = URL(fileURLWithPath: request.executable)
    process.arguments = request.arguments
    process.environment = request.environment
    process.standardOutput = standardOutputPipe
    process.standardError = standardErrorPipe

    if let workingDirectory = request.workingDirectory {
      var isDirectory: ObjCBool = false
      guard FileManager.default.fileExists(atPath: workingDirectory, isDirectory: &isDirectory),
        isDirectory.boolValue
      else {
        throw RedactedProcessRunnerError.invalidWorkingDirectory(redact(workingDirectory))
      }
      process.currentDirectoryURL = URL(fileURLWithPath: workingDirectory)
    }

    do {
      try process.run()
    } catch {
      throw RedactedProcessRunnerError.processFailedToLaunch(record.executable)
    }

    let standardOutput = DataBox()
    let standardError = DataBox()
    let readers = DispatchGroup()

    readers.enter()
    DispatchQueue.global().async {
      standardOutput.set(standardOutputPipe.fileHandleForReading.readDataToEndOfFile())
      readers.leave()
    }
    readers.enter()
    DispatchQueue.global().async {
      standardError.set(standardErrorPipe.fileHandleForReading.readDataToEndOfFile())
      readers.leave()
    }

    // Bound the wait: if a timeout is set and the child is still running when it elapses, force-kill
    // it so a hung child cannot block the caller (or a repeat gate) indefinitely.
    var watchdog: DispatchWorkItem?
    if let timeout = request.timeout {
      let item = DispatchWorkItem {
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
      }
      DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: item)
      watchdog = item
    }
    process.waitUntilExit()
    watchdog?.cancel()
    readers.wait()

    guard let output = String(data: standardOutput.value, encoding: .utf8),
      let errorOutput = String(data: standardError.value, encoding: .utf8)
    else {
      throw RedactedProcessRunnerError.undecodableOutput
    }

    let redactedOutput = redact(output)
    let redactedErrorOutput = redact(errorOutput)
    guard !containsProtectedValue(redactedOutput), !containsProtectedValue(redactedErrorOutput)
    else {
      throw RedactedProcessRunnerError.protectedOutput
    }

    return RedactedProcessResult(
      terminationStatus: process.terminationStatus,
      terminationReason: process.terminationReason == .uncaughtSignal ? .uncaughtSignal : .exit,
      standardOutput: redactedOutput,
      standardError: redactedErrorOutput,
      record: record
    )
  }

  private func containsProtectedValue(_ value: String) -> Bool {
    ProtectedValueDetector.containsProtectedValue(in: value)
  }

  private func redact(_ value: String) -> String {
    pathReplacements
      .sorted {
        if $0.key.count == $1.key.count {
          return $0.key < $1.key
        }
        return $0.key.count > $1.key.count
      }
      .reduce(value) { result, replacement in
        result.replacingOccurrences(of: replacement.key, with: replacement.value)
      }
  }
}

private final class DataBox: @unchecked Sendable {
  private let lock = NSLock()
  private var data = Data()

  var value: Data {
    lock.withLock { data }
  }

  func set(_ value: Data) {
    lock.withLock {
      data = value
    }
  }
}
