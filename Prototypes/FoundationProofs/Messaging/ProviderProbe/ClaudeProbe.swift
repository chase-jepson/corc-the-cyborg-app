import Foundation
import ProofHarness

/// A completed provider probe: the runtime-derived version + executable hash and the classified
/// capability roster. Written into `provider-contracts.md` evidence.
public struct ProviderProbeReport: Sendable, Equatable {
  public let provider: String
  public let version: String
  public let executablePath: String
  public let executableSHA256: String
  public let capabilities: [ProviderCapability]

  public init(
    provider: String, version: String, executablePath: String, executableSHA256: String,
    capabilities: [ProviderCapability]
  ) {
    self.provider = provider
    self.version = version
    self.executablePath = executablePath
    self.executableSHA256 = executableSHA256
    self.capabilities = capabilities
  }
}

/// Probes Claude Code for its documented control surfaces (version + help only — NO session launch,
/// NO login). Capability classification is a PURE function of the help output so every label is
/// offline-mutation-provable; the live invocation only supplies the version, hash, and help text.
public struct ClaudeProbe: Sendable {
  private let probe: ProviderProbe

  public init(probe: ProviderProbe) {
    self.probe = probe
  }

  public func run() throws -> ProviderProbeReport {
    let invocation = try probe.invoke(arguments: ["--help"], versionArguments: ["--version"])
    return ProviderProbeReport(
      provider: "claude",
      version: invocation.version,
      executablePath: invocation.executablePath,
      executableSHA256: invocation.executableSHA256,
      capabilities: Self.classify(helpOutput: invocation.standardOutput)
    )
  }

  /// Classifies Claude's messaging-relevant surfaces from the help output. Documentation status and
  /// production eligibility come from the recorded research + rulings O-3/O-4/A1-3; `runtimeObserved`
  /// is derived from the live help text.
  public static func classify(helpOutput: String) -> [ProviderCapability] {
    let mentionsAgents = helpOutput.contains("agents")
    let mentionsHooks = helpOutput.contains("hook")

    return [
      // Official cross-session messaging — the sole live transport for same-home Claude pairs (O-1).
      ProviderCapability(
        provider: "claude",
        mechanism: .providerDirect,
        surface: "cross-session messaging (ListAgents / SendMessage; background agents)",
        documentationStatus: .stable,
        documentationCitation: "code.claude.com/docs/en/cross-session-messaging",
        authenticationBoundary: "official CLI login (spec line 363)",
        accountIsolationConstraint:
          "per-CLAUDE_CONFIG_DIR supervisor and peer registry; peers registered in another account "
          + "home are not discoverable (research: account-isolation)",
        productionEligibility: .productionEligible,
        runtimeObserved: mentionsAgents
      ),
      // safePointPromptInjection over CommandOS's own Session-Host PTY (O-3 — no provider API).
      ProviderCapability(
        provider: "claude",
        mechanism: .safePointPromptInjection,
        surface: "Session-Host PTY prompt-boundary injection (bracketed-paste honesty, delayed Enter)",
        documentationStatus: .stable,
        documentationCitation:
          "ruling O-3 (issue #3 comment 5371394383); Task 4 PTY proof; herdr §5 PTY delivery mechanics",
        authenticationBoundary: "none — CommandOS-owned PTY, no provider API consumed",
        accountIsolationConstraint: "local PTY into a session launched under a proof home",
        productionEligibility: .productionEligible,
        runtimeObserved: true
      ),
      // Managed hooks — the A1-2 safe-boundary detection ladder's primary signal (A1-3).
      ProviderCapability(
        provider: "claude",
        mechanism: .safePointPromptInjection,
        surface: "settings.json managed hooks (Stop, SessionStart) — safe-boundary detection (A1-1/A1-2)",
        documentationStatus: .stable,
        documentationCitation:
          "code.claude.com/docs/en/hooks (settings.json hooks; --include-hook-events); ruling A1-3",
        authenticationBoundary: "official CLI login; hook script is harness-owned, decision-neutral",
        accountIsolationConstraint:
          "hooks configured per proof workspace settings.json; signal drop file outside the repo",
        productionEligibility: .productionEligible,
        runtimeObserved: mentionsHooks
      ),
      // Channels — documented PREVIEW; probe-only with the O-4 promotion clause.
      ProviderCapability(
        provider: "claude",
        mechanism: .commandOSControlChannel,
        surface: "MCP channels (ordered event push into a running session)",
        documentationStatus: .preview,
        documentationCitation:
          "code.claude.com/docs/en/channels-reference (research preview; allowlist or an explicit "
          + "dangerous development flag); ruling O-4 promotion clause",
        authenticationBoundary: "official CLI login",
        accountIsolationConstraint: "per-home channel registration",
        productionEligibility: .previewOnly,
        runtimeObserved: false
      ),
      // Document fallback — labeled degraded, proven never to satisfy the live gate (spec line 394).
      ProviderCapability(
        provider: "claude",
        mechanism: .documentFallback,
        surface: "handoff document (recovery/degraded context only)",
        documentationStatus: .stable,
        documentationCitation: "spec line 394 (document fallback never satisfies live delivery)",
        authenticationBoundary: "none",
        accountIsolationConstraint: "n/a",
        productionEligibility: .degradedFallbackOnly,
        runtimeObserved: true
      ),
    ]
  }
}
