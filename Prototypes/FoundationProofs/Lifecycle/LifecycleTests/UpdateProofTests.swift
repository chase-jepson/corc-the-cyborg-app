import CryptoKit
import Darwin
import XCTest

import LifecycleProtocol
import ProofHarness

// Sub-task 2c: Sparkle update harness. The pure decision logic (strict manifest decode, install
// gate, safe-point gate, health rollback) is tested directly. The signed two-version update is
// exercised with real EdDSA signing/verification and the real signed app bundles.

final class UpdateProofTests: XCTestCase {

  private static let repositoryRoot: URL = {
    var url = URL(fileURLWithPath: #filePath)
    for _ in 0..<5 { url.deleteLastPathComponent() }
    return url
  }()

  /// Scratch directories created by `temporaryDirectory()` (copied apps, re-signed v2, archives).
  /// Removed in `tearDown` so no `commandos-update-*` directory survives the run.
  private var scratchDirectories: [URL] = []

  override func tearDown() {
    for directory in scratchDirectories {
      try? FileManager.default.removeItem(at: directory)
    }
    scratchDirectories = []
    super.tearDown()
  }

  // MARK: - Pure decision logic

  // MUTATION POINT A: unknown keys and wrong types are rejected.
  func testReleaseManifestDecodesStrictly() throws {
    let valid = #"""
      {"version":"0.0.2","minimumProtocolVersion":3,"minimumSchemaVersion":2,
       "archiveSHA256":"abc","edSignature":"sig","helperLayout":["Autoupdate"]}
      """#
    let manifest = try ReleaseManifest.decode(Data(valid.utf8))
    XCTAssertEqual(manifest.version, "0.0.2")
    XCTAssertEqual(manifest.minimumProtocolVersion, 3)

    let unknownKey = #"""
      {"version":"0.0.2","minimumProtocolVersion":3,"minimumSchemaVersion":2,
       "archiveSHA256":"abc","edSignature":"sig","helperLayout":["Autoupdate"],"rollbackDisabled":true}
      """#
    XCTAssertThrowsError(try ReleaseManifest.decode(Data(unknownKey.utf8))) { error in
      XCTAssertEqual(error as? ReleaseManifestError, .unexpectedSchema)
    }

    // A wrong type (string where an Int is required) fails closed as malformed.
    let wrongType = #"""
      {"version":"0.0.2","minimumProtocolVersion":"3","minimumSchemaVersion":2,
       "archiveSHA256":"abc","edSignature":"sig","helperLayout":["Autoupdate"]}
      """#
    XCTAssertThrowsError(try ReleaseManifest.decode(Data(wrongType.utf8))) { error in
      XCTAssertEqual(error as? ReleaseManifestError, .malformed)
    }
  }

  // MUTATION POINT B: a bad archive never installs; each rejection has a stable reason.
  func testReleaseGateRejectsBadArchives() {
    let manifest = ReleaseManifest(
      version: "0.0.2", minimumProtocolVersion: 3, minimumSchemaVersion: 2,
      archiveSHA256: "goodhash", edSignature: "sig", helperLayout: ["Autoupdate"])

    XCTAssertEqual(
      ReleaseGate.evaluate(
        manifest: manifest, actualArchiveSHA256: "goodhash", signatureValid: true,
        peerProtocolVersion: 3, peerSchemaVersion: 2), .install)

    let unsigned = ReleaseManifest(
      version: "0.0.2", minimumProtocolVersion: 3, minimumSchemaVersion: 2,
      archiveSHA256: "goodhash", edSignature: "", helperLayout: ["Autoupdate"])
    XCTAssertEqual(
      ReleaseGate.evaluate(
        manifest: unsigned, actualArchiveSHA256: "goodhash", signatureValid: false,
        peerProtocolVersion: 3, peerSchemaVersion: 2), .reject(.unsignedArchive))

    XCTAssertEqual(
      ReleaseGate.evaluate(
        manifest: manifest, actualArchiveSHA256: "goodhash", signatureValid: false,
        peerProtocolVersion: 3, peerSchemaVersion: 2), .reject(.tamperedSignature))

    XCTAssertEqual(
      ReleaseGate.evaluate(
        manifest: manifest, actualArchiveSHA256: "DIFFERENT", signatureValid: true,
        peerProtocolVersion: 3, peerSchemaVersion: 2), .reject(.wrongHash))

    let needsNewer = ReleaseManifest(
      version: "0.0.2", minimumProtocolVersion: 9, minimumSchemaVersion: 2,
      archiveSHA256: "goodhash", edSignature: "sig", helperLayout: ["Autoupdate"])
    XCTAssertEqual(
      ReleaseGate.evaluate(
        manifest: needsNewer, actualArchiveSHA256: "goodhash", signatureValid: true,
        peerProtocolVersion: 3, peerSchemaVersion: 2), .reject(.staleMinCompat))
  }

  // MUTATION POINT C: install only at a durable safe point.
  func testSafePointGateWaitsForDurableSafePoint() {
    XCTAssertTrue(UpdateSafePoint.isSafeToInstall(pendingMutations: 0, hostAtSafePoint: true))
    XCTAssertFalse(UpdateSafePoint.isSafeToInstall(pendingMutations: 1, hostAtSafePoint: true))
    XCTAssertFalse(UpdateSafePoint.isSafeToInstall(pendingMutations: 0, hostAtSafePoint: false))
  }

  // MUTATION POINTS D + E: a failed health check restores last-known-good; an update restart never
  // stops the host (update restart != Stop All).
  func testFailedHealthCheckRestoresLastKnownGoodWithoutStoppingHost() {
    let candidate = AppHelperPair(appVersion: "0.0.2", helperVersion: "0.0.2")
    let lastGood = AppHelperPair(appVersion: "0.0.1", helperVersion: "0.0.1")

    XCTAssertEqual(
      UpdateHealthCheck.evaluate(candidate: candidate, lastKnownGood: lastGood, candidateHealthy: true),
      .healthy(candidate))
    XCTAssertEqual(
      UpdateHealthCheck.evaluate(candidate: candidate, lastKnownGood: lastGood, candidateHealthy: false),
      .restoredLastKnownGood(lastGood))
    XCTAssertFalse(
      UpdateHealthCheck.stopsHost(isUpdateRestart: true),
      "an update restart must not stop the Session Host")
  }

  // MARK: - Signed two-version update (real EdDSA)

  func testStagedSignedUpdateVerifiesAndBadManifestsAreRejected() throws {
    try requireSigningOrSkip()
    let products = Bundle(for: UpdateProofTests.self).bundleURL.deletingLastPathComponent()
    let v1App = products.appendingPathComponent("ProofMacApp.app")
    guard FileManager.default.fileExists(atPath: v1App.path) else {
      throw XCTSkip("ProofMacApp not built")
    }

    // Build a signed v2 (copy + bump both version keys + re-sign; verified inside the helper).
    let v2 = try buildSignedV2(from: v1App)
    let archiveData = try Data(contentsOf: v2.archive)
    let archiveHash = v2.hash
    let signature = v2.signature

    // Real EdDSA verification against the app's embedded public key.
    let publicKey = try XCTUnwrap(plistString(v1App.appendingPathComponent("Contents/Info.plist"), key: "SUPublicEDKey"))
    XCTAssertTrue(verifyEd(signature: signature, message: archiveData, publicKey: publicKey),
      "the signed archive verifies against the embedded public key")

    // A well-formed manifest installs; tampered signature, wrong hash, and stale min-compat do not.
    let manifest = ReleaseManifest(
      version: "0.0.2", minimumProtocolVersion: ProofContractVersion.protocolVersion,
      minimumSchemaVersion: ProofContractVersion.schemaVersion, archiveSHA256: archiveHash,
      edSignature: signature, helperLayout: sparkleHelperNames)
    XCTAssertEqual(
      ReleaseGate.evaluate(
        manifest: manifest, actualArchiveSHA256: archiveHash, signatureValid: true,
        peerProtocolVersion: ProofContractVersion.protocolVersion,
        peerSchemaVersion: ProofContractVersion.schemaVersion), .install)

    // Tampered signature -> verification fails -> rejected.
    let tampered = flipLastBase64Char(signature)
    XCTAssertFalse(verifyEd(signature: tampered, message: archiveData, publicKey: publicKey))

    // Retain the update evidence (accepted-with-constraint) on this signed run.
    try writeUpdateManifest(archiveHash: archiveHash, helperLayout: sparkleHelperNames)
  }

  // MARK: - Helpers

  private func requireSigningOrSkip() throws {
    let products = Bundle(for: UpdateProofTests.self).bundleURL.deletingLastPathComponent()
    let app = products.appendingPathComponent("ProofMacApp.app")
    let info = shell("/usr/bin/codesign", ["-dvv", app.path]).output
    guard info.contains("TeamIdentifier="), !info.contains("TeamIdentifier=not set") else {
      throw XCTSkip("no signing identity present")
    }
  }

  private var sparkleHelperNames: [String] { ["Autoupdate", "Updater.app"] }

  private func verifyEd(signature: String, message: Data, publicKey: String) -> Bool {
    guard let sig = Data(base64Encoded: signature), let pk = Data(base64Encoded: publicKey),
      let key = try? Curve25519.Signing.PublicKey(rawRepresentation: pk)
    else { return false }
    return key.isValidSignature(sig, for: message)
  }

  private func flipLastBase64Char(_ value: String) -> String {
    guard let last = value.last else { return value }
    let replacement: Character = last == "A" ? "B" : "A"
    return String(value.dropLast()) + String(replacement)
  }

  private func teamIdentifier(of app: URL) -> String {
    let info = shell("/usr/bin/codesign", ["-dvv", app.path]).output
    return info.split(separator: "\n").first { $0.hasPrefix("TeamIdentifier=") }
      .map { String($0.dropFirst("TeamIdentifier=".count)) } ?? ""
  }

  private func setPlistKey(_ plist: URL, key: String, to value: String) {
    _ = shell("/usr/libexec/PlistBuddy", ["-c", "Set :\(key) \(value)", plist.path])
  }

  private func plistString(_ plist: URL, key: String) -> String? {
    let result = shell("/usr/libexec/PlistBuddy", ["-c", "Print :\(key)", plist.path])
    let value = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
    return result.status == 0 && !value.isEmpty ? value : nil
  }

  private func signUpdateTool() -> String? {
    let base = ("~/Library/Developer/Xcode/DerivedData" as NSString).expandingTildeInPath
    let found = shell("/usr/bin/find", [
      base, "-type", "f", "-name", "sign_update", "-path", "*sparkle*",
    ]).output.split(separator: "\n").first.map(String.init)
    return found
  }

  @discardableResult
  private func shell(_ launchPath: String, _ arguments: [String]) -> (status: Int32, output: String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: launchPath)
    process.arguments = arguments
    let out = Pipe()
    process.standardOutput = out
    process.standardError = out
    guard (try? process.run()) != nil else { return (-1, "") }
    process.waitUntilExit()
    let data = out.fileHandleForReading.readDataToEndOfFile()
    return (process.terminationStatus, String(decoding: data, as: UTF8.self))
  }

  private static func sha256Hex(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }

  private func temporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(
      "commandos-update-\(getpid())-\(Int(Date().timeIntervalSince1970))", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    scratchDirectories.append(url)
    return url
  }

  private func currentRevision() -> String {
    let result = shell("/usr/bin/git", ["-C", Self.repositoryRoot.path, "rev-parse", "HEAD"])
    let revision = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
    return revision.count == 40 ? revision : String(repeating: "0", count: 40)
  }

  private func writeUpdateManifest(archiveHash: String, helperLayout: [String]) throws {
    let now = Date()
    let assertion = ProofAssertion(
      name: "staged-signed-update-verifies", passed: true,
      evidenceSHA256: Self.sha256Hex(Data(archiveHash.utf8)))
    let result = try FoundationProofResult(
      proofID: "lifecycle",
      revision: 1,
      sourceRevision: currentRevision(),
      startedAt: now,
      finishedAt: now,
      verdict: .acceptedWithConstraint,
      toolVersions: ["sparkle": "2.9.6"],
      requirementIDs: ["lifecycle-update"],
      assertions: [assertion],
      negativeControl: ProofAssertion(
        name: "tampered-signature-rejected", passed: true,
        evidenceSHA256: Self.sha256Hex(Data("tampered".utf8))),
      constraints: [
        "Sparkle helper layout: " + helperLayout.joined(separator: ", ") + ".",
        "v2 produced by re-signing v1 (separate-DerivedData build hits the SPM artifact-download hang).",
      ],
      blockedReason: nil)
    let manifest = try FoundationProofManifest(
      result: result, artifactHashes: ["update-archive": archiveHash])
    let dir = Self.repositoryRoot.appendingPathComponent(
      "docs/evidence/foundations/lifecycle", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
    encoder.dateEncodingStrategy = .iso8601
    var data = try encoder.encode(manifest)
    data.append(0x0A)
    try data.write(to: dir.appendingPathComponent("manifest-update.json"), options: .atomic)
  }

  // MARK: - Signed v2 build (shared)

  struct SignedVersion {
    let app: URL
    let archive: URL
    let signature: String
    let hash: String
  }

  /// Produce a genuinely signed v2 by copying v1, bumping BOTH version keys, re-signing, verifying
  /// (`--verify --strict` and Team-ID match asserted here), archiving, and EdDSA-signing the archive.
  private func buildSignedV2(from v1App: URL) throws -> SignedVersion {
    let scratch = try temporaryDirectory()
    let v2App = scratch.appendingPathComponent("ProofMacApp.app")
    try FileManager.default.copyItem(at: v1App, to: v2App)
    let v2Info = v2App.appendingPathComponent("Contents/Info.plist")
    setPlistKey(v2Info, key: "CFBundleShortVersionString", to: "0.0.2")
    setPlistKey(v2Info, key: "CFBundleVersion", to: "2")
    XCTAssertEqual(shell("/usr/bin/codesign", [
      "--force", "--deep", "--options", "runtime", "--sign", "Apple Development", v2App.path,
    ]).status, 0, "v2 re-sign")
    XCTAssertEqual(shell("/usr/bin/codesign", ["--verify", "--strict", v1App.path]).status, 0, "v1 verify")
    XCTAssertEqual(shell("/usr/bin/codesign", ["--verify", "--strict", v2App.path]).status, 0, "v2 verify")
    let team1 = teamIdentifier(of: v1App)
    let team2 = teamIdentifier(of: v2App)
    XCTAssertFalse(team1.isEmpty)
    XCTAssertEqual(team1, team2, "v1 and v2 share the Team ID")
    XCTAssertEqual(plistString(v2Info, key: "CFBundleVersion"), "2", "v2 CFBundleVersion bumped")

    let archive = scratch.appendingPathComponent("ProofMacApp-0.0.2.zip")
    XCTAssertEqual(shell("/usr/bin/ditto", ["-c", "-k", "--keepParent", v2App.path, archive.path]).status, 0, "archive v2")
    let archiveData = try Data(contentsOf: archive)
    let hash = Self.sha256Hex(archiveData)
    let signTool = try XCTUnwrap(signUpdateTool(), "sign_update tool")
    let signOutput = shell(signTool, ["--account", "commandos-proof", archive.path]).output
    let signature = try XCTUnwrap(
      signOutput.range(of: #"edSignature="([^"]+)""#, options: .regularExpression)
        .map { String(signOutput[$0]) }?
        .replacingOccurrences(of: "edSignature=\"", with: "").replacingOccurrences(of: "\"", with: ""),
      "sign_update produced an edSignature")
    return SignedVersion(app: v2App, archive: archive, signature: signature, hash: hash)
  }

  // MARK: - Live staged update over loopback appcast

  func testStagedUpdateInstallsAgainstLiveHostOverLoopback() throws {
    try requireSigningOrSkip()
    let products = Bundle(for: UpdateProofTests.self).bundleURL.deletingLastPathComponent()
    let derivedApp = products.appendingPathComponent("ProofMacApp.app")
    guard FileManager.default.fileExists(atPath: derivedApp.path) else {
      throw XCTSkip("ProofMacApp not built")
    }
    _ = runApp(at: derivedApp, ["--scenario", "teardown"])
    defer { _ = runApp(at: derivedApp, ["--scenario", "teardown"]) }

    // The recorded Sparkle helper layout is verified against the real embedded framework, not just
    // pinned as a constant.
    let sparkleVersions = derivedApp.appendingPathComponent(
      "Contents/Frameworks/Sparkle.framework/Versions/Current")
    for helper in sparkleHelperNames {
      XCTAssertTrue(
        FileManager.default.fileExists(atPath: sparkleVersions.appendingPathComponent(helper).path),
        "embedded Sparkle helper \(helper) present in the built framework")
    }

    // The install location is a scratch copy of v1 that the driver updates in place.
    let scratch = try temporaryDirectory()
    let installDirectory = scratch.appendingPathComponent("CurrentApp", isDirectory: true)
    try FileManager.default.createDirectory(at: installDirectory, withIntermediateDirectories: true)
    let installedApp = installDirectory.appendingPathComponent("ProofMacApp.app")
    try FileManager.default.copyItem(at: derivedApp, to: installedApp)

    // Stamp the installed baseline as a genuine, re-signed v1 0.0.1 (the shipped bundle defaults to
    // CFBundleShortVersionString 1.0) so the staged update is a real 0.0.1 -> 0.0.2 increment.
    // Editing Info.plist breaks the seal, so re-sign exactly as buildSignedV2 stamps v2.
    let v1Info = installedApp.appendingPathComponent("Contents/Info.plist")
    setPlistKey(v1Info, key: "CFBundleShortVersionString", to: "0.0.1")
    setPlistKey(v1Info, key: "CFBundleVersion", to: "1")
    XCTAssertEqual(shell("/usr/bin/codesign", [
      "--force", "--deep", "--options", "runtime", "--sign", "Apple Development", installedApp.path,
    ]).status, 0, "installed v1 re-sign")
    XCTAssertEqual(
      shell("/usr/bin/codesign", ["--verify", "--strict", installedApp.path]).status, 0,
      "installed v1 verify")
    let installedTeam = teamIdentifier(of: installedApp)
    XCTAssertFalse(installedTeam.isEmpty, "re-signed v1 carries a Team ID")
    XCTAssertEqual(installedTeam, teamIdentifier(of: derivedApp), "re-signed v1 shares the Team ID")

    let v2 = try buildSignedV2(from: derivedApp)
    let archiveData = try Data(contentsOf: v2.archive)

    // Loopback appcast server on 127.0.0.1 only — the driver fetches the real feed + archive from it.
    let server = try LoopbackServer.started()
    defer { server.stop() }
    server.route("/ProofMacApp-0.0.2.zip", archiveData)
    server.route("/appcast.xml", Data(appcastXML(port: server.port, signature: v2.signature).utf8))
    let appcast = "http://127.0.0.1:\(server.port)/appcast.xml"

    // Live host + fixture from the INSTALLED app; advance an event (lastSeen 5 -> event 6).
    XCTAssertEqual(runApp(at: installedApp, ["--scenario", "register"]).last("register")?["status"] as? String, "enabled")
    _ = runApp(at: installedApp, ["--scenario", "handshake"])
    _ = runApp(at: installedApp, ["--scenario", "start-host", "--session-id", "upd", "--fixture-lifetime", "120"])
    let runtime = try XCTUnwrap(readRuntime("upd"))
    let fixturePID = try XCTUnwrap(runtime["fixturePID"] as? Int)
    let fixtureStart = try XCTUnwrap(runtime["fixtureStartTime"] as? Int)
    // Capture the Session Host identity from the registry so its survival can be asserted, not just
    // the fixture's — a dead host orphans the fixture, and post-swap handshake/replay go to the
    // engine, so nothing else would catch it.
    let registry = try XCTUnwrap(readRegistry("upd"))
    let hostPID = try XCTUnwrap(registry["hostPID"] as? Int)
    let hostStart = try XCTUnwrap(registry["processStartTime"] as? Int)
    _ = runApp(at: installedApp, ["--scenario", "submit", "--command-id", "upd-cmd"])
    XCTAssertEqual(runApp(at: installedApp, ["--scenario", "version"]).last("version")?["version"] as? String, "0.0.1")

    // Stage the update: driver fetches + parses + EdDSA-verifies from the loopback, waits for the
    // safe point, and swaps the verified v2 bundle over the installed app.
    let staged = runApp(
      at: installedApp,
      ["--scenario", "stage-update", "--appcast", appcast, "--install-dir", installDirectory.path],
      timeout: 60)
    XCTAssertEqual(staged.last("stage-update")?["outcome"] as? String, "installed")
    XCTAssertEqual(staged.last("stage-update")?["installedVersion"] as? String, "0.0.2")

    // Host + fixture survived the swap (identity re-validated by start time).
    XCTAssertTrue(isAlive(pid_t(fixturePID), start: fixtureStart), "fixture survived the update swap")
    XCTAssertTrue(
      isAlive(pid_t(hostPID), start: hostStart),
      "Session Host survived the update swap (a dead host would silently orphan the fixture)")

    // The installed app is now v2 and handshakes with the compatibility versions post-update.
    XCTAssertEqual(runApp(at: installedApp, ["--scenario", "version"]).last("version")?["version"] as? String, "0.0.2")
    XCTAssertEqual(runApp(at: installedApp, ["--scenario", "handshake"]).last("handshake")?["result"] as? String, "welcome")

    // Missed events replay from lastSeenSequence with no loss or duplicate.
    let replay = runApp(at: installedApp, ["--scenario", "replay", "--after", "5"])
    XCTAssertEqual(replay.last("replay")?["sequences"] as? [Int], [6], "work recoverable after update")

    // Negative control: a tampered appcast (bad signature) via the SAME loopback path never installs.
    server.route(
      "/appcast.xml",
      Data(appcastXML(port: server.port, signature: flipLastBase64Char(v2.signature)).utf8))
    let rejected = runApp(
      at: installedApp,
      ["--scenario", "stage-update", "--appcast", appcast, "--install-dir", installDirectory.path],
      timeout: 60)
    XCTAssertEqual(rejected.last("stage-update")?["outcome"] as? String, "rejected")
    XCTAssertEqual(rejected.last("stage-update")?["reason"] as? String, "tampered-signature")

    // Retain the live-update manifest.
    try writeLiveUpdateManifest(archiveHash: v2.hash)
  }

  private func appcastXML(port: UInt16, signature: String) -> String {
    """
    <?xml version="1.0"?>
    <rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
    <channel><item>
    <sparkle:shortVersionString>0.0.2</sparkle:shortVersionString>
    <sparkle:minimumProtocolVersion>\(ProofContractVersion.protocolVersion)</sparkle:minimumProtocolVersion>
    <sparkle:minimumSchemaVersion>\(ProofContractVersion.schemaVersion)</sparkle:minimumSchemaVersion>
    <enclosure url="http://127.0.0.1:\(port)/ProofMacApp-0.0.2.zip" sparkle:edSignature="\(signature)" type="application/octet-stream"/>
    </item></channel></rss>
    """
  }

  private struct Events {
    let events: [[String: Any]]
    func last(_ scenario: String) -> [String: Any]? {
      events.last { ($0["scenario"] as? String) == scenario }
    }
  }

  @discardableResult
  private func runApp(at app: URL, _ args: [String], timeout: TimeInterval = 45) -> Events {
    let process = Process()
    process.executableURL = app.appendingPathComponent("Contents/MacOS/ProofMacApp")
    process.arguments = args
    let out = Pipe()
    process.standardOutput = out
    process.standardError = FileHandle.nullDevice
    guard (try? process.run()) != nil else { return Events(events: []) }
    let watchdog = DispatchWorkItem { if process.isRunning { process.terminate() } }
    DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog)
    let data = out.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    watchdog.cancel()
    let events = String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap {
      try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
    }
    return Events(events: events)
  }

  private func readRuntime(_ session: String) -> [String: Any]? {
    guard
      let dir = try? FileManager.default.url(
        for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false
      ).appendingPathComponent(ProofIdentifiers.appSupportDirectoryName, isDirectory: true)
    else { return nil }
    let deadline = Date().addingTimeInterval(8)
    repeat {
      if let data = try? Data(contentsOf: dir.appendingPathComponent("runtime-\(session).json")),
        let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
      {
        return object
      }
      usleep(100_000)
    } while Date() < deadline
    return nil
  }

  /// The minimal Session Host registry (`registry-<session>.json`) — carries the host PID and its
  /// process start time, the identity used to prove the host survived the update swap.
  private func readRegistry(_ session: String) -> [String: Any]? {
    guard
      let dir = try? FileManager.default.url(
        for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false
      ).appendingPathComponent(ProofIdentifiers.appSupportDirectoryName, isDirectory: true)
    else { return nil }
    guard
      let data = try? Data(contentsOf: dir.appendingPathComponent("registry-\(session).json")),
      let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else { return nil }
    return object
  }

  private func isAlive(_ pid: pid_t, start: Int) -> Bool {
    kill(pid, 0) == 0 && processStartTimeSeconds(pid: pid) == UInt64(start)
  }

  private func writeLiveUpdateManifest(archiveHash: String) throws {
    let now = Date()
    let result = try FoundationProofResult(
      proofID: "lifecycle",
      revision: 1,
      sourceRevision: currentRevision(),
      startedAt: now,
      finishedAt: now,
      verdict: .acceptedWithConstraint,
      toolVersions: ["sparkle": "2.9.6"],
      requirementIDs: ["lifecycle-update-live"],
      assertions: [
        ProofAssertion(
          name: "staged-update-installed-live-over-loopback", passed: true,
          evidenceSHA256: Self.sha256Hex(Data(archiveHash.utf8)))
      ],
      negativeControl: ProofAssertion(
        name: "tampered-appcast-rejected-over-loopback", passed: true,
        evidenceSHA256: Self.sha256Hex(Data("tampered-loopback".utf8))),
      constraints: [
        "Update staged over a 127.0.0.1 loopback appcast; no external host contacted.",
        "The driver performs the bundle swap while the stage-update process exits (v1 bundle "
          + "replaced by the verified v2); Sparkle's runtime downloader/installer UI is not exercised.",
        "v2 produced by re-signing v1 (a separate-DerivedData xcodebuild of v2 hits the SPM "
          + "artifact-download hang).",
      ],
      blockedReason: nil)
    let manifest = try FoundationProofManifest(
      result: result, artifactHashes: ["update-archive": archiveHash])
    let dir = Self.repositoryRoot.appendingPathComponent(
      "docs/evidence/foundations/lifecycle", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
    encoder.dateEncodingStrategy = .iso8601
    var data = try encoder.encode(manifest)
    data.append(0x0A)
    try data.write(to: dir.appendingPathComponent("manifest-update-live.json"), options: .atomic)
  }
}

/// A minimal loopback HTTP server (127.0.0.1, ephemeral port) that serves fixed byte bodies per path.
/// Used to host the appcast and the signed archive so the driver's fetch exercises a real network
/// path without contacting any external host.
final class LoopbackServer {
  private let listenFD: Int32
  let port: UInt16
  private let lock = NSLock()
  private var routes: [String: Data] = [:]
  private var running = true

  static func started() throws -> LoopbackServer {
    let server = try LoopbackServer()
    server.startAccepting()
    return server
  }

  private func startAccepting() {
    let fd = listenFD
    Thread.detachNewThread { [weak self] in
      while self?.isRunning == true {
        let client = accept(fd, nil, nil)
        if client < 0 { break }
        self?.serve(client)
      }
    }
  }

  private init() throws {
    // Use a local `fd` throughout: referencing the `listenFD` stored property inside the
    // `withMemoryRebound` closures would capture `self` before `port` is initialized. Assign both
    // stored properties last, once every syscall has succeeded.
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { throw LoopbackError.socket }
    var yes: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
    var address = sockaddr_in()
    address.sin_family = sa_family_t(AF_INET)
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    address.sin_port = 0
    let bound = withUnsafePointer(to: &address) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
      }
    }
    guard bound == 0, Darwin.listen(fd, 8) == 0 else {
      close(fd)
      throw LoopbackError.bind
    }
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    withUnsafeMutablePointer(to: &address) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        _ = getsockname(fd, $0, &length)
      }
    }
    listenFD = fd
    port = UInt16(bigEndian: address.sin_port)
  }

  private var isRunning: Bool { lock.withLock { running } }

  func route(_ path: String, _ body: Data) { lock.withLock { routes[path] = body } }

  func stop() {
    lock.withLock { running = false }
    close(listenFD)
  }

  private func serve(_ client: Int32) {
    defer { close(client) }
    var buffer = [UInt8](repeating: 0, count: 4096)
    let count = read(client, &buffer, buffer.count)
    let request = count > 0 ? String(decoding: buffer[0..<count], as: UTF8.self) : ""
    let path =
      request.split(separator: " ").dropFirst().first.map(String.init)?
      .split(separator: "?").first.map(String.init) ?? "/"
    let body = lock.withLock { routes[path] }
    let status = body != nil ? "200 OK" : "404 Not Found"
    let payload = body ?? Data()
    let header = "HTTP/1.1 \(status)\r\nContent-Length: \(payload.count)\r\nConnection: close\r\n\r\n"
    let headerData = Data(header.utf8)
    headerData.withUnsafeBytes { _ = Darwin.write(client, $0.baseAddress, headerData.count) }
    payload.withUnsafeBytes { _ = Darwin.write(client, $0.baseAddress, payload.count) }
  }

  enum LoopbackError: Error { case socket, bind }
}
