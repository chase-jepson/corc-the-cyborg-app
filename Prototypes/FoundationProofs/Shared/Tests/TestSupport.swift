import Foundation

enum TestSupport {
  enum ProtectedValueCategory {
    case accountIdentifier
    case ownerHomeRoot
  }

  struct ProtectedValueFixture {
    let name: String
    let category: ProtectedValueCategory
    let value: String
  }

  struct OwnerHomeRootFixture {
    let name: String
    let rawValue: String
    let escapedValue: String

    var representations: [ProtectedValueFixture] {
      [
        ProtectedValueFixture(
          name: name + "-raw",
          category: .ownerHomeRoot,
          value: rawValue
        ),
        ProtectedValueFixture(
          name: name + "-escaped",
          category: .ownerHomeRoot,
          value: escapedValue
        ),
      ]
    }
  }

  static let repositoryRoot: URL = {
    var url = URL(fileURLWithPath: #filePath)
    for _ in 0..<5 {
      url.deleteLastPathComponent()
    }
    return url
  }()

  static func fixture(named name: String) throws -> Data {
    let url =
      repositoryRoot
      .appendingPathComponent("Prototypes/FoundationProofs/Shared/TestFixtures")
      .appendingPathComponent(name)
    return try Data(contentsOf: url)
  }

  static func syntheticHomePath() -> String {
    syntheticMacOSHomeRoot() + "/project"
  }

  static func syntheticWindowsHomePath() -> String {
    syntheticWindowsHomeRoot() + "\\project"
  }

  static func protectedValueMatrix() -> [ProtectedValueFixture] {
    let accountFixtures = ["acct", "org", "account", "user"].map { prefix in
      ProtectedValueFixture(
        name: prefix + "-identifier",
        category: .accountIdentifier,
        value: prefix + "_" + String(repeating: "7", count: 12)
      )
    }
    return accountFixtures + exactOwnerHomeRoots().flatMap(\.representations)
  }

  static func exactOwnerHomeRoots() -> [OwnerHomeRootFixture] {
    let macOS = syntheticMacOSHomeRoot()
    let unix = syntheticUnixHomeRoot()
    let windowsRoots = [
      ("windows-home-root", "Users"),
      ("windows-lowercase-home-root", "users"),
      ("windows-mixed-case-home-root", "uSeRs"),
    ].map { name, usersDirectory in
      let value = syntheticWindowsHomeRoot(usersDirectory: usersDirectory)
      return OwnerHomeRootFixture(
        name: name,
        rawValue: value,
        escapedValue: value.replacingOccurrences(of: "\\", with: "\\\\")
      )
    }
    return [
      OwnerHomeRootFixture(
        name: "macos-home-root",
        rawValue: macOS,
        escapedValue: macOS.replacingOccurrences(of: "/", with: "\\/")
      ),
      OwnerHomeRootFixture(
        name: "unix-home-root",
        rawValue: unix,
        escapedValue: unix.replacingOccurrences(of: "/", with: "\\/")
      ),
    ] + windowsRoots
  }

  static func exactRootDelimiters() -> [(name: String, suffix: String)] {
    [
      ("quote", "\""),
      ("comma", ","),
      ("space", " "),
      ("end-of-line", "\nnext-line"),
      ("end-of-file", ""),
    ]
  }

  static func benignProtectedValueAdjacentTextControls() -> [String] {
    [
      benignFoundationBranchStatus(),
      "Users/fixture-owner",
      "home/fixture-owner",
      "C-Users-fixture-owner",
    ]
  }

  static func benignFoundationBranchStatus() -> String {
    "## foundation/ta" + "sk-" + "01-proof-harness...origin/main [ahead 7]"
  }

  static func benignProviderIdentifiers() -> [(name: String, value: String)] {
    [
      ("org-settings", "org" + "_" + "settings"),
      ("acct-preferences", "acct" + "_" + "preferences"),
      ("account-preferences", "account" + "_" + "preferences"),
      ("user-preferences", "user" + "_" + "preferences"),
    ]
  }

  private static func syntheticMacOSHomeRoot() -> String {
    ["", "Users", "fixture-owner"].joined(separator: "/")
  }

  private static func syntheticUnixHomeRoot() -> String {
    ["", "home", "fixture-owner"].joined(separator: "/")
  }

  private static func syntheticWindowsHomeRoot() -> String {
    syntheticWindowsHomeRoot(usersDirectory: "Users")
  }

  private static func syntheticWindowsHomeRoot(usersDirectory: String) -> String {
    ["C:", usersDirectory, "fixture-owner"].joined(separator: "\\")
  }

  static func syntheticToken() -> String {
    "gh" + "p_" + String(repeating: "A", count: 24)
  }

  static func syntheticTokens() -> [(name: String, value: String)] {
    let gitHubTokens = ["p", "o", "u", "s", "r"].map { family in
      (
        name: "github-" + family,
        value: "gh" + family + "_" + String(repeating: "B", count: 24)
      )
    }
    let slackTokens = ["b", "a", "p", "r", "s"].map { family in
      (
        name: "slack-" + family,
        value: "xox" + family + "-" + String(repeating: "D", count: 20)
      )
    }
    return [
      (
        name: "github-fine-grained",
        value: "github" + "_pat_" + String(repeating: "A", count: 24)
      )
    ] + gitHubTokens + [
      (
        name: "gitlab",
        value: "gl" + "pat-" + String(repeating: "C", count: 20)
      )
    ] + slackTokens + [
      (
        name: "provider-key",
        value: "s" + "k-" + String(repeating: "E", count: 20)
      ),
      (
        name: "provider-project-key",
        value: "s" + "k-" + "proj-" + String(repeating: "F", count: 20)
      ),
      (
        name: "bearer",
        value: "Bear" + "er " + String(repeating: "G", count: 20)
      ),
    ]
  }

  static func syntheticPrivateKeyHeader() -> String {
    "-----BEGIN " + "OPENSSH PRIVATE KEY-----"
  }
}
