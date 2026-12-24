# Foundation Proof Evidence

This directory retains reviewed evidence for the disposable CommandOS foundation proofs. A green
synthetic harness proves only the harness contract; it does not open G7 or substitute for a signed,
real-account, accessibility, process-control, or CloudKit proof.

This release keeps the machine-readable manifests and only the two reports that tests read: restricted execution, and
the renderer part of the terminal report.

## Task 1 harness contract

Task 1 establishes:

- a deterministic XcodeGen 2.46.0 project rooted at
  `Prototypes/FoundationProofs/project.yml`;
- the exact `FoundationProofResult` types from the approved plan;
- a `FoundationProofManifest` envelope that adds the required artifact-hash map without changing
  those result types;
- one complete per-manifest structural-plus-semantic validation command,
  `./Scripts/test-foundations.sh --validate-manifest FILE`;
- one bundled fixture/self-test command, `./Scripts/test-foundations.sh --schema-contract`;
- fail-closed fixture and process-output guards;
- proof-specific local-prerequisite confirmations; and
- aggregate schema, build, sanitation, and publication checks.

The retained synthetic machine-readable examples are:

- `Prototypes/FoundationProofs/Shared/TestFixtures/complete.json`; and
- `Prototypes/FoundationProofs/Shared/TestFixtures/missing-required-fields.json`.

The first is fictional and complete. The second intentionally omits verdict, tool versions,
assertions, the negative control, and artifact hashes. Neither contains a real account, repository,
path, token, signing identity, or provider transcript.

## Local-only boundary

Copy `Prototypes/FoundationProofs/Config/Local.example.xcconfig` to the ignored
`Local.xcconfig` only for a later proof that declares local prerequisites. Real account matrices,
signing teams, container identifiers, provider homes, and private proof output remain outside Git.
The bootstrap and generation scripts never install tools.

Sensitive proof cases require their own named confirmation flag:

| Proof | Declared local prerequisites | Required confirmation |
|---|---|---|
| Lifecycle | signing and destructive process control | `--confirm-lifecycle-signing-and-process-control` |
| Persistence | Keychain | `--confirm-persistence-keychain` |
| Terminal | destructive process control | `--confirm-terminal-process-control` |
| Messaging | provider usage | `--confirm-messaging-provider-usage` |
| Restricted execution | provider usage and destructive process control | `--confirm-restricted-provider-usage-and-process-control` |
| Remote control | signing, Keychain, and CloudKit | `--confirm-remote-signing-keychain-cloudkit` |

Harness and Markdown cases declare no sensitive local prerequisite. A confirmation flag cannot be
supplied to a case that did not declare one.

The messaging deterministic `--repeat 100` gate runs in a CLEAN environment WITHOUT the real-CLI
path variables (`COMMANDOS_CLAUDE_CLI`, `COMMANDOS_CODEX_NODE`, `COMMANDOS_CODEX_JS`), so the
real-CLI provider probes blocked-skip through their ladder rather than spawning a CLI on every
iteration. Setting `COMMANDOS_MESSAGING_REPEAT_GATE=1` forces that skip even if the CLI-path
variables are still exported.

Provider-usage cases also require a two-step, local-only usage-plan fence. The plan is a sanitized
JSON object containing exactly `proofName`, `accountLabels`, `matrixLabels`, `scenarios`, and a
nonnegative `estimatedCostUSD`; it must contain labels and estimates only. First validate and retain
the printed SHA-256. Each provider-usage proof permits exactly one reviewed execution; the runner
rejects `--repeat` values other than `1` before project generation or scheme invocation:

```bash
./Scripts/run-foundation-proof.sh messaging --preflight /safe/local/usage-plan.json
```

Then use the same plan and printed digest with the proof-specific confirmation. The runner prints
the validated plan summary again before it invokes `xcodebuild`:

```bash
./Scripts/run-foundation-proof.sh messaging \
  --usage-plan /safe/local/usage-plan.json \
  --preflight-sha256 <printed-sha-256> \
  --confirm-messaging-provider-usage
```

No provider action occurs during preflight. Task 9 per-manifest validation uses
`./Scripts/test-foundations.sh --validate-manifest FILE`. This command includes the timestamp-order
semantic pass; `./Scripts/test-foundations.sh --schema-contract` is only the bundled
fixture/self-test.

