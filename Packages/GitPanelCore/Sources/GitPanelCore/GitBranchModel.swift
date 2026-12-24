import Foundation

/// One local branch, as reported by `GitCommand.branchList()`.
public struct GitBranch: Equatable, Sendable, Identifiable {
  public let name: String
  public let isCurrent: Bool
  public var id: String { name }

  public init(name: String, isCurrent: Bool) {
    self.name = name
    self.isCurrent = isCurrent
  }
}
