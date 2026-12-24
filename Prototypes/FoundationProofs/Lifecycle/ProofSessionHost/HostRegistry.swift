import Foundation

// The minimal reattachment registry. It persists ONLY what a supervisor needs to re-find and
// re-validate a Session Host: session ID, host PID, process start time, socket path, and the
// Keychain reference for the capability token. The token itself is NEVER stored here (nor in argv
// or the environment); only a reference to its Keychain item is kept.

public struct HostRegistryRecord: Equatable, Codable {
  public let sessionID: String
  public let hostPID: Int32
  public let processStartTime: UInt64
  public let socketPath: String
  public let keychainReference: String

  public init(
    sessionID: String,
    hostPID: Int32,
    processStartTime: UInt64,
    socketPath: String,
    keychainReference: String
  ) {
    self.sessionID = sessionID
    self.hostPID = hostPID
    self.processStartTime = processStartTime
    self.socketPath = socketPath
    self.keychainReference = keychainReference
  }

  public static let allowedKeys: Set<String> = [
    "sessionID", "hostPID", "processStartTime", "socketPath", "keychainReference",
  ]

  public init(from decoder: any Decoder) throws {
    // Reject any key beyond the minimal schema. An extra persisted field fails closed.
    let raw = try decoder.container(keyedBy: AnyRegistryKey.self)
    guard Set(raw.allKeys.map(\.stringValue)) == HostRegistryRecord.allowedKeys else {
      throw HostRegistryError.unexpectedSchema
    }
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      sessionID: try container.decode(String.self, forKey: .sessionID),
      hostPID: try container.decode(Int32.self, forKey: .hostPID),
      processStartTime: try container.decode(UInt64.self, forKey: .processStartTime),
      socketPath: try container.decode(String.self, forKey: .socketPath),
      keychainReference: try container.decode(String.self, forKey: .keychainReference)
    )
  }
}

public enum HostRegistryError: Error, Equatable {
  case unexpectedSchema
}

private struct AnyRegistryKey: CodingKey {
  let stringValue: String
  let intValue: Int?
  init?(stringValue: String) {
    self.stringValue = stringValue
    self.intValue = nil
  }
  init?(intValue: Int) {
    self.stringValue = String(intValue)
    self.intValue = intValue
  }
}

public enum HostRegistry {
  /// Encode a record deterministically.
  public static func encode(_ record: HostRegistryRecord) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    return try encoder.encode(record)
  }

  /// Decode and re-validate a record's schema. Unknown keys fail closed.
  public static func decode(_ data: Data) throws -> HostRegistryRecord {
    try JSONDecoder().decode(HostRegistryRecord.self, from: data)
  }
}
