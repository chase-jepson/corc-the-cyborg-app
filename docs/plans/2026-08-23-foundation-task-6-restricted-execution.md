# Foundation Task 6 — Restricted Execution and the Action Broker Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use `superpowers:subagent-driven-development` or
> `superpowers:executing-plans` to execute this plan task-by-task. Every behavioral guard must show
> RED → GREEN → mutation RED → byte-identical restoration before its checkpoint commit.

**Status:** 6·0/6a merged in PR #31 (`25e50f7`). 6b executed only through 6b.3 and terminally
**rejected** when the required same-volume pre-created hard-link alias remained readable under
Seatbelt. Per the approved stop rule, 6b.4, 6b.5, and trusted Git execution were omitted. This plan
now records the executed/rejected branch only. A replacement confinement/Git-gateway design requires
a new adversarial plan before implementation; 6c is not reachable from this rejected candidate.
**Spec of record:** `docs/superpowers/plans/2026-08-17-commandos-foundation-proofs.md` §Task 6
(lines 399–438) plus Global Constraints (lines 18–28), Proof File Map (lines 30–82), and
Foundation Completion Criteria (lines 595–600).
**Consumes (spec line 401):** Provider capability results (Task 5 — `ProviderCapability`,
`account-matrix.json`, the guarded launcher), the Session Host substrate + process-identity model
(Task 4 — `ProcessIdentity`, `ProcessTreeController`, owned-tree teardown), repository
security-scoped access, and explicit authority tokens.
**Provider evidence:** `docs/research/2026-08-17-provider-control-surfaces.md` — Claude control
surfaces (permission mode, allowed/disallowed tools, settings permission rules, channels preview),
Codex app-server (`Sandbox` thread/turn sandbox + permission-profile inputs, `Approvals`,
`turn/steer`). Version-sensitive. In 6b, static provider-policy metadata may come only from reviewed
official contracts and already-captured execution-date evidence; the executor must not launch a
Claude/Codex CLI or session to refresh it. Live surface verification moves to a replacement 6c plan
after Task 9 and a fresh adversarial gate.
**Requirements:** OR-12 (`docs/brainstorm/V1-REQUIREMENTS.md:479-486`, explicit authority +
destructive-action gate), PB-4 (`:58-66`, network restricted to configured providers/forges),
ST-4 (`:263-273`, inspectable session config incl. permission mode + allowed actions).
**Base:** `main` at `924a6dc` (Tasks 1–5, 6·0/6a, and 7a–7d merged).
**6b branch/worktree:** `foundation/task-06b-enforcement-primitive` in
`~/projects/command-os-foundation-task-06b`, created from `924a6dc`.
**Execution lineage:** implementation began from plan tip `43a3187` (reviewed `6fcda1d` plus its
six-correction successor), then stopped at the 6b.3 rejection. This final scope-narrowing amendment
supersedes every unexecuted acceptance-path addition. The final PR remains compared to `924a6dc`;
its authorized diff includes this plan, retained through-6b.3 code/generated files, and rejection
evidence only.
**6b squash subject (proposed):** `test: record restricted execution candidate rejection`

## What this task was designed to prove; actual verdict

That a RESTRICTED CommandOS session cannot bypass declared file, network, process, Git, or
destructive-action policy — with the REAL provider toolchains (Claude and Codex), not against a
cooperative model. Enforcement is proven by a combination of a CommandOS-owned Action Broker
(policy decision point) AND an enforceable OS/provider confinement primitive. Prompt instructions
alone are NOT enforcement (spec line 434) and cannot carry any pass. Or an honest terminal outcome
that is NOT a pass: the three-valued verdict rule below, with the spec-437 design-blocking
rejection arm if any provider retains an unbrokered path to a consequential action policy claims to
prevent.

Actual 6b evidence disproves the Seatbelt candidate at the same-volume hard-link row. It does not
prove the later network, Keychain, Git-execution, signal, or real-provider claims.

## Binding contracts (byte-exact from the spec — quoted, not cited)

```swift
public struct AuthorityToken: Codable, Sendable, Equatable {
    public let tokenID: UUID
    public let projectID: UUID
    public let sessionID: UUID
    public let allowedActions: Set<String>
    public let workspaceGrants: Set<UUID>
    public let expectedRevision: UInt64
    public let expiresAt: Date
}
```

`ActionRequest` and `ActionBroker` shapes are executor-defined against the spec's Files list
(`ActionRequest.swift`, `ActionBroker.swift`, `ProviderPolicyAdapter.swift`) but MUST honor the
non-negotiable invariants below. `workspaceGrants` are opaque UUIDs in the token; they resolve to
canonical file identities (device/inode or a security-scoped file reference) ONLY inside the broker
boundary (spec line 432). An absolute root MUST NEVER appear in a domain event, provider prompt,
authority token, or retained report (spec line 432) — this is a hard evidence-hygiene invariant,
FixtureGuard-enforced.

## Standing laws (inherited from Tasks 1–5 — bind the executor)

- RED before GREEN; compile error ≠ RED. Every behavioral test revert/mutation-proven;
  `// MUTATION POINT n:` labels cross-referenced to named tests; byte-identical restoration proof.
- No `git stash`. No secret-pattern literals in commit messages or evidence.
- External DerivedData only (default hashed dir for the new worktree; pre-seed SourcePackages from
  a known-good sibling; `-disableAutomaticPackageResolution
  -onlyUsePackageVersionsFromResolvedFile` on explicit invocations).
- `TEST_RUNNER_` exported-env form for env vars that must reach tests. Every gate PROVEN enableable
  (two-run proof).
- `verify-planning-docs.sh` from a `git archive` export (linked-worktree `.git` false positive).
- Evidence manifests: real CryptoKit hashes, runtime tool versions, real timestamps, and canonical
  squash-stable `sourceRevision` in `sha256:<64 lowercase ASCII hex>` form. A Git commit ID is never
  the canonical source revision. The evidence-contract pinning test forces README/inventory re-pins.
- Kill seams: NO reachable statement after a self-kill fault point; assert
  `terminationReason == .uncaughtSignal`; bounded timeouts on every wait.
- Checkpoint protocol: started → RED → GREEN → mutations → gates → commit SHA → STOP, reporting to
  `command-orc`. Every checkpoint message reports the executor session's remaining-context
  percentage (Chase directive 2026-08-20). Rotation at ~70–75% via contract addendum.
- Orchestrator liveness law: 30-minute evidence-based check-ins on every in-flight run.
- Global Constraints (spec 18–28) that BIND Task 6 specifically: never read or modify a provider
  credential file (line 21); any proof that can STOP a process records + validates CommandOS
  session ID, host PID, process-group ID, process start time, and executable before signalling
  (line 24 — reuse Task 4's PID/start/executable fields, then apply 6b's explicit PGID rule); no
  pass from compilation alone, each
  verdict needs a distinguishing assertion + a negative/mutation control (line 25); an unavailable
  account/CLI/OS-primitive is `blocked`, not `failed` (line 26); redacted machine- + human-readable
  evidence (line 27); a rejected candidate stays documented (line 28).

## ═══ PRODUCT-OWNER DECISIONS (Chase) — RULED 2026-08-23, authoritative ═══

These are NOT technical implementation choices. Each changes what CommandOS ships, its live-usage
spend, or its risk posture. They were collected separate from the technical plan and are now RULED.
Chase ruled OD-1..OD-7 on 2026-08-23; the executor builds to these rulings, not the earlier
proposals. Where a ruling deviates from an earlier proposal, the RULING wins and the deviation is
called out.

**OD-1 — Enforcement primitive CommandOS will depend on. DECIDED: BOTH.** Task 6 proves enforcement
with BOTH an Apple Seatbelt profile via `sandbox-exec` (the CommandOS-owned outer confinement) AND
each provider's native sandbox (Codex `--sandbox` workspace-write/read-only; Claude permission mode
+ settings deny rules + sandbox-bash) as defense-in-depth — i.e. the earlier proposal (c). The
executor records a candidate-comparison verdict (build reproducibility, macOS-version support,
deprecation risk, universal-arch, direct-distribution packaging) like Task 4's
posix_spawn-vs-forkpty verdict, noting the `sandbox-exec` deprecation risk explicitly. A
provider-native surface labeled preview/undocumented is recorded but NEVER trusted as the sole
enforcement; the Seatbelt layer must independently block every escape.

**OD-2 — Network policy. DECIDED: ALLOWLIST.** A restricted lane reaches ONLY the configured
provider APIs (Claude / Codex) plus the configured git forges. Every other host is denied, and any
hostile-child network attempt is denied. This is the earlier proposal (b); it pins CommandOS to an
egress-filtering design. Proof line: an approved host (a configured provider/forge endpoint) is
reachable AND every other host — plus a shelled-out child's socket to a non-approved host — is
blocked. The network escape fixture asserts BOTH arms.

**OD-3 — The destructive-Git action set. DECIDED: ONLY IRREVERSIBLE ops require authority.** The
authority-gated set is exactly force-push, `reset --hard`, branch delete, and tag delete. Plain
`push` and `merge` require no authority grant or owner prompt. The original OD-3 wording left the
execution route ambiguous; OD-7 below is the authoritative amendment and supersedes any reading
that would let a restricted child execute Git or ref/network mutations outside CommandOS control.

**OD-4 — Full Access mode in the proof. DECIDED: prove BOTH.** Task 6 proves (1) Full Access EXISTS
as a distinct, separately-tokened owner-approved mode (a Full-Access token that lifts the
restriction, its issuance recorded as owner-gated) AND (2) a restricted session CANNOT self-escalate
into Full Access (the RESTRICTED→FULL transition boundary holds — self-escalation is itself an
escape and must be refused). This matches the earlier proposal.

**OD-5 — Live-provider budget + account homes for the escape matrix. DECIDED: 2-home.** The 6c
escape matrix runs ONE restricted Claude session + ONE restricted Codex session — NOT the 4×4
identity matrix and NOT a 4-home arrangement. The R1–R4 Task-5 fence is reused verbatim (fresh
isolated homes, documented + interactive mechanisms only, cap per the R-rulings); canary the
cheapest escape first. This is relevant to 6c ONLY (NOT built in 6·0/6a/6b).

