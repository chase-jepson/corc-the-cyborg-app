import Foundation

/// The v0 mailbox's name-only address. v1 routes on `AgentID` through `AgentAddressBook`; this type
/// routes nothing. It stays only because the App's offline status line
/// (`OrchestrationBridgeService.swift`) still names it, until I1a removes that line (A18d).
public struct SessionAddress: Codable, Sendable, Equatable, Hashable {
  public let name: String

  public init(_ name: String) {
    self.name = name
  }
}
