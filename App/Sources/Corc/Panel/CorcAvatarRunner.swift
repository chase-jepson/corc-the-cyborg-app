import AppKit
import CorcAvatarHost
import OSLog

/// The avatar: one web host, and, once the page is ready, the director's conductor with its timer. The panel
/// service owns one and feeds it the app's events. The rules live in CorcAvatarCore, where `swift test` covers
/// them: `CorcAvatarEvents` decides what each page event does (the director only from the VERIFIED manifest, the
/// still image for a script error or a failed load, the native fallback after `CorcAvatarEvents.crashLimit` crashes,
/// nothing after `shutdown()`), and `CorcAvatarConductor` sequences the director. This file is the glue that runs
/// them on the clock.
@MainActor
final class CorcAvatarRunner {
  let host: CorcWebHost
  /// nil until the page is ready, and for a host that shows the still image only.
  private(set) var conductor: CorcAvatarConductor?
  /// Called when the page is dropped and the panel should show its native fallback.
  var onGiveUp: (() -> Void)?
  /// Called when the conductor is built (the page is ready): the service sends the state it holds.
  var onReady: ((CorcAvatarConductor) -> Void)?

  private let log = Logger(subsystem: "dev.commandos.app", category: "corc-panel")
  private var events: CorcAvatarEvents
  private var timer: Task<Void, Never>?

  init(size: CGSize) {
    // Two-phase: the event handler needs `self`, which the host's init cannot capture yet.
    // The host calls back on the main actor; the closure type does not say so.
    let box = EventBox()
    let assets = CorcHostAssets.load()
    events = CorcAvatarEvents(assets: assets)
    host = CorcWebHost(assets: assets, frame: CGRect(origin: .zero, size: size)) { event in
      MainActor.assumeIsolated { box.deliver(event) }
    }
    box.runner = self
  }

  /// The live avatar, with native transparent clicks while it rests.
  var view: NSView { host.panelView }

  func start() {
    host.load()
  }

  func shutdown() async {
    events.shutDown()
    timer?.cancel()
    timer = nil
    conductor = nil
    await host.shutdown()
  }

  // MARK: - Page events

  fileprivate func handle(_ event: CorcHostEvent) {
    switch events.handle(event) {
    case .none:
      break
    case .buildConductor(let animations):
      buildConductor(animations)
    case .feed(let input):
      conductor?.send(input)
    case .showStill(let line):
      log.error("\(line, privacy: .public)")
      host.showStill()
    case .giveUp:
      giveUp()
    }
  }

  private func buildConductor(_ animations: [CorcRuntime.Animation]) {
    let director = CorcDirector(animations: animations, clock: { ProcessInfo.processInfo.systemUptime })
    let built = CorcAvatarConductor(
      director: director, clock: { ProcessInfo.processInfo.systemUptime },
      apply: { [weak self] commands in self?.host.apply(commands) },
      didChange: { [weak self] in self?.reschedule() })
    conductor = built
    #if DEBUG
    // At .notice, so `log show` keeps it for Scripts/corc-cpu-sample.sh.
    if let pid = host.debugWebContentProcessIdentifier {
      log.notice("corc webcontent pid=\(pid, privacy: .public)")
    }
    #endif
    // The service sends what it holds; its `pageReady` plays Corc's wave and the cue of any ask that waits.
    onReady?(built)
  }

  private func giveUp() {
    timer?.cancel()
    timer = nil
    conductor = nil
    log.error("Corc: the web content process ended \(CorcAvatarEvents.crashLimit) times; showing the native fallback.")
    Task { @MainActor [weak self] in
      await self?.host.shutdown()
      self?.onGiveUp?()
    }
  }

  // MARK: - Timer

  /// One pending wait at a time: the conductor's delay is at most a second and shorter at a deadline.
  private func reschedule() {
    timer?.cancel()
    guard !events.isShutDown, let conductor else { return }
    let delay = conductor.fireDelay()
    timer = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .seconds(delay))
      guard !Task.isCancelled else { return }
      self?.conductor?.tick()
    }
  }

  /// Hands page events to the runner after its init.
  @MainActor
  private final class EventBox {
    weak var runner: CorcAvatarRunner?
    func deliver(_ event: CorcHostEvent) {
      runner?.handle(event)
    }
  }
}
