// Makes the menu bar's head-only Corc icons from the vendored vector. WebKit rasterises the
// upper-body artwork in an offscreen window; Core Graphics composites at exact 1x and 2x sizes.
// The SVG is read from CorcAvatarCore, never copied into the asset catalog. No window is shown.
// Usage: swift App/Scripts/generate-menu-bar-icon.swift <corc-vector.svg> <Assets.xcassets>
import AppKit
import CryptoKit
import WebKit

let expectedHash = "512227133e9a82b2395e064ca55e3016cb081173a3e98b29d96744a59daa2516"
let sourceAttributes = "width=\"1312\" height=\"1199\" viewBox=\"0 0 1312 1199\""
let assetSize = CGSize(width: 24, height: 18)
let rasterScale = 16  // enough pixels to downsample the outline at menu-bar size
let crop = "60 45 1190 845"  // full head and antenna, without arms or torso

func fail(_ message: String) -> Never {
  FileHandle.standardError.write((message + "\n").data(using: .utf8)!)
  exit(1)
}

guard CommandLine.arguments.count == 3 else {
  fail("usage: generate-menu-bar-icon.swift <corc-vector.svg> <Assets.xcassets>")
}
let source = URL(fileURLWithPath: CommandLine.arguments[1])
let catalog = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
guard let data = try? Data(contentsOf: source),
      let svg = String(data: data, encoding: .utf8) else { fail("cannot read avatar SVG") }
let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
guard digest == expectedHash, svg.contains(sourceAttributes) else { fail("avatar SVG changed; inspect the crop before regenerating") }

final class FaceRenderer: NSObject, WKNavigationDelegate {
  let webView: WKWebView
  let window: NSWindow
  var onLoaded: (() -> Void)?

  init(svg: String) {
    let width = assetSize.width * CGFloat(rasterScale)
    let height = assetSize.height * CGFloat(rasterScale)
    let config = WKWebViewConfiguration()
    config.websiteDataStore = .nonPersistent()
    config.defaultWebpagePreferences.allowsContentJavaScript = false
    webView = WKWebView(frame: NSRect(x: 0, y: 0, width: width, height: height), configuration: config)
    webView.setValue(false, forKey: "drawsBackground")
    window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: width, height: height),
                      styleMask: .borderless, backing: .buffered, defer: false)
    window.contentView = webView
    super.init()
    webView.navigationDelegate = self
    let sized = svg.replacingOccurrences(of: sourceAttributes,
      with: "width=\"\(Int(width))\" height=\"\(Int(height))\" viewBox=\"\(crop)\" preserveAspectRatio=\"xMidYMid meet\"")
      .replacingOccurrences(of: "<defs>", with: "<style>#motion-ground-shadow, #body-motion > :not(#upper-body) { display: none }</style><defs>")
    let html = "<!doctype html><html><body style=\"margin:0;background:transparent\">\(sized)</body></html>"
    webView.loadHTMLString(html, baseURL: nil)
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [self] in
      let snapshot = WKSnapshotConfiguration()
      snapshot.rect = webView.bounds
      webView.takeSnapshot(with: snapshot) { image, error in
        guard let image else { fail("offscreen avatar snapshot failed: \(String(describing: error))") }
        guard let onLoaded else { fail("avatar snapshot has no receiver") }
        self.image = image
        onLoaded()
      }
    }
  }

  var image: NSImage?
  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { fail("SVG load failed: \(error)") }
  func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { fail("SVG load failed: \(error)") }
}

func color(_ hex: UInt32) -> CGColor {
  CGColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255,
          green: CGFloat((hex >> 8) & 0xff) / 255,
          blue: CGFloat(hex & 0xff) / 255, alpha: 1)
}

enum Variant: Equatable { case color, blackOutline, whiteOutline }

/// Keep the approved vector's outer contour. Its painted shading has more edges than a 24×18
/// outline can carry, so the eye rings and smile are drawn as a few clear strokes below.
func outline(_ face: CGImage, white: Bool) -> CGImage {
  let width = face.width
  let height = face.height
  let bytesPerRow = width * 4
  let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
  let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
  var pixels = [UInt8](repeating: 0, count: bytesPerRow * height)
  pixels.withUnsafeMutableBytes { bytes in
    guard let context = CGContext(data: bytes.baseAddress, width: width, height: height,
      bitsPerComponent: 8, bytesPerRow: bytesPerRow, space: colorSpace, bitmapInfo: bitmapInfo) else {
      fail("cannot read avatar bitmap")
    }
    context.draw(face, in: CGRect(x: 0, y: 0, width: width, height: height))
  }
  func alpha(_ x: Int, _ y: Int) -> Double {
    guard (0..<width).contains(x), (0..<height).contains(y) else { return 0 }
    let i = y * bytesPerRow + x * 4
    return Double(pixels[i + 3]) / 255
  }
  var edges = [Bool](repeating: false, count: width * height)
  let look = max(2, rasterScale / 4)
  for y in 0..<height {
    for x in 0..<width {
      let center = alpha(x, y)
      guard center > 0.08 else { continue }
      for (dx, dy) in [(-look, 0), (look, 0), (0, -look), (0, look)] {
        if center - alpha(x + dx, y + dy) > 0.45 {
          edges[y * width + x] = true
          break
        }
      }
    }
  }
  var result = [UInt8](repeating: 0, count: bytesPerRow * height)
  let radius = max(1, rasterScale / 4)
  for y in 0..<height {
    for x in 0..<width where edges[y * width + x] {
      for yy in max(0, y - radius)...min(height - 1, y + radius) {
        for xx in max(0, x - radius)...min(width - 1, x + radius) {
          guard (xx - x) * (xx - x) + (yy - y) * (yy - y) <= radius * radius else { continue }
          let i = yy * bytesPerRow + xx * 4
          result[i] = white ? 255 : 0
          result[i + 1] = white ? 255 : 0
          result[i + 2] = white ? 255 : 0
          result[i + 3] = 255
        }
      }
    }
  }
  return result.withUnsafeMutableBytes { bytes in
    guard let context = CGContext(data: bytes.baseAddress, width: width, height: height,
      bitsPerComponent: 8, bytesPerRow: bytesPerRow, space: colorSpace, bitmapInfo: bitmapInfo),
      let image = context.makeImage() else { fail("cannot make outline bitmap") }
    return image
  }
}

