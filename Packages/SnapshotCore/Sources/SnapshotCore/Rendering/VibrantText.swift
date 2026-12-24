import AppKit

/// Sidebar text drawn with vibrancy. On screen, the compositor blends such a layer with whatever is
/// behind the window (a `vibrantColorMatrix` filter); `cacheDisplay` ignores filters and draws the
/// layer's raw color, which in dark mode is dark gray on dark gray. For the capture, each vibrant text
/// layer is drawn in the plain label color instead: the primary label color for the strongest
/// vibrancy in the window (the rows), the secondary label color for weaker ones (section headers).
/// Only text layers whose filter is the plain "lighten or darken" kind are touched this way: icons and
/// highlights keep their raw colors (sidebar icons stay dim in dark mode).
///
/// A shape filled with a color in a vibrant sidebar (a status dot) is another case: SwiftUI fills the
/// layer white and puts the color in the filter's matrix, which the compositor applies to what is
/// behind. Capture applies the matrix to the window background color instead (`recolorFills`), so the
/// dot comes out in its color, not white.
@MainActor
enum VibrantText {
  struct Candidate {
    let layer: CALayer
    /// How far the filter lightens (dark mode) or darkens (light mode) what is behind.
    let strength: Float
  }

  /// Recolors every vibrant text layer and filled shape under `root`; the returned closure puts
  /// them back.
  static func recolor(under root: CALayer) -> () -> Void {
    let restoreFills = recolorFills(under: root, backdrop: .windowBackgroundColor)
    let candidates = find(under: root)
    guard let strongest = candidates.map(\.strength).max() else { return restoreFills }
    var undo: [() -> Void] = [restoreFills]
    for candidate in candidates {
      let color: NSColor =
        candidate.strength >= strongest - strengthTolerance ? .labelColor : .secondaryLabelColor
      guard let recolored = image(of: candidate.layer, filledWith: color) else { continue }
      let layer = candidate.layer
      let original = layer.contents
      layer.contents = recolored
      undo.append { layer.contents = original }
    }
    return { undo.reversed().forEach { $0() } }
  }

  /// Strengths this close count as the same (the rows' filters differ by rounding only).
  static let strengthTolerance: Float = 0.01

  static func find(under root: CALayer) -> [Candidate] {
    var found: [Candidate] = []
    func visit(_ layer: CALayer) {
      if !layer.isHidden, isText(layer), layer.contents != nil, (layer.sublayers ?? []).isEmpty,
        let strength = labelStrength(of: layer.filters ?? [])
      {
        found.append(Candidate(layer: layer, strength: strength))
      }
      (layer.sublayers ?? []).forEach(visit)
    }
    visit(root)
    return found
  }

  /// SwiftUI draws text into these.
  static func isText(_ layer: CALayer) -> Bool {
    String(describing: type(of: layer)) == "CGDrawingLayer"
  }

  /// Fills every vibrant shape under `root` — a layer with a solid background, nothing drawn in it and
  /// nothing inside it — with its filter's matrix applied to `backdrop`.
  static func recolorFills(under root: CALayer, backdrop: NSColor) -> () -> Void {
    guard let behind = backdrop.usingColorSpace(.sRGB) else { return {} }
    let backdropComponents: [Float] = [behind.redComponent, behind.greenComponent, behind.blueComponent, 1]
      .map(Float.init)
    var undo: [() -> Void] = []
    func visit(_ layer: CALayer) {
      if !layer.isHidden, layer.contents == nil, (layer.sublayers ?? []).isEmpty,
        let background = layer.backgroundColor, let matrix = vibrantMatrix(in: layer.filters ?? [])
      {
        let color = apply(matrix, to: backdropComponents).map(CGFloat.init)
        layer.backgroundColor = CGColor(
          srgbRed: color[0], green: color[1], blue: color[2], alpha: color[3] * background.alpha)
        undo.append { layer.backgroundColor = background }
      }
      (layer.sublayers ?? []).forEach(visit)
    }
    visit(root)
    return { undo.reversed().forEach { $0() } }
  }

  /// `matrix` (4 rows of red, green, blue, alpha, bias) applied to an RGBA color, each result in 0...1.
  static func apply(_ matrix: [Float], to color: [Float]) -> [Float] {
    (0..<4).map { row in
      let value = (0..<4).reduce(matrix[row * 5 + 4]) { $0 + matrix[row * 5 + $1] * color[$1] }
      return min(max(value, 0), 1)
    }
  }

  /// The matrix of a `vibrantColorMatrix` filter among `filters`; nil when there is none.
  static func vibrantMatrix(in filters: [Any]) -> [Float]? {
    for filter in filters {
      let object = filter as AnyObject
      guard object.responds(to: NSSelectorFromString("name")),
        object.value(forKey: "name") as? String == "vibrantColorMatrix",
        let matrix = colorMatrix(object.value(forKey: "inputColorMatrix"))
      else { continue }
      return matrix
    }
    return nil
  }

  /// The strength of a `vibrantColorMatrix` filter whose matrix only adds the same amount to red,
  /// green and blue (the label kind); nil for any other filter.
  static func labelStrength(of filters: [Any]) -> Float? {
    vibrantMatrix(in: filters).flatMap(labelStrength(ofMatrix:))
  }

  /// `matrix`: 4 rows of 5 (red, green, blue, alpha, bias). The label kind is the identity plus one
  /// bias on red, green and blue.
  static func labelStrength(ofMatrix matrix: [Float]) -> Float? {
    guard matrix.count == 20 else { return nil }
    let identity: [Float] = [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]
    let linear = (0..<4).flatMap { row in matrix[(row * 5)..<(row * 5 + 4)] }
    let bias = [matrix[4], matrix[9], matrix[14]]
    guard zip(linear, identity).allSatisfy({ abs($0 - $1) < 0.001 }), matrix[19] == 0,
      bias.allSatisfy({ abs($0 - bias[0]) < 0.001 }), bias[0] != 0
    else { return nil }
    return abs(bias[0])
  }

  /// A `CAColorMatrix` read through key-value coding: 20 floats in an `NSValue` or `Data`.
  static func colorMatrix(_ value: Any?) -> [Float]? {
    var floats = [Float](repeating: 0, count: 20)
    if let data = value as? Data, data.count == 80 {
      floats = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    } else if let value = value as? NSValue {
      value.getValue(&floats, size: 80)
    } else {
      return nil
    }
    return floats
  }

  /// `layer`'s own drawing (its shape, not its color), filled with `color`.
  static func image(of layer: CALayer, filledWith color: NSColor) -> CGImage? {
    let scale = max(layer.contentsScale, 1)
    let width = Int((layer.bounds.width * scale).rounded(.up))
    let height = Int((layer.bounds.height * scale).rounded(.up))
    guard width > 0, height > 0,
      let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }
    // Sidebar text layers hold their drawing top-down (flipped), like the hosting view they sit in.
    if layer.contentsAreFlipped() {
      context.translateBy(x: 0, y: CGFloat(height))
      context.scaleBy(x: 1, y: -1)
    }
    context.scaleBy(x: scale, y: scale)
    context.translateBy(x: -layer.bounds.minX, y: -layer.bounds.minY)
    layer.render(in: context)
    // Keep the drawing's coverage, replace its color.
    context.setBlendMode(.sourceIn)
    context.setFillColor(color.cgColor)
    context.fill(layer.bounds)
    return context.makeImage()
  }
}
