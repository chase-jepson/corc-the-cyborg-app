// Renders the Corc app icon set from Corc's vendored avatar art: a macOS-style rounded square in the
// Corc theme's ink colours with Corc's head centred on it, no text. The art is rasterised by WebKit
// (an off-screen WKWebView snapshot, never the screen), then composited with Core Graphics at each exact
// pixel size, so every size is a fresh render of the vector art and not a downscale of the 1024 master.
// Sizes at or below `tightCropMaxPixels` use a tighter crop (eyes and smile) so the face still reads.
// The art raster is a render at the display's backing scale (2x on a 2x Mac), composited at each exact size,
// so the bytes depend on that scale; each run prints it to stderr. The same Mac gives identical PNGs on re-run.
// WebKit runs with a non-persistent data store and no page JavaScript, so it writes nothing to the home folder.
// All ten icons are rendered first and only then moved into the appiconset, so a failed render leaves the set
// untouched. The moves run one file at a time: a move that fails midway (a locked PNG) leaves a mixed set — restore it
// with git.
// Usage: swift generate-app-icon.swift <corc-vector.svg> <AppIcon.appiconset dir>
//   e.g. swift App/Scripts/generate-app-icon.swift \
//        Packages/CorcAvatarCore/Sources/CorcAvatarHost/Runtime/corc-vector.svg \
//        App/Resources/Assets.xcassets/AppIcon.appiconset
import AppKit
import WebKit

/// Output file name -> pixel size (the names and sizes in the appiconset's Contents.json).
let outputs: [(file: String, pixels: Int)] = [
    ("icon_16x16.png", 16), ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32), ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128), ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256), ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024),
]

let sourceSize = (width: 1312.0, height: 1199.0)  // the SVG's own width, height and viewBox
/// Square crops in SVG units: head with antenna and a little belly; and the eyes with the smile.
let wideCrop = CGRect(x: 118, y: -60, width: 1100, height: 1100)
let tightCrop = CGRect(x: 255, y: 205, width: 780, height: 780)
let tightCropMaxPixels = 64

// Canvas proportions of the standard macOS icon grid, in 1024ths: an 824 body with a 185 corner radius.
let gridMargin = 100.0 / 1024
let gridCorner = 185.0 / 1024
// Corc theme dark palette (ThemeCore CorcPaletteSource): card at the top, bg (the avatar ink) at the bottom.
let plateTop = CGColor(srgbRed: 0x2b / 255.0, green: 0x20 / 255.0, blue: 0x1b / 255.0, alpha: 1)
let plateBottom = CGColor(srgbRed: 0x1b / 255.0, green: 0x0f / 255.0, blue: 0x0a / 255.0, alpha: 1)

func fail(_ message: String) -> Never {
    FileHandle.standardError.write((message + "\n").data(using: .utf8)!)
    exit(1)
}

guard CommandLine.arguments.count == 3 else {
    fail("usage: generate-app-icon.swift <corc-vector.svg> <AppIcon.appiconset dir>")
}
let svgURL = URL(fileURLWithPath: CommandLine.arguments[1])
let outDir = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
guard let svgText = try? String(contentsOf: svgURL, encoding: .utf8) else { fail("cannot read \(svgURL.path)") }
let sourceAttributes = "width=\"\(Int(sourceSize.width))\" height=\"\(Int(sourceSize.height))\" viewBox=\"0 0 \(Int(sourceSize.width)) \(Int(sourceSize.height))\""
guard svgText.contains(sourceAttributes) else { fail("the SVG root no longer has the expected size attributes") }

/// The art for one crop, as a transparent square image `pixels` wide, rasterised by an off-screen WebKit view.
final class ArtRenderer: NSObject, WKNavigationDelegate {
    private let webView: WKWebView
    private let window: NSWindow
    private let svgText: String
    private let sourceAttributes: String
    private var onLoaded: (() -> Void)?

    init(svgText: String, sourceAttributes: String) {
        self.svgText = svgText
        self.sourceAttributes = sourceAttributes
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 16, height: 16), configuration: configuration)
        webView.setValue(false, forKey: "drawsBackground")  // keep the page transparent
        // Never ordered front: the window exists only so WebKit has something to lay out in.
        window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 16, height: 16),
                          styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = webView
        super.init()
        webView.navigationDelegate = self
    }

    func render(crop: CGRect, pixels: Int, completion: @escaping (NSImage) -> Void) {
        let side = CGFloat(pixels)
        webView.frame = NSRect(x: 0, y: 0, width: side, height: side)
        window.setContentSize(NSSize(width: side, height: side))
        let box = "\(crop.minX) \(crop.minY) \(crop.width) \(crop.height)"
        let svg = svgText.replacingOccurrences(
            of: sourceAttributes,
            with: "width=\"\(pixels)\" height=\"\(pixels)\" viewBox=\"\(box)\" preserveAspectRatio=\"xMidYMid meet\"")
        let html = "<!doctype html><html><head><style>svg{display:block}</style></head><body style=\"margin:0;background:transparent\">\(svg)</body></html>"
        onLoaded = { [webView] in
            // One run-loop turn after didFinish lets WebKit paint the inline SVG before the snapshot.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                let configuration = WKSnapshotConfiguration()
                configuration.rect = NSRect(x: 0, y: 0, width: side, height: side)
                webView.takeSnapshot(with: configuration) { image, error in
                    guard let image else { fail("snapshot failed: \(String(describing: error))") }
                    guard hasVisiblePixel(image) else { fail("the \(Int(side)) px art snapshot is empty") }
                    FileHandle.standardError.write("art \(Int(side)) px: backing scale \(backingScale(of: image))\n".data(using: .utf8)!)
                    completion(image)
                }
            }
        }
        webView.loadHTMLString(html, baseURL: nil)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { onLoaded?() }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { fail("load failed: \(error)") }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { fail("load failed: \(error)") }
}