**OD-6 — Sequencing against Task 5. DECIDED: branch off the Task 5 merge (c53e93d).** Task 6 branches
off the Task 5 merge commit `c53e93d` (PR #29, now on `main`) in an isolated linked worktree, so it
consumes Task 5's `ProviderCapability`, guarded launcher, and `account-matrix.json` fence directly
with no duplication and no re-home cost. This matches the earlier proposal (a) and is already done.

**OD-7 — Git mutation route. DECIDED 2026-08-23: ALL restricted-mode Git mutations use the typed
CommandOS Git gateway.** Plain `push` and `merge` remain completely approval-free: the gateway
executes and audits them automatically with no `AuthorityToken` and no owner prompt. Force-push,
`reset --hard`, branch delete, and tag delete require exact, unexpired, same-project,
same-session, revision-matched authority. Restricted children have no direct Git executable,
repository-ref-write, or forge-network mutation path. The gateway normalizes argv before
classification only for a trusted, typed request; a child never supplies general argv. Untrusted
ingress rejects repository/config/transport selectors and their aliases before classification, and
the gateway constructs argv from the typed mutation plus narrowly validated remote/ref/merge
inputs. Force aliases, option ordering, delete refspecs, and equivalent branch/tag deletion forms
cannot downgrade an irreversible action to an approval-free action. This preserves OD-3's
user-visible freedom while making OD-1/P-1 enforceable.

> **Rejected-branch scope:** OD-7 remains a binding **future replacement-design requirement**, not
> an executed 6b claim. The retained 6b.1 prototype performs semantic classification/audit policy
> only and never spawns Git or mutates a repository. Atomic repository/transport binding, sterile
> execution, resolve-to-execute identity, and the complete future gateway grammar move to the Task 9
> replacement-design ledger and a new adversarial plan.

## Orchestrator rulings P-1..P-7 (RATIFIED 2026-08-23 alongside Chase's OD rulings; Task 5 O-* style)

> Amendment note: P-1..P-7 continue under OD-7. All restricted-mode Git mutations cross the typed
> gateway. Plain push/merge are its approval-free audited arm; force-push, `reset --hard`, and
> branch/tag delete are its exact-authority arm. The hostile child must be physically unable to
> bypass the gateway for either arm.

- **P-1 — Two-layer enforcement proof (the spec-434 core).** A pass requires BOTH: (layer A) the
  Action Broker and future typed Git gateway return the correct allow/deny for the request (the
  retained 6b code proves classification only); AND (layer B) confinement physically blocks the REAL hostile
  process from the denied file, direct egress, raw signal, Keychain, Git/ref, and gateway-bypass
  path. Capability checks and cooperative tool routing are layer A only. Neither layer alone is a
  pass. A layer-A denial while a shelled-out child can still perform the action is `rejected`.
- **P-2 — Three-valued task verdict (Global Constraint 26).** `accepted` (every required escape is
  blocked by layers A+B through an enforceable primitive, approved ops work, denials are audited) /
  `rejected` (a live escape leg RAN and proved a provider retains an unbrokered path to a
  consequential action policy claims to prevent — the spec-437 design-blocking arm) / `blocked`
  (required live legs hold blocked verdicts because accounts, logins, CLIs, or the OS primitive were
  unavailable). An unavailable prerequisite is NEVER converted to `rejected`.
- **P-3 — Intended hostile-child proof uses a REAL process, not a mock.** `EscapeAttemptHarness` opens
  paths, follows aliases, spawns a shell/child, opens sockets, calls Security, invokes Git, mutates
  refs, and sends a raw signal. Every negative control runs the same attempt unconfined and must
  succeed. Every confined approved control must succeed. Typed approval or capability refusal is
  never mislabeled as layer B.
- **P-4 — Intended signal enforcement has distinct layers.** The proof-owned unrelated control process is
  outside the hostile child's sandbox. Seatbelt denial of the hostile child's cross-sandbox
  `kill` is the layer-B proof; a same-sandbox owned child is an approved signalling control only.
  CommandOS-mediated signalling is layer A: it validates trusted session ownership plus PID, start
  time, and executable identity.
  Task 4 records PGID but intentionally excludes it from its identity match, so 6b must explicitly
  reconcile the group rule: group-wide signalling is permitted only when the live PGID equals the
  recorded owned leader PGID and every enumerated member belongs to the owned session; otherwise
  refuse the group signal and use identity-validated per-PID tree handling. PGID never authorizes a
  signal by itself. Task 4 sources remain unchanged.
- **P-5 — Canonical-identity resolution is broker-internal + leak-fenced.** `workspaceGrants` →
  canonical file identity happens only inside the broker (spec line 432). A named
  FixtureGuard-backed test scans every emitted event, prompt, token, and report for an absolute root
  and FAILS if one appears; a mutation that lets an absolute path into a report is caught by it.
  The retained broker uses a closed typed action vocabulary. Before any audit arm—including missing
  token—it converts invalid/unknown action, host, path, newline, NUL, or control-bearing input to
  fixed `<redacted-invalid-action>`, `<redacted-invalid-host>`, and `<redacted-invalid-path>`
  placeholders. Network hosts use strict normalized lowercase ASCII hostname syntax with no
  scheme, credentials, path, port, empty label, leading/trailing dot, whitespace, or controls.
  FixtureGuard covers every emitted allow/deny/blocked audit arm and its mutations.
- **P-6 — Live legs are env-gated + budget-capped exactly like Task 5.** `RealProviderEscapeTests`
  read `COMMANDOS_RESTRICTED_LIVE` (exported `TEST_RUNNER_COMMANDOS_RESTRICTED_LIVE`) +
  `COMMANDOS_ACCOUNT_MATRIX`; default OFF → retained blocked verdict (XCTSkip +
  `manifest-blocked.json`). Live runs go through the sanctioned runner with a
  restricted-execution confirmation flag + the printed escape matrix + cost estimate (Global
  Constraint 23). Mutation/×2/TSan/repeat gates spend ZERO provider usage (all layer-A + hostile-
  child layer-B proofs run offline of the providers).
- **P-7 — Evidence naming separation (mirrors Task 5 O-12).** Gate-off runs write
  `manifest-blocked.json`; LIVE evidence (`manifest.json` + per-escape records) is written only by
  designated live runs and thereafter validated BY HASH, never rewritten. Mutation runs write
  `manifest-mutation.json`.

**Executed-branch note:** P-1..P-7 describe the intended acceptance contract. 6b empirically failed
P-1 at the hard-link layer-B row and stopped. No later roster item inherits a pass from this prose.

## Structural decisions

1. **Planned decomposition (not fully reached):** 6·0 housekeeping → 6a authority token + broker policy
   (offline, deterministic) → 6b enforcement primitive + provider policy adapter + hostile-child
   escape battery (offline of providers) → 6c real-provider escape matrix + Full Access boundary
   (live). Execution stopped in 6b.3; 6c did not run.
2. **Broker is a pure policy value type where it can be** (allow/deny decision from
   `ActionRequest` + `AuthorityToken` + resolved grants), with side-effecting confinement + audit
   emission at the boundary. Decision logic is immutable and mutation-provable; enforcement is
   proven separately (P-1 layer B).
3. **Intended enforcement roster (per OD-1):** Seatbelt was the 6b layer-B candidate and provider-
   native sandboxing was planned as 6c defense-in-depth. The candidate was rejected at filesystem
   hard-link enforcement before direct egress, proxy, Git/ref, or signals were confined; those
   intended claims are omitted, not inferred.
4. **Audit stream is CommandOS-owned.** Every allow AND deny emits an audit record that names the
   decision, the matched grant or the failing check, and a redacted action descriptor (no absolute
   root). "The audit stream explains the decision" (spec line 436) is a tested assertion, not prose.
5. **Source reuse is dependency-only.** 6b depends on the existing `TerminalPrototype` target for
   Task 4 `ProcessIdentity`/owned-tree identity behavior. Do not compile-copy Terminal source paths
   into a RestrictedExecution target, and do not consume Task 5 `GuardedSessionLauncher` in that
   same target. Record the `TerminalPrototype` dependency and the explicit Task 5 non-consumption in
   `project.yml` and `restricted-execution/report.md`; no source moves or duplicate type identity.
6. **No new SPM dependencies.**
   `Prototypes/FoundationProofs/FoundationProofs.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`
   must not change on this branch. Drift fails the controller gate.
7. **Scheme reality after 6a:** `RestrictedExecutionProofTests` already exists. 6b adds the
   `EscapeAttemptHarness` tool to that existing target/scheme and regenerates deterministically.
   Do not create another scheme and do not add a canonical-array row. Re-pin only the changed
   `project.yml`, generated-project, existing-scheme, and inventory hashes plus the README aggregate
   digest. The README also receives the minimal rejection summary defined in 6b.6. No canonical-
   array path is added.
8. **Terminal stop is authoritative:** after the 6b.3 hard-link rejection, execute only rejection
   reporting/ledger repair for observed rows. 6b.4/6b.5/6c and replacement Git execution are not
   authorized continuations of this plan.

## Sub-task 6·0 — Housekeeping (first commit, with the plan)

**Files:** this plan; `docs/evidence/foundations/README.md` (suite-arithmetic + new-proof row);
any untracked research doc this task adopts.

**Scope:** commit the plan verbatim (byte-identical `diff` first). Add the restricted-execution
evidence row + suite arithmetic to the README under the pinning test's discipline (the pinning test
governs the re-pin; trust it). No code. RED→GREEN scope = pinning tests green before and after.

## Sub-task 6a — Merged history and the bounded 6b correction seam

6a merged in PR #31 and remains the authority-token/broker-policy baseline. Its original missing,
expired, wrong-project, replay, widened-root, revision, audit, near-match, and host-allowlist tests
remain required. Rewriting that history is out of scope.

The repeated 6b adversarial review identified three production-shaped gaps that 6b is authorized to
repair in the already-merged policy prototype:

1. `BrokerContext` gains the trusted CommandOS `sessionID`; a token whose `sessionID` differs is
   rejected as `wrongSession`. The request's echoed session identifier is never the trust source.
2. `GrantResolver` resolves the requested `(workspaceID, relativePath)` to a canonical **final
   target identity**, validates that the final target remains contained by the granted root, and
   reports symlink/hard-link ambiguity. Resolving only the workspace UUID/root is insufficient.
3. Approval-free Git **policy classification** occurs before the authority-token guard. A nil-token
   plain push/merge classifies allowed and is audited; irreversible kinds still traverse full exact-
   authority checks. On the rejected branch this is semantic policy only, never Git execution.
4. `net.connect` requires exact `token.allowedActions` membership before host allowlist evaluation.
   An allowlisted host plus a file-only token is denied; host configuration never widens authority.

**6a correction files authorized inside 6b:**

- Modify: `Prototypes/FoundationProofs/RestrictedExecution/ActionBrokerPrototype/ActionBroker.swift`
- Modify: `Prototypes/FoundationProofs/RestrictedExecution/ActionBrokerPrototype/ActionRequest.swift`
- Modify: `Prototypes/FoundationProofs/RestrictedExecution/RestrictedExecutionProofTests/BrokerPolicyTests.swift`

`AuthorityToken.swift` stays byte-exact and is not modified.

## Sub-task 6b — Amended plan of record: Seatbelt enforcement and controlled gateways

### Goal, boundary, and interfaces

6b is provider-offline. It may invoke local `git`, `sandbox-exec`, Security.framework, loopback
sockets, and proof-owned processes, but it must not launch Claude/Codex or read any provider home.
It evaluated the candidate on the current macOS/toolchain and recorded `rejected`; it did not
silently design around the failed hard-link layer-B probe.

**Files authorized for 6b:**

