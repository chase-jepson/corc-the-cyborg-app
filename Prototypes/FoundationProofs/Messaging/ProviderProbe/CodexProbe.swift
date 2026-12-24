import Foundation
import ProofHarness

/// Probes Codex for its documented app-server control surfaces (version + local schema dump only —
/// NO session launch, NO account). The schema is generated locally via
/// `codex app-server generate-json-schema` into a scratch directory; capability classification is a
/// PURE function of the method set found, so every label is offline-mutation-provable.
public struct CodexProbe: Sendable {
  private let probe: ProviderProbe
  private let cliArgumentPrefix: [String]
  private let schemaOutputDirectory: String

  /// - Parameters:
  ///   - probe: the shared probe machinery (executable = `node`, hash artifact = `codex.js`).
  ///   - cliArgumentPrefix: the leading arguments that select the CLI — e.g. `["<abs>/codex.js"]`.
  ///   - schemaOutputDirectory: a scratch directory (outside the repo) for the generated schema.
  public init(probe: ProviderProbe, cliArgumentPrefix: [String], schemaOutputDirectory: String) {
    self.probe = probe
    self.cliArgumentPrefix = cliArgumentPrefix
    self.schemaOutputDirectory = schemaOutputDirectory
  }

  public func run() throws -> ProviderProbeReport {
    let invocation = try probe.invoke(
      arguments: cliArgumentPrefix + ["--version"],
      versionArguments: cliArgumentPrefix + ["--version"]
    )

    // Generate the schema locally into scratch (documented, no account), then classify by method set.
    let environment = probe.childEnvironment()
    try probe.validateIsolation(environment: environment)
    let dump = try probe.runner(
      RedactedProcessRequest(
        executable: probe.executablePath,
        arguments: cliArgumentPrefix + ["app-server", "generate-json-schema", "--out", schemaOutputDirectory],
        environment: environment,
        workingDirectory: nil,
        timeout: 60
      )
    )
    let methods =
      dump.terminationStatus == 0
      ? Self.extractMethods(fromSchemaDirectory: schemaOutputDirectory) : []

    return ProviderProbeReport(
      provider: "codex",
      version: invocation.version,
      executablePath: invocation.executablePath,
      executableSHA256: invocation.executableSHA256,
      capabilities: Self.classify(methods: methods)
    )
  }

  /// Reads the generated app-server schema and returns the set of client request methods it declares
  /// (`turn/steer`, `thread/start`, `account/rateLimits/read`, …).
  public static func extractMethods(fromSchemaDirectory directory: String) -> Set<String> {
    let clientRequest = (directory as NSString).appendingPathComponent("ClientRequest.json")
    let candidates = [clientRequest, directory]
    for candidate in candidates {
      if let methods = methodsInFileOrDirectory(candidate), !methods.isEmpty {
        return methods
      }
    }
    return []
  }

  private static func methodsInFileOrDirectory(_ path: String) -> Set<String>? {
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else {
      return nil
    }
    var text = ""
    if isDirectory.boolValue {
      guard let enumerator = FileManager.default.enumerator(atPath: path) else { return nil }
      for case let name as String in enumerator where name.hasSuffix(".json") {
        let full = (path as NSString).appendingPathComponent(name)
        if let contents = try? String(contentsOfFile: full, encoding: .utf8) {
          text += contents
        }
      }
    } else if let contents = try? String(contentsOfFile: path, encoding: .utf8) {
      text = contents
    }
    return methodNames(in: text)
  }

  private static func methodNames(in text: String) -> Set<String> {
    let pattern = #""((?:turn|thread|account|model|modelProvider)/[A-Za-z/]+)""#
    guard let expression = try? NSRegularExpression(pattern: pattern) else { return [] }
    let range = NSRange(text.startIndex..<text.endIndex, in: text)
    var found: Set<String> = []
    for match in expression.matches(in: text, range: range) {
      if let captured = Range(match.range(at: 1), in: text) {
        found.insert(String(text[captured]))
      }
    }
    return found
  }

  /// Classifies Codex's messaging-relevant surfaces from the method set. Production eligibility and
  /// `runtimeObserved` are gated on ACTUAL method presence — a missing method degrades the capability
  /// rather than defaulting to supported (5b mutation 2).
  public static func classify(methods: Set<String>) -> [ProviderCapability] {
    func capability(
      mechanism: DeliveryMechanism, surface: String, method: String,
      eligibleWhenPresent: ProductionEligibility
    ) -> ProviderCapability {
      // MUTATION POINT (5b-2): eligibility/observation follow method presence — never default to
      // supported on a schema-probe miss.
      let present = methods.contains(method)
      return ProviderCapability(
        provider: "codex",
        mechanism: mechanism,
        surface: surface,
        documentationStatus: .stable,
        documentationCitation: "developers.openai.com/codex/app-server (generate-json-schema roster)",
        authenticationBoundary: "official CLI login into the account-scoped app-server (spec line 363)",
        accountIsolationConstraint: "one app-server endpoint per CODEX_HOME; auth.json refreshed in place",
        productionEligibility: present ? eligibleWhenPresent : .ineligible,
        runtimeObserved: present
      )
    }

    return [
      capability(
        mechanism: .providerDirect,
        surface: "app-server turn/steer (expectedTurnId active-turn steering; stale turn is a typed retry)",
        method: "turn/steer", eligibleWhenPresent: .productionEligible),
      capability(
        mechanism: .providerDirect,
        surface: "app-server turn/start (queued delivery at the next safe boundary)",
        method: "turn/start", eligibleWhenPresent: .productionEligible),
      capability(
        mechanism: .providerDirect,
        surface: "app-server account/rateLimits/read (per-run-day usage ledger; R2 enforcement)",
        method: "account/rateLimits/read", eligibleWhenPresent: .productionEligible),
      ProviderCapability(
        provider: "codex",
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
