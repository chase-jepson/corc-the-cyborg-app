import Foundation
import OSLog
import WebKit

/// What the page tells Swift. The bridge sends these only when something changes, never once per frame.
public enum CorcHostEvent: Equatable, Sendable {
  /// The page's animation list, equal to the verified manifest's (a list that differs comes as `.scriptError`).
  /// Build the director from `CorcHostAssets.manifest`, never from this event.
  case ready([CorcRuntime.Animation])
  case state(activeName: String?, paused: Bool)
  /// A one-shot finished by itself. Feed it to the director as `.animationEnded`.
  case ended(String)
  /// The page was asked for a name it cannot play and showed the still pose.
  case fallback(String)
  /// A JavaScript error, or a page animation list that failed the bridge's checks. A report only: the host does
  /// not act on it. U1 answers it with `showStill()`.
  case scriptError(String)
  case loadFailed(String)
  /// The WebContent process ended (a crash or a kill). The host has already called `showStill()`.
  case webContentTerminated
}

/// One WKWebView (`CorcAvatarWebView`, which takes no input) that shows the one inline Corc SVG. The panel (U1)
/// owns where it sits on screen.
@MainActor
public final class CorcWebHost: NSObject {
  public let webView: WKWebView
  private var restingAvatar: CorcRestingAvatarView?
  /// The avatar shown in the panel. Tests and callers that need WebKit itself can still use `webView`.
  public var panelView: NSView {
    if let restingAvatar { return restingAvatar }
    let view = CorcRestingAvatarView(web: webView, supportsBlinkViewport: assets.supportsBlinkViewport)
    restingAvatar = view
    return view
  }

  public let assets: CorcHostAssets
  /// Every message the page has posted. The tests count these over 2 s to prove there is no per-frame traffic.
  public private(set) var messageCount = 0
  /// The last `refusedNavigationLimit` navigations the host refused (anything but its own loads).
  public private(set) var refusedNavigations: [URL] = []
  /// True while the still page shows (from its commit, or from the start on a host whose check failed). There is
  /// no bridge then, so `apply` does nothing.
  public private(set) var isShowingStill: Bool

  static let refusedNavigationLimit = 32
  /// Most entries the page's animation list may have; the manifest lists 18.
  static let readyListLimit = 64
  /// Longest string the bridge passes on: an error message is cut there.
  static let stringLimit = 200
  /// Longest wait for the page's stop script at shutdown, so a hung page cannot hold up quit or panel close.
  static let shutdownWait: Duration = .milliseconds(500)

  private let onEvent: (CorcHostEvent) -> Void
  private let log = Logger(subsystem: "dev.commandos.app", category: "corc-host")
  private var didStartEntryLoad = false
  /// The one page load the policy lets through next: the entry page at the first `load()`, the still page at
  /// each `showStill()`. Nothing the page starts itself is ever allowed.
  private var permittedLoad: URL?
  /// Set as `shutdown()` begins: from then on the policy refuses every navigation and `apply`/`showStill` do nothing.
  private var didShutDown = false
  private static let nameShape = try! NSRegularExpression(pattern: "^[a-z][a-z-]{0,31}$")

  public convenience init(assets: CorcHostAssets, frame: CGRect = CGRect(x: 0, y: 0, width: 100, height: 100), onEvent: @escaping (CorcHostEvent) -> Void) {
    self.init(assets: assets, frame: frame, testScripts: [], onEvent: onEvent)
  }

