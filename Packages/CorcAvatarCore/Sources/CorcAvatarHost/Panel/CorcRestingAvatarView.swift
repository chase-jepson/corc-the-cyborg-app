import AppKit
import WebKit

/// WindowServer treats a transparent WKWebView as a rectangular mouse target. While Corc is
/// resting, an AppKit image of that same frame lets a clear pixel pass the press to the window
/// underneath. During a blink only the live eye needs WebKit. Other poses use the full web view.
@MainActor
final class CorcRestingAvatarView: NSView {
  private let web: WKWebView
  private let picture = RestPicture(frame: .zero)
  private let eyeClip = NSView(frame: .zero)
  private let supportsBlinkViewport: Bool
  private var snapshot: NSImage?
  private var request = 0
  private var pending = false
  private var mayBeResting = false

  init(web: WKWebView, supportsBlinkViewport: Bool) {
    self.web = web
    self.supportsBlinkViewport = supportsBlinkViewport
    super.init(frame: web.frame)
    eyeClip.wantsLayer = true
    eyeClip.layer?.masksToBounds = true
    picture.imageScaling = .scaleAxesIndependently
    addSubview(web)
  }

  required init?(coder: NSCoder) { nil }

  private var showsLiveEye: Bool { web.superview === eyeClip }

  override func setFrameSize(_ size: NSSize) {
    let resized = size != frame.size
    if resized { discardImage() }
    super.setFrameSize(size)
    if web.superview === self { web.frame = bounds }
    if resized { checkForRest() }
  }

  override func setFrameOrigin(_ origin: NSPoint) {
    super.setFrameOrigin(origin)
    if showsLiveEye && blinkViewport != eyeClip.frame { discardImage() }
  }

  override func layout() {
    super.layout()
    let resized = picture.frame.size != bounds.size
    if resized || (showsLiveEye && blinkViewport != eyeClip.frame) { discardImage() }
    if !showsLiveEye { web.frame = bounds }
    picture.frame = bounds
    if resized { checkForRest() }
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    discardImage()
    checkForRest()
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    discardImage()
    checkForRest()
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    discardImage()
    checkForRest()
  }

  /// Moving only the organic eyelids is safe within this rectangle for the pinned SVG and
  /// host CSS. Restrict it to the six verified geometries, including Small's 1 pt vertical offset.
  private var blinkViewport: CGRect? {
    guard supportsBlinkViewport, let scale = window?.backingScaleFactor, scale == 1 || scale == 2,
      [64, 100, 150].contains(Int(bounds.height)),
      bounds == CGRect(origin: .zero, size: CorcPanelLayout.avatarSize(height: Int(bounds.height)))
    else { return nil }
    let inWindow = convert(bounds, to: nil)
    guard inWindow.size == bounds.size, (inWindow.minX * scale).rounded() == inWindow.minX * scale,
      (inWindow.minY * scale).rounded() == inWindow.minY * scale else { return nil }
    let x = floor(bounds.width * 0.21 * scale) / scale
    let right = ceil(bounds.width * 0.48 * scale) / scale
    let top = floor(bounds.height * 0.17 * scale) / scale
    let bottom = ceil(bounds.height * 0.55 * scale) / scale
    return CGRect(x: x, y: bounds.height - bottom, width: right - x, height: bottom - top)
  }

  func willPlay(_ name: String) {
    mayBeResting = false
    guard name == "blink", picture.superview === self, !showsLiveEye,
      picture.frame == bounds, let rect = blinkViewport else {
      restoreWeb()
      return
    }
    invalidateRequest()
    // Cut the same rectangle out of the still. Painting both would darken translucent pixels.
    picture.hole = rect
    eyeClip.frame = rect
    addSubview(eyeClip)
    web.frame = CGRect(origin: CGPoint(x: -rect.minX, y: -rect.minY), size: bounds.size)
    eyeClip.addSubview(web)
  }

  func didReceiveActivePose(_ name: String) {
    mayBeResting = false
    if name == "blink" && showsLiveEye { invalidateRequest() }
    else { restoreWeb() }
  }

  private func invalidateRequest() {
    request &+= 1
    pending = false
  }

  private func restoreWeb() {
    invalidateRequest()
    guard web.superview !== self else { return }
    web.removeFromSuperview()
    eyeClip.removeFromSuperview()
    picture.removeFromSuperview()
    picture.hole = nil
    web.frame = bounds
    addSubview(web)
  }

  func discardSnapshot() {
    mayBeResting = false
    discardImage()
  }

  private func discardImage() {
    restoreWeb()
    snapshot = nil
    picture.image = nil
  }

  /// Only page-ready and stationary-state messages request a look. Reading the bridge again
  /// resolves a late message that arrived while a newer play command was already queued.
  func considerRest() {
    mayBeResting = true
    checkForRest()
  }

  private func checkForRest() {
    guard mayBeResting, !pending, web.superview != nil, let window, !bounds.isEmpty else { return }
    let size = bounds.size
    let scale = window.backingScaleFactor
    let ticket = request
    pending = true
    web.evaluateJavaScript("window.CorcBridge?.state().activeName === null") { [weak self] state, _ in
      guard let self, self.request == ticket else { return }
      guard state as? Bool == true, self.bounds.size == size, self.window?.backingScaleFactor == scale else {
        self.pending = false
        return
      }
      if let snapshot = self.snapshot {
        self.present(snapshot)
        return
      }
      let configuration = WKSnapshotConfiguration()
      configuration.afterScreenUpdates = true
      self.web.takeSnapshot(with: configuration) { [weak self] image, _ in
        guard let self, self.request == ticket else { return }
        self.pending = false
        guard self.bounds.size == size, self.window?.backingScaleFactor == scale,
          let image, Self.hasRestingArt(image, size: size, scale: scale)
        else { return }
        self.snapshot = image
        self.present(image)
      }
    }
  }

  private func present(_ image: NSImage) {
    pending = false
    web.removeFromSuperview()
    eyeClip.removeFromSuperview()
    picture.hole = nil
    picture.frame = bounds
    picture.image = image
    if picture.superview !== self { addSubview(picture) }
  }

  /// A snapshot taken before first paint can be empty. Reject it and any image missing
  /// the display's resolution or the transparent background of Corc's verified neutral art.
  private static func hasRestingArt(_ image: NSImage, size: CGSize, scale: CGFloat) -> Bool {
    var rect = NSRect(origin: .zero, size: size)
    guard let cg = image.cgImage(forProposedRect: &rect, context: nil, hints: nil),
      cg.width == Int((size.width * scale).rounded()), cg.height == Int((size.height * scale).rounded())
    else { return false }
    let rep = NSBitmapImageRep(cgImage: cg)
    return rep.colorAt(x: 0, y: 0)?.alphaComponent == 0
      && (rep.colorAt(x: cg.width / 2, y: cg.height / 2)?.alphaComponent ?? 0) > 0.5
  }
}

/// AppKit draws the neutral bitmap normally except where WebKit is showing the live eye.
@MainActor
private final class RestPicture: NSImageView {
  var hole: CGRect? { didSet { needsDisplay = true } }

  override func draw(_ dirtyRect: NSRect) {
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    if let hole {
      let outside = NSBezierPath(rect: bounds)
      outside.appendRect(hole)
      outside.windingRule = .evenOdd
      outside.addClip()
    }
    image?.draw(in: bounds, from: .zero, operation: .sourceOver, fraction: 1,
                respectFlipped: false, hints: nil)
  }
}
