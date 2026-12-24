import CryptoKit
import Foundation

/// Everything the web host may serve, checked against the manifest once at load. A failed check leaves
/// the still image only: the host never runs scripts it could not verify.
public struct CorcHostAssets: Sendable {
  public enum Status: Equatable, Sendable {
    case verified
    /// A file is missing, unreadable or does not match the manifest. Show Corc's still image.
    case stillOnly(reason: String)
  }

  public static let hostPage = "corc-host.html"
  public static let stillPage = "corc-still.html"
  private static let scripts = ["corc-arm-3d.js", "corc-renderer.js", "corc-animations.js", "corc-controller.js"]
  private static let hostFiles = ["corc-host.css", "corc-bridge.js"]
  private static let svgPlaceholder = "<!--CORC-SVG-->"

  // The host applies this filter to its HTML container. Its one CSS pixel follows the final silhouette
  // at every avatar size, without re-filtering the SVG geometry on each animation frame.
  private static let edgeFilter = """
    <filter id="corc-edge" x="-20%" y="-20%" width="140%" height="140%" color-interpolation-filters="sRGB">
      <feMorphology in="SourceAlpha" operator="erode" radius="1" result="inside"/>
      <feComposite in="SourceAlpha" in2="inside" operator="out" result="rim"/>
      <feFlood flood-color="#1b0f0a" result="dark"/>
      <feComposite in="dark" in2="rim" operator="in" result="edge"/>
      <feComposite in="edge" in2="SourceGraphic" operator="over"/>
    </filter>
    """

  // Kept in code so a damaged or absent Host folder cannot take the emergency page with it.
  // The SVG is fetched as an image, never inserted into the HTML or served with a script policy.
  private static func stillPageHTML(hasSVG: Bool) -> Data {
    let picture = hasSVG
      ? "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"-176 0 1664 1199\" role=\"img\" aria-label=\"Corc\"><defs>\(edgeFilter)</defs><image href=\"corc-vector.svg\" width=\"1312\" height=\"1199\"/></svg>"
      : "<span role=\"img\" aria-label=\"Corc\">Corc</span>"
    return Data("""
      <!doctype html><html lang="en"><head><meta charset="utf-8">
      <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src corc:; img-src corc:">
      <meta name="viewport" content="width=device-width, initial-scale=1"><title>Corc</title>
      <link rel="stylesheet" href="corc-still.css"></head><body><div id="corc">\(picture)</div></body></html>
      """.utf8)
  }

  private static let stillCSS = Data("""
    html, body { margin: 0; width: 100%; height: 100%; background: transparent; overflow: hidden; }
    #corc { position: absolute; inset: 0; display: grid; place-items: center; font: 600 18px system-ui; color: #1b0f0a; }
    #corc span { background: #e7d3b2; border: 2px solid #1b0f0a; border-radius: 16px; padding: 4px 10px; }
    #corc:has(svg) { filter: url(#corc-edge); }
    #corc svg { display: block; width: 100%; height: 100%; }
    @media (max-height: 80px) { #corc svg { transform: translateY(1px); } }
    """.utf8)

  public let status: Status
  /// Served path (no leading slash) to bytes. Nothing outside this table is ever served.
  public let files: [String: Data]
  /// The page to load: the live page when verified, the still page otherwise.
  public var entryPage: String { status == .verified ? Self.hostPage : Self.stillPage }
  public let manifest: CorcRuntime.Manifest?
  private(set) var supportsBlinkViewport = false

  public static func load(searching folders: [URL] = CorcRuntime.defaultSearchFolders) -> CorcHostAssets {
    load(runtimeFolder: try? CorcRuntime.runtimeFolder(searching: folders),
         hostFolder: try? CorcRuntime.hostFolder(searching: folders))
  }

