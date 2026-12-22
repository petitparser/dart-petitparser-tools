# PetitParser Tools

[![CI](https://github.com/petitparser/dart-petitparser-tools/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/petitparser/dart-petitparser-tools/actions/workflows/ci.yml)
[![Install in VS Code](https://img.shields.io/badge/VS%20Code-Install%20Extension-007ACC?logo=visualstudiocode&logoColor=white)](vscode:extension/lukas-renggli.petitparser-tools)
[![GitHub Issues](https://img.shields.io/github/issues/petitparser/dart-petitparser-tools.svg)](https://github.com/petitparser/dart-petitparser-tools/issues)
[![GitHub License](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

First-party IDE tooling, static analysis, visualizers, interactive debugger, and MCP server for [PetitParser](https://github.com/petitparser/dart-petitparser) — built directly on plain Dart source code (`GrammarDefinition`, mixins, `ExpressionBuilder`, and standalone `Parser` expressions) with **no separate `.peg` DSL** and **zero `pubspec.yaml` dependency conflicts**.

## Quick Install

### Option 1: VS Code Extension (Recommended)

Install **PetitParser Tools** directly in VS Code (or click the badge above):

```bash
code --install-extension lukas-renggli.petitparser-tools
```

Open any Dart or Flutter project that depends on `petitparser` and run **`PetitParser: Enable in Project`** (or click the one-time prompt in trusted workspaces). It patches your root `analysis_options.yaml` without touching `pubspec.yaml` and restarts the Dart Analysis Server automatically.

### Option 2: CLI (`petitparser_tools`)

```bash
# One-time global install (lean CLI with zero analyzer dependencies)
dart pub global activate petitparser_tools

# Inside any Dart or Flutter project (auto-detects Pub Workspaces & shadowing nested options)
petitparser_tools init

# Or enable curated opt-in lints + install the VS Code extension in one step
petitparser_tools init --recommended --install-vscode
```

Day-to-day lifecycle commands:

```bash
petitparser_tools configure            # Interactive lint presets, rule toggles, and severities
petitparser_tools configure --preset strict
petitparser_tools upgrade              # Check pub.dev and update constraint in analysis_options.yaml
petitparser_tools doctor               # Check SDK floor, plugin placement, and nested shadowing
petitparser_tools remove --vscode      # Cleanly remove plugin configuration
```

### Option 3: Zero-Tooling CI / IntelliJ / Android Studio (`analysis_options.yaml`)

Paste two lines into your repository's root `analysis_options.yaml` (no `pubspec.yaml` edit required):

```yaml
plugins:
  petitparser_analyzer_plugin: ^0.1.0
```

Every `dart analyze`, `flutter analyze`, IntelliJ / Android Studio window, and `dart mcp-server` session immediately runs PetitParser warnings and quick fixes.

### Option 4: Standalone MCP Server for AI Coding Assistants

VS Code registers `petitparser_mcp_server` automatically. For standalone MCP hosts (Claude Code, Cursor, Windsurf, Zed, etc.):

```bash
dart pub global activate petitparser_ide_server
```

Then configure your MCP client to run `petitparser_mcp_server` over stdio (pass `--allow-live-dart` only in trusted workspaces if you want AI agents to execute Live Dart Mode samples).

## Features

- **Real-Time Grammar Diagnostics (`petitparser_analyzer_plugin`):**
  - **16 default-on warnings** catching bugs before runtime: direct & indirect left recursion, nullable repeaters (infinite loops), invalid `pattern()` ranges, invalid repeat/pick/permute bounds, direct production calls instead of `refN`, `ExpressionBuilder` misuse, shadowed/repeated/unreachable choices, unresolved `undefined()` settables, unused productions, and more — with clickable related-location `contextMessages`.
  - **15 opt-in performance & idiomatic lints** (`character_repeater`, `unoptimized_flatten`, `prefer_typed_ref`, `prefer_typed_sequence`, `avoid_single_char_string`, `missing_end_on_start`, bucketed `duplicate_parser`, `overlapping_choice`, and more).
  - **18 quick fixes** (including "Fix all in file") and **24 refactoring assists** (extract/inline production, swap choice branches, convert sequence/choice/repeater styles, wrap/unwrap combinators, scaffold `GrammarDefinition`).
- **Interactive Railroad & Dependency Visualizers (VS Code):**
  - Dedicated **Railroad** and **Dependencies** Webview panels rendered directly from the symbolic `Parser` graph with VS Code theme tokens, 100% default zoom, pan/zoom controls, follow-cursor selection with a Pin toggle, and SVG/DOT/Mermaid export.
  - **Parsers & Productions** and **Production Inspector** Activity Bar TreeViews displaying calling/called productions, `FIRST` / `FOLLOW` consumers, nullability, SCC cycles, and Problems-panel recommendations.
- **Dual-Mode Play & Two-Level Parser Debugger:**
  - **Static Mode (safe in untrusted workspaces):** Runs a fused single-pass trace, progress chart, backtrack heatmap, per-production profile, and min-depth DP sample generator directly on the symbolic parser graph without executing project code.
  - **Live Dart Mode (opt-in in trusted workspaces):** Warm resident Dart runner executing your real parser actions and custom predicates with full `Analyzer(liveParser)` reflection.
  - **Two-Level Debugger:** Level 1 chronological time-travel step scrubber synced across input highlights, progress chart, and trace tree; Level 2 one-click **`Debug in Dart`** launching a real VS Code Dart debug session with breakpoints inside your grammar code.
- **MCP Tools for AI Agents (`petitparser_mcp_server`):**
  - Exposes structured grammar discovery, `RuleAnalysis` (`FIRST`/`FOLLOW`/cycles/nullability), Railroad/Dependency graph rendering, sample generation, and Static/Live Play execution over standard MCP stdio.

## Architecture

```text
                    ┌──────────────────────────────────────────┐
                    │      petitparser_static_analysis         │
                    │  Symbolic Evaluator · Graph Linter       │
                    │  RuleAnalysis · Railroad · Dep Graph     │
                    │  Static Play · Sample Gen · Discovery    │
                    └─────────────┬──────────────┬─────────────┘
                                  │              │
            ┌─────────────────────▼────┐    ┌────▼────────────────────────┐
            │ petitparser_analyzer_    │    │ petitparser_ide_server      │
            │ plugin                   │    │ JSON-RPC IDE Server +       │
            │ (analysis_server_plugin) │    │ MCP Server + Live Dart      │
            └─────────────┬────────────┘    └──────────────┬──────────────┘
                          │                                │ (bundled in VSIX
                          ▼                                │  + cached .dill)
               dart analyze / IDEs          ┌──────────────▼──────────────┐
              (configured via CLI or        │ vscode/ (PetitParser Tools) │
               petitparser_tools)           │ Railroad · Dependencies ·   │
                                            │ Play · Debugger · CodeLens  │
                                            └─────────────────────────────┘
```

See [DESIGN.md](DESIGN.md) for the full technical design, soundness invariants, and architecture notes.

## Packages & Components

| Package | Purpose |
| :--- | :--- |
| [`packages/petitparser_static_analysis`](packages/petitparser_static_analysis/README.md) | Pure-Dart static analysis, symbolic evaluator, graph linter, bucketed duplicate index, `RuleAnalysis`, Railroad SVG, Dependency Graph layout, Static Mode Play, Sample Generator, and Parser Discovery. |
| [`packages/petitparser_analyzer_plugin`](packages/petitparser_analyzer_plugin/README.md) | First-party Dart `analysis_server_plugin` delivering 16 warnings, 15 opt-in lints, 18 quick fixes, and 24 refactoring assists. |
| [`packages/petitparser_ide_server`](packages/petitparser_ide_server/README.md) | Companion IDE JSON-RPC and MCP stdio server (`petitparser_ide_server` & `petitparser_mcp_server`) with cross-library mixin resolution, cancelable worker `Isolate`, Live Dart runner, and debugger harness. |
| [`packages/petitparser_tools`](packages/petitparser_tools/README.md) | Zero-analyzer-dependency CLI (`init`, `configure`, `doctor`, `upgrade`, `remove`) with comment-preserving `analysis_options.yaml` patching and Pub Workspace support. |
| [`vscode`](vscode/README.md) | Universal VS Code extension bundling `petitparser_ide_server` (executed via the workspace Dart SDK with cached `.dill` snapshots in `globalStorageUri`). |

## Corpus Validation

Continuously audited against all **24 real-world grammar configurations across 17 language families** from [`dart-petitparser-examples`](https://github.com/petitparser/dart-petitparser-examples) (`bibtex`, `json`, `lisp`, `math`, `pascal`, `prolog`, `regexp`, `smalltalk`, `tabular`, `uri`, `gedcom`, `workbench` PEG/ABNF/ANTLR, `markdown`, `dart`, `python`):

- **0 crashes** across symbolic evaluation, `RuleAnalysis`, Railroad SVG, Dependency Graph, and Static Mode Play.
- **0 false-positive warnings** and **0 false-positive fatal errors** across all 24 configurations.
- Full cross-library evaluation resolves **0/245 opaque productions** on `DartGrammarDefinition`, while single-library analyzer plugin evaluation runs in `1–5 ms` (`0–2 µs` warm cache hit).

## Local Development

```bash
# 1. Resolve Dart workspace dependencies
dart pub get

# 2. Format & analyze all Dart packages
dart format --output=none --set-exit-if-changed .
dart analyze --fatal-infos .

# 3. Run all Dart test suites (works from root or any package subdirectory)
dart test packages/petitparser_static_analysis/test packages/petitparser_analyzer_plugin/test packages/petitparser_ide_server/test packages/petitparser_tools/test

# 4. Typecheck, build, bundle server, and test the VS Code extension
cd vscode
npm ci
npm run typecheck
npm run build
npm run bundle:server
npm test

# 5. Package universal VSIX
npm run package
```

### Upstream `petitparser` Notes

Ready-to-apply documentation and upstream reflection proposals for [`petitparser/dart-petitparser`](https://github.com/petitparser/dart-petitparser) are maintained in:

- [docs/petitparser-readme-snippet.md](docs/petitparser-readme-snippet.md) — `Install in VS Code` badge and quick onboarding section for `package:petitparser`'s README.
- [docs/upstream-petitparser-proposal.md](docs/upstream-petitparser-proposal.md) — Structured `LinterIssue` metadata and bucketed `O(N)` `DuplicateParser` / `RemoveDuplicate` upstream PR proposal.

## License

MIT License — see [LICENSE](LICENSE). Copyright (c) 2006-2026 Lukas Renggli.
