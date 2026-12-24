import CorcAnswerCore
import CorcAsksCore
import Foundation
import OrchestrationCore
import SessionAllocation
import SessionPaneCore
import SettingsCore

/// The pure mappings from the app's own types to CorcAnswerCore's counts (CorcAnswerCore README, "Field map"), one
/// case for case. No state and no text: `CorcAnswerInputs` reads the services and calls these.
enum CorcCountMappings {
  static func limit(_ reading: AccountLimitReading) -> CorcLimitReading {
    switch reading {
    case .atLimit: .atLimit
    case .belowLimit: .belowLimit
    case .unknown: .unknown
    }
  }

  static func activity(_ status: PaneStatus) -> CorcPaneActivity {
    switch status {
    case .working: .working
    case .waiting: .waiting
    case .idle: .idle
    case .exited: .ended
    }
  }

  static func counted(_ kind: CorcAskKind) -> CorcAskKindCounted {
    switch kind {
    case .limit: .limit
    case .contextFull: .contextFull
    case .rotation: .rotation
    case .changedContract: .changedContract
    case .messages: .messages
    case .waiting: .waiting
    case .playbooks: .playbooks
    case .fileConflict: .fileConflict
    case .notificationsOff: .notificationsOff
    }
  }

  static func rotation(_ mode: RotationMode) -> CorcRotationSetting {
    switch mode {
    case .automatic: .automatic
    case .ask: .ask
    case .off: .off
    }
  }

  static func limitPolicy(_ policy: LimitPolicySetting) -> CorcLimitPolicySetting {
    switch policy {
    case .waitAndResume: .waitAndResume
    case .keepWorking: .keepWorking
    case .ask: .ask
    }
  }
}
