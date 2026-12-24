import CryptoKit
import Foundation
import LifecycleProtocol
import Sparkle

// `import Sparkle` is intentionally retained though no Sparkle symbol is referenced here: Sparkle 2.9.6
// is linked and embedded into ProofMacApp via project.yml, and the update test asserts the embedded
// framework on disk. The updater-delegate surface was trimmed because nothing instantiated it.
//
// The Sparkle update driver fetches the appcast and archive from a test-owned loopback URL,
// EdDSA-verifies the enclosure against the app's embedded public key, gates the decision through the
// pure ReleaseManifest / ReleaseGate / UpdateSafePoint logic, and — only at a durable safe point —
// installs by swapping the verified v2 bundle over the installed app. Health-check rollback is
// exercised as pure logic in UpdateHealthCheck.swift. Compiled only into ProofMacApp.

enum SparkleUpdateDriver {

  // MARK: - Loopback staged update (real network path, driver-performed install)

  struct StageResult {
    let outcome: String  // "installed" | "rejected" | "deferred" | "failed"
    let reason: String?
    let installedVersion: String?
  }

  /// Fetch the appcast from a loopback URL, parse it, EdDSA-verify the enclosure against the app's
  /// embedded public key, gate the decision, and — only at a safe point — perform the install by
  /// swapping the verified v2 bundle over the installed app (the install-on-quit step Sparkle's UI
  /// installer would perform). No external host is contacted.
  static func stageUpdate(
    appcastURL: URL, installDirectory: URL, publicKeyBase64: String, hostAtSafePoint: Bool,
    pendingMutations: Int
  ) -> StageResult {
    guard let appcastData = synchronousGET(appcastURL) else {
      return StageResult(outcome: "failed", reason: "appcast-fetch", installedVersion: nil)
    }
    let xml = String(decoding: appcastData, as: UTF8.self)
    guard let enclosure = attribute(xml, "url"),
      let signature = attribute(xml, "sparkle:edSignature"),
      let archiveURL = URL(string: enclosure)
    else {
      return StageResult(outcome: "failed", reason: "appcast-parse", installedVersion: nil)
    }
    let minProtocol = intElement(xml, "sparkle:minimumProtocolVersion") ?? 0
    let minSchema = intElement(xml, "sparkle:minimumSchemaVersion") ?? 0
    let version = element(xml, "sparkle:shortVersionString") ?? "0.0.0"

    guard let archiveData = synchronousGET(archiveURL) else {
      return StageResult(outcome: "failed", reason: "archive-fetch", installedVersion: nil)
    }
    let archiveHash = sha256Hex(archiveData)
    let signatureValid = verifyEd(signature: signature, message: archiveData, publicKey: publicKeyBase64)
    let manifest = ReleaseManifest(
      version: version, minimumProtocolVersion: minProtocol, minimumSchemaVersion: minSchema,
      archiveSHA256: archiveHash, edSignature: signature, helperLayout: [])

    let decision = ReleaseGate.evaluate(
      manifest: manifest, actualArchiveSHA256: archiveHash, signatureValid: signatureValid,
      peerProtocolVersion: ProofContractVersion.protocolVersion,
      peerSchemaVersion: ProofContractVersion.schemaVersion)

    switch decision {
    case .reject(let reason):
      return StageResult(outcome: "rejected", reason: reason.rawValue, installedVersion: nil)
    case .install:
      guard UpdateSafePoint.isSafeToInstall(
        pendingMutations: pendingMutations, hostAtSafePoint: hostAtSafePoint)
      else {
        return StageResult(outcome: "deferred", reason: "not-safe-point", installedVersion: nil)
      }
      guard installVerifiedArchive(archiveData, into: installDirectory) else {
        return StageResult(outcome: "failed", reason: "install", installedVersion: nil)
      }
      return StageResult(outcome: "installed", reason: nil, installedVersion: version)
    }
  }

  private static func installVerifiedArchive(_ archive: Data, into installDirectory: URL) -> Bool {
    let temporary = FileManager.default.temporaryDirectory
      .appendingPathComponent("update-\(getpid()).zip")
    do {
      try archive.write(to: temporary)
    } catch {
      return false
    }
    defer { try? FileManager.default.removeItem(at: temporary) }
    // Replace the installed app with the verified v2. Fail closed if the stale bundle cannot be
    // removed — never let ditto merge the new bundle over a surviving old one.
    let installedApp = installDirectory.appendingPathComponent("ProofMacApp.app")
    if FileManager.default.fileExists(atPath: installedApp.path) {
      do {
        try FileManager.default.removeItem(at: installedApp)
      } catch {
        return false
      }
    }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
    process.arguments = ["-x", "-k", temporary.path, installDirectory.path]
    guard (try? process.run()) != nil else { return false }
    process.waitUntilExit()
    return process.terminationStatus == 0
      && FileManager.default.fileExists(atPath: installedApp.path)
  }

  private static func synchronousGET(_ url: URL) -> Data? {
    let semaphore = DispatchSemaphore(value: 0)
    var result: Data?
    let task = URLSession.shared.dataTask(with: url) { data, _, _ in
      result = data
      semaphore.signal()
    }
    task.resume()
    _ = semaphore.wait(timeout: .now() + 15)
    return result
  }

  private static func verifyEd(signature: String, message: Data, publicKey: String) -> Bool {
    guard let sig = Data(base64Encoded: signature), let pk = Data(base64Encoded: publicKey),
      let key = try? Curve25519.Signing.PublicKey(rawRepresentation: pk)
    else { return false }
    return key.isValidSignature(sig, for: message)
  }

  private static func sha256Hex(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }

  private static func attribute(_ xml: String, _ name: String) -> String? {
    guard let range = xml.range(of: "\(name)=\"[^\"]*\"", options: .regularExpression) else {
      return nil
    }
    return String(xml[range]).replacingOccurrences(of: "\(name)=\"", with: "")
      .replacingOccurrences(of: "\"", with: "")
  }

  private static func element(_ xml: String, _ name: String) -> String? {
    guard let range = xml.range(of: "<\(name)>[^<]*</\(name)>", options: .regularExpression) else {
      return nil
    }
    return String(xml[range]).replacingOccurrences(of: "<\(name)>", with: "")
      .replacingOccurrences(of: "</\(name)>", with: "")
  }

  private static func intElement(_ xml: String, _ name: String) -> Int? {
    element(xml, name).flatMap(Int.init)
  }
}
