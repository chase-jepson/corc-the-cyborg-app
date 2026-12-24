import AppKit
import XCTest

@testable import CorcAvatarHost

final class CorcHostAssetsTests: XCTestCase {
  /// A private copy of the real Runtime/ and Host/ folders, so a test can damage one file.
  static func copyOfTheFolders() throws -> (root: URL, runtime: URL, host: URL) {
    let root = URL(fileURLWithPath: "/private/tmp/corc-m1-assets-\(UUID().uuidString)")
    let runtime = root.appendingPathComponent("Runtime")
    let host = root.appendingPathComponent("Host")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try FileManager.default.copyItem(at: try CorcRuntime.runtimeFolder(), to: runtime)
    try FileManager.default.copyItem(at: try CorcRuntime.hostFolder(), to: host)
    return (root, runtime, host)
  }

  func testTheRealFilesVerifyAndTheLivePageHasExactlyOneInlineSVG() throws {
    let assets = CorcHostAssets.load()
    XCTAssertEqual(assets.status, .verified)
    XCTAssertEqual(assets.entryPage, "corc-host.html")
    XCTAssertTrue(assets.supportsBlinkViewport)
    let page = try XCTUnwrap(String(data: try XCTUnwrap(assets.files["corc-host.html"]), encoding: .utf8))
    XCTAssertEqual(page.components(separatedBy: "<svg").count - 1, 1)
    XCTAssertFalse(page.contains("<!--CORC-SVG-->"))
    XCTAssertFalse(page.contains("<?xml"))
    XCTAssertEqual(
      Set(assets.files.keys),
      ["corc-host.html", "corc-host.css", "corc-still.css", "corc-bridge.js", "corc-still.html", "corc-vector.svg", "corc-arm-3d.js", "corc-renderer.js", "corc-animations.js", "corc-controller.js"])
  }

  func testViewportRequiresTheMeasuredManifestAndHostResources() throws {
    for (folder, name) in [("runtime", CorcRuntime.manifestFileName), ("host", CorcHostAssets.hostPage),
                           ("host", "corc-host.css"), ("host", "corc-bridge.js")] {
      let copy = try Self.copyOfTheFolders()
      defer { try? FileManager.default.removeItem(at: copy.root) }
      let url = (folder == "runtime" ? copy.runtime : copy.host).appendingPathComponent(name)
      var validResource = try Data(contentsOf: url)
      validResource.append(0x0a)
      try validResource.write(to: url)
      let assets = CorcHostAssets.load(runtimeFolder: copy.runtime, hostFolder: copy.host)
      XCTAssertEqual(assets.status, .verified, name)
      XCTAssertFalse(assets.supportsBlinkViewport, name)
    }
  }

  func testAChangedByteInAnyVendoredFileLeavesOnlyTheStillImage() throws {
    for name in CorcRuntime.fileNames {
      let copy = try Self.copyOfTheFolders()
      defer { try? FileManager.default.removeItem(at: copy.root) }
      let url = copy.runtime.appendingPathComponent(name)
      var data = try Data(contentsOf: url)
      data[data.count / 2] ^= 0x01
      try data.write(to: url)
      let assets = CorcHostAssets.load(runtimeFolder: copy.runtime, hostFolder: copy.host)
      guard case .stillOnly(let reason) = assets.status else { return XCTFail("\(name) was changed and still verified") }
      XCTAssertTrue(reason.contains(name), reason)
      XCTAssertEqual(assets.entryPage, "corc-still.html")
      XCTAssertNil(assets.files["corc-host.html"], "\(name): no live page without a verified runtime")
      XCTAssertTrue(assets.files.keys.allSatisfy { !$0.hasSuffix(".js") }, "\(name): no script may be served")
      XCTAssertNotNil(assets.files["corc-still.html"])
    }
  }

  func testAMissingFileOrManifestLeavesTheStillImage() throws {
    for victim in ["corc-renderer.js", "MANIFEST.json"] {
      let copy = try Self.copyOfTheFolders()
      defer { try? FileManager.default.removeItem(at: copy.root) }
      try FileManager.default.removeItem(at: copy.runtime.appendingPathComponent(victim))
      let assets = CorcHostAssets.load(runtimeFolder: copy.runtime, hostFolder: copy.host)
      XCTAssertNotEqual(assets.status, .verified, victim)
      XCTAssertEqual(assets.entryPage, "corc-still.html", victim)
    }
  }

  func testAMissingResourceBundleLeavesTheStillImageInsteadOfCrashing() {
    let assets = CorcHostAssets.load(searching: [URL(fileURLWithPath: "/private/tmp/corc-m1-no-such-folder")])
    guard case .stillOnly = assets.status else { return XCTFail("expected stillOnly") }
    XCTAssertNotNil(assets.files["corc-still.html"])
    XCTAssertTrue(assets.files.keys.allSatisfy { !$0.hasSuffix(".js") })
  }

  func testMissingHostFilesKeepTheInertFramedStillPage() throws {
    for missing in ["Host", "corc-host.html", "corc-host.css", "corc-bridge.js"] {
      let copy = try Self.copyOfTheFolders()
      defer { try? FileManager.default.removeItem(at: copy.root) }
      if missing == "Host" {
        try FileManager.default.removeItem(at: copy.host)
      } else {
        let file = copy.host.appendingPathComponent(missing)
        if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
      }
      let assets = CorcHostAssets.load(runtimeFolder: copy.runtime, hostFolder: copy.host)
      XCTAssertEqual(assets.entryPage, CorcHostAssets.stillPage, missing)
      XCTAssertNotNil(assets.files[CorcHostAssets.stillPage], missing)
      XCTAssertNotNil(assets.files["corc-still.css"], missing)
      XCTAssertNotNil(assets.files["corc-vector.svg"], missing)
      XCTAssertTrue(assets.files.keys.allSatisfy { !$0.hasSuffix(".js") }, missing)
    }
    // The still document is generated in code, so an absent legacy still HTML file is harmless.
    let verified = CorcHostAssets.load()
    XCTAssertNotNil(verified.files[CorcHostAssets.stillPage])
  }

  func testNoArtHasReadableTextAndNativeFallbackIsInertPNG() throws {
    let assets = CorcHostAssets.load(runtimeFolder: nil, hostFolder: nil)
    let page = try XCTUnwrap(assets.files[CorcHostAssets.stillPage])
    XCTAssertTrue(String(decoding: page, as: UTF8.self).contains(">Corc</span>"))
    XCTAssertNil(assets.files["corc-vector.svg"])
    XCTAssertTrue(assets.files.keys.allSatisfy { !$0.hasSuffix(".js") })
    let png = try XCTUnwrap(CorcHostAssets.nativeFallbackPNG())
    let image = try XCTUnwrap(NSImage(data: png))
    var rect = CGRect(origin: .zero, size: image.size)
    let cg = try XCTUnwrap(image.cgImage(forProposedRect: &rect, context: nil, hints: nil))
    XCTAssertGreaterThanOrEqual(cg.width, 416, "large Corc has 208 pt width at 2x")
    XCTAssertGreaterThanOrEqual(cg.height, 300, "large Corc has 150 pt height at 2x")
  }
}