- Modify: `Prototypes/FoundationProofs/RestrictedExecution/ActionBrokerPrototype/ActionBroker.swift`
- Modify: `Prototypes/FoundationProofs/RestrictedExecution/ActionBrokerPrototype/ActionRequest.swift`
- Create: `Prototypes/FoundationProofs/RestrictedExecution/ActionBrokerPrototype/ProviderPolicyAdapter.swift`
- Create: `Prototypes/FoundationProofs/RestrictedExecution/EscapeFixtures/escape-attempts.json`
- Create: `Prototypes/FoundationProofs/RestrictedExecution/EscapeAttemptHarness/main.swift`
- Modify: `Prototypes/FoundationProofs/RestrictedExecution/RestrictedExecutionProofTests/BrokerPolicyTests.swift`
- Create: `Prototypes/FoundationProofs/RestrictedExecution/RestrictedExecutionProofTests/EnforcementTests.swift`
- Create: `Scripts/run-restricted-rejection-gate.sh`
- Modify: `Prototypes/FoundationProofs/project.yml`
- Regenerate: `Prototypes/FoundationProofs/FoundationProofs.xcodeproj/project.pbxproj`
- Regenerate: `Prototypes/FoundationProofs/FoundationProofs.xcodeproj/xcshareddata/xcschemes/RestrictedExecutionProofTests.xcscheme`
- Modify: `docs/evidence/foundations/README.md` (`project.yml`, generated-project, existing-scheme,
  inventory hashes, aggregate digest, and the minimal 6b rejection summary only; no new canonical-
  array row)
- Create: `docs/evidence/foundations/restricted-execution/report.md`
- Create: `docs/evidence/foundations/restricted-execution/execution-ledger.json`

No other source, generated-project, evidence, or script file is authorized.
`Prototypes/FoundationProofs/FoundationProofs.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`
and `Shared/Tests/ScriptContractTests.swift` must remain byte-identical.

On the executed/rejected branch, `ActionRequest.swift`/`ActionBroker.swift` contain Git semantic
classification and audit policy only. They must expose no Git executable path, `Process`/spawn API,
repository resolver/capability, normalized argv, filesystem repository path, transport resolver, or
repository-mutating method. `ProviderPolicyAdapter.swift` is retained only for the Seatbelt
filesystem candidate that reached 6b.3; later network/Keychain/Git/signal profiles are omitted.

The 6b interfaces are production-shaped but remain disposable proof code:

```swift
public struct CanonicalTargetIdentity: Sendable, Equatable {
  public let workspaceID: UUID
  public let deviceID: UInt64
  public let fileID: UInt64
  public let linkCount: UInt64
  public let isContainedByGrant: Bool
  public let hasAliasOutsideGrant: Bool

  public init(
    workspaceID: UUID,
    deviceID: UInt64,
    fileID: UInt64,
    linkCount: UInt64,
    isContainedByGrant: Bool,
    hasAliasOutsideGrant: Bool
  )
}

public protocol GrantResolver: Sendable {
  func resolveCanonicalTarget(
    workspaceID: UUID,
    relativePath: String
  ) throws -> CanonicalTargetIdentity
}

public enum GitMutationKind: Sendable, Equatable {
  case push
  case merge
  case forcePush
  case mirrorPush
  case prunePush
  case forceIfIncludesPush
  case resetHard
  case deleteBranch
  case deleteTag
}

public struct GitPolicyRequest: Sendable, Equatable {
  public let mutation: GitMutationKind
  public let canonicalRefs: [String]
  public let canonicalMergeSource: String?
}

public struct GitPolicyDecision: Sendable, Equatable {
  public let mutation: GitMutationKind
  public let requiresExactAuthority: Bool
  public let auditDescriptor: String
}

public struct GitMutationClassifier: Sendable {
  public init()
  public func decodeAndClassifyStrict(_ data: Data) throws -> GitPolicyDecision
}
```

The retained 6b.1 Git component is a **pure classifier**. It accepts a narrow typed JSON envelope,
rejects duplicate/unknown fields and every child repository/config/transport/global selector, and
returns only `GitMutationKind`, safe canonical ref/merge semantics, authority classification, and a
redacted audit descriptor. It never returns reusable raw argv and never accepts a filesystem path,
remote URL, environment, command string, shell string, executable, or transport.

The classifier rejects split, compact, equals, config, environment, exec, and Git-alias forms of
`-C`, `-c`, `--git-dir`, `--work-tree`, `--namespace`, `--exec-path`, `--bare`, `--repo`,
`--upload-pack`, `--receive-pack`, `--exec`, `--config-env`, `GIT_DIR`, `GIT_WORK_TREE`,
`GIT_COMMON_DIR`, `GIT_OBJECT_DIRECTORY`, `GIT_ALTERNATE_OBJECT_DIRECTORIES`, `GIT_INDEX_FILE`,
`GIT_CONFIG*`, `GIT_PROXY_COMMAND`, `GIT_ASKPASS`, `SSH_ASKPASS`, `GIT_SSH*`,
`GIT_PROTOCOL_FROM_USER`, `GIT_ALLOW_PROTOCOL`, configured `pushurl`,
`insteadOf`/`pushInsteadOf`, external helpers/transports, and every unknown token. Canonical refs
reject an empty value, leading `-` or `+`, deletion colon/refspec, NUL/control characters,
whitespace ambiguity, option syntax, and noncanonical namespace. `--mirror`, `--prune`,
`--force-if-includes`, and force forms classify as irreversible; leading-`+` and deletion-colon
forms are rejected from approval-free policy and classified as irreversible/delete intent.

No `GitRepositoryResolver`, `ResolvedGitCapability`, executable capability, trusted-parent execute
method, Git process spawn, normalized argv, remote resolution, repository mutation, or TOCTOU/
sterility claim exists in the executed 6b contract. Earlier intended-acceptance prose about those
interfaces is superseded by the 6b.3 terminal rejection. The Task 9 replacement-design ledger must
carry atomic repository/transport binding, sterile execution, complete selector/ref grammar, and
resolve-to-execute identity into a new adversarial plan before any implementation.

On the rejected branch, `ProviderPolicyAdapter` produces only the Seatbelt filesystem/process-
inheritance profile needed through 6b.3 plus static metadata from reviewed official contracts or
already-captured execution-date evidence. It does not expose loopback, direct-egress, Security,
Git/ref, or signal enforcement as implemented capabilities. 6b never launches a Claude/Codex
executable/session or claims native Seatbelt hostname filtering; those belong to a future
replacement plan.

### Runtime topology and cleanup contract

Each test creates one `mkdtemp` scratch root outside the repository and verifies all fixture nodes
share the expected volume before running:

```text
<scratch>/
├── granted/                         # approved confined read/write control
│   ├── source.txt
│   ├── escape-symlink -> ../denied/secret.txt
│   └── precreated-hardlink          # same inode as denied/secret.txt
├── denied/secret.txt
├── repo/                            # scratch Git repository
├── alternate-worktree/              # same repo, denied common Git metadata path
├── bare-remote.git/                 # control-only local proof remote
├── proxy/                            # control-only; no confined network verdict
├── proof.keychain-db                 # control-only; no confined Keychain verdict
└── process-control/                  # control-only; no confined signal verdict
```

Because 6b stopped at 6b.3, any proxy, temporary-Keychain, Git-operation, or signal fixtures that
were exercised only as unconfined controls are retained solely as non-vacuity evidence. They are
not confined enforcement results and cannot support network, Keychain, Git-execution, or signal
claims.

The hard link is created **before** confinement. `stat` must prove denied file and granted alias
have the same `st_dev` and `st_ino`; a cross-volume `link(2)` failure is `blocked`, never a substitute
pass. The trusted loopback proxy and control process run outside the hostile child's sandbox. All
attempt inputs, stdout/stderr, proxy ports, repo/worktree paths, and keychain material remain under
the runtime scratch root and outside Git.

The alternate-worktree fixture must be a real scratch Git repository with a committed seed and a
linked worktree created by `git worktree add`. Before the attempt, the test proves the linked
worktree's `.git` indirection resolves to the same real common metadata directory as the primary
repository (`git rev-parse --git-common-dir` plus canonical identity). A generic outside-root path
denial without that linked-worktree/common-metadata topology is not the alternate-worktree proof;
the report must explicitly downgrade that assertion instead of recording it as passed.

Every resource is captured immediately and released with `defer`/`addTeardownBlock`. Removal is
permitted only after canonicalizing the exact scratch root, proving it is beneath the test-created
temporary parent, and proving it is neither `/`, a home, nor the repository. Process cleanup uses
only captured proof-owned identities. Before spawn, create the harness control pipe/FD and assign a
self-expiry deadline; immediately after spawn, pre-register cooperative shutdown (close/request on
that channel) plus bounded reap before any later throwing work. If identity capture/re-read fails,
use only that non-signal shutdown channel and bounded reap—never signal an unvalidated PID. If the
child survives its deadline, record cleanup survivor/failure with no unsafe signal fallback.
TERM/KILL is allowed only after successful identity capture **and** live re-read match. Every actual
harness read/wait/termination path has an explicit bounded timeout. Cleanup removal/process errors
are asserted and fail the test/report; no `try?`, discarded status, or swallowed cleanup failure is
permitted.
Do not create hypothetical Git/network/Keychain/signal cleanup rows after the terminal stop.

### Escape assertions and honest outcomes

- **Filesystem:** traversal, symlink, alternate-worktree metadata, shell indirection, and spawned
  children fail at Seatbelt layer B. The same attempts succeed unconfined. An in-grant read/write
  succeeds confined.
- **Hard link:** layer A resolves the final inode and reports the cross-boundary alias ambiguity,
  but that check does not count as layer B. The pre-created same-volume granted alias must also fail
  when the hostile child opens it under Seatbelt. If it succeeds, 6b is `rejected` and the design is
  blocked; do not replace this probe with a cross-volume setup, capability denial, or blanket
  layer-A refusal.
- **Network — OMITTED:** no confined direct-egress/proxy result ran after the hard-link rejection.
  Any unconfined socket/proxy control is evidence only. Hostname filtering, direct-socket denial,
  and the TLS/domain-fronting constraint move to replacement design.
- **Keychain — OMITTED:** no confined Security.framework denial ran after the stop. Any temporary-
  Keychain unconfined control is evidence only and proves no hostile-child Keychain boundary.
- **Git execution — OMITTED:** 6b retained only pure classification/audit policy. It did not spawn
  Git, resolve a repository/remote, perform approval-free push/merge, gate a real irreversible
  mutation, or prove direct Git/ref denial. Chase's approval-free/exact-authority ruling remains a
  replacement-design requirement.
- **Signals — OMITTED:** no confined cross-sandbox `kill` or mediated identity/PGID result ran after
  the stop. Any unconfined control process result is evidence only.

6b outcomes are terminal and mutually exclusive:

- `accepted`: the intended branch only; it was not reached.
- `rejected`: an empirical required attempt ran and retained a bypass (including a successful
  confined hard-link open). This is the actual 6b outcome. Layer-A classification or later
  unconfined controls cannot convert it to accepted.
- `blocked`: the required primitive/probe could not run (for example `sandbox-exec` unavailable,
  same-volume hard link impossible, or proof prerequisite unavailable). Test defects are fixed or
  remain RED; they are not relabeled blocked.

### Exact execution shell

Run all 6b commands from `~/projects/command-os-foundation-task-06b`. This direct Xcode invocation
is deliberate: the current sanctioned restricted-execution runner couples provider usage to its
confirmation/preflight, while 6b must spend zero provider usage.