  static func load(runtimeFolder: URL?, hostFolder: URL?) -> CorcHostAssets {
    var served: [String: Data] = [:]
    for name in hostFiles {
      if let hostFolder { served[name] = try? Data(contentsOf: hostFolder.appendingPathComponent(name)) }
    }
    let template = hostFolder.flatMap { try? String(contentsOf: $0.appendingPathComponent(hostPage), encoding: .utf8) }
    func still(_ reason: String, manifest: CorcRuntime.Manifest? = nil) -> CorcHostAssets {
      var table: [String: Data] = ["corc-still.css": stillCSS]
      if let runtimeFolder, let svg = try? Data(contentsOf: runtimeFolder.appendingPathComponent("corc-vector.svg")) {
        table["corc-vector.svg"] = svg
      }
      table[stillPage] = stillPageHTML(hasSVG: table["corc-vector.svg"] != nil)
      return CorcHostAssets(status: .stillOnly(reason: reason), files: table, manifest: manifest)
    }

    guard let runtimeFolder,
      let manifestData = try? Data(contentsOf: runtimeFolder.appendingPathComponent(CorcRuntime.manifestFileName)),
      let manifest = try? JSONDecoder().decode(CorcRuntime.Manifest.self, from: manifestData)
    else {
      return still("\(CorcRuntime.manifestFileName) could not be read.")
    }
    guard manifest.files.map(\.name) == CorcRuntime.fileNames, !manifest.animations.isEmpty else {
      return still("The manifest does not list the expected Corc files.", manifest: manifest)
    }
    var runtime: [String: Data] = [:]
    for entry in manifest.files {
      guard let data = try? Data(contentsOf: runtimeFolder.appendingPathComponent(entry.name)) else {
        return still("\(entry.name) could not be read.", manifest: manifest)
      }
      guard data.count == entry.bytes, sha256(data) == entry.vendoredSha256 else {
        return still("\(entry.name) does not match its manifest hash.", manifest: manifest)
      }
      runtime[entry.name] = data
    }
    guard let template, template.contains(svgPlaceholder), let svg = inlineSVG(runtime["corc-vector.svg"]),
      served["corc-bridge.js"] != nil, served["corc-host.css"] != nil else {
      return still("The Corc host page could not be built.", manifest: manifest)
    }
    served[hostPage] = Data(template.replacingOccurrences(of: svgPlaceholder, with: svg).utf8)
    served[stillPage] = stillPageHTML(hasSVG: true)
    served["corc-still.css"] = stillCSS
    for name in scripts + ["corc-vector.svg"] { served[name] = runtime[name] }
    var assets = CorcHostAssets(status: .verified, files: served, manifest: manifest)
    // The measured blink bounds depend on the artwork, rendering code, inline SVG framing and CSS.
    // A new asset release can still play every pose in full WebKit until its bounds are checked.
    assets.supportsBlinkViewport = sha256(manifestData) == "8cd10bd1dc6461517ef342e103ea5232efaabf2428bcee58d91e9964b1f5a6fa"
      && served[hostPage].map(sha256) == "c9e2e1f14e9f0abae33d729d6e7bcb00159e6959aee69bedd0d6abe33e1e8464"
      && served["corc-host.css"].map(sha256) == "39a50fa5890e879af80d2d110c9234d93c225ca3893de61a6b123e3709a8f149"
      && served["corc-bridge.js"].map(sha256) == "0393c6c30edcbe9a24a78d2f20fa18d99e23d039f62a901950bb8fcd94e7f650"
    return assets
  }

  /// The SVG text from its `<svg` tag on (a prolog or doctype is not valid inside HTML).
  private static func inlineSVG(_ data: Data?) -> String? {
    guard let data, let text = String(data: data, encoding: .utf8), let start = text.range(of: "<svg") else { return nil }
    var svg = String(text[start.lowerBound...])
    guard let openingEnd = svg.firstIndex(of: ">") else { return nil }
    svg.insert(contentsOf: "<defs>\(edgeFilter)</defs>", at: svg.index(after: openingEnd))
    return svg
  }

  private static func sha256(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }

  /// A small, inert neutral picture for the AppKit path after repeated WebContent failures.
  public static func nativeFallbackPNG(searching folders: [URL] = CorcRuntime.defaultSearchFolders) -> Data? {
    guard let folder = try? CorcRuntime.hostFolder(searching: folders) else { return nil }
    return try? Data(contentsOf: folder.appendingPathComponent("corc-neutral.png"))
  }
}