## Reproduce Task 1

From the repository root:

```bash
./Scripts/bootstrap.sh --check
./Scripts/generate-project.sh --proofs
xcodebuild -project Prototypes/FoundationProofs/FoundationProofs.xcodeproj \
  -scheme ProofHarnessTests -destination 'platform=macOS' test
./Scripts/test-foundations.sh --all
./Scripts/sanitize-proof-report.sh Prototypes/FoundationProofs/Shared/TestFixtures
./Scripts/scan-secrets.sh --working-tree --history-if-present
git diff --check
```

Run project generation twice and compare the sorted SHA-256 inventory of the generated project.
Identical inputs must produce an identical inventory. A missing or wrong XcodeGen version is a setup
blocker, not a proof failure or pass.

Create the inventory from the repository root with:

```bash
(
  cd Prototypes/FoundationProofs
  find FoundationProofs.xcodeproj -type f -print0 \
    | LC_ALL=C sort -z \
    | xargs -0 shasum -a 256
)
```

The reported inventory digest is the SHA-256 of that sorted command output.

## Task 1 retained verification

Verified on 2026-08-19 with:

- XcodeGen 2.46.0;
- Xcode 26.6, build 17F113;
- Apple Swift 6.3.3; and
- jq 1.8.1.

Two consecutive real XcodeGen runs produced the same ten-file project inventory (the Task 2
`LifecycleProofTests.xcscheme`, the SPM `Package.resolved`, the Task 3
`PersistenceProofTests.xcscheme`, and the Task 4 `TerminalProofTests.xcscheme`; adding the Task 3
GRDB package changed `Package.resolved` and `project.pbxproj`, the Task 4a–4c terminal targets
changed `project.pbxproj`, and the Task 4d SwiftTerm 1.18.0 pin (plus its transitive
`swift-argument-parser`) changed both `Package.resolved` and `project.pbxproj`; Task 7d added the
exact `swift-markdown-engine` 0.12.0 candidate plus resolved HighlighterSwift 3.1.0 and SwiftMath
1.7.3 pins, changing both files again; XcodeGen regeneration
preserves the resolved pins). The SHA-256 of the sorted inventory is retained below.

The bundled `--schema-contract` proves a present schema `maxLength` is a nonnegative JSON integer by
a lexical check on the value's preserved JSON literal, not by numeric rounding. This depends on jq
preserving decimal number literals; jq 1.8.1 preserves them, and a fail-closed self-probe rejects
any jq build that cannot preserve the lexical distinction.

Generated project inventory SHA-256: `13086cf7297bab76ee79e33b0daa313349a2ceae4326c7cdadaa9fd846c7a18b`.

| Generated inventory file | SHA-256 |
|---|---|
| `FoundationProofs.xcodeproj/project.pbxproj` | `652d55717b2d35cdc71b8249d6e77de88b96860b7fd9191f8c47a19291fefc2b` |
| `FoundationProofs.xcodeproj/project.xcworkspace/contents.xcworkspacedata` | `7f3b00b5c3fdb45242d7b87e1e5c4e25d1fa8129a16c94295ecc4e8ea2235c5f` |
| `FoundationProofs.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved` | `b8f4e899428bfa7ff6af31f742b3061507ed81533d62440fcc5b8c943349b9ae` |
| `FoundationProofs.xcodeproj/xcshareddata/xcschemes/ProofHarnessTests.xcscheme` | `8fc0c224e8b6c0fe0ffb66f6e732a495d6b5a918e0e1c4b041feb32b95a7ae35` |
| `FoundationProofs.xcodeproj/xcshareddata/xcschemes/LifecycleProofTests.xcscheme` | `f555de154b599b3bf96b1ed49852ce1b866447abd5148ac7d2e210fe007f9062` |
| `FoundationProofs.xcodeproj/xcshareddata/xcschemes/PersistenceProofTests.xcscheme` | `ba1beb2ed91cbb4abb6177cdcf958e6fff4ffdbf4377ce1aed99b842ccff4e87` |
| `FoundationProofs.xcodeproj/xcshareddata/xcschemes/TerminalProofTests.xcscheme` | `4ffa4db015cfadd2f87c480b2532ec0ef66143a1a8b5f341b59b583d627ef6e1` |
| `FoundationProofs.xcodeproj/xcshareddata/xcschemes/MessagingProofTests.xcscheme` | `b713bc5a5cb7712324138274b26a766186b1be0b1d4ea2b8c9b4bfcfa77901a1` |
| `FoundationProofs.xcodeproj/xcshareddata/xcschemes/RestrictedExecutionProofTests.xcscheme` | `0f59d40e747d6f033a58d4590ed80d6373d9201ebc4f7fd5bd975286a6f3c91e` |
| `FoundationProofs.xcodeproj/xcshareddata/xcschemes/MarkdownProofTests.xcscheme` | `12ad603f513d02b225985a654f573fdde31e5ef3ab2beaea3373a12e949603dc` |

