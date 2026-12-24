# Third-party notices

## In this repository

### SwiftTerm

- Path: `Vendor/SwiftTerm`
- Source: <https://github.com/migueldeicaza/SwiftTerm>, at the tag and commit in `Vendor/SwiftTerm/UPSTREAM`
- License: MIT, in `Vendor/SwiftTerm/LICENSE`
- Changes: the patches in `Vendor/SwiftTerm/patches`, and trailing blanks removed

### OpenAI Codex CLI model catalogs

- Paths:
  - `Packages/PlaybookCore/Sources/PlaybookRunner/CodexToolLists/codex-cli-0.157.1.json`
  - `Packages/CorcAnswerCore/Sources/CorcAnswerCore/CorcCodexToolLists/codex-cli-0.164.0.json`
  - `docs/evidence/corc-headless-probe/codex-tool-list-0.164.0/codex-cli-0.164.0.json` (the same file)
- Source: the output of `codex debug models --bundled`. Its text is in `codex-rs/models-manager/models.json` of
  <https://github.com/openai/codex>, tags `rust-v0.157.1` and `rust-v0.164.0`.
- License: Apache License 2.0, in `LICENSES/Apache-2.0.txt`
- Changes: `tool_mode` and `multi_agent_version` are set to `null` on every model (`Scripts/codex-tool-list.sh`)
- Upstream NOTICE:

  > OpenAI Codex
  > Copyright 2025 OpenAI
  >
  > This project includes code derived from [Ratatui](https://github.com/ratatui/ratatui), licensed under the MIT license.
  > Copyright (c) 2016-2022 Florian Dehau
  > Copyright (c) 2023-2025 The Ratatui Developers

### Orca

The order of the checks in `Prototypes/FoundationProofs/Messaging/DeliveryHarness/SafeBoundaryDetector.swift` follows a
design idea from Orca (MIT License, Lovecast Inc.). No Orca code or text is copied.

### Captured command-line output

The test fixtures hold short, redacted captures of what Claude Code (Anthropic) and Codex CLI (OpenAI) print. They are
here only so the tests can check how Corc reads that output. Claude, Claude Code, Codex and ChatGPT are trademarks of
their owners. Corc is an independent project, with no connection to Anthropic or OpenAI.

## Downloaded at build time

Swift Package Manager downloads these. They are not in this repository.

- The app: [HighlighterSwift](https://github.com/smittytone/HighlighterSwift) 3.1.0 (it includes highlight.js).
- `Prototypes/FoundationProofs` only: the packages in its `Package.resolved`.

Read each package's own license before you share a build that includes it.
