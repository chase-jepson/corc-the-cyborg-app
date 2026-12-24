import Foundation

// A strict, transport-free release manifest plus the pure decision logic that gates an update. No
// Sparkle import here so the test target can exercise the decisions directly.

public struct ReleaseManifest: Equatable {
  public let version: String
  public let minimumProtocolVersion: Int
  public let minimumSchemaVersion: Int
  public let archiveSHA256: String
  public let edSignature: String
  public let helperLayout: [String]

  public init(
    version: String,
    minimumProtocolVersion: Int,
    minimumSchemaVersion: Int,
    archiveSHA256: String,
    edSignature: String,
    helperLayout: [String]
  ) {
    self.version = version
    self.minimumProtocolVersion = minimumProtocolVersion
    self.minimumSchemaVersion = minimumSchemaVersion
    self.archiveSHA256 = archiveSHA256
    self.edSignature = edSignature
    self.helperLayout = helperLayout
  }

  static let allowedKeys: Set<String> = [
    "version", "minimumProtocolVersion", "minimumSchemaVersion", "archiveSHA256", "edSignature",
    "helperLayout",
  ]

  /// Strictly decode a manifest, rejecting unknown keys and wrong types.
  public static func decode(_ data: Data) throws -> ReleaseManifest {
    guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      throw ReleaseManifestError.malformed
    }
    // MUTATION POINT A (strict unknown-key rejection): any key beyond the schema fails closed.
    guard Set(object.keys) == allowedKeys else {
      throw ReleaseManifestError.unexpectedSchema
    }
    guard
      let version = object["version"] as? String,
      let minProto = object["minimumProtocolVersion"] as? Int,
      let minSchema = object["minimumSchemaVersion"] as? Int,
      let archive = object["archiveSHA256"] as? String,
      let signature = object["edSignature"] as? String,
      let layout = object["helperLayout"] as? [String]
    else {
      throw ReleaseManifestError.malformed
    }
    return ReleaseManifest(
      version: version,
      minimumProtocolVersion: minProto,
      minimumSchemaVersion: minSchema,
      archiveSHA256: archive,
      edSignature: signature,
      helperLayout: layout
    )
  }
}

public enum ReleaseManifestError: Error, Equatable {
  case malformed
  case unexpectedSchema
}

public enum ReleaseRejectionReason: String, Equatable {
  case unsignedArchive = "unsigned-archive"
  case tamperedSignature = "tampered-signature"
  case wrongHash = "wrong-hash"
  case staleMinCompat = "stale-min-compat"
}

public enum ReleaseDecision: Equatable {
  case install
  case reject(ReleaseRejectionReason)
}

public enum ReleaseGate {
  /// Decide whether a staged update installs. Never install an unsigned, tampered, wrong-hash, or
  /// incompatible archive; each rejection carries a stable reason.
  public static func evaluate(
    manifest: ReleaseManifest,
    actualArchiveSHA256: String,
    signatureValid: Bool,
    peerProtocolVersion: Int,
    peerSchemaVersion: Int
  ) -> ReleaseDecision {
    // MUTATION POINT B (never install a bad archive): reject unsigned, tampered, wrong-hash, and
    // incompatible archives, each with a stable reason; only a fully valid archive installs.
    if manifest.edSignature.isEmpty {
      return .reject(.unsignedArchive)
    }
    if !signatureValid {
      return .reject(.tamperedSignature)
    }
    if manifest.archiveSHA256 != actualArchiveSHA256 {
      return .reject(.wrongHash)
    }
    if manifest.minimumProtocolVersion > peerProtocolVersion
      || manifest.minimumSchemaVersion > peerSchemaVersion
    {
      return .reject(.staleMinCompat)
    }
    return .install
  }
}

public enum UpdateSafePoint {
  /// It is only safe to install when no mutating command is in flight and the host is at a durable
  /// safe point (its fixture quiescent).
  public static func isSafeToInstall(pendingMutations: Int, hostAtSafePoint: Bool) -> Bool {
    // MUTATION POINT C (safe-point wait): install only with no in-flight mutation and a quiescent host.
    return pendingMutations == 0 && hostAtSafePoint
  }
}
