import Foundation

public enum ProofLocalPrerequisite: String, Codable, Sendable, CaseIterable {
  case providerUsage = "provider-usage"
  case signing
  case keychain = "Keychain"
  case destructiveProcess = "destructive-process"
  case cloudKit = "CloudKit"
}

public struct ProofCaseDescriptor: Codable, Sendable, Equatable {
  public let proofID: String
  public let scheme: String
  public let localPrerequisites: Set<ProofLocalPrerequisite>
  public let confirmationFlag: String?

  public init(
    proofID: String,
    scheme: String,
    localPrerequisites: Set<ProofLocalPrerequisite>,
    confirmationFlag: String?
  ) {
    self.proofID = proofID
    self.scheme = scheme
    self.localPrerequisites = localPrerequisites
    self.confirmationFlag = confirmationFlag
  }
}
