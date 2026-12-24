import Foundation
import XCTest

@testable import CorcAvatarHost

/// The bridge's checks on what the page posts (F7, review-m1 SHOULD-6). The messages are built here as WebKit
/// hands them over (JavaScript null arrives as NSNull), so no web view is needed.
@MainActor
final class CorcBridgeMessageTests: XCTestCase {
  private var manifest: [CorcRuntime.Animation] { (try? CorcRuntime.manifest().animations) ?? [] }

  private func entries(_ animations: [CorcRuntime.Animation]) -> [[String: Any]] {
    animations.map { ["name": $0.name, "kind": $0.kind, "enabled": $0.enabled] }
  }

  private func event(_ body: Any) -> CorcHostEvent? {
    CorcWebHost.event(from: body, manifest: manifest)
  }

  private func isError(_ event: CorcHostEvent?) -> Bool {
    if case .scriptError? = event { true } else { false }
  }

  func testTheManifestsOwnListInAnyOrderIsReady() {
    XCTAssertEqual(manifest.count, 18)
    XCTAssertEqual(event(["type": "ready", "animations": entries(manifest.reversed())]), .ready(manifest.reversed()))
  }

  /// ⟲ A list that differs from the verified manifest in any way is an error event, never a ready.
  func testAReadyListThatDiffersFromTheManifestIsAnErrorNotAReady() {
    let list = entries(manifest)
    var renamed = list
    renamed[0]["name"] = "made-up"
    var rekinded = list
    rekinded[0]["kind"] = "continuous-ish"
    var disabled = list
    disabled[0]["enabled"] = false
    let wrong: [(String, [[String: Any]])] = [
      ("one short", Array(list.dropLast())), ("one twice", list + [list[0]]), ("renamed", renamed),
      ("another kind", rekinded), ("disabled", disabled),
    ]
    for (label, animations) in wrong {
      XCTAssertTrue(isError(event(["type": "ready", "animations": animations])), label)
    }
    XCTAssertTrue(
      isError(CorcWebHost.event(from: ["type": "ready", "animations": list], manifest: nil)),
      "no verified manifest: never a ready")
  }

  func testAReadyListOverTheCapOrOfTheWrongShapeIsAnError() {
    let long = (0..<65).map { index -> [String: Any] in ["name": "a\(String(repeating: "b", count: index % 20))", "kind": "one-shot", "enabled": true] }
    XCTAssertTrue(isError(event(["type": "ready", "animations": long])), "more than 64 entries")
    var badName = entries(manifest)
    badName[0]["name"] = "../x"
    XCTAssertTrue(isError(event(["type": "ready", "animations": badName])), "a name outside the allowlist")
    var extra = entries(manifest)
    extra[0]["script"] = "alert(1)"
    XCTAssertTrue(isError(event(["type": "ready", "animations": extra])), "an entry with another field")
    XCTAssertTrue(isError(event(["type": "ready", "animations": "wave"])), "not a list")
    XCTAssertTrue(isError(event(["type": "ready", "animations": entries(manifest), "more": 1])), "another field")
  }

  func testEveryNameMustPassTheAllowlist() {
    XCTAssertEqual(event(["type": "ended", "name": "arm-stretch"]), .ended("arm-stretch"))
    XCTAssertEqual(event(["type": "fallback", "name": "no-such-animation"]), .fallback("no-such-animation"))
    XCTAssertEqual(event(["type": "state", "activeName": NSNull(), "paused": false]), .state(activeName: nil, paused: false))
    XCTAssertEqual(event(["type": "state", "activeName": "idle", "paused": true]), .state(activeName: "idle", paused: true))
    XCTAssertNil(event(["type": "ended", "name": "wave\"); alert(1); (\""]))
    XCTAssertNil(event(["type": "fallback", "name": "../../x"]))
    XCTAssertNil(event(["type": "state", "activeName": "Idle Loop", "paused": true]))
    XCTAssertNil(event(["type": "ended", "name": String(repeating: "a", count: 33)]), "names are 32 characters at most")
  }

  func testAnErrorMessageIsCutTo200Characters() {
    XCTAssertEqual(event(["type": "error", "message": "boom"]), .scriptError("boom"))
    XCTAssertEqual(event(["type": "error", "message": String(repeating: "x", count: 1_000)]), .scriptError(String(repeating: "x", count: 200)))
  }

  func testAnyOtherFieldOrShapeIsDropped() {
    XCTAssertNil(event(["type": "ended", "name": "wave", "extra": 1]), "another field")
    XCTAssertNil(event(["type": "state", "activeName": "idle"]), "a missing field")
    XCTAssertNil(event(["type": "state", "activeName": 3, "paused": false]), "a name that is not a string")
    XCTAssertNil(event(["type": "state", "activeName": "idle", "paused": "no"]), "a flag that is not a boolean")
    XCTAssertNil(event(["type": "error", "message": 42]))
    XCTAssertNil(event(["type": "teleport"]), "an unknown type")
    XCTAssertNil(event(["name": "wave"]), "no type")
    XCTAssertNil(event("ready"), "not an object")
  }

  /// The host checks against its OWN verified manifest: a host whose hash check failed never reports ready, and a
  /// dropped message is still counted.
  func testTheHostChecksAgainstItsOwnVerifiedManifest() throws {
    let copy = try CorcHostAssetsTests.copyOfTheFolders()
    defer { try? FileManager.default.removeItem(at: copy.root) }
    let url = copy.runtime.appendingPathComponent("corc-controller.js")
    var data = try Data(contentsOf: url)
    data[10] ^= 0x01
    try data.write(to: url)
    let ready: [String: Any] = ["type": "ready", "animations": entries(manifest)]

    var verifiedEvents: [CorcHostEvent] = []
    let verified = CorcWebHost(assets: .load()) { verifiedEvents.append($0) }
    verified.receive(ready)
    verified.receive(["type": "teleport"])
    XCTAssertEqual(verifiedEvents, [.ready(manifest)])
    XCTAssertEqual(verified.messageCount, 2, "a dropped message still counts as traffic")

    var stillEvents: [CorcHostEvent] = []
    let still = CorcWebHost(assets: CorcHostAssets.load(runtimeFolder: copy.runtime, hostFolder: copy.host)) { stillEvents.append($0) }
    still.receive(ready)
    XCTAssertEqual(stillEvents.count, 1)
    XCTAssertTrue(isError(stillEvents.first), "\(stillEvents)")
  }
}