The plan's exact `xcodebuild` command discovers and executes 104 tests. The final controller gate ran
on the independent prospective squash publication of the merged Task 1 revision. It proved all 104
tests passing with zero failures. The `./Scripts/test-foundations.sh --all` gate passed on that same
tree. This retained evidence is accepted. A temporary ignored `Local.xcconfig` proved that all three
documented local-only settings reach generated Xcode build settings. It was removed immediately after
the check.

The focused evidence-contract invocation emitted a CoreSimulator version warning while selecting
the macOS destination. Simulator device support was not used. The focused evidence-contract
invocation and the full 104-test harness run both completed with `TEST SUCCEEDED` on the merged
Task 1 revision.

| Retained artifact | SHA-256 |
|---|---|
| `Prototypes/FoundationProofs/project.yml` | `5d84d2590a8853a61ddfea4d6ebe306f7c4eeba3a9f5212b4f32ec6c268166a7` |
| `Prototypes/FoundationProofs/FoundationProofs.xcodeproj/project.pbxproj` | `652d55717b2d35cdc71b8249d6e77de88b96860b7fd9191f8c47a19291fefc2b` |
| `Prototypes/FoundationProofs/FoundationProofs.xcodeproj/project.xcworkspace/contents.xcworkspacedata` | `7f3b00b5c3fdb45242d7b87e1e5c4e25d1fa8129a16c94295ecc4e8ea2235c5f` |
| `Prototypes/FoundationProofs/FoundationProofs.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved` | `b8f4e899428bfa7ff6af31f742b3061507ed81533d62440fcc5b8c943349b9ae` |
| `Prototypes/FoundationProofs/FoundationProofs.xcodeproj/xcshareddata/xcschemes/ProofHarnessTests.xcscheme` | `8fc0c224e8b6c0fe0ffb66f6e732a495d6b5a918e0e1c4b041feb32b95a7ae35` |
| `Prototypes/FoundationProofs/FoundationProofs.xcodeproj/xcshareddata/xcschemes/LifecycleProofTests.xcscheme` | `f555de154b599b3bf96b1ed49852ce1b866447abd5148ac7d2e210fe007f9062` |
| `Prototypes/FoundationProofs/FoundationProofs.xcodeproj/xcshareddata/xcschemes/PersistenceProofTests.xcscheme` | `ba1beb2ed91cbb4abb6177cdcf958e6fff4ffdbf4377ce1aed99b842ccff4e87` |
| `Prototypes/FoundationProofs/FoundationProofs.xcodeproj/xcshareddata/xcschemes/TerminalProofTests.xcscheme` | `4ffa4db015cfadd2f87c480b2532ec0ef66143a1a8b5f341b59b583d627ef6e1` |
| `Prototypes/FoundationProofs/FoundationProofs.xcodeproj/xcshareddata/xcschemes/MessagingProofTests.xcscheme` | `b713bc5a5cb7712324138274b26a766186b1be0b1d4ea2b8c9b4bfcfa77901a1` |
| `Prototypes/FoundationProofs/FoundationProofs.xcodeproj/xcshareddata/xcschemes/RestrictedExecutionProofTests.xcscheme` | `0f59d40e747d6f033a58d4590ed80d6373d9201ebc4f7fd5bd975286a6f3c91e` |
| `Prototypes/FoundationProofs/FoundationProofs.xcodeproj/xcshareddata/xcschemes/MarkdownProofTests.xcscheme` | `12ad603f513d02b225985a654f573fdde31e5ef3ab2beaea3373a12e949603dc` |
| `Tests/ContractFixtures/FoundationProofManifest.schema.json` | `8866797f9baa829951485997bf144a7cc376dac37425f90c281631a3089e5f7d` |
| `Prototypes/FoundationProofs/Shared/TestFixtures/complete.json` | `c75667f74714ce270376ad8d5dc4bc2ad2dc02b6ccc1f7332bf73cbf97c70daf` |
| `Prototypes/FoundationProofs/Shared/TestFixtures/missing-required-fields.json` | `7b670c049c4806775d2e0a05dbb684a631d82db1a3c67315c20f8801571afeab` |

