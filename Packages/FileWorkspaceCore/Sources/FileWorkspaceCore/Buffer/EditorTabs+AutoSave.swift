import DocumentCore
import Foundation

/// No automatic path asks a question or opens a panel. The caller may offer ⌘S when a choice is
/// needed; the original tabs and bytes remain available in every refusal case.
public enum EditorAutoSaveOutcome: Sendable, Equatable {
  case saved(EditorTabs)
  case conflict(Conflict)
  case needsManualSave
  case failed
  case stale
}

extension EditorTabs {
  /// Saves only the exact buffer version whose delayed timer fired. A newer edit, manual save,
  /// close or move makes the timer stale and cannot write a different buffer.
  public func autoSaving(_ buffer: EditorBuffer, with saver: EditorBufferSaver) -> EditorAutoSaveOutcome {
    guard buffer.isDirty, self.buffer(for: buffer.url) == buffer else { return .stale }
    guard !buffer.requiresManualSaveAfterMerge else { return .needsManualSave }
    do {
      switch try saver.save(buffer) {
      case .saved(let saved): return .saved(replacing(saved))
      case .conflict(let conflict): return .conflict(conflict)
      case .mustAsk, .mustSaveElsewhere: return .needsManualSave
      }
    } catch {
      return .failed
    }
  }
}