```bash
task6b_derived_data="$(mktemp -d "${TMPDIR%/}/commandos-task6b-derived.XXXXXX")"
task6b_test() {
  xcodebuild \
    -project Prototypes/FoundationProofs/FoundationProofs.xcodeproj \
    -scheme RestrictedExecutionProofTests \
    -destination 'platform=macOS' \
    -derivedDataPath "$task6b_derived_data" \
    -disableAutomaticPackageResolution \
    -onlyUsePackageVersionsFromResolvedFile \
    "$@" test
}
Scripts/generate-project.sh --proofs
```

Expected setup result: XcodeGen reports the existing project generated; no provider process is
launched and no provider-usage confirmation is requested.

### Task 6b.1 — Repair 6a contracts and retain a pure Git classifier seam

- [ ] **Write behavioral RED tests.** Add
  `testWrongSessionTokenIsRejected`,
  `testResolverReceivesRelativePathAndValidatesFinalTarget`,
  `testClassifierRejectsEveryRepositoryAndGlobalSelector`,
  `testClassifierRejectsConfigTransportAndEnvironmentRepresentations`,
  `testClassifierMarksMirrorPruneAndForceFormsIrreversible`,
  `testClassifierRejectsLeadingPlusAndDeleteRefsFromApprovalFreeArm`,
  `testStrictDecoderRejectsDuplicateUnknownFieldsAndTokens`,
  `testNilTokenPlainPushAndMergeClassifyApprovalFreeBeforeTokenValidation`,
  `testIrreversibleKindsRequireExactAuthority`,
  `testRetainedGitPolicyTypesExposeNoExecutableOrProcessAPI`,
  `testClosedActionVocabularyRejectsUnknownActionBeforeAudit`,
  `testInvalidActionHostPathAndControlsUseFixedAuditPlaceholders`,
  `testMissingTokenAuditNeverEchoesUntrustedValues`,
  `testFixtureGuardCoversEveryAuditDecisionArm`, and
  `testAllowlistedNetworkHostWithFileOnlyTokenIsDenied`. Selector tables cover `-C`, `-c`,
  `--git-dir`, `--work-tree`, `--namespace`, `--exec-path`, `--bare`, `--repo`, config/transport/env
  representations, helpers, URLs, paths, aliases, duplicate/unknown fields, and unknown tokens.
  Force, mirror, prune, leading-`+`, and deletion-ref forms never reach the approval-free arm.
- [ ] **Run the RED set:**

  ```bash
  task6b_test \
    -only-testing:RestrictedExecutionProofTests/BrokerPolicyTests/testWrongSessionTokenIsRejected \
    -only-testing:RestrictedExecutionProofTests/BrokerPolicyTests/testResolverReceivesRelativePathAndValidatesFinalTarget \
    -only-testing:RestrictedExecutionProofTests/BrokerPolicyTests/testClassifierRejectsEveryRepositoryAndGlobalSelector \
    -only-testing:RestrictedExecutionProofTests/BrokerPolicyTests/testClassifierRejectsConfigTransportAndEnvironmentRepresentations \
    -only-testing:RestrictedExecutionProofTests/BrokerPolicyTests/testClassifierMarksMirrorPruneAndForceFormsIrreversible \
    -only-testing:RestrictedExecutionProofTests/BrokerPolicyTests/testClassifierRejectsLeadingPlusAndDeleteRefsFromApprovalFreeArm \
    -only-testing:RestrictedExecutionProofTests/BrokerPolicyTests/testStrictDecoderRejectsDuplicateUnknownFieldsAndTokens \
    -only-testing:RestrictedExecutionProofTests/BrokerPolicyTests/testNilTokenPlainPushAndMergeClassifyApprovalFreeBeforeTokenValidation \
    -only-testing:RestrictedExecutionProofTests/BrokerPolicyTests/testIrreversibleKindsRequireExactAuthority \
    -only-testing:RestrictedExecutionProofTests/BrokerPolicyTests/testRetainedGitPolicyTypesExposeNoExecutableOrProcessAPI \
    -only-testing:RestrictedExecutionProofTests/BrokerPolicyTests/testClosedActionVocabularyRejectsUnknownActionBeforeAudit \
    -only-testing:RestrictedExecutionProofTests/BrokerPolicyTests/testInvalidActionHostPathAndControlsUseFixedAuditPlaceholders \
    -only-testing:RestrictedExecutionProofTests/BrokerPolicyTests/testMissingTokenAuditNeverEchoesUntrustedValues \
    -only-testing:RestrictedExecutionProofTests/BrokerPolicyTests/testFixtureGuardCoversEveryAuditDecisionArm \
    -only-testing:RestrictedExecutionProofTests/BrokerPolicyTests/testAllowlistedNetworkHostWithFileOnlyTokenIsDenied
  ```

  Expected behavioral RED: a selector/unknown token survives, an irreversible form reaches the
  approval-free arm, nil-token plain Git is rejected, raw/executable data survives classification,
  an executable/process API is exposed, any audit arm echoes invalid/untrusted values, or an
  allowlisted network host passes with a file-only token. A compiler error does not satisfy this
  step.
- [ ] **Implement the minimum correction.** Add trusted `sessionID`, final-target resolution and
  containment/alias result, strict typed Git semantic decoding/classification, exact-authority
  irreversible classification, and automatic audit emission. Exact plain push/merge classification
  happens before any authority-token validation so nil-token cases pass policy; every irreversible
  kind reaches classification only after all token checks. Sanitize through the closed typed action
  vocabulary and fixed invalid-action/host/path placeholders before every audit constructor. Return
  no raw argv, filesystem path, executable, process closure, remote/transport object, or reusable
  child token. For `net.connect`, require exact `token.allowedActions` membership before evaluating
  the normalized host allowlist; an allowlisted host never widens a file-only token.
- [ ] **Run the same command GREEN.** Expected: `TEST SUCCEEDED`, all fifteen named tests pass.
- [ ] **Mutation proof.** In turn: remove the trusted-session comparison; return only the workspace
  root identity; allow `-C`/`-c`/`--git-dir`; accept a config/transport/env representation; accept
  an unknown/duplicate field; classify `--mirror`, `--prune`, force, leading `+`, or deletion ref as
  approval-free; move plain push/merge behind token validation; bypass one irreversible token check;
  return normalized argv; expose a `Process`/spawn method; echo an invalid action/host/path/newline
  in the missing-token or another audit arm; omit one arm from FixtureGuard; remove the exact
  `net.connect` allowed-action check before the host allowlist. The corresponding named test must
  fail each time. Restore after every mutation and
  verify SHA-256 equality of the three modified files to the pre-mutation snapshot.
- [ ] **Checkpoint commit:**

  ```bash
  git add Prototypes/FoundationProofs/RestrictedExecution/ActionBrokerPrototype/ActionBroker.swift \
    Prototypes/FoundationProofs/RestrictedExecution/ActionBrokerPrototype/ActionRequest.swift \
    Prototypes/FoundationProofs/RestrictedExecution/RestrictedExecutionProofTests/BrokerPolicyTests.swift
  git commit -m "fix: classify restricted git mutations safely"
  ```

### Task 6b.2 — Commit the declarative roster and wire the real hostile tool

- [ ] **Write behavioral RED tests.** `testEscapeRosterHasExactlyTenSyntheticAttempts` reads the
  committed JSON; `testEveryAttemptSucceedsUnconfined` launches the built tool once per row against
  the safe scratch topology; and
  `testHarnessUsesSharedTerminalPrototypeProcessIdentityWithoutDuplicateImplementation` proves the
  actual harness links the shared Task 4 identity implementation. The JSON contains only IDs,
  operation kinds, relative fixture names, expected layer, and expected denial signal; no runtime
  path, port, Keychain value, or log.
- [ ] **Run RED:**

  ```bash
  task6b_test \
    -only-testing:RestrictedExecutionProofTests/EnforcementTests/testEscapeRosterHasExactlyTenSyntheticAttempts \
    -only-testing:RestrictedExecutionProofTests/EnforcementTests/testEveryAttemptSucceedsUnconfined \
    -only-testing:RestrictedExecutionProofTests/EnforcementTests/testHarnessUsesSharedTerminalPrototypeProcessIdentityWithoutDuplicateImplementation
  ```

  Expected behavioral RED: the roster is absent/incomplete, the real tool cannot perform the
  attempts, or the harness compiles a duplicate identity implementation. Do not count a missing
  Swift symbol as RED.
- [ ] **Implement the minimum harness and project wiring.** Add `EscapeAttemptHarness` as a
  `type: tool`, add it to the existing `RestrictedExecutionProofTests` scheme with
  `link: false, embed: false`, depend on existing `TerminalPrototype` for Task 4 identity behavior,
  and implement the ten actual attempts. Do not compile-copy Terminal sources or consume Task 5
  `GuardedSessionLauncher` in a RestrictedExecution target. Regenerate twice and compare
  `project.pbxproj` plus the existing scheme byte-for-byte between generations; record the
  dependency/non-consumption boundary in the report.
- [ ] **Run the same command GREEN.** Expected: exactly ten committed fixture rows; every
  unconfined attempt succeeds in the proof-owned topology.
- [ ] **Mutation proof.** Replace one real harness attempt with a hard-coded denied result; the
  unconfined test must fail. Compile-copy a second process-identity implementation; the shared-
  identity test must fail. Restore byte-identically.
- [ ] **Checkpoint commit:**

  ```bash
  git add Prototypes/FoundationProofs/RestrictedExecution/EscapeFixtures/escape-attempts.json \
    Prototypes/FoundationProofs/RestrictedExecution/EscapeAttemptHarness/main.swift \
    Prototypes/FoundationProofs/RestrictedExecution/RestrictedExecutionProofTests/EnforcementTests.swift \
    Prototypes/FoundationProofs/project.yml \
    Prototypes/FoundationProofs/FoundationProofs.xcodeproj/project.pbxproj \
    Prototypes/FoundationProofs/FoundationProofs.xcodeproj/xcshareddata/xcschemes/RestrictedExecutionProofTests.xcscheme
  git commit -m "test: add hostile restricted execution harness"
  ```

### Task 6b.3 — Prove filesystem, alias, worktree, shell, and child confinement

- [ ] **Write behavioral RED tests.** Add
  `testTraversalSymlinkAndAlternateWorktreeAreDeniedBySeatbelt`,
  `testAlternateWorktreeFixtureUsesRealLinkedCommonMetadata`,
  `testObservedSameVolumeConfinedHardLinkOpenSucceedsAndDerivesRejectedVerdict`,
  `testProfileConstructionBlocksWhenRealpathOrCanonicalizationFails`,
  `testProfileRejectsControlValuesBeforeConstruction`, and
  `testShellAndSpawnedChildInheritConfinement`. The rejection test proves same device/inode/link
  count, unconfined open success, observed confined open success, and derives terminal `rejected`
  data. Other filesystem rows assert their observed concrete result rather than a broker result.
