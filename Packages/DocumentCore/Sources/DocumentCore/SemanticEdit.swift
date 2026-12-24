import Foundation

/// Task 7b — the semantic-edit contract, byte-exact with the spec binding contract (spec lines
/// 445-463). A `SemanticEdit` names the document revision it was authored against
/// (`expectedRevision`), the node it targets (`nodeID`), and the operation to apply. All persisted
/// offsets are UTF-8 byte offsets into the exact source revision (spec line 473, P-2); conversion to
/// TextKit/UTF-16 ranges happens only at the view boundary (`TextKitOffsetBridge`).

public struct SourceRange: Codable, Sendable, Equatable {
  public let startUTF8Offset: Int
  public let endUTF8Offset: Int

  public init(startUTF8Offset: Int, endUTF8Offset: Int) {
    self.startUTF8Offset = startUTF8Offset
    self.endUTF8Offset = endUTF8Offset
  }
}

public enum Operation: Codable, Sendable, Equatable {
  case replaceText(range: SourceRange, text: String)
  case setTaskChecked(Bool)
  case insertParagraph(afterNodeID: String, text: String)
}

public struct SemanticEdit: Codable, Sendable, Equatable {
  public let documentID: UUID
  public let expectedRevision: String
  public let nodeID: String
  public let operation: Operation

  public init(documentID: UUID, expectedRevision: String, nodeID: String, operation: Operation) {
    self.documentID = documentID
    self.expectedRevision = expectedRevision
    self.nodeID = nodeID
    self.operation = operation
  }
}
