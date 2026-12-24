import CommandOSShell
import CorcAnswerCore
import Foundation

/// The live runner: reads the app's state (`CorcAnswerInputs`) and asks K1's answer core. The one door to a model
/// call (`CorcAnswerService`) is made on the first question, never at launch, and this is the only file of the App
/// that names it (a pin test).
@MainActor
final class CorcLiveQuestionRunner: CorcQuestionRunning {
  private let dependencies: CorcDependencies
  private let inputs: CorcAnswerInputs
  private var service: CorcAnswerService?
  private var answerTask: Task<CorcAnswer, Never>?

  init(dependencies: CorcDependencies, openAsks: any CorcOpenAsksReading) {
    self.dependencies = dependencies
    inputs = CorcAnswerInputs(dependencies: dependencies, openAsks: openAsks)
  }

  func prepare() async -> CorcAskInputs {
    await inputs.read()
  }

  func answer(_ question: CorcQuestion, with inputs: CorcAskInputs) async -> CorcAnswer {
    // A snapshot run starts nothing of Corc: no call, no folder.
    guard dependencies.isLive else { return .cancelled }
    guard let service = makeService() else { return .failed(topicIDs: []) }
    // The call runs in a task of its own that `cancel()` can cancel: a close that lands before K1 has registered
    // the call still stops it (K1 cancels a call whose task is already cancelled when it starts).
    let task = Task {
      await service.answer(question, accounts: inputs.accounts, counts: inputs.counts, places: inputs.places)
    }
    answerTask = task
    return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
  }

  var isLive: Bool { dependencies.isLive }

  func gitRepositoryFolder(_ inputs: CorcAskInputs) -> String? {
    CorcWorkFolder.gitRepositoryFolder(dataFolder: inputs.places.dataFolder)
  }

  func cancel() {
    answerTask?.cancel()
    service?.cancel()
  }

  /// At quit: SIGTERM, a 1 s grace, then the SIGKILL sweep; returns once the CLI is gone.
  func cancelAndWait() async {
    answerTask?.cancel()
    await service?.cancelAndWait()
  }

  private func makeService() -> CorcAnswerService? {
    if let service { return service }
    guard let help = try? CorcHelp.bundled() else { return nil }
    let made = CorcAnswerService(help: help)
    service = made
    return made
  }
}
