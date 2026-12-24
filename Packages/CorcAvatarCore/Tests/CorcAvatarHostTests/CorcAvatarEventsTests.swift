import XCTest

@testable import CorcAvatarHost

/// S4: what each page event does (`CorcAvatarEvents`, the rules `CorcAvatarRunner` follows).
final class CorcAvatarEventsTests: XCTestCase {
  private func verified() throws -> CorcHostAssets {
    let assets = CorcHostAssets.load()
    return try XCTUnwrap(assets.status == .verified ? assets : nil, "the vendored runtime must verify: \(assets.status)")
  }

  /// ⟲ The director comes only from the VERIFIED manifest, once, at the page's ready.
  func testTheDirectorIsBuiltOnceFromTheVerifiedManifest() throws {
    let assets = try verified()
    var events = CorcAvatarEvents(assets: assets)
    XCTAssertEqual(events.handle(.ended("wave")), .none, "no director yet: nothing to feed")
    XCTAssertEqual(events.handle(.ready([])), .buildConductor(assets.manifest?.animations ?? []), "from the manifest, not the page's list")
    XCTAssertEqual(events.handle(.ready([])), .none, "built once")
    XCTAssertEqual(events.handle(.ended("wave")), .feed(.animationEnded("wave")))
  }

  /// ⟲ A host whose check failed shows the still image and never gets a director, whatever its manifest.
  func testAnUnverifiedHostNeverGetsADirector() throws {
    let manifest = try verified().manifest
    var events = CorcAvatarEvents(assets: CorcHostAssets(status: .stillOnly(reason: "a pin mismatch"), files: [:], manifest: manifest))
    XCTAssertEqual(events.handle(.ready(manifest?.animations ?? [])), .none)
    XCTAssertEqual(events.handle(.ended("wave")), .none)
  }

  /// ⟲ A script error and a failed load show the still pose.
  func testAScriptErrorOrAFailedLoadShowsTheStillPose() throws {
    var events = CorcAvatarEvents(assets: try verified())
    guard case .showStill(let line) = events.handle(.scriptError("x is undefined")) else { return XCTFail("no still") }
    XCTAssertTrue(line.contains("x is undefined"))
    guard case .showStill = events.handle(.loadFailed("gone")) else { return XCTFail("no still") }
  }

  /// ⟲ Three crashes give the page up (the native fallback); fewer do not; nothing counts after.
  func testThreeCrashesGiveUpThePage() throws {
    var events = CorcAvatarEvents(assets: try verified())
    _ = events.handle(.ready([]))
    XCTAssertEqual(events.handle(.webContentTerminated), .none)
    XCTAssertEqual(events.handle(.webContentTerminated), .none)
    XCTAssertEqual(events.handle(.webContentTerminated), .giveUp)
    XCTAssertEqual(CorcAvatarEvents.crashLimit, 3)
    XCTAssertTrue(events.isGivenUp)
    XCTAssertEqual(events.handle(.ended("wave")), .none, "given up: ignored")
    XCTAssertEqual(events.handle(.webContentTerminated), .none, "given up once")
  }

  /// ⟲ After the shutdown every event is ignored.
  func testEveryEventIsIgnoredAfterTheShutdown() throws {
    var events = CorcAvatarEvents(assets: try verified())
    events.shutDown()
    for event: CorcHostEvent in [.ready([]), .ended("wave"), .scriptError("x"), .loadFailed("x"), .webContentTerminated, .webContentTerminated, .webContentTerminated] {
      XCTAssertEqual(events.handle(event), .none, "\(event)")
    }
  }

  /// The page's state reports and its own fallbacks change nothing.
  func testStateAndFallbackReportsDoNothing() throws {
    var events = CorcAvatarEvents(assets: try verified())
    XCTAssertEqual(events.handle(.state(activeName: "blink", paused: false)), .none)
    XCTAssertEqual(events.handle(.fallback("missing")), .none)
  }
}
