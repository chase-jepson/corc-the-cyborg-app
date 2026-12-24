import Foundation
import SessionAllocation

/// Each provider's own install and setup page, which the ask's "Install Claude…" and "Set Up Claude…"
/// open in the browser (Chase's R11, 2026-10-02). Both pages cover installing the CLI and its first
/// sign-in, which creates the account folder. Corc runs no installer itself: the CLI's makers keep
/// the steps current, and Chase sees every command before it runs.
public enum AgentSetupPage {
  public static func url(for provider: Provider) -> URL {
    switch provider {
    case .claude: claude
    case .codex: codex
    }
  }

  // Checked 2026-10-02: Claude Code's "Advanced setup" page (install, then `claude` to sign in), and
  // the Codex CLI page (developers.openai.com redirects it to ChatGPT Learn).
  private static let claude = URL(string: "https://code.claude.com/docs/en/setup")!
  private static let codex = URL(string: "https://developers.openai.com/codex/cli")!
}
