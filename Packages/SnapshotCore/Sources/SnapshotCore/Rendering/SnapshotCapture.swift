import AppKit

/// Renders a `SnapshotWindow` — title bar, toolbar and content — to PNG with `cacheDisplay`, the one
/// drawing path that works for a window that is never on screen.
///
/// `cacheDisplay` draws each layer itself instead of asking the window server to composite, so what
/// exists only in the compositor comes out wrong. Capture fixes what it can for the one draw and puts
/// everything back after (`MaterialFlattening`):
/// - blur backdrops (`CABackdropLayer`) draw black, so they are hidden;
/// - a scroll view's edge effect (`NSScrollPocket`) masks the whole scroll view away, so it is hidden —
///   without this the sidebar's project list vanishes;
/// - the selected-row material draws black, so it is drawn as a flat selection color;
/// - glass groups mask themselves with `destIn`/`destOut` layers, which `cacheDisplay` applies to the
///   whole window (a glass-prominent button blanked everything), so those layers are hidden;
/// - a tabs picker's selected tab came out blank, so its glass lens is drawn as a flat capsule;
/// - vibrant sidebar text keeps its raw color, dark gray in dark mode, so it is drawn in the plain
///   label colors (`VibrantText`);
/// - a view that paints itself in `draw(_:)` keeps whatever its layer last held, and a window that is
///   never on screen never gets a display pass: the classes in `redrawing` (the terminal) are drawn
///   afresh and laid over their layer's background color.
/// What it cannot fix: Liquid Glass blends with the live backdrop in the compositor, so the glass
/// sidebar and toolbar buttons show the window background through them instead of a blur.
/// The image is then laid over the window background color inside the window's rounded outline.
@MainActor
public enum SnapshotCapture {
  public struct Image {
    public let png: Data
    public let pixelWidth: Int
    public let pixelHeight: Int
  }

  /// The window as a PNG at its backing scale. `redrawing`: classes of views that paint themselves in
  /// `draw(_:)` (see above).
  public static func png(of window: SnapshotWindow, redrawing: [NSView.Type] = []) throws -> Image {
    guard let frameView = window.contentView?.superview else {
      throw SnapshotCaptureError("the window has no frame view")
    }
    frameView.layoutSubtreeIfNeeded()
    let appearance = window.effectiveAppearance
    let bounds = frameView.bounds
    let scale = window.backingScaleFactor
    let pixelWidth = Int((bounds.width * scale).rounded())
    let pixelHeight = Int((bounds.height * scale).rounded())
    guard pixelWidth > 0, pixelHeight > 0 else { throw SnapshotCaptureError("the window has no size") }

    let drawn = try bitmap(pixelWidth: pixelWidth, pixelHeight: pixelHeight, points: bounds.size)
    appearance.performAsCurrentDrawingAppearance {
      let restore = MaterialFlattening.flatten(frameView, redrawing: redrawing)
      frameView.cacheDisplay(in: bounds, to: drawn)
      restore()
    }

    let composed = try bitmap(pixelWidth: pixelWidth, pixelHeight: pixelHeight, points: bounds.size)
    guard let context = NSGraphicsContext(bitmapImageRep: composed) else {
      throw SnapshotCaptureError("could not draw into a bitmap")
    }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    appearance.performAsCurrentDrawingAppearance {
      let radius = windowCornerRadius(frameView)
      let outline = NSBezierPath(roundedRect: NSRect(origin: .zero, size: bounds.size), xRadius: radius, yRadius: radius)
      outline.addClip()
      NSColor.windowBackgroundColor.setFill()
      outline.fill()
      drawn.draw(
        in: NSRect(origin: .zero, size: bounds.size), from: .zero, operation: .sourceOver, fraction: 1,
        respectFlipped: false, hints: nil)
    }
    NSGraphicsContext.restoreGraphicsState()

    guard let png = composed.representation(using: .png, properties: [:]) else {
      throw SnapshotCaptureError("could not encode the PNG")
    }
    return Image(png: png, pixelWidth: pixelWidth, pixelHeight: pixelHeight)
  }

  /// The window's corner radius as its frame view draws it; 0 when it has none.
  static func windowCornerRadius(_ frameView: NSView) -> CGFloat {
    max(frameView.layer?.cornerRadius ?? 0, 0)
  }

  static func bitmap(pixelWidth: Int, pixelHeight: Int, points: NSSize) throws -> NSBitmapImageRep {
    guard
      let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixelWidth, pixelsHigh: pixelHeight, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
        bitsPerPixel: 0)
    else { throw SnapshotCaptureError("could not make a \(pixelWidth)x\(pixelHeight) bitmap") }
    rep.size = points
    return rep
  }
}

public struct SnapshotCaptureError: Error, Equatable, CustomStringConvertible {
  public let description: String

  public init(_ description: String) {
    self.description = description
  }
}

/// The compositor-only effects `cacheDisplay` cannot draw, found by class name (they are AppKit
/// internals with no public type), and what capture does with each.
@MainActor
enum MaterialFlattening {
  static func descendants(of view: NSView) -> [NSView] {
    view.subviews.flatMap { [$0] + descendants(of: $0) }
  }

  static func className(_ object: AnyObject) -> String {
    String(describing: type(of: object))
  }