## Task 2 retained verification

Task 2 proves the supervised lifecycle in three reviewed sub-tasks under
`Prototypes/FoundationProofs/Lifecycle/`. It adds the `LifecycleProtocol` static library, the
`LifecycleProofTests` unit-test target, the signed `ProofMacApp` app with its embedded `ProofEngine`
and `ProofSessionHost` helpers, and the `LifecycleProofTests` scheme. The generated scheme file is
pinned in the inventory tables above.

Sub-task 2a defines the versioned service envelope and the XPC protocol contract (6 methods).
Sub-task 2b adds the `SMAppService` engine, the detached Session Host, and the five lifecycle
sequences (5 methods) in `LifecycleProofTests.swift`. Sub-task 2c adds the Sparkle 2.9.6 update
harness — strict release-manifest decode, the install gate, the safe-point wait, health-check
rollback, a real EdDSA-signed two-version update, and a staged update installed over a 127.0.0.1
loopback appcast against a live host and fixture with event replay — in `UpdateProofTests.swift`
(6 methods). The `LifecycleProofTests` target now holds 17 methods. The harness target
`ProofHarnessTests` stays at exactly 104 methods, so the full lifecycle-plus-harness total is 121
(104 harness + 17 lifecycle).

The lifecycle suite runs with
`./Scripts/run-foundation-proof.sh lifecycle --confirm-lifecycle-signing-and-process-control`. The
2a envelope logic is pure and needs no signing. The 2b sequences require the signed app, its
embedded engine registered through `SMAppService`, and destructive process control. Sub-task 2c links
Sparkle only into `ProofMacApp`; the proof public EdDSA key enters the build only through the ignored
`Local.xcconfig`. The retained machine-readable manifests (including the update manifests) live under
`docs/evidence/foundations/lifecycle/`.

## Task 3 retained verification

Task 3 proves encrypted event storage and recovery in three reviewed sub-tasks under
`Prototypes/FoundationProofs/Persistence/`. It adds the `PersistencePrototype` framework (the
`ProofEventJournal` contract, `EncryptedJournal` actor, `EventRecord`, and `JournalMigrator`), the
`PersistenceProofTests` unit-test target, and the `PersistenceProofTests` scheme. The generated
scheme file is pinned in the inventory tables above; adding the GRDB package changed
`Package.resolved` and `project.pbxproj`, whose refreshed hashes are also pinned above.

Integration verdict (`accepted-with-constraint`): the proof uses the DuckDuckGo `GRDB.swift`
SQLCipher package (`https://github.com/duckduckgo/GRDB.swift`, exact version `3.0.0`, resolved
revision `46098847eeabdb008f238bef5750a8e64097b6ed`), a checksum-pinned prebuilt XCFramework
(SPM binary-artifact SHA-256 `41f01022f6a35986393e063e1ef386fd896646ed032f7d0419c4b02fa3afe61d`).
It bundles GRDB `7.4.1` and SQLCipher `4.7.0`. Recorded constraints: the bundled versions differ
from the plan's named GRDB `7.11.1` and SQLCipher `4.17.0`; the artifact is a prebuilt binary
reproducible only by the SPM checksum pin; upstream `groue/GRDB.swift` documents that custom
SQLite/SQLCipher builds are not compatible with SPM, so no in-fence SPM route delivers the exact
named versions. Licenses: GRDB MIT, SQLCipher Community BSD-style. The macOS XCFramework slice is
`macos-arm64_x86_64` (both architectures).

Sub-task 3a defines the append core: an append-only journal over a GRDB `DatabasePool` with
optimistic-revision concurrency, `commandID` idempotency, contiguous `read(after:)`, per-record
SHA-256 checksum columns verified on read, and a recorded, idempotent schema migration history,
proven in `JournalConcurrencyTests.swift` (6 methods).

