import CoreFoundation
import Darwin
import Foundation

/// Where Codex keeps an account's sign-in (R16, Chase 2026-10-02): its `cli_auth_credentials_store`
/// setting in codex-cli 0.157.1 — "file" (the sign-in file in `CODEX_HOME`), "keyring", "auto" (the
/// keyring first, then the file) or "ephemeral" (memory only). Not set means "file": Codex's packaged
/// defaults say so, and a scratch home with no setting reads its sign-in from the file (lane probe,
/// 2026-10-02).
///
/// Only a store that is certainly "file" is `.file`. `codex login status` on a keyring store reads the
/// system keyring, which can show a Keychain dialog (A12), and on "ephemeral" it ignores the file. So
/// anything else — another value, or a setting Corc cannot read for sure — is `.other`.
public enum CodexCredentialStore: Sendable, Equatable {
  case file
  case other

  /// What reading one config file gave.
  public enum ConfigFile: Sendable, Equatable {
    case missing
    case text(String)
    /// There, but not a readable UTF-8 regular file of at most `configByteLimit` bytes.
    case unreadable
  }

  /// The setting's name, the same in every layer Codex reads.
  static let settingName = "cli_auth_credentials_store"
  /// The account's own config, in its `CODEX_HOME`. Codex 0.157.1 reads no other per-account file
  /// unless it is started with `--profile`, which the check never passes.
  static let userConfigName = "config.toml"
  /// The system-wide files codex-cli 0.157.1 also reads (its binary names them): config, legacy managed
  /// config and requirements. They are not parsed: one that names the setting, or that is there but
  /// cannot be read, makes the store `.other`.
  static let systemConfigPaths = [
    "/etc/codex/config.toml", "/etc/codex/managed_config.toml", "/etc/codex/requirements.toml",
  ]
  /// Codex's managed-preferences domain (MDM) and its two keys, each a whole TOML file in base64. Either
  /// one present makes the store `.other`: Corc does not decode them.
  static let managedPreferencesDomain = "com.openai.codex"
  static let managedPreferenceKeys = ["config_toml_base64", "requirements_toml_base64"]
  /// A real config is a few KB; a larger file is not read at all.
  static let configByteLimit = 1 << 20

  /// The store for the account at `codexHome`, read now. Only the one setting is looked for: nothing
  /// else in any file is kept.
  public static func read(
    codexHome: String, readFile: (String) -> ConfigFile = readConfig(atPath:),
    hasManagedPreferences: () -> Bool = hasManagedPreferences
  ) -> CodexCredentialStore {
    for path in systemConfigPaths {
      switch readFile(path) {
      case .missing: continue
      case .unreadable: return .other
      case .text(let text): if text.contains(settingName) { return .other }
      }
    }
    if hasManagedPreferences() { return .other }
    switch readFile((codexHome as NSString).appendingPathComponent(userConfigName)) {
    case .missing: return .file
    case .unreadable: return .other
    case .text(let text): return store(inUserConfig: text)
    }
  }

  /// The store an account's `config.toml` sets: `.file` when no line names the setting, or when exactly
  /// one does and it is a plain top-level `cli_auth_credentials_store = "file"` (or `'file'`), with at
  /// most a comment after it. Any other mention — in a table, quoted, inside another value, twice — is
  /// `.other`. A line that starts with `#` is a comment, and never a setting.
  static func store(inUserConfig text: String) -> CodexCredentialStore {
    var isInTable = false
    var value: Substring?
    var mentions = 0
    for line in text.split(omittingEmptySubsequences: true, whereSeparator: \.isNewline) {
      let trimmed = line.drop(while: isBlank)
      if trimmed.hasPrefix("#") { continue }
      // A table header, or (read the safe way) a line of a value that starts like one.
      if trimmed.hasPrefix("[") { isInTable = true }
      guard trimmed.contains(settingName) else { continue }
      mentions += 1
      guard !isInTable, let plain = plainValue(trimmed) else { return .other }
      value = plain
    }
    guard mentions <= 1 else { return .other }
    return value == nil || value == "file" ? .file : .other
  }

  /// The value of a plain `cli_auth_credentials_store = "value"` line (a one-line basic or literal string
  /// of lowercase letters, then blanks and at most a comment); nil for any other form.
  private static func plainValue(_ line: Substring) -> Substring? {
    guard line.hasPrefix(settingName) else { return nil }
    var rest = line.dropFirst(settingName.count).drop(while: isBlank)
    guard rest.first == "=" else { return nil }
    rest = rest.dropFirst().drop(while: isBlank)
    guard let quote = rest.first, quote == "\"" || quote == "'" else { return nil }
    rest = rest.dropFirst()
    let value = rest.prefix { $0.isASCII && $0.isLowercase }
    rest = rest.dropFirst(value.count)
    guard !value.isEmpty, rest.first == quote else { return nil }
    rest = rest.dropFirst().drop(while: isBlank)
    return rest.isEmpty || rest.first == "#" ? value : nil
  }

  private static func isBlank(_ character: Character) -> Bool {
    character == " " || character == "\t"
  }

  /// The file at `path` (a link is followed, as Codex follows it). Non-blocking, so a FIFO put in its
  /// place never stalls the check.
  public static func readConfig(atPath path: String) -> ConfigFile {
    let descriptor = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
    guard descriptor >= 0 else { return errno == ENOENT || errno == ENOTDIR ? .missing : .unreadable }
    defer { close(descriptor) }
    var info = stat()
    guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= configByteLimit else {
      return .unreadable
    }
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 64 * 1024)
    while true {
      let count = Darwin.read(descriptor, &buffer, buffer.count)
      if count < 0, errno == EINTR { continue }
      guard count >= 0 else { return .unreadable }
      guard count > 0 else { break }
      data.append(contentsOf: buffer[..<count])
      // The file grew after `fstat`.
      guard data.count <= configByteLimit else { return .unreadable }
    }
    return String(data: data, encoding: .utf8).map(ConfigFile.text) ?? .unreadable
  }

  /// Whether either managed-preferences key is set for Codex's domain. Read only; nothing is decoded.
  public static func hasManagedPreferences() -> Bool {
    managedPreferenceKeys.contains { key in
      CFPreferencesCopyAppValue(key as CFString, managedPreferencesDomain as CFString) != nil
    }
  }
}