  /// A blur that samples what is behind the window.
  static func isBackdrop(_ view: NSView) -> Bool {
    view.layer.map { className($0) == "CABackdropLayer" } ?? false
  }

  /// A scroll view's edge effect under the title bar.
  static func isScrollPocket(_ view: NSView) -> Bool {
    className(view) == "NSScrollPocket"
  }

  /// A table or list row's selection highlight.
  static func isSelectionMaterial(_ view: NSView) -> Bool {
    (view as? NSVisualEffectView)?.material == .selection
  }

  /// The flat color a selection highlight is drawn in: the accent-tinted one while its list has the
  /// keyboard, the quiet one otherwise (the sidebar, while a terminal has the keyboard).
  static func selectionColor(emphasized: Bool) -> NSColor {
    emphasized ? .selectedContentBackgroundColor : .unemphasizedSelectedContentBackgroundColor
  }

  /// Hides or repaints every effect under `root` for one draw, and draws each view of a `redrawing`
  /// class afresh; the returned closure undoes it all.
  static func flatten(_ root: NSView, redrawing: [NSView.Type]) -> () -> Void {
    var undo: [() -> Void] = []
    if let layer = root.layer {
      undo.append(hideMaskingLayers(under: layer))
      undo.append(VibrantText.recolor(under: layer))
    }
    for view in descendants(of: root) where !view.isHidden {
      if isBackdrop(view) || isScrollPocket(view) {
        view.isHidden = true
        undo.append { view.isHidden = false }
      } else if let material = view as? NSVisualEffectView, isSelectionMaterial(view), let layer = view.layer {
        let background = layer.backgroundColor
        let shownSublayers = (layer.sublayers ?? []).filter { !$0.isHidden }
        shownSublayers.forEach { $0.isHidden = true }
        layer.backgroundColor = selectionColor(emphasized: material.isEmphasized).cgColor
        undo.append {
          shownSublayers.forEach { $0.isHidden = false }
          layer.backgroundColor = background
        }
      } else if redrawing.contains(where: { view.isKind(of: $0) }), let cover = freshDrawing(of: view) {
        view.layer?.addSublayer(cover)
        undo.append { cover.removeFromSuperlayer() }
      } else if view is NSSegmentedControl, let layer = view.layer {
        undo.append(flattenSelectedTab(under: layer))
      }
    }
    return { undo.reversed().forEach { $0() } }
  }

  /// Compositing that only means something inside a Liquid Glass group: on screen it masks the group;
  /// `cacheDisplay` applies it to the whole drawing. A `.glassProminent` button's `destIn` layer left
  /// the window blank but for the button, and a tabs picker's `destOut` layer blanked its selected tab
  /// (both found by lane-proto). Such layers are hidden for the draw.
  static let maskingCompositingFilters: Set<String> = ["destIn", "destOut"]

  static func compositingFilterName(_ layer: CALayer) -> String? {
    guard let filter = layer.compositingFilter else { return nil }
    if let name = filter as? String { return name }
    let object = filter as AnyObject
    return object.responds(to: NSSelectorFromString("name")) ? object.value(forKey: "name") as? String : nil
  }

  static func hideMaskingLayers(under root: CALayer) -> () -> Void {
    let masking = layerTree(root).filter {
      !$0.isHidden && compositingFilterName($0).map(maskingCompositingFilters.contains) == true
    }
    masking.forEach { $0.isHidden = true }
    return { masking.forEach { $0.isHidden = false } }
  }

  /// A macOS 27 tabs picker (a segmented control) redraws its selected tab's label through a Liquid
  /// Glass lens (`SDFLayer`) that `cacheDisplay` cannot draw; the lens is drawn as a flat capsule, so
  /// the label under it shows (its `destOut` cut is hidden by `hideMaskingLayers`). Found by lane-proto.
  static func flattenSelectedTab(under root: CALayer) -> () -> Void {
    var undo: [() -> Void] = []
    for layer in layerTree(root) where !layer.isHidden {
      if className(layer) == "SDFLayer" {
        let background = layer.backgroundColor
        let radius = layer.cornerRadius
        let shown = (layer.sublayers ?? []).filter { !$0.isHidden }
        shown.forEach { $0.isHidden = true }
        layer.backgroundColor = NSColor.controlColor.cgColor
        layer.cornerRadius = layer.bounds.height / 2
        undo.append {
          shown.forEach { $0.isHidden = false }
          layer.backgroundColor = background
          layer.cornerRadius = radius
        }
      }
    }
    return { undo.reversed().forEach { $0() } }
  }

  static func layerTree(_ layer: CALayer) -> [CALayer] {
    [layer] + (layer.sublayers ?? []).flatMap(layerTree)
  }

  /// `view` drawn now by its own `draw(_:)` (subviews included), on its layer's background color, as a
  /// layer that covers it.
  static func freshDrawing(of view: NSView) -> CALayer? {
    guard let layer = view.layer, view.bounds.width > 0, view.bounds.height > 0,
      let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)
    else { return nil }
    view.cacheDisplay(in: view.bounds, to: rep)
    let cover = CALayer()
    cover.frame = layer.bounds
    cover.backgroundColor = layer.backgroundColor
    cover.contents = rep.cgImage
    cover.contentsGravity = .resize
    return cover
  }
}