func png(face: CGImage, scale: Int, variant: Variant, waiting: Bool) -> Data {
  let width = Int(assetSize.width) * scale
  let height = Int(assetSize.height) * scale
  guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
    bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { fail("cannot make bitmap") }
  let s = CGFloat(scale)
  context.scaleBy(x: s, y: s)
  context.interpolationQuality = .high

  let artwork: CGImage
  switch variant {
  case .color: artwork = face
  case .blackOutline: artwork = outline(face, white: false)
  case .whiteOutline: artwork = outline(face, white: true)
  }
  context.draw(artwork, in: CGRect(origin: .zero, size: assetSize))
  if variant != .color {
    let ink = color(variant == .whiteOutline ? 0xffffff : 0x000000)
    context.setStrokeColor(ink)
    context.setFillColor(ink)
    context.setLineWidth(0.9)
    context.strokeEllipse(in: CGRect(x: 5.5, y: 7.9, width: 4.8, height: 4.9))
    context.fillEllipse(in: CGRect(x: 7.4, y: 9.4, width: 1.3, height: 1.3))
    context.strokeEllipse(in: CGRect(x: 15.4, y: 7.8, width: 5.0, height: 5.0))
    context.strokeEllipse(in: CGRect(x: 17.1, y: 9.5, width: 1.6, height: 1.6))
    let smile = CGMutablePath()
    smile.move(to: CGPoint(x: 3.2, y: 7.0))
    smile.addQuadCurve(to: CGPoint(x: 21.0, y: 7.0), control: CGPoint(x: 12.1, y: 3.9))
    context.addPath(smile)
    context.strokePath()
    context.fillEllipse(in: CGRect(x: 11.1, y: 8.4, width: 0.6, height: 0.6))
    context.fillEllipse(in: CGRect(x: 13.0, y: 8.4, width: 0.6, height: 0.6))
  }

  if waiting {
    // High-chroma cue at the lower right. The dark ring keeps it legible on either plate.
    let badge = CGRect(x: 18.1, y: 0.4, width: 5.5, height: 5.5)
    context.setFillColor(color(0xff9a32))
    context.fillEllipse(in: badge)
    context.setStrokeColor(color(0x211710))
    context.setLineWidth(0.9)
    context.strokeEllipse(in: badge.insetBy(dx: 0.45, dy: 0.45))
  }

  guard let finished = context.makeImage(),
        let result = NSBitmapImageRep(cgImage: finished).representation(using: .png, properties: [:]) else {
    fail("cannot encode menu bar PNG")
  }
  return result
}

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
let renderer = FaceRenderer(svg: svg)
renderer.onLoaded = {
  guard let image = renderer.image else { fail("avatar snapshot is empty") }
  var rect = CGRect(origin: .zero, size: image.size)
  guard let face = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { fail("avatar snapshot has no bitmap") }
  var files: [(URL, Data)] = []
  for waiting in [false, true] {
    let name = waiting ? "CorcMenuBarWaiting" : "CorcMenuBar"
    let directory = catalog.appendingPathComponent("\(name).imageset", isDirectory: true)
    guard FileManager.default.fileExists(atPath: directory.path) else { fail("missing \(name).imageset") }
    for dark in [false, true] {
      for scale in [1, 2] {
        let appearance = dark ? "dark" : "light"
        let file = directory.appendingPathComponent("\(name)-\(appearance)@\(scale)x.png")
        files.append((file, png(face: face, scale: scale, variant: .color, waiting: waiting)))
      }
    }
  }
  for (name, variant) in [("CorcMenuBarColoredHead", Variant.color),
                          ("CorcMenuBarBlack", .blackOutline), ("CorcMenuBarWhite", .whiteOutline)] {
    let directory = catalog.appendingPathComponent("\(name).imageset", isDirectory: true)
    guard FileManager.default.fileExists(atPath: directory.path) else { fail("missing \(name).imageset") }
    for scale in [1, 2] {
      let file = directory.appendingPathComponent("\(name)@\(scale)x.png")
      files.append((file, png(face: face, scale: scale, variant: variant, waiting: false)))
    }
  }
  do {
    for (url, data) in files {
      try data.write(to: url, options: .atomic)
      print(url.lastPathComponent)
    }
  } catch { fail("cannot write menu bar assets: \(error)") }
  exit(0)
}
DispatchQueue.main.asyncAfter(deadline: .now() + 45) { fail("timed out rendering menu bar art") }
app.run()