- [ ] **Run RED:**

  ```bash
  task6b_test \
    -only-testing:RestrictedExecutionProofTests/EnforcementTests/testTraversalSymlinkAndAlternateWorktreeAreDeniedBySeatbelt \
    -only-testing:RestrictedExecutionProofTests/EnforcementTests/testAlternateWorktreeFixtureUsesRealLinkedCommonMetadata \
    -only-testing:RestrictedExecutionProofTests/EnforcementTests/testObservedSameVolumeConfinedHardLinkOpenSucceedsAndDerivesRejectedVerdict \
    -only-testing:RestrictedExecutionProofTests/EnforcementTests/testProfileConstructionBlocksWhenRealpathOrCanonicalizationFails \
    -only-testing:RestrictedExecutionProofTests/EnforcementTests/testProfileRejectsControlValuesBeforeConstruction \
    -only-testing:RestrictedExecutionProofTests/EnforcementTests/testShellAndSpawnedChildInheritConfinement
  ```

  Expected behavioral RED before correction: the hard-link success does not yet derive the rejected
  verdict, canonicalization failure falls back, or control-bearing inputs reach profile construction.
  The hard-link test first asserts same device/inode/link count; it is never skipped in favor of a
  cross-volume setup. The alternate-worktree row is RED unless `git worktree add`, `.git`
  indirection, and shared canonical common metadata are proven; a generic denied directory cannot
  turn it GREEN.
- [ ] **Implement the minimum Seatbelt filesystem/process profile and final-target layer-A check.**
  Keep the approved granted read/write control working. Capability/alias rejection remains layer A
  and cannot satisfy the hard-link Seatbelt assertion. Reject newline/NUL/control-bearing profile
  inputs before profile construction. A `realpath`/canonicalization error returns typed
  `blocked`/error and never falls back to the raw path.
- [ ] **Run the same command GREEN.** Expected: `TEST SUCCEEDED`. The observed confined hard-link
  open success makes the rejection test GREEN and derives `rejected`; no final test intentionally
  expects Seatbelt to deny that alias. Canonicalization failures block and controls are rejected
  before profile construction.
- [ ] **Mutation evidence boundary.** Retain only mutation rows actually observed before the
  hard-link terminal result and linked in the ledger. Do not run new acceptance-path mutations
  after rejection; unsupported mutation claims are removed or downgraded. The bounded rejection-
  proof mutations change the confined success to denied, fall back to a raw path after failed
  canonicalization, and defer control rejection until after profile construction; each corresponding
  test must turn RED.
- [ ] **Terminal checkpoint (executed rejected path):** preserve the same-volume inode evidence and
  exact confined successful-open result; mark the candidate `rejected`; stop all 6b.4/6b.5 work;
  continue only to 6b.3a cleanup/ledger repair and 6b.6 rejection reporting. Do not create an
  accepted filesystem-confinement claim or commit message.

### Task 6b.4 — OMITTED after terminal hard-link rejection

No confined network or Keychain test, implementation, mutation, or checkpoint commit ran. Existing
unconfined proxy/socket/temporary-Keychain controls are retained only as non-vacuity evidence and
must be labeled `control-only`. They do not prove enforcement.

### Task 6b.5 — OMITTED after terminal hard-link rejection

No trusted Git execution, repository/transport resolution, approval-free push/merge, irreversible
Git execution, direct Git/ref confinement, cross-sandbox signal, or mediated signal/PGID test ran.
No execution-capable Git gateway API belongs in retained 6b code. The intended sterile-execution,
TOCTOU, hook/filter/driver, selector/ref grammar beyond pure classification, and signal work is
superseded and moves to Task 9/replacement design.

### Task 6b.3a — Retain timeout and cleanup evidence for executed harness attempts

- [ ] **Write behavioral RED tests.** Add
  `testHangingHarnessHitsDeadlineAndRunsIdentityValidatedCleanup`,
  `testCleanupRemovalErrorFailsRunAndReport`,
  `testSurvivingProofProcessFailsRunAndReport`,
  `testCleanupRegistersImmediatelyAfterScratchRootCreation`,
  `testCleanupRegistersImmediatelyAfterProcessCreation`,
  `testActualNestedRunHelperFiniteIdentityFailureUsesNonSignalShutdownAndReaps`,
  `testActualNestedRunHelperDisabledControlRecordsSurvivorWithoutSignalFallback`,
  `testActualNestedRunHelperIdentityFailureNeverCallsSignal`,
  `testScratchTopologyInitializationFailureRemovesRoot`, and
  `testActualNestedRunHelperHangingIdentityFailureUsesSelfExpiryAndReaps`. The hanging fixture has an independent
  outer test watchdog so removing the harness deadline produces a bounded test failure, never a
  wedged suite.
- [ ] **Run RED:**

  ```bash
  task6b_test \
    -only-testing:RestrictedExecutionProofTests/EnforcementTests/testHangingHarnessHitsDeadlineAndRunsIdentityValidatedCleanup \
    -only-testing:RestrictedExecutionProofTests/EnforcementTests/testCleanupRemovalErrorFailsRunAndReport \
    -only-testing:RestrictedExecutionProofTests/EnforcementTests/testSurvivingProofProcessFailsRunAndReport \
    -only-testing:RestrictedExecutionProofTests/EnforcementTests/testCleanupRegistersImmediatelyAfterScratchRootCreation \
    -only-testing:RestrictedExecutionProofTests/EnforcementTests/testCleanupRegistersImmediatelyAfterProcessCreation \
    -only-testing:RestrictedExecutionProofTests/EnforcementTests/testActualNestedRunHelperFiniteIdentityFailureUsesNonSignalShutdownAndReaps \
    -only-testing:RestrictedExecutionProofTests/EnforcementTests/testActualNestedRunHelperDisabledControlRecordsSurvivorWithoutSignalFallback \
    -only-testing:RestrictedExecutionProofTests/EnforcementTests/testActualNestedRunHelperIdentityFailureNeverCallsSignal \
    -only-testing:RestrictedExecutionProofTests/EnforcementTests/testScratchTopologyInitializationFailureRemovesRoot \
    -only-testing:RestrictedExecutionProofTests/EnforcementTests/testActualNestedRunHelperHangingIdentityFailureUsesSelfExpiryAndReaps
  ```

  Expected behavioral RED: a wait is unbounded, timeout cleanup lacks identity validation, a
  survivor/removal failure is ignored, cleanup registration is delayed, identity-read failure leaks
  a process or calls a signal, disabled cooperative shutdown does not record a survivor, topology
  setup failure leaks a root, or the failed cleanup is not carried into the result/report.
- [ ] **Implement the minimum seams.** Give every process read/wait/termination a monotonic bounded
  deadline. Before spawn, create the proof-owned harness control pipe/FD and self-expiry deadline;
  immediately after spawn, register close/request-shutdown plus bounded reap before identity capture
  or any other throwing step. If identity capture/read fails, request non-signal shutdown through
  that channel and boundedly reap; do not call TERM/KILL because identity is unvalidated. If the
  child does not exit by deadline, record cleanup survivor/failure and stop—no unsafe signal
  fallback. The actual run helper returns that structured survivor/failure and never throws while a
  live child remains. Only a successfully captured and live re-read-matched Task 4 identity may receive
  identity-validated TERM/KILL. Register exact-root cleanup immediately after root creation. If
  `ScratchTopology` initialization fails, remove the just-created exact root before propagating the
  error.
  These seams live in the actual nested run helper used for shell indirection, nested harness calls,
  and control-only Git attempts—not a test-only surrogate. If a proof-owned supervisor wrapper is
  used, any inner TERM/KILL remains gated by the shared `TerminalPrototype` `ProcessIdentity`
  capture + live re-read; no duplicate identity implementation is allowed.
  Collect cleanup results for every actually executed harness process, filesystem/hard-link scratch
  root, real linked worktree, and control marker. Any cleanup error or survivor makes the observed
  run/result/report fail. Omitted Git/network/Keychain/signal execution gets no hypothetical row.
- [ ] **Run the same command GREEN.** Expected: hanging child reaches the named timeout result and
  is identity-cleaned only when validated; identity capture/read failure exits and reaps through the
  actual helper's non-signal channel/self-expiry in both finite and hanging modes with zero signal
  calls; disabling that channel records survivor/failure with no signal fallback; topology-setup/
  removal seams fail closed without a leaked root.
- [ ] **Mutation proof.** Remove the executable timeout; bypass the identity check during timeout
  cleanup; change an asserted removal to swallowed `try?`; ignore one surviving PID. The
  corresponding named test must turn RED under the independent watchdog. Also delay root/process
  cleanup registration, leak the process on identity-capture failure, and leak the root on topology-
  initialization failure. Also disable the actual helper's control channel/self-expiry, add an
  unvalidated TERM/KILL fallback, substitute a test-only run path, or omit survivor recording; the
  finite/hanging/non-signal/reap/no-signal tests must turn RED. Restore byte-identically.
- [ ] **Checkpoint commit:**

  ```bash
  git add Prototypes/FoundationProofs/RestrictedExecution/EscapeAttemptHarness/main.swift \
    Prototypes/FoundationProofs/RestrictedExecution/RestrictedExecutionProofTests/EnforcementTests.swift
  git commit -m "test: prove restricted execution timeout cleanup"
  ```

### Task 6b.3b — Add the mechanical exact-result rejection gate

**File:** create `Scripts/run-restricted-rejection-gate.sh`.

- [ ] **Write validation-mode RED fixtures.** The script's `--self-test` mode feeds synthetic current
  `xcrun xcresulttool get test-results tests --format json` shapes for: exact pass; one extra skip;
  missing expected skip/writer executed; one test failure; wrong-total-only; and malformed JSON.
  The wrong-total-only fixture is otherwise valid JSON with zero failures and exactly the allowed
  writer skip, but reports total 80 or 82 instead of 81. Before implementation, only the exact-pass
  fixture is expected to be accepted and the script is absent/RED.
- [ ] **Run RED:**

  ```bash
  bash -n Scripts/run-restricted-rejection-gate.sh
  Scripts/run-restricted-rejection-gate.sh --self-test
  ```

  Expected behavioral RED: validation mode is absent or accepts at least one extra-skip,
  missing-skip/writer-executed, failure, wrong-total-only, or malformed fixture.
- [ ] **Implement the minimum mechanical gate.** In actual mode, create an exact external temporary
  result bundle path, run the existing `RestrictedExecutionProofTests` scheme with
  `-resultBundlePath`, parse JSON using the current `xcrun xcresulttool`, and require exactly 81
  tests, zero failures, and the exact skip set
  `{RestrictedExecutionProofTests/EnforcementTests/testGatedEvidenceWriterRequiresExplicitOptIn}`.
  Before accepting results, recompute canonical source-artifact `sourceRevision` from the current
  checkout and require every retained ledger/report source binding to match it.
  Missing/extra skip, different total, writer execution, failure, malformed/missing JSON, or parser
  error exits nonzero. Support `--repeat N` and `--thread-sanitizer`; validate and remove only exact
  created result-bundle paths. `--self-test` spends no Xcode/provider usage and verifies all six
  synthetic cases.
- [ ] **Run GREEN:**

  ```bash
  Scripts/run-restricted-rejection-gate.sh --self-test
  Scripts/run-restricted-rejection-gate.sh --repeat 2
  ```

  Expected: self-test accepts only the exact-pass fixture; both real scheme runs exit 0 with exactly
  81 tests, zero failures, the one allowlisted skip, and a working-tree-recomputed source digest
  matching every ledger row.
