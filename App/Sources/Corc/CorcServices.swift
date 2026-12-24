import CommandOSShell
import CorcAvatarHost
import SettingsCore

/// Corc's services, built ONCE by `AppModel.wireLaneConformers` (step 6 I0 and I0b). Each is an inert stub with
/// its init dependencies fixed here, so a U-lane fills its own files and never edits `AppModel.swift`:
///
/// | Service | Seam | Folder | Lane |
/// |---|---|---|---|
/// | `CorcPanelService` | the five protocols of `CorcPanelSeams.swift` | `Panel/` | U1 |
/// | `CorcAsksService` + `CorcBubbleService` | `CorcAsksPublishing`, `CorcOpenAsksReading`; `CorcBubbleProviding` | `Bubble/` | U2 |
/// | `CorcAnswersService` | `CorcQuestionAnswering` | `Answers/` | U3 |
/// | `CorcSounds` | (a `CorcCuePolicy`) | `Sounds/` | U4 |
///
/// Who holds whom: the panel is built first and holds nothing but the dependencies; it receives the bubble
/// through `attach(bubble:)` once everything is built. The asks and the answers hold the panel (through the
/// narrow typealiases of `CorcPanelSeams.swift`) and the sounds. The answers read the asks through
/// `CorcOpenAsksReading`. The bubble holds the asks and the answers. The one cycle (panel, bubble, asks, panel)
/// is broken by the panel's WEAK bubble; this class owns the bubble.
///
/// A stub file keeps the marker line `I0 STUB` until a lane fills it (`Corc*StubPinTests`, one file per lane).
@MainActor
final class CorcServices {
  let panel: CorcPanelService
  let asks: CorcAsksService
  let bubble: CorcBubbleService
  let answers: CorcAnswersService
  let sounds: CorcSounds

  /// The quit runner: one per run, so a second `beginQuit` joins the first.
  private let quit = BoundedQuit()

  /// How long a quit waits for `stop()` before it lets the app exit anyway.
  static let quitLimit: Duration = .seconds(2)

  init(dependencies: CorcDependencies) {
    let sounds = CorcSounds(settings: dependencies.settings)
    let panel = CorcPanelService(dependencies: dependencies)
    let asks = CorcAsksService(dependencies: dependencies, sounds: sounds, panel: panel)
    let answers = CorcAnswersService(dependencies: dependencies, sounds: sounds, panel: panel, openAsks: asks)
    let bubble = CorcBubbleService(asks: asks, questions: answers)
    panel.attach(bubble: bubble)
    self.sounds = sounds
    self.panel = panel
    self.asks = asks
    self.answers = answers
    self.bubble = bubble
  }

  /// After launch (`AppDelegate`, U1): a snapshot run never calls it.
  func start() {
    panel.start()
    asks.start()
  }

  /// At quit, in this order: the asks, the call in flight (it ends its CLI), then the panel. A caller on the main
  /// thread never waits on it: it uses `beginQuit(then:)`.
  func stop() async {
    asks.stop()
    await answers.cancelAndWait()
    await panel.stop()
  }

  /// The quit path (U1 calls it from `applicationShouldTerminate`, which returns `.terminateLater`): starts
  /// `stop()`, returns at once, and calls `finish` once, when the stop ends or `limit` passes. `finish` is
  /// `NSApp.reply(toApplicationShouldTerminate: true)`. A pair (begin, then reply) rather than a blocking call,
  /// because `stop()` needs the main actor to finish and so cannot be waited on from the main thread.
  /// A second call while a quit is in flight joins it (`BoundedQuit`).
  func beginQuit(limit: Duration = CorcServices.quitLimit, then finish: @escaping @MainActor () -> Void) {
    quit.run(limit: limit, work: { [self] in await stop() }, finish: finish)
  }
}
