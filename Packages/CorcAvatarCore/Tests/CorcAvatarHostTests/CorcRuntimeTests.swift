import CryptoKit
import Foundation
import XCTest

@testable import CorcAvatarHost

final class CorcRuntimeTests: XCTestCase {
  private func sha256(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }

  func testTheFiveRuntimeFilesShipInLoadOrderAndCaptureDoesNot() {
    XCTAssertEqual(
      CorcRuntime.fileNames,
      ["corc-vector.svg", "corc-arm-3d.js", "corc-renderer.js", "corc-animations.js", "corc-controller.js"])
    XCTAssertFalse(CorcRuntime.fileNames.contains("corc-capture.js"))
  }

  func testEveryShippedFileIsInTheBundleAndMatchesTheManifest() throws {
    let folder = try CorcRuntime.runtimeFolder()
    let manifest = try CorcRuntime.manifest()
    XCTAssertEqual(manifest.files.map(\.name), CorcRuntime.fileNames)
    for entry in manifest.files {
      let data = try Data(contentsOf: folder.appendingPathComponent(entry.name))
      XCTAssertEqual(sha256(data), entry.vendoredSha256, "\(entry.name) does not match its manifest hash")
      XCTAssertEqual(data.count, entry.bytes, "\(entry.name) does not match its manifest size")
    }
  }

  func testTheBundleHoldsNothingElseButTheManifestAndReadme() throws {
    let folder = try CorcRuntime.runtimeFolder()
    let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
    XCTAssertEqual(names, (CorcRuntime.fileNames + ["MANIFEST.json", "README.md"]).sorted())
  }

  func testTheManifestListsTheEighteenAnimationsAllEnabled() throws {
    let manifest = try CorcRuntime.manifest()
    XCTAssertEqual(manifest.animations.count, 18)
    XCTAssertEqual(Set(manifest.animations.map(\.name)).count, 18)
    XCTAssertTrue(manifest.animations.allSatisfy(\.enabled))
    XCTAssertTrue(Set(manifest.animations.map(\.kind)).isSubset(of: ["one-shot", "continuous"]))
    let expected = [
      "blink", "happy", "surprised", "yawn", "settle", "arm-stretch", "wave", "tiny-hop", "notification",
      "inflate-throat", "idle", "talking", "listening", "thinking", "processing", "reading-lens", "confused", "sleep",
    ]
    XCTAssertEqual(expected.count, 18)
    XCTAssertEqual(Set(manifest.animations.map(\.name)), Set(expected))
    let kinds = Dictionary(uniqueKeysWithValues: manifest.animations.map { ($0.name, $0.kind) })
    XCTAssertEqual(kinds["wave"], "one-shot")
    XCTAssertEqual(kinds["sleep"], "continuous")
  }

  func testTheManifestRecordsTheSourceCommit() throws {
    let manifest = try CorcRuntime.manifest()
    XCTAssertEqual(manifest.schema, 1)
    XCTAssertNotNil(manifest.sourceCommit.range(of: #"^[0-9a-f]{40}$"#, options: .regularExpression))
  }

  func testEachScriptOnlyReadsGlobalsThatEarlierScriptsSet() throws {
    // The handoff's load order, checked from the files themselves: walking CorcRuntime.fileNames, every
    // `window.Corc…` a script reads must be set by a script before it, and each script sets its own.
    let folder = try CorcRuntime.runtimeFolder()
    let global = try NSRegularExpression(pattern: #"window\.(Corc[A-Za-z0-9]*)(\s*=[^=])?"#)
    var set: Set<String> = []
    for file in CorcRuntime.fileNames where file.hasSuffix(".js") {
      let text = try String(contentsOf: folder.appendingPathComponent(file), encoding: .utf8)
      var assigned: Set<String> = []
      var read: Set<String> = []
      for match in global.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
        let name = String(text[Range(match.range(at: 1), in: text)!])
        if match.range(at: 2).location != NSNotFound { assigned.insert(name) } else { read.insert(name) }
      }
      XCTAssertEqual(assigned.count, 1, "\(file) should set exactly one global, set \(assigned)")
      XCTAssertTrue(read.subtracting(assigned).isSubset(of: set),
                    "\(file) reads \(read.subtracting(assigned).subtracting(set)) before any earlier script sets it")
      set.formUnion(assigned)
    }
    XCTAssertEqual(set, ["CorcArm3D", "CorcRenderer", "CorcAnimationDefinitions", "CorcAnimationController"])
  }

  func testAMissingBundleThrowsInsteadOfCrashing() {
    let empty = URL(fileURLWithPath: "/private/tmp/corc-no-such-folder")
    XCTAssertThrowsError(try CorcRuntime.runtimeFolder(searching: [empty])) {
      XCTAssertEqual($0 as? CorcRuntime.LoadError, .resourceBundleMissing)
    }
  }
}