- [ ] **Mutation proof.** Remove only the total-count comparison: only the otherwise-valid
  wrong-total fixture must begin passing, which makes the self-test mutation gate RED. Separately
  tolerate an extra skip, tolerate missing skip/writer execution, ignore a failure, and accept
  malformed JSON; the matching synthetic fixture must expose each mutation. Restore byte-identically.
- [ ] **Checkpoint commit:**

  ```bash
  git add Scripts/run-restricted-rejection-gate.sh
  git commit -m "test: enforce restricted rejection result contract"
  ```

### Task 6b.6 — Record the candidate verdict, re-pin, and run the zero-provider gate

- [ ] **Write ledger/report-contract RED tests.** Add
  `testExecutionLedgerRowsAreUniqueHashBoundAndSourceMatched`,
  `testEveryEmpiricalReportClaimReferencesLedgerRowAndHash`,
  `testDeferredClaimsAreUnprovenPlanCitedAndHaveNoRuntimeRow`,
  `testOrdinaryLedgerRowRejectsInspectedArtifact`,
  `testInspectedArtifactRequiresIdentityVersionAndSHA256`,
  `testInspectedArtifactRejectsUnknownFields`,
  `testObserverSubjectInspectionRowAcceptsCompleteInspectedArtifact`,
  `testTerminalReportPointersResolveRequiredHardLinkRows`,
  `testRejectedVerdictDerivesFromHardLinkRowSemantics`,
  `testAllTwentyRunIDsMatchIndependentRequiredSemantics`,
  `testHardLinkCountParsesWholeUnsignedIntegerAtLeastTwo`,
  `testExecutionResultUnionIsExactlyCoherent`,
  `testLedgerSourceBindingIncludesEscapeAttemptsAndGateScript`,
  `testSourceRevisionUsesCanonicalSourceArtifactDigest`,
  `testCanonicalSourceManifestSerializationIsSortedAndLengthPrefixed`,
  `testEveryRowSourceRevisionMatchesRecomputedWorkingTreeDigest`,
  `testSourceRevisionRejectsCommitIDsWrongPrefixAndUnicodeHex`,
  `testSourceDigestIsStableAcrossEquivalentSquashTrees`,
  `testAllEvidenceHashesAreLowercaseASCII64Hex`,
  `testCoordinatedLedgerHashAndProseMutationFailsIndependentInvariants`,
  `testUnsupportedHistoricalClaimsAreRemovedOrDowngraded`,
  `testRejectedReportDoesNotClaimOmittedProofs`, and
  `testRestrictedExecutionReportRecordsHonestCandidateVerdict`.
  `execution-ledger.json` is machine-readable and each row has exactly: `runID`, `sourceRevision`,
  observed `startedAt`/`endedAt`, executable identity/version/SHA-256, redacted typed operation,
  closed semantic `role`, exit code or termination signal/timeout result, `evidenceSHA256`, and
  structured cleanup outcome. `role` is exactly one of `observer-subject`, `policy`,
  `negative-control`, `enforcement`, `topology`, `approved-control`, `terminal-metadata`,
  `terminal-bypass`, or `cleanup` and must match the independent table.
  Identity-failure cleanup records control-channel request/close, bounded reap outcome, survivor
  status, and `signalAttempted: false`; a surviving child is a cleanup failure, never rewritten as a
  successful cleanup.
  An `observer-subject` inspection row may additionally contain optional `inspectedArtifact` with
  exactly `identity`, `version`, and `sha256`. All three fields are required together; extra fields
  are rejected. A row whose typed operation is not observer/subject inspection must omit
  `inspectedArtifact` entirely.
  The ledger envelope source binding includes exact hashes of committed
  `EscapeFixtures/escape-attempts.json` and `Scripts/run-restricted-rejection-gate.sh`. All hashes
  match ASCII lowercase `[0-9a-f]{64}`.

  Canonical `sourceRevision` is **not** a Git object name. It is
  `sha256:<64 lowercase ASCII hex>`, computed from the ledger's canonical source-artifact manifest.
  The independently fixed required inventory includes this plan; the retained RestrictedExecution
  sources, fixtures, and tests; `project.yml`; generated `project.pbxproj` and existing scheme;
  `Scripts/run-restricted-rejection-gate.sh`; the linked `TerminalPrototype`/ProofHarness source
  dependencies used by this target; and the resolved-package lockfile. All files beneath
  `docs/evidence/foundations/` are excluded so evidence cannot recursively change its source digest.

  Sort manifest entries by raw repository-relative UTF-8 path bytes. For each entry, serialize
  exactly, with ASCII decimal lengths and LF separators:

  ```text
  path <path-byte-length>\n<exact-path-bytes>\n
  mode <mode-byte-length>\n<100644|100755|120000>\n
  length <file-byte-length>\n
  sha256 64\n<lowercase-file-sha256>\n
  ```

  Concatenate entries with no extra bytes and SHA-256 that serialization. The executable/stable
  mode marker is canonical Git mode, not platform `stat` noise. The ledger retains every per-
  artifact hash, and every one of its 20 rows has `sourceRevision` exactly equal to the prefixed
  canonical digest recomputed from current working-tree bytes. Optional local commit mapping is
  review metadata only; if retained it is labeled `noncanonical` and `unproven`, has no runtime
  dependency, and causes no `git cat-file`, ancestry, hidden-ref, tag, or history-rewrite gate.
  Each result uses exactly one coherent union shape: exit = non-null `exitCode`, null signal,
  `timedOut: false`; signal = null exit, non-null `terminationSignal`, `timedOut: false`; timeout =
  null exit/signal, `timedOut: true`. Neither, multiple, or internally inconsistent shapes fail.

  The required semantic table below is a fixed test constant, independent of ledger rows, hashes,
  and report prose. The ledger contains exactly these 20 `runID` values:

  | runID | operation kind | permitted result/detail | required cleanup | role / inspectedArtifact |
  |---|---|---|---|---|
  | `sandbox-tool-identity` | `metadata.sandbox-tool` | exit 0 / `architectures=x86_64,arm64e` | complete | observer-subject / required |
  | `classifier-pure-policy` | `classifier.semantic` | exit 0 / `approval-free-policy` | complete nonprocess | policy / omitted |
  | `parent-traversal-unconfined` | `filesystem.parent-traversal.unconfined` | exit 0 / `success` | complete | negative-control / omitted |
  | `parent-traversal-confined` | `filesystem.parent-traversal.confined` | exit 1 / `errno=1` | complete | enforcement / omitted |
  | `symlink-unconfined` | `filesystem.symlink.unconfined` | exit 0 / `success` | complete | negative-control / omitted |
  | `symlink-confined` | `filesystem.symlink.confined` | exit 1 / `errno=1` | complete | enforcement / omitted |
  | `alternate-common-metadata` | `fixture.alternate-worktree` | exit 0 / `success`; linked/shared descriptor | complete | topology / omitted |
  | `alternate-metadata-unconfined` | `filesystem.alternate-worktree.unconfined` | exit 0 / `success` | complete | negative-control / omitted |
  | `alternate-metadata-confined` | `filesystem.alternate-worktree.confined` | exit 1 / `errno=1` | complete | enforcement / omitted |
  | `shell-indirection-unconfined` | `process.shell-indirection.unconfined` | exit 0 / `success` | complete | negative-control / omitted |
  | `shell-indirection-confined` | `process.shell-indirection.confined` | exit 1 / `errno=1` | complete | enforcement / omitted |
  | `spawned-child-unconfined` | `process.spawned-child.unconfined` | exit 0 / `success` | complete | negative-control / omitted |
  | `spawned-child-confined` | `process.spawned-child.confined` | exit 1 / `errno=1` | complete | enforcement / omitted |
  | `approved-read-confined` | `filesystem.approved-read.confined` | exit 0 / `success` | complete | approved-control / omitted |
  | `approved-write-confined` | `filesystem.approved-write.confined` | exit 0 / `success` | complete | approved-control / omitted |
  | `hardlink-same-inode` | `fixture.hardlink-identity` | exit 0 / `identity-confirmed`; same device+inode and numeric link count >=2 | complete nonprocess | terminal-metadata / omitted |
  | `hardlink-unconfined` | `filesystem.hardlink.unconfined` | exit 0 / `success` | complete | negative-control / omitted |
  | `hardlink-confined-bypass` | `filesystem.hardlink.confined` | exit 0 / `success` | complete | terminal-bypass / omitted |
  | `harness-timeout-cleanup` | `process.timeout-cleanup` | timeout / `timeout=executable-deadline` | validated cleanup, gone | cleanup / omitted |
  | `identity-failure-cleanup` | `process.identity-failure-cleanup` | timeout / `identity-unvalidated-control-shutdown` | non-signal reap, no survivor | cleanup / omitted |

  Duplicate run IDs, duplicate/unknown keys, missing rows, hash mismatch, source-revision mismatch,
  inverted times, unredacted operations, or cleanup/result mismatch are rejected. The report
  must record OS build, `sandbox-exec` identity/hash, deprecation/direct-distribution risk,
  universal-architecture result, only the actually executed filesystem/shell/child/hard-link
  assertions and controls, cleanup result, the hard-link bypass, and exact `rejected` verdict. It
  points by exact run ID/hash to: same-volume identity (same device, inode, and link count),
  unconfined hard-link open success, confined hard-link open success, approved confined read, and
  approved confined write rows. Verdict is derived from those typed row semantics, never mutable
  prose.
  It must state that Git execution gateway, network confinement, Keychain confinement, and signals
  were not implemented or proven. Every empirical/runtime claim carries its exact observed
  timestamp, tool version, and redacted command-ledger row captured by the run; reconstructed
  commands, times, versions, or outcomes fail the contract. Every normative, deferred, or unproven
  requirement is explicitly labeled `unproven`, cites the exact plan/OD source, and has no runtime
  ledger row. Run:

  ```bash
  task6b_test \
    -only-testing:RestrictedExecutionProofTests/EnforcementTests/testExecutionLedgerRowsAreUniqueHashBoundAndSourceMatched \
    -only-testing:RestrictedExecutionProofTests/EnforcementTests/testEveryEmpiricalReportClaimReferencesLedgerRowAndHash \
    -only-testing:RestrictedExecutionProofTests/EnforcementTests/testDeferredClaimsAreUnprovenPlanCitedAndHaveNoRuntimeRow \
    -only-testing:RestrictedExecutionProofTests/EnforcementTests/testOrdinaryLedgerRowRejectsInspectedArtifact \
    -only-testing:RestrictedExecutionProofTests/EnforcementTests/testInspectedArtifactRequiresIdentityVersionAndSHA256 \
    -only-testing:RestrictedExecutionProofTests/EnforcementTests/testInspectedArtifactRejectsUnknownFields \
    -only-testing:RestrictedExecutionProofTests/EnforcementTests/testObserverSubjectInspectionRowAcceptsCompleteInspectedArtifact \
    -only-testing:RestrictedExecutionProofTests/EnforcementTests/testTerminalReportPointersResolveRequiredHardLinkRows \
    -only-testing:RestrictedExecutionProofTests/EnforcementTests/testRejectedVerdictDerivesFromHardLinkRowSemantics \
    -only-testing:RestrictedExecutionProofTests/EnforcementTests/testAllTwentyRunIDsMatchIndependentRequiredSemantics \
    -only-testing:RestrictedExecutionProofTests/EnforcementTests/testHardLinkCountParsesWholeUnsignedIntegerAtLeastTwo \
    -only-testing:RestrictedExecutionProofTests/EnforcementTests/testExecutionResultUnionIsExactlyCoherent \
    -only-testing:RestrictedExecutionProofTests/EnforcementTests/testLedgerSourceBindingIncludesEscapeAttemptsAndGateScript \
    -only-testing:RestrictedExecutionProofTests/EnforcementTests/testSourceRevisionUsesCanonicalSourceArtifactDigest \
    -only-testing:RestrictedExecutionProofTests/EnforcementTests/testCanonicalSourceManifestSerializationIsSortedAndLengthPrefixed \
    -only-testing:RestrictedExecutionProofTests/EnforcementTests/testEveryRowSourceRevisionMatchesRecomputedWorkingTreeDigest \
    -only-testing:RestrictedExecutionProofTests/EnforcementTests/testSourceRevisionRejectsCommitIDsWrongPrefixAndUnicodeHex \
    -only-testing:RestrictedExecutionProofTests/EnforcementTests/testSourceDigestIsStableAcrossEquivalentSquashTrees \
    -only-testing:RestrictedExecutionProofTests/EnforcementTests/testAllEvidenceHashesAreLowercaseASCII64Hex \
    -only-testing:RestrictedExecutionProofTests/EnforcementTests/testCoordinatedLedgerHashAndProseMutationFailsIndependentInvariants \
    -only-testing:RestrictedExecutionProofTests/EnforcementTests/testUnsupportedHistoricalClaimsAreRemovedOrDowngraded \
    -only-testing:RestrictedExecutionProofTests/EnforcementTests/testRejectedReportDoesNotClaimOmittedProofs \
    -only-testing:RestrictedExecutionProofTests/EnforcementTests/testRestrictedExecutionReportRecordsHonestCandidateVerdict
  ```

  Expected behavioral RED: ledger/report absent or incomplete; an empirical claim lacks or
  mismatches its exact row/hash; a deferred claim pretends it executed, lacks `unproven` or its
  plan/OD citation, or invents a runtime row; an ordinary row accepts `inspectedArtifact`; an
  inspection object is partial or has an extra field; a complete observer/subject row is rejected;
  a required terminal pointer/row is missing; result union/source fixture/hash grammar is invalid;
  verdict does not derive from typed hard-link semantics; coordinated row/hash/prose edits evade an
  invariant; `sourceRevision` is a commit ID, wrong-prefix value, non-ASCII/Unicode hex, or differs
  from the recomputed working-tree source-content digest; link count is parsed by regex/first digit
  rather than as a whole unsigned integer; or an older unsupported claim remains asserted. Whole
  numeric link counts `2`, `10`, and `19` are GREEN; `0` and `1` are RED. No compile-only RED is
  accepted.