Sub-task 3b adds Keychain-keyed SQLCipher encryption and redacted full-text search. A random 32-byte
database key is resolved from the proof Keychain scope (I2 ladder: the data-protection access-group
tier returns `errSecMissingEntitlement` in the unsigned test host, so the login-keychain generic
password under service `dev.commandos.proofs.persistence` serves the key). The key is applied to
every connection; the database, WAL, and SHM files are encrypted (a seeded sentinel is absent from
their raw bytes); a wrong key fails closed; and the key never reaches a database table. Full-text
search runs only over a redacted projection written in the same transaction as the append, so the
sentinel is neither searchable nor present in any FTS shadow table. This is proven in
`EncryptionTests.swift` (8 methods, including the retained-manifest writer and the fail-closed
blocked-scope path) and `RedactionSearchTests.swift` (2 methods). The retained machine-readable
manifest lives at `docs/evidence/foundations/persistence/manifest.json` (verdict
`accepted-with-constraint`).

Sub-task 3c adds atomic crash recovery, corruption fencing, and encrypted backup. An unsigned
`PersistenceFaultProbe` tool self-terminates (SIGKILL) at a compiled-in fault point so the parent can
prove a mid-transaction crash rolls back fully while a post-commit crash is present and exactly-once.
A corrupt page detected on open (`cipher_integrity_check`) puts the journal into read-only recovery —
append is refused and never acknowledged, while uncorrupted streams stay readable. `createBackup`
writes an encrypted artifact plus a key-free `BackupEnvelope` (schema version, per-stream rolling
hashes, record counts, envelope checksum); restore reproduces the digests, counts, and FTS results
without replay. This is proven in `RecoveryTests.swift` (7 methods). A second retained manifest,
`manifest-mutation.json` (verdict `rejected`), records each caught mutation.

