#if DEBUG
import AgentBridgeCore
import AgentSignalsCore
import Foundation
import OrchestrationCore
import SessionAllocation
import SwiftUI
import UsageCore

/// Debug ▸ Simulate … (core-three §10; V1 F3.7, F4.1–F4.3): the focused agent pane hits a usage limit or
/// a full context the way Claude reports one, so the limit banners, the stale path, Show Pane and the
/// full-context path can be driven live without spending a limit or filling a window. The lines are
/// OrchestrationCore's `SignalSimulation` (tested there). Debug builds only — the whole file is — and a
/// CommandOSShell pin keeps it out of Release.
extension AgentAutomationHub {
  /// Appends the simulation's lines to the pane's agent's `signals.jsonl`, as the hook and status-line
  /// helpers would. Nothing is typed. Returns why it could not, or nil.
  func simulate(_ simulation: SignalSimulation, pane: UUID) -> String? {
    guard let agent = agent(ofPane: pane), let layout, let watched = signals.monitor(of: pane)?.current.signals
    else { return "This pane runs no agent Corc watches." }
    let now = Date()
    let target = SignalSimulation.Pane(
      agent: agent.agentID.description, generation: agent.generation.signalValue, provider: watched.provider,
      transcriptPath: watched.cliFilePath, reportedVersion: watched.reportedVersion, reading: watched.reading(now: now))
    switch simulation.input(for: target, at: now) {
    case .failure(let refusal):
      return refusal.text
    case .success(.rollout(let records)):
      // A Codex pane reads its limit from its rollout: the records go in as if its file had them. Nothing is written.
      signals.monitor(of: pane)?.simulateRollout(records)
      return nil
    case .success(.spool(let lines)):
      for line in lines {
        let outcome = SpoolAppender.append(line, to: layout.signalsFile(agent.agentID).path)
        guard outcome == .appended else { return "Corc couldn't write the signal file: \(outcome)." }
      }
      return nil
    }
  }
}

/// The Debug menu: each simulation, for the focused session, and Corc's sample asks.
struct DebugSimulationCommands: Commands {
  let model: AppModel
  @FocusedValue(\.sessionGrid) private var grid

  /// The focused pane's provider; nil with no watched agent pane.
  private var focusedProvider: Provider? {
    guard let pane = grid?.layout.focusedID else { return nil }
    return model.automation?.hub.signals.monitor(of: pane)?.configuration.subscription.provider
  }

  private func isAvailable(_ simulation: SignalSimulation) -> Bool {
    focusedProvider.map(simulation.isAvailable(for:)) ?? true
  }

  /// A simulation a Codex pane can't take says so in the item (it has no Codex meaning).
  private func title(of simulation: SignalSimulation) -> String {
    isAvailable(simulation) ? simulation.title : "\(simulation.title) (Claude only)"
  }

  /// Simulated usage readings (memory only): `UsageStore.quotaFacts` reads them over the real ones.
  private var usageReadingMenu: some View {
    Menu("Simulate Usage Reading") {
      let accounts = model.usage.simulatedSubscriptions
      ForEach(accounts, id: \.self) { account in
        let name = AccountName.of(account, among: accounts)
        ForEach(SimulatedUsageReadings.Window.allCases, id: \.self) { window in
          Button("\(name): \(window == .fiveHour ? "5-Hour" : "Weekly") at \(Self.simulatedPercent)%") {
            model.usage.simulate(window, of: account, percent: Double(Self.simulatedPercent))
          }
        }
      }
      Divider()
      Button("Clear Simulated Readings") { model.usage.clearSimulatedReadings() }
        .disabled(model.usage.simulatedReadings.isEmpty)
    }
  }

  private static let simulatedPercent = 92

  var body: some Commands {
    CommandMenu("Debug") {
      ForEach(SignalSimulation.allCases, id: \.self) { simulation in
        Button(title(of: simulation)) {
          guard let pane = grid?.layout.focusedID, let hub = model.automation?.hub else { return }
          if let problem = hub.simulate(simulation, pane: pane) { NSLog("Corc: \(simulation.title): \(problem)") }
        }
        .disabled(grid?.layout.focusedID == nil || model.automation == nil || !isAvailable(simulation))
      }
      Divider()
      usageReadingMenu
      Divider()
      // Corc's bubble with one ask of each kind (step 6 U2 #7, `CorcAskSimulation`).
      Button(model.corc?.asks.showsSampleAsks == true ? "Hide Corc's Sample Asks" : "Show Corc's Sample Asks") {
        model.corc?.asks.showsSampleAsks.toggle()
      }
      .disabled(model.corc == nil)
    }
  }
}
#endif