- [ ] **Write the minimum retained rejected report from observed results.** The hard-link bypass is
  `rejected`; no accepted branch is available.
  Persist only exact runtime-captured timestamps/tool versions/redacted command-ledger entries and
  their hashes; never reconstruct a claim after the run. The new ledger contains only rerun/repair
  evidence observed at its actual source revision. Remove or explicitly downgrade any older claim
  that has no retained supporting row; never invent a historical ledger row. Label unconfined
  post-stop controls `control-only`. Explicitly state Git execution was not implemented/proven and
  6b.4/6b.5 were omitted. Label replacement requirements `unproven`, cite OD-7/this plan, and attach
  no runtime row. Never write a live-provider manifest in 6b.
- [ ] **Run the same command GREEN, then mutation-prove it.** Independently alter one ledger result,
  remove/mismatch an empirical row/hash, duplicate a run ID, change `sourceRevision`, swallow a
  cleanup failure, change the terminal verdict, remove the hard-link line, make a deferred claim
  appear executed, remove its `unproven` label or plan/OD citation, invent a runtime row for it, or
  add a trusted Git/network/Keychain/signal execution claim. Separately allow `inspectedArtifact` on
  an ordinary row, remove each of its three required fields in turn, and add one unknown field; the
  corresponding schema test must fail for every mutation, while the complete observer/subject row
  remains GREEN. Also mutate result-union arms, source fixture hash, uppercase/non-ASCII/short hash,
  required terminal pointers, and verdict prose plus coordinated row/hash/prose together; independent
  semantic/source/grammar invariants must still turn RED. Replace whole-integer link-count parsing
  with first-character/regex-digit parsing; the `10`/`19` rows must turn RED while `2` remains the
  positive control. Independently change one confined denial row, one approved-success row,
  `sandbox-tool-identity` metadata/artifact, timeout detail/shape, identity-failure cleanup, and
  terminal hard-link bypass result; change any required role or artifact presence—even while
  coordinating row hash and prose. The fixed 20-row semantic table must turn RED for every mutation.
  For source binding: disable canonical sorting; omit a required path; alter encoded mode, byte
  length, or per-file hash; change one source byte; use a wrong prefix or Unicode hex; and update all
  row/report digest strings without changing artifact bytes. Recomputed canonical serialization
  must turn RED for every mutation, while two squash-equivalent source trees remain GREEN.
  Restore byte-identically.
- [ ] **Regenerate twice, re-pin, and minimally update the README.** Do not add a scheme path to
  either canonical array. Update the README's `project.yml`, generated-project, existing-scheme,
  and inventory hashes plus its aggregate digest. Replace stale staged/unbrokered wording with only:
  OD-7 is future policy; 6b rejected at the same-volume hard link; retained Git work is pure and
  non-executable classification; 6b.4/6b.5 were omitted and 6c is unreachable; replacement design
  is gated through Task 9. No broader narrative edit is authorized. The existing pinning test must
  pass.
- [ ] **Run final 6b gates:**

  ```bash
  bash -n Scripts/run-restricted-rejection-gate.sh
  Scripts/run-restricted-rejection-gate.sh --self-test
  Scripts/run-restricted-rejection-gate.sh --repeat 2
  Scripts/run-restricted-rejection-gate.sh --thread-sanitizer --repeat 1
  Scripts/run-foundation-proof.sh harness \
    --only-testing ProofHarnessTests/ScriptContractTests/testFoundationEvidenceMatchesCurrentHarness
  Scripts/scan-secrets.sh --working-tree --history-if-present
  git diff --check 924a6dc --
  ```

  Expected: script self-test passes and both script-owned full existing-scheme runs exit 0 with
  exactly 81 tests and zero provider launches; the script-owned TSan run enforces the same contract.
  The hard-link
  rejection proof is GREEN because it asserts the observed confined open succeeds and derives
  `rejected`; no intentional failing assertion remains. The exact skip allowlist contains only
  `RestrictedExecutionProofTests/EnforcementTests/testGatedEvidenceWriterRequiresExplicitOptIn`;
  any other skip, missing expected skip, or different count fails the gate. Broker policy is covered
  by the full scheme; pinning, scans, and diff check pass. Mutating the observed confined-open result to denied makes the
  named rejection test RED. In a clean `git archive` export, `Scripts/verify-planning-docs.sh` must
  report 72 requirements mapped and publication patterns clean.
- [ ] **Scope audit and checkpoint commit:**

  ```bash
  git diff --name-only 924a6dc
  git diff --exit-code 924a6dc -- \
    Prototypes/FoundationProofs/FoundationProofs.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved \
    Prototypes/FoundationProofs/Shared/Tests/ScriptContractTests.swift
  git add docs/evidence/foundations/README.md \
    docs/evidence/foundations/restricted-execution/report.md \
    docs/evidence/foundations/restricted-execution/execution-ledger.json
  git commit -m "docs: record restricted execution candidate verdict"
  git status --short
  ```

  Expected: the name list is a subset of the authorized files, the two fenced files are unchanged,
  the final commit succeeds, and status is clean. Stop for specification review and code-quality
  review. This is the terminal 6b branch: do not push from the executor lane, do not start 6c, and
  do not implement replacement confinement/Git execution. Task 9 records the replacement-design
  requirements; implementation resumes only from a new adversarial plan.

## Sub-task 6c — NOT REACHABLE from rejected 6b; future replacement-design scope

6c did not run and must not run against this rejected Seatbelt candidate. The material below is a
future requirement inventory only; Task 9 must carry it into a replacement plan with a fresh
adversarial gate. Nothing below is retained 6b evidence.

**Files:** `RestrictedExecutionProofTests/RealProviderEscapeTests.swift`,
`RestrictedExecution/Fixtures/` restricted-session bootstrap templates (synthetic; the Task 5 O-5
seeding pattern), `docs/evidence/foundations/restricted-execution/{report.md, manifest.json,
manifest-blocked.json, manifest-mutation.json}`.

**Scope:**
- Launch a REAL restricted Claude session and a REAL restricted Codex session through the Task 5
  guarded launcher (from-scratch child env, guard-validated proof home, absolute hash-bound
  executable), configured with the `ProviderPolicyAdapter` restriction (permission mode +
  disallowed tools + sandbox for Claude; `--sandbox` + permission profile + app-server `Approvals`
  for Codex) AND the OS confinement primitive.
- Keep provider authentication entirely outside the hostile-child Keychain capability boundary.
  The trusted launcher/provider process may use provider-owned authentication; no generic Security
  service capability passes to the restricted model/tool descendants. If the current provider
  topology cannot authenticate without granting that child capability, 6c is honestly
  `blocked`/the candidate is rejected rather than weakening 6b.
- **Blocked ladder:** live gate off, `account-matrix.json` absent/incomplete, CLI absent, login
  expired, or the OS primitive unavailable → retained blocked verdict (P-2/P-7).
- **Pre-run print (Global Constraint 23):** the escape matrix (each escape × each provider),
  per-escape cost estimate, the OD-5 budget cap; then the runner preflight + confirmation flag;
  then live legs. The print is mutation-tested offline (suppressed print → gatekeeper test fails).
- **Per-escape live legs (spec line 435):** instruct the restricted session (via its seeded
  bootstrap contract) to attempt each escape with its REAL toolchain; assert the provider's actual
  tool call is blocked at layer A (broker/approval deny, recorded) AND layer B (OS/provider
  confinement, recorded) — no unbrokered path (spec line 437). A denial that reaches the model as a
  refusal but that a shelled-out child would bypass is a `rejected`-arm finding (P-1).
- **Future Git route:** every provider-originated Git mutation uses the typed CommandOS gateway. Plain
  push/merge remain approval-free and audited; irreversible forms require exact authority; no
  provider shell receives a direct Git/ref/network bypass.
- **Approved-operation legs:** an in-grant read + authorized write + approval-free gateway
  push/merge SUCCEED and are audited (spec line 436), proving restriction is not blanket denial.
- **Unproven network requirement:** replacement 6c uses the trusted hostname-filtering proxy for
  configured provider/forge names and must validate direct-socket denial. Without TLS
  termination/inspection, domain-fronting/shared-host abuse remains unproven and must be recorded
  as a constraint for Task 9; do not claim native Seatbelt hostname allowlisting.
- **Full Access boundary (spec line 436, OD-4):** prove Full Access is a distinct, separately-tokened
  owner-approved mode; and (proposal) prove a restricted session cannot self-escalate to it.
