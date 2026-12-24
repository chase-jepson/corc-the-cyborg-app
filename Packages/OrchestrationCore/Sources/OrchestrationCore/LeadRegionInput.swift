import AgentSignalsCore
import Foundation
import SessionPaneCore

/// How a write into a pane counts for its lead region's proof of the flow's bottom (cl5b): SessionPaneCore's reading
/// of the bytes (`PaneScrollInput`) in AgentSignalsCore's terms (`ClaudeLeadRegionWatch.InputScroll`). The App notes
/// every write its view sends (the owner's keys, pastes and mouse reports) and every write Corc's injector makes;
/// nil: harmless on every version, nothing to note.
public enum LeadRegionInput {
  public static func scroll(_ bytes: Data, kind: PaneInputKind) -> ClaudeLeadRegionWatch.InputScroll? {
    switch PaneScrollInput.verdict(bytes, kind: kind) {
    case .harmless: nil
    case .harmlessWhereProven: .unlessProven
    case .mayScroll: .anywhere
    }
  }

  /// One write of Corc's own injector, read alone: each paste is one write with both markers, the CR one byte,
  /// and a timed-out paste's close a lone `ESC[201~` (`MonitorInjectionPane.paste`).
  public static func scroll(ofAutomationWrite bytes: Data) -> ClaudeLeadRegionWatch.InputScroll? {
    var classifier = PaneInputClassifier()
    return scroll(bytes, kind: classifier.classify(bytes))
  }
}