/// The snapshot's pixels per point (2 on a 2x Mac, 1 on a 1x Mac).
func backingScale(of image: NSImage) -> Double {
    var rect = CGRect(origin: .zero, size: image.size)
    guard let cg = image.cgImage(forProposedRect: &rect, context: nil, hints: nil), image.size.width > 0 else { return 0 }
    return Double(cg.width) / Double(image.size.width)
}

/// True when the image has at least one pixel that is not fully transparent.
func hasVisiblePixel(_ image: NSImage) -> Bool {
    var rect = CGRect(origin: .zero, size: image.size)
    guard let cg = image.cgImage(forProposedRect: &rect, context: nil, hints: nil),
          let ctx = CGContext(data: nil, width: cg.width, height: cg.height, bitsPerComponent: 8, bytesPerRow: cg.width * 4,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
          let data = ctx.data
    else { return false }
    ctx.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
    let bytes = data.assumingMemoryBound(to: UInt8.self)
    return stride(from: 3, to: cg.width * cg.height * 4, by: 4).contains { bytes[$0] != 0 }
}

/// One finished icon: the plate, then the art clipped to the plate, as an sRGB bitmap of exactly `pixels` square.
func compose(art: NSImage, pixels: Int) -> NSBitmapImageRep {
    let canvas = CGFloat(pixels)
    let margin = canvas * gridMargin
    let body = CGRect(x: margin, y: margin, width: canvas - 2 * margin, height: canvas - 2 * margin)
    let radius = canvas * gridCorner
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    guard let ctx = CGContext(
        data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
        space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { fail("could not create bitmap context") }
    ctx.interpolationQuality = .high
    let shape = CGPath(roundedRect: body, cornerWidth: radius, cornerHeight: radius, transform: nil)

    // Soft drop shadow under the body.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -canvas * 12 / 1024), blur: canvas * 28 / 1024,
                  color: CGColor(gray: 0, alpha: 0.35))
    ctx.addPath(shape)
    ctx.setFillColor(plateBottom)
    ctx.fillPath()
    ctx.restoreGState()

    // Plate gradient, then the art centred on the body and clipped to it.
    ctx.saveGState()
    ctx.addPath(shape)
    ctx.clip()
    let gradient = CGGradient(colorsSpace: colorSpace, colors: [plateTop, plateBottom] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: body.maxY), end: CGPoint(x: 0, y: body.minY), options: [])
    var artRect = CGRect(origin: .zero, size: CGSize(width: body.width, height: body.height))
    artRect.origin = body.origin
    guard let artImage = art.cgImage(forProposedRect: &artRect, context: nil, hints: [.interpolation: NSImageInterpolation.high.rawValue])
    else { fail("art has no bitmap") }
    ctx.draw(artImage, in: artRect)
    ctx.restoreGState()

    // Thin inner highlight stroke.
    let inset = max(canvas * 2 / 1024, 0.5)
    ctx.addPath(CGPath(roundedRect: body.insetBy(dx: inset, dy: inset), cornerWidth: radius - inset, cornerHeight: radius - inset, transform: nil))
    ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.12))
    ctx.setLineWidth(max(canvas * 4 / 1024, 0.5))
    ctx.strokePath()

    guard let image = ctx.makeImage() else { fail("could not make image") }
    return NSBitmapImageRep(cgImage: image)
}

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
let renderer = ArtRenderer(svgText: svgText, sourceAttributes: sourceAttributes)
var remaining = outputs[...]

var rendered: [(file: String, png: Data)] = []

/// Moves the finished PNGs into the appiconset; runs only after every icon rendered.
func installAll() {
    let staging = FileManager.default.temporaryDirectory.appendingPathComponent("corc-icon-\(UUID().uuidString)", isDirectory: true)
    do {
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        for item in rendered { try item.png.write(to: staging.appendingPathComponent(item.file)) }
        for item in rendered {
            let target = outDir.appendingPathComponent(item.file)
            _ = try FileManager.default.replaceItemAt(target, withItemAt: staging.appendingPathComponent(item.file))
            print("\(item.file)")
        }
        try? FileManager.default.removeItem(at: staging)
    } catch { fail("could not install the icons: \(error)") }
}

func renderNext() {
    guard let job = remaining.popFirst() else { installAll(); exit(0) }
    let bodyPixels = Int((Double(job.pixels) * (1 - 2 * gridMargin)).rounded())
    let crop = job.pixels <= tightCropMaxPixels ? tightCrop : wideCrop
    renderer.render(crop: crop, pixels: bodyPixels) { art in
        let bitmap = compose(art: art, pixels: job.pixels)
        guard let png = bitmap.representation(using: .png, properties: [:]) else { fail("could not encode \(job.file)") }
        rendered.append((job.file, png))
        renderNext()
    }
}

DispatchQueue.main.async { renderNext() }
DispatchQueue.main.asyncAfter(deadline: .now() + 120) { fail("timed out") }
app.run()
