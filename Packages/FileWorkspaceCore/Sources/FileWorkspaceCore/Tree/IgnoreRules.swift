/// Names skipped when enumerating a directory into a `FileNode` tree.
public struct IgnoreRules: Sendable, Equatable {
  public let ignoredNames: Set<String>

  public init(ignoredNames: Set<String>) {
    self.ignoredNames = ignoredNames
  }

  public static let `default` = IgnoreRules(ignoredNames: [
    ".git", ".build", ".swiftpm", "node_modules", "DerivedData", ".DS_Store",
  ])

  public func isIgnored(_ name: String) -> Bool {
    ignoredNames.contains(name)
  }
}
