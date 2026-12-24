/// What the avatar does with each event of its page (plan §4.6), as rules the App's `CorcAvatarRunner` follows:
/// - the director is built once, when the page is ready, and only from a VERIFIED manifest (never from the page's
///   own list); a host whose check failed shows the still image and gets no director;
/// - a script error or a failed load shows the still pose;
/// - after `crashLimit` web content crashes the page is given up: the panel shows its native fallback;
/// - after `shutDown()`, or once given up, every event is ignored.
public struct CorcAvatarEvents: Sendable {
  /// A web content process that ends this many times gives up the page.
  public static let crashLimit = 3

  public enum Action: Equatable, Sendable {
    case none
    /// Build the director from these animations (the verified manifest's).
    case buildConductor([CorcRuntime.Animation])
    /// Send this input to the conductor.
    case feed(CorcInput)
    /// Show the still pose and log this line.
    case showStill(log: String)
    /// Drop the page and show the native fallback.
    case giveUp
  }

  private let verifiedAnimations: [CorcRuntime.Animation]?
  public private(set) var crashes = 0
  public private(set) var hasConductor = false
  public private(set) var isShutDown = false
  public private(set) var isGivenUp = false

  public init(assets: CorcHostAssets) {
    verifiedAnimations = assets.status == .verified ? assets.manifest?.animations : nil
  }

  public mutating func shutDown() {
    isShutDown = true
  }

  public mutating func handle(_ event: CorcHostEvent) -> Action {
    guard !isShutDown, !isGivenUp else { return .none }
    switch event {
    case .ready:
      guard !hasConductor, let animations = verifiedAnimations else { return .none }
      hasConductor = true
      return .buildConductor(animations)
    case .ended(let name):
      return hasConductor ? .feed(.animationEnded(name)) : .none
    case .scriptError(let message):
      return .showStill(log: "Corc page error; showing the still pose: \(message)")
    case .loadFailed(let message):
      return .showStill(log: "Corc page load failed; showing the still pose: \(message)")
    case .webContentTerminated:
      // The host has shown the still pose already.
      crashes += 1
      guard crashes >= Self.crashLimit else { return .none }
      isGivenUp = true
      hasConductor = false
      return .giveUp
    case .state, .fallback:
      return .none
    }
  }
}
