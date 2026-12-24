import Foundation

/// Fail-closed errors from `AgentSessionDescriptorStore.load()`. A missing file is NOT an error (fresh
/// install / nothing launched yet) — these cover a file that exists but cannot be trusted.
public enum AgentSessionDescriptorStoreError: Error, Equatable, Sendable {
  /// The file exists but its bytes could not be read, or could not be decoded as the envelope shape at
  /// all (truncated write, non-JSON content, wrong top-level shape). The reason string is diagnostic
  /// only — never matched on.
  case corruptData(String)
  /// The file decoded cleanly but carries a schema version this build does not understand (a newer
  /// build wrote it). Refusing to guess — surfaced so a caller can tell Chase rather than silently
  /// dropping his saved launch intents.
  case unsupportedSchemaVersion(Int)
}

/// On-disk envelope: a schema version alongside the descriptor list, so a future format change can be
/// detected instead of silently misparsed.
private struct AgentSessionDescriptorEnvelope: Codable {
  let schemaVersion: Int
  let descriptors: [AgentSessionDescriptor]
}

/// Persists launched agents' launch INTENT (see `AgentSessionDescriptor`) so the app can offer to
/// relaunch them next time it opens. Fail-closed on read: corrupt or unrecognized-schema content throws
/// rather than silently returning an empty/partial list or crashing — losing Chase's saved sessions
/// without telling him would be worse than a visible error. Not testable via a Codable round trip alone
/// because the corrupt/version-mismatch paths matter as much as the happy path — see
/// `AgentSessionDescriptorStoreTests`.
public struct AgentSessionDescriptorStore: Sendable {
  /// v2 (2026-09-24) added `AgentSessionDescriptor.conversation`; v3 (2026-09-27) added `worktree`;
  /// v4 (2026-09-27) added `worktreeRemovedAt`; v5 (2026-10-07, core-three I1a) added `agentID`,
  /// `generation` and `rotationOptOut`. Older files still load — their descriptors take each newer
  /// field's default — and are rewritten as the current version on the next save. An older build
  /// refuses a newer file instead of re-saving it without the fields it doesn't know (a v3 build would
  /// drop the removal marks and could hand a removed copy's folder to a new agent; a v4 build would
  /// drop every agent's identity).
  public static let currentSchemaVersion = 5
  public static let readableSchemaVersions = 1...currentSchemaVersion

  public let fileURL: URL

  public init(fileURL: URL) {
    self.fileURL = fileURL
  }

  /// Loads the persisted descriptor list. No file yet -> `[]` (the normal first-run state, not an
  /// error). A file that exists but is unreadable or fails to decode -> `.corruptData`. A file that
  /// decodes but carries a schema newer than this build reads -> `.unsupportedSchemaVersion`.
  public func load() throws -> [AgentSessionDescriptor] {
    guard FileManager.default.fileExists(atPath: fileURL.path) else { return [] }
    guard let data = FileManager.default.contents(atPath: fileURL.path) else {
      throw AgentSessionDescriptorStoreError.corruptData("unreadable file at \(fileURL.path)")
    }
    let envelope: AgentSessionDescriptorEnvelope
    do {
      envelope = try JSONDecoder().decode(AgentSessionDescriptorEnvelope.self, from: data)
    } catch {
      throw AgentSessionDescriptorStoreError.corruptData(String(describing: error))
    }
    guard Self.readableSchemaVersions.contains(envelope.schemaVersion) else {
      throw AgentSessionDescriptorStoreError.unsupportedSchemaVersion(envelope.schemaVersion)
    }
    return envelope.descriptors
  }

  /// Replaces the full persisted list with `descriptors`. Atomic write (mirrors the WS-C editor
  /// write-guard lesson) so a crash mid-save can never leave a truncated file that `load()` would then
  /// have to reject as corrupt.
  public func save(_ descriptors: [AgentSessionDescriptor]) throws {
    let envelope = AgentSessionDescriptorEnvelope(
      schemaVersion: Self.currentSchemaVersion, descriptors: descriptors)
    let data = try JSONEncoder().encode(envelope)
    try data.write(to: fileURL, options: .atomic)
  }
}