  /// `testScripts` run before the page's own (the tests' frame pump). Internal: the app passes none.
  init(assets: CorcHostAssets, frame: CGRect, testScripts: [String], onEvent: @escaping (CorcHostEvent) -> Void) {
    self.assets = assets
    self.onEvent = onEvent
    isShowingStill = assets.entryPage == CorcHostAssets.stillPage
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    configuration.setURLSchemeHandler(CorcSchemeHandler(files: assets.files), forURLScheme: CorcSchemeHandler.scheme)
    for script in testScripts {
      configuration.userContentController.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: true))
    }
    webView = CorcAvatarWebView(frame: frame, configuration: configuration)
    super.init()
    configuration.userContentController.add(MessageProxy(host: self), name: "corc")
    webView.navigationDelegate = self
    webView.uiDelegate = self
    // The one private WebKit key Release uses, accepted as SPI (step 6 M1 review LOW-4): WKWebView on macOS has
    // no public way to draw no background, and the panel must be transparent. Guarded, so a WebKit without the
    // key shows an opaque background instead of crashing.
    if webView.responds(to: NSSelectorFromString("_setDrawsBackground:")) {
      webView.setValue(false, forKey: "drawsBackground")
    }
    #if DEBUG
    webView.isInspectable = true
    #endif
  }

  public func load() {
    let url = Self.pageURL(assets.entryPage)
    if !didStartEntryLoad {
      didStartEntryLoad = true
      permittedLoad = url
    }
    webView.load(URLRequest(url: url))
  }

  /// Shows Corc's still image (the neutral SVG as an image; the page runs no script). The way back to a safe
  /// picture: a WebContent crash calls it by itself, and U1 calls it on `.scriptError`. A second call while its
  /// load waits does nothing, so it never cancels the first. It cannot rescue a HUNG page (the load waits until
  /// the WebContent process ends): when an evaluate never answers, call `shutdown()` and make a new host.
  public func showStill() {
    let url = Self.pageURL(CorcHostAssets.stillPage)
    guard !didShutDown, permittedLoad != url else { return }
    restingAvatar?.discardSnapshot()
    permittedLoad = url
    webView.load(URLRequest(url: url))
  }

  /// Runs the director's commands on the page. Names are checked here too; a bad name shows the still pose.
  public func apply(_ commands: [CorcCommand]) {
    guard !didShutDown, !isShowingStill else { return }
    for command in commands {
      switch command {
      case .play(let name):
        restingAvatar?.willPlay(name)
        guard Self.isAllowedName(name), let encoded = Self.jsonString(name) else {
          log.error("Corc: refused animation name; showing the still pose.")
          evaluate("CorcBridge.stop()")
          continue
        }
        evaluate("CorcBridge.play(\(encoded))")
      case .stop: evaluate("CorcBridge.stop()")
      case .pause: evaluate("CorcBridge.pause()")
      case .resume: evaluate("CorcBridge.resume()")
      case .showStill(let reason):
        log.error("\(reason, privacy: .public)")
        evaluate("CorcBridge.stop()")
      }
    }
  }

  /// Stops the animation, then detaches the bridge and drops the view: the script handlers removed, loading
  /// stopped and the view out of its superview. The stop script gets `shutdownWait` at most, and a hung page is
  /// detached all the same. The delegates stay (a web view with no navigation delegate allows every navigation)
  /// and refuse everything from here on. Call before the web view goes away (panel close, app quit), then
  /// release the host.
  public func shutdown() async {
    didShutDown = true
    restingAvatar?.discardSnapshot()
    await evaluate("window.CorcBridge && CorcBridge.teardown()", waitingAtMost: Self.shutdownWait)
    webView.configuration.userContentController.removeAllScriptMessageHandlers()
    webView.stopLoading()
    webView.removeFromSuperview()
  }

  /// Runs a script on the page and returns its result. For tests and the self-check.
  public func evaluateForResult(_ script: String) async throws -> Any? {
    try await webView.evaluateJavaScript(script)
  }

  #if DEBUG
  /// The WebContent process that renders the page, for CPU measurement. A private WebKit property: Debug builds only.
  public var debugWebContentProcessIdentifier: Int32? {
    guard webView.responds(to: NSSelectorFromString("_webProcessIdentifier")) else { return nil }
    return (webView.value(forKey: "_webProcessIdentifier") as? NSNumber)?.int32Value
  }
  #endif

  static func isAllowedName(_ name: String) -> Bool {
    nameShape.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil
  }

  private static func pageURL(_ page: String) -> URL {
    URL(string: "\(CorcSchemeHandler.scheme)://\(CorcSchemeHandler.host)/\(page)")!
  }

  private static func jsonString(_ value: String) -> String? {
    (try? JSONEncoder().encode(value)).flatMap { String(data: $0, encoding: .utf8) }
  }

  private func evaluate(_ script: String) {
    webView.evaluateJavaScript(script) { [log] _, error in
      if let error { log.error("Corc bridge call failed: \(error.localizedDescription, privacy: .public)") }
    }
  }

  /// Runs `script` and returns when it finishes or after `wait`, whichever comes first.
  private func evaluate(_ script: String, waitingAtMost wait: Duration) async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      let once = ResumeOnce(continuation)
      let timer = Task { @MainActor in
        try? await Task.sleep(for: wait)
        once.resume()
      }
      webView.evaluateJavaScript(script) { _, _ in
        timer.cancel()
        once.resume()
      }
    }
  }

  func refuse(_ url: URL) {
    refusedNavigations = Array((refusedNavigations + [url]).suffix(Self.refusedNavigationLimit))
  }

  /// Checks one page message before it becomes an event; a message that fails is dropped with a log line.
  func receive(_ body: Any) {
    messageCount += 1
    guard let event = Self.event(from: body, manifest: assets.status == .verified ? assets.manifest?.animations : nil) else {
      log.error("Corc: dropped a page message that failed the bridge's checks.")
      return
    }
    onEvent(event)
    guard !didShutDown, !isShowingStill, permittedLoad == nil else { return }
    switch event {
    case .ready, .state(activeName: nil, paused: false):
      restingAvatar?.considerRest()
    case .state(activeName: let name?, paused: _):
      restingAvatar?.didReceiveActivePose(name)
    default: break
    }
  }

  /// The event a page message stands for, or nil to drop it. Each type has its exact fields and shapes; every
  /// name passes `isAllowedName`; an error message is cut to `stringLimit` characters. The animation list must
  /// equal the verified manifest's (at most `readyListLimit` entries): any other list is a `.scriptError`.
  static func event(from body: Any, manifest: [CorcRuntime.Animation]?) -> CorcHostEvent? {
    guard let message = body as? [String: Any], let type = message["type"] as? String else { return nil }
    let fields = Set(message.keys)
    switch type {
    case "ready":
      guard fields == ["type", "animations"], let items = message["animations"] as? [Any], items.count <= readyListLimit,
        let animations = animationList(items), let manifest, byName(animations) == byName(manifest)
      else { return .scriptError("The page's animation list does not match the verified manifest.") }
      return .ready(animations)
    case "state":
      guard fields == ["type", "activeName", "paused"], let paused = message["paused"] as? Bool, let active = message["activeName"] else { return nil }
      if active is NSNull { return .state(activeName: nil, paused: paused) }
      guard let name = active as? String, isAllowedName(name) else { return nil }
      return .state(activeName: name, paused: paused)
    case "ended", "fallback":
      guard fields == ["type", "name"], let name = message["name"] as? String, isAllowedName(name) else { return nil }
      return type == "ended" ? .ended(name) : .fallback(name)
    case "error":
      guard fields == ["type", "message"], let text = message["message"] as? String else { return nil }
      return .scriptError(String(text.prefix(stringLimit)))
    default:
      return nil
    }
  }

  private static func animationList(_ items: [Any]) -> [CorcRuntime.Animation]? {
    let animations = items.compactMap { item -> CorcRuntime.Animation? in
      guard let entry = item as? [String: Any], Set(entry.keys) == ["name", "kind", "enabled"],
        let name = entry["name"] as? String, isAllowedName(name),
        let kind = entry["kind"] as? String, kind.count <= stringLimit,
        let enabled = entry["enabled"] as? Bool
      else { return nil }
      return CorcRuntime.Animation(name: name, kind: kind, enabled: enabled)
    }
    return animations.count == items.count ? animations : nil
  }

  private static func byName(_ animations: [CorcRuntime.Animation]) -> [CorcRuntime.Animation] {
    animations.sorted { $0.name < $1.name }
  }

  /// WKUserContentController keeps its handlers alive; the proxy keeps the host from being kept alive by it.
  private final class MessageProxy: NSObject, WKScriptMessageHandler {
    weak var host: CorcWebHost?
    init(host: CorcWebHost) { self.host = host }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
      let body = message.body
      MainActor.assumeIsolated { host?.receive(body) }
    }
  }

  /// Resumes a continuation once, whichever of two callers comes first.
  @MainActor
  private final class ResumeOnce {
    private var continuation: CheckedContinuation<Void, Never>?
    init(_ continuation: CheckedContinuation<Void, Never>) { self.continuation = continuation }
    func resume() {
      continuation?.resume()
      continuation = nil
    }
  }
}

extension CorcWebHost: WKNavigationDelegate {
  public func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
    if !didShutDown, let url = navigationAction.request.url, url == permittedLoad {
      permittedLoad = nil
      return .allow
    }
    if let url = navigationAction.request.url { refuse(url) }
    return .cancel
  }

  public func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
    restingAvatar?.discardSnapshot()
    isShowingStill = webView.url == Self.pageURL(CorcHostAssets.stillPage)
  }

  public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
    onEvent(.loadFailed(error.localizedDescription))
  }

  public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
    onEvent(.loadFailed(error.localizedDescription))
  }

  public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    log.error("Corc: the web content process ended; showing the still pose.")
    // A load still waiting for its decision died with the process, so the still page starts again; before the
    // event, so a handler's own showStill() finds it pending and does nothing.
    permittedLoad = nil
    showStill()
    onEvent(.webContentTerminated)
  }
}

extension CorcWebHost: WKUIDelegate {
  public func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
    nil
  }
}
