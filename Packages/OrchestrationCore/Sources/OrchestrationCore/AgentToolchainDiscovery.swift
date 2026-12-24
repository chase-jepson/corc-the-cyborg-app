import SessionAllocation

/// Pure helpers the app layer uses to build THIS Mac's `AgentToolchain` from what is actually installed.
/// The filesystem is a predicate seam, so nothing here touches disk. A missing binary resolves to "" and
/// a missing account is dropped — `AgentLaunchResolver` then fails closed instead of launching a CLI that
/// is not there, or creating a config home for an account this Mac does not have.
public enum AgentToolchainDiscovery {
  /// The first candidate path that passes `isExecutable`, or "" when none do.
  public static func firstExecutable(in candidates: [String], isExecutable: (String) -> Bool) -> String {
    candidates.first(where: isExecutable) ?? ""
  }

  /// `<nvmNodeRoot>/<version>/bin/<binaryName>` for each nvm node-version directory, newest version
  /// first by numeric comparison (v24.21.0 before v24.3.0). Entries that are not `vX.Y.Z` are skipped.
  public static func nvmCandidates(
    nodeVersionDirectories: [String], nvmNodeRoot: String, binaryName: String
  ) -> [String] {
    nodeVersionDirectories
      .compactMap { name in nodeVersion(name).map { (name: name, version: $0) } }
      .sorted { $1.version.lexicographicallyPrecedes($0.version) }
      .map { "\(nvmNodeRoot)/\($0.name)/bin/\(binaryName)" }
  }

  /// Only the accounts whose config home exists on this Mac.
  public static func existingHomes(
    _ homes: [Workspace: String], exists: (String) -> Bool
  ) -> [Workspace: String] {
    homes.filter { exists($0.value) }
  }

  private static func nodeVersion(_ directoryName: String) -> [Int]? {
    guard directoryName.hasPrefix("v") else { return nil }
    let parts = directoryName.dropFirst().split(separator: ".").compactMap { Int($0) }
    return parts.count == 3 ? parts : nil
  }
}

extension AgentToolchain {
  /// The accounts that can launch `provider` on this Mac, in `Workspace.allCases` order. Empty when the
  /// provider's binary is missing — the launch pickers show only these.
  public func workspaces(for provider: Provider) -> [Workspace] {
    let (executable, homes) =
      provider == .claude
      ? (claudeExecutablePath, claudeConfigDirByWorkspace)
      : (codexExecutablePath, codexHomeByWorkspace)
    guard !executable.isEmpty else { return [] }
    return Workspace.allCases.filter { homes[$0] != nil }
  }
}