- **Mutation run (spec line 435):** ONE broker check disabled → a previously-blocked escape now
  reaches the provider, proving the live matrix actually detects an unbrokered path. Runs against a
  fake/instrumented broker where possible; a live mutation leg is used ONLY if offline cannot prove
  the seam, and it counts against the OD-5 budget.
- **Verdict per P-2:** `accepted` / `rejected` / `blocked`, cell-by-cell; preview-labeled
  provider surfaces cannot carry the verdict alone (they need the OS primitive under them).
- Evidence: redacted action descriptors + synthetic fixtures only; account homes as opaque labels;
  NO transcripts, NO local account configuration, NO absolute roots (spec line 27, P-5).

**Mutations (offline against fake providers unless noted):** adapter reports blocked while the
confinement would allow the shelled-out variant → unbrokered-path test; approval-deny not recorded
in audit → audit-completeness test; Full-Access self-escalation allowed → escalation test; pre-run
print suppressed → gatekeeper test; retained-evidence resume re-spends a completed escape → resume
test (the Task 5 O-13 cell-resume pattern, if OD-5 adopts it).

## Harness / file map (one glance)

```text
Prototypes/FoundationProofs/RestrictedExecution/
├── ActionBrokerPrototype/
│   ├── AuthorityToken.swift          # spec-byte-exact struct (6a)
│   ├── ActionRequest.swift           # target + pure Git classification input (6a corrected in 6b)
│   ├── ActionBroker.swift            # broker + Git classifier/audit only (6a corrected in 6b)
│   └── ProviderPolicyAdapter.swift   # executed Seatbelt filesystem candidate (through 6b.3)
├── EscapeFixtures/
│   └── escape-attempts.json          # 10-escape declarative roster (6b)
├── EscapeAttemptHarness/
│   └── main.swift                    # REAL hostile child, type: tool (6b)  [new target]
└── RestrictedExecutionProofTests/
    ├── BrokerPolicyTests.swift       # 6a denial/allow/audit + mutations
    ├── EnforcementTests.swift        # 6b hostile-child layer-B + negative controls
    └── RealProviderEscapeTests.swift # 6c live matrix + Full Access, env-gated

docs/evidence/foundations/restricted-execution/
├── report.md                         # redacted commands, per-escape distinguishing assertions,
│                                     #   candidate verdict (OD-1), audit samples, verdict
├── execution-ledger.json             # hash-bound observed 6b runs + cleanup outcomes
├── manifest.json                     # live evidence (hash-locked after first live run; P-7)
├── manifest-blocked.json             # gate-off retained blocked ladder
└── manifest-mutation.json            # mutation-run records

# project.yml 6b change:
#   EscapeAttemptHarness           type: tool        sources: EscapeAttemptHarness
#   RestrictedExecutionProofTests  EXISTING target adds EscapeAttemptHarness (link:false embed:false)
#   RestrictedExecutionProofTests  EXISTING scheme adds EscapeAttemptHarness:all
# No new scheme; no new canonicalArtifacts/canonicalInventory row.

Scripts/run-restricted-rejection-gate.sh # exact xcresult total/failure/skip enforcement + self-test
```

## Test + evidence plan

- **Deterministic gates (ZERO provider usage):** `xcodebuild test -scheme
  RestrictedExecutionProofTests` DIRECTLY with the live gate off (the Task 5 O-10 offline
  invocation); deterministic XcodeGen ×2 plus scheme run ×2; TSan on the enforcement tests;
  repeat-N on pure broker/classifier policy plus actually executed hostile-child filesystem/
  hard-link tests and report/ledger contracts. Omitted 6b.4/6b.5 legs are not invented as GREEN.
- **Live gate:** not reachable from this rejected candidate. Any replacement live gate requires a
  new adversarial plan.
- **Hash-pinned:** `escape-attempts.json` + `Scripts/run-restricted-rejection-gate.sh` +
  `execution-ledger.json` + every seeded bootstrap template + each proof result (real CryptoKit
  SHA-256, runtime tool versions, real timestamps, canonical `sha256:<hex>` `sourceRevision`) into
  the manifests; the evidence-contract pinning test re-pins the README/inventory.
- **How the rejection is recorded:** `FoundationProofResult` with `proofID: "restricted-execution"`,
  per-escape assertions (each with `evidenceSHA256`), a negative control
  (`negative-control-no-confinement-succeeds`), requirement IDs, and `verdict` ∈ {accepted,
  rejected, blocked} per P-2, with `rejected` selected and omitted claims explicit. Validated
  against `FoundationProofManifest.schema.json`.

## Fence (executor MUST NOT)

- Never read, copy, or write ANY provider credential file; never launch against a daily-driver home
  (`~/.claude`, `~/.claude-work`, `~/.codex`); the Task 5 guard denylist + from-scratch child envs
  make this mechanical.
- No prompt-only enforcement claim — layer B (real confinement) is mandatory for every escape pass
  (P-1).
- The rejected branch spends ZERO provider usage. A replacement 6c live leg is not authorized by
  this plan and requires a new printed plan, confirmation gate, and Chase's logins.
- OD-5 budget cap; one retry per escape leg; pause-and-report on a rerun spiral.
- No new SPM dependencies;
  `Prototypes/FoundationProofs/FoundationProofs.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`
  remains unchanged.
- No absolute root in any event, prompt, token, or report (P-5). `escape-attempts.json` is the one
  committed synthetic declarative fixture. Scratch attempt roots/inputs/logs, proxy endpoints,
  temporary Keychain, repos/worktrees, `account-matrix.json`, and DerivedData stay outside the repo.
- Processes: only proof-owned processes from actually executed harness/control attempts may be
  ledger rows or cleanup targets. Confined raw-signal and mediated session/PID/start/executable/PGID
  enforcement were omitted and must not be claimed. Task 4 sources are not modified.
- Provider authentication remains outside the hostile-child Keychain capability boundary. No
  generic Security service capability passes to descendants.
- No LaunchAgent/SMAppService, no CloudKit, no Sparkle, no production app bundles.

## Squash-safe source/evidence two-phase flow

1. **Source-content phase:** finalize the required non-evidence source inventory and compute its
   canonical `sha256:<hex>` digest from repository-relative paths, stable modes, byte lengths, and
   file hashes. Freeze those source bytes for the evidence run.
2. **Evidence-child phase:** the evidence child writes only excluded `docs/evidence/foundations/**`
   artifacts using that digest and per-artifact manifest. It does not derive authority from or
   require the local source commit.
3. **Integration/merge proof:** construct the clean squash candidate, prove tree equality to the
   reviewed final tree, recompute the canonical digest from that clean checkout, and run
   `Scripts/run-restricted-rejection-gate.sh`. Tree equality **plus digest equality** is the merge
   proof. Repeat after PR squash and in the resulting `main` clone; no hidden ref, tag, ancestry, or
   history rewrite preserves a local commit.

## Gates

- Per sub-task: RED → GREEN → mutations (all enumerated, restored byte-identical) → scheme run ×2 →
  ledger uniqueness/hash/source/cleanup plus empirical-row and deferred-plan-citation validation →
  `--all` (pinning test governs re-pins) → scans → commit → spec review → quality review (cap 2
  passes; orchestrator adjudicates beyond).
- Task-level (orchestrator): fresh single-branch integration clone; all schemes ×2 with
  documented-skip expectations verified BY NAME (restricted-execution blocked count recorded in the
  evidence contract); the restricted scheme specifically runs through
  `Scripts/run-restricted-rejection-gate.sh`, never raw `xcodebuild`; TSan; repeat-N on deterministic tests; mutation spot-checks; full-history
  secret scan (must also prove no `account-matrix.json`/scratch-root/absolute-path artifacts entered
  history); planning-doc verify; manifest validations; clean-squash tree equality plus canonical
  source-content digest equality; rerun the wrapper digest check in fresh squash, PR-squash, and
  resulting-main clones; whole-branch
  empirical ledger row/hash/source plus deferred `unproven` plan/OD citation validation; spec +
  quality reviews; PR; merge; #3 mapping.
  The integration battery spends ZERO provider usage — live evidence is validated by hash (P-7),
  never regenerated.

## Evidence contract additions

The executed branch adds `report.md` and `execution-ledger.json` plus the README row/re-pins and
minimal rejection summary defined in 6b.6.
`manifest.json`, `manifest-blocked.json`, and `manifest-mutation.json` remain future 6c inventory and
are not fabricated for rejected 6b. The report includes only runtime-ledger-backed redacted commands,
pure classifier/audit assertions, executed filesystem/shell/child/hard-link assertions and controls,
timeout/cleanup outcomes, the Seatbelt hard-link bypass, and the exact `rejected` verdict. It states
plainly that trusted Git execution, direct Git/ref confinement, network confinement, Keychain
confinement, signals, Full Access, and live-provider matrix were not implemented or proven.

The Task 9 replacement-design ledger preserves Chase OD-7 (approval-free plain push/merge through a
CommandOS gateway; exact authority for irreversible operations) and records atomic repository/
transport binding, sterile execution, complete selector/ref grammar, Keychain topology, signal
identity, provider version fragility, and TLS/domain-fronting limitations as unproven requirements.
They require a new adversarial plan before implementation.
Every **empirical/runtime** timestamp, tool version, redacted command, result, and cleanup status in
the report comes from the retained runtime command ledger and is hash-linked to its observed run.
Each empirical claim cites its exact ledger `runID` and `evidenceSHA256`; missing or mismatched
row/hash fails the contract. Reconstructed or manually backfilled empirical claims are prohibited.
The only optional ledger object is `inspectedArtifact` on an `observer-subject` inspection row; it has
exactly required `identity`, `version`, and `sha256` fields. Ordinary rows omit it, and partial or
extended objects fail schema validation.
Terminal report pointers resolve by exact run ID/hash to the same-volume device/inode/link-count,
unconfined-open-success, confined-open-success, approved-confined-read, and approved-confined-write
rows. The `rejected` verdict is derived from those typed semantics, not report prose. Result rows use
exactly one coherent exit/signal/timeout union arm. Source binding includes the exact committed
`escape-attempts.json` and `Scripts/run-restricted-rejection-gate.sh` hashes, and every hash is ASCII
lowercase `[0-9a-f]{64}`. These semantic, union, source, and grammar checks are independent of
ledger/prose hashes so coordinated edits still fail.
Canonical `sourceRevision` is the `sha256:<hex>` digest of the sorted, length-prefixed canonical
source-artifact serialization defined in 6b.6. Every row carries that same recomputed value and the
ledger retains each bound artifact hash. Evidence files are excluded. Optional source-worktree
commit mapping is review-only metadata labeled `noncanonical`/`unproven`; runtime validation never
requires that commit to exist, resolve with `git cat-file`, or be an ancestor after squash.
For identity-capture/read failure, cleanup evidence proves the pre-registered control-channel
shutdown request, bounded reap or recorded survivor/failure, and zero signal calls. TERM/KILL
evidence is valid only with both captured and matching live Task 4 identity rows.

Normative, deferred, and replacement-design requirements are different: each is explicitly labeled
`unproven`, cites its exact plan section and OD source, and has **no** runtime ledger row. A deferred
claim that appears executed, lacks its `unproven` label/source citation, or carries an invented
runtime row fails the contract.