The persistence suite runs with
`./Scripts/run-foundation-proof.sh persistence --confirm-persistence-keychain`. The harness target
`ProofHarnessTests` stays at exactly 104 methods and `LifecycleProofTests` at exactly 17. The
`PersistenceProofTests` target holds 23 methods after sub-task 3c — 6 append-core,
8 encryption-and-keychain (one writes the retained manifest), 2 redacted-search, and 7 recovery. The
`TerminalProofTests` target holds 43 methods after sub-task 4d — the 12 from sub-task 4a (10 PTY
byte-fidelity / spawn / frame-contract methods plus 2 that write the retained accepted and mutation
manifests) plus 16 from sub-task 4b in `ProcessTreeTests.swift` (process identity, ownership, and
owned-tree teardown, including the quality-review amendment's P1/P2/P3/R6 tests), 4 in
`ReattachmentTests.swift` (sub-task 4c reattachment and environmental honesty), and 11 in
`TerminalAccessibilityTests.swift` (sub-task 4d SwiftTerm 1.18.0 renderer evaluation — render,
keyboard, focus, selection+copy, scalable font, macOS VoiceOver-text gap, the accessibility negative
control, the blocked VoiceOver-driving leg, the comparison-table-consistency test, and the two
renderer manifest writers). So the full harness-plus-lifecycle-plus-persistence-plus-terminal total
is 187 (104 + 17 + 23 + 43). Adding the SwiftTerm 1.18.0 pin (and its transitive
`swift-argument-parser`) changed `Package.resolved` and `project.pbxproj`; building the terminal
scheme now also requires the Metal Toolchain (SwiftTerm bundles a Metal shader — fence amendment
ratified by Chase 2026-08-21). Plain terminal-scheme runs now show exactly TWO documented skips (the R2
lock leg and the TCC-gated VoiceOver-driving leg).

## Task 6 restricted-execution (rejected)

Task 6b rejected the Seatbelt candidate when a precreated same-volume hard-link alias remained
readable while confined. Retained Git work is pure, non-executable semantic classification only;
OD-7 remains future replacement-design policy rather than an executed gateway claim. Sub-tasks
6b.4 and 6b.5 were omitted, 6c is unreachable from this candidate, and Task 9 gates selection and
review of a replacement enforcement design.

## Task 7 markdown reconciliation (staged)

Task 7 proves lossless rendered Markdown and workspace reconciliation under
`Prototypes/FoundationProofs/Markdown/`. Chase ruled the product-owner decisions OD-1..OD-4 on
2026-08-23: OD-1
makes GFM/GLFM core richly editable and everything else a protected source span; OD-2 supports BOTH
GFM and GLFM as first-class through a per-document `flavor` attribute (`strictlyGitHub`,
`strictlyGitLab`, or `both`), with byte-losslessness flavor-agnostic; OD-3 proves the fuller
reconciliation path (stale-save refuse, reload, keep-local, three-way merge, neither side discarded);
OD-4 carries the automated accessibility verdict in-process through real NSAccessibility and defers a
manual VoiceOver spot-check to Task 9. Task 7 is entirely OFFLINE — it declares no sensitive local
prerequisite and no confirmation flag exists for it (see the sensitive-proof table above).

Sub-task 7a adds the offline, deterministic document core — `DocumentSnapshot` (immutable source bytes
+ stable revision + `flavor`), `SourcePreservationMap` (nodeID ↔ UTF-8 source span + protected-span
registry), the round-trip corpus (GitHub-only, GitLab-only, and mixed fixtures with a provenance
manifest), and the `MarkdownProofTests` scheme. It proves byte-losslessness by
`SHA-256(source) == SHA-256(saved)` on a no-edit open→save for every fixture, protected-span
byte-identity, mixed-line-ending preservation, and a per-flavor structural parse signature under the
correct local forge options (not a live GitHub/GitLab renderer comparison). The generated scheme file
and the refreshed `project.yml`, `project.pbxproj`, and
`Package.resolved` hashes are re-pinned in the inventory tables above under the evidence-contract
pinning test when 7a lands. Unlike Tasks 5 and 6, Task 7 EXPECTS new `Package.resolved` entries for
the markdown package graph.

Sub-tasks 7b and 7c add to the SAME `MarkdownProofTests` target (no new scheme, so no canonical-array
change; the `project.pbxproj` hash and inventory digest above are refreshed for the added sources).
Sub-task 7b adds the semantic-edit contract (`SemanticEdit` / `SourceRange` / `Operation`, byte-exact
with the spec), the node map (nodeID ↔ UTF-8 byte span + task-checkbox marker), the apply engine
(`DocumentEditor`), and the TextKit UTF-8↔UTF-16 view-boundary bridge. It proves that a supported edit
touches the smallest source span — a full byte-diff shows every unrelated byte (whitespace, protected
spans, neighbours) identical — that offsets are UTF-8 byte offsets (tested against emoji, combining
marks, split scalars, and CRLF), and that a stale-revision or unknown-node edit is refused fail-closed.
Sub-task 7c adds the reconciler (`DocumentReconciler` + a line-based three-way merge): a save whose
open revision no longer matches the on-disk revision is refused fail-closed, neither side discarded;
reload, keep-local, and merge reconcile the change; non-overlapping edits combine while overlapping
edits surface a conflict region retaining both sides. The external change is produced by a REAL
separate process (`/bin/sh` writing the file) between open and save, not a mocked revision counter.
Sub-task 7d (rendered view + accessibility + candidate verdict, adding the `swift-markdown-engine`
view dependency) adds `RenderedMarkdownView`, which hosts the candidate's real AppKit/TextKit 2
`NativeTextView` in-process through `NSHostingView`. The live editor keeps source text editable,
routes view edits through the 7b UTF-8 semantic model, attaches ordered semantic children to the
view's actual `NSAccessibility` hierarchy, and evaluates the candidate against preview-only and
full-rewrite reject arms. The candidate verdict is `accepted-with-constraint`; adoption remains a
Task 9 ruling, and actual VoiceOver speech plus real user font-scaling geometry remain explicit
manual Task 9 checks. The same `MarkdownProofTests` target and scheme now hold 51 methods (28 from
7a-7c plus 23 from 7d); no scheme or canonical-array row was added. Retained evidence is explicitly
pinned to code-under-proof commit `1d49635633a57c8d7e7e623e5bdbd9d668f968cf` through the
`TEST_RUNNER_COMMANDOS_MARKDOWN_SOURCE_REVISION` export path; invalid explicit pins fail closed.

## Review rule

Every later proof must retain a machine-readable manifest and a human-readable report for the exact
revision under review. Each report needs distinguishing assertions, a negative or mutation control,
tool versions, redacted commands, artifact hashes, constraints, and an honest verdict. Compilation
alone never satisfies a proof.
