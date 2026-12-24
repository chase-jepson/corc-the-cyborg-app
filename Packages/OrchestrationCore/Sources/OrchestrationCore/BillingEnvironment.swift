/// The variables that bill an agent to API credit or send it to another endpoint (G5, PP2a). A
/// cancelled subscription plus one of these in the login environment can bill API credit the usage
/// view never sees. Usage probes drop them (`UsageCore.ProbeEnvironment`); audits drop the wider
/// `ANTHROPIC_` / `OPENAI_` families (`AuditEnvironment`, a superset). Interactive launches keep them
/// until the owner rules on Q7 (A7).
///
/// Names, not whole families: the rest of `ANTHROPIC_` / `OPENAI_` neither bills nor reroutes.
/// `CLAUDE_CODE_USE_*` (Bedrock, Vertex, Foundry) is already dropped by the `CLAUDE_CODE_` prefix.
/// `CODEX_ACCESS_TOKEN` replaces Codex's file sign-in, so the run is no longer the account's (PP0).
public enum BillingEnvironment {
  public static let names: Set<String> = [
    "ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "ANTHROPIC_BASE_URL",
    "OPENAI_API_KEY", "OPENAI_BASE_URL", "CODEX_API_KEY", "CODEX_ACCESS_TOKEN",
  ]
}
