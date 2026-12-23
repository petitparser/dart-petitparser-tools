# PetitParser Tools

[![Pub Package](https://img.shields.io/pub/v/petitparser_tools.svg)](https://pub.dev/packages/petitparser_tools)
[![VS Code Marketplace](https://img.shields.io/visual-studio-marketplace/v/lukas-renggli.petitparser-tools.svg?label=VS%20Code%20Marketplace)](https://marketplace.visualstudio.com/items?itemName=lukas-renggli.petitparser-tools)
[![Build Status](https://github.com/petitparser/dart-petitparser-tools/actions/workflows/dart.yml/badge.svg?branch=main)](https://github.com/petitparser/dart-petitparser-tools/actions)
[![Code Coverage](https://codecov.io/gh/petitparser/dart-petitparser-tools/branch/main/graph/badge.svg)](https://codecov.io/gh/petitparser/dart-petitparser-tools)
[![GitHub Issues](https://img.shields.io/github/issues/petitparser/dart-petitparser-tools.svg)](https://github.com/petitparser/dart-petitparser-tools/issues)
[![GitHub Forks](https://img.shields.io/github/forks/petitparser/dart-petitparser-tools.svg)](https://github.com/petitparser/dart-petitparser-tools/network)
[![GitHub Stars](https://img.shields.io/github/stars/petitparser/dart-petitparser-tools.svg)](https://github.com/petitparser/dart-petitparser-tools/stargazers)
[![GitHub License](https://img.shields.io/badge/license-MIT-blue.svg)](https://raw.githubusercontent.com/petitparser/dart-petitparser-tools/main/LICENSE)

IDE tooling, static analysis, visualizers, interactive debugger, CLI, and MCP server for [PetitParser](https://github.com/petitparser/dart-petitparser) grammars written in Dart.

## Requirements

- **Dart SDK 3.14 or newer** (required by `analysis_server_plugin` and `analyzer` 14).
- Projects using the analyzer plugin should depend on `petitparser` `^7.3.0`.

## Quick Install

### VS Code Extension

```bash
code --install-extension lukas-renggli.petitparser-tools
```

Open a Dart or Flutter project using `petitparser` and run **`PetitParser: Enable in Project`** (or accept the one-time prompt in trusted workspaces) to configure `analysis_options.yaml` and restart the Dart Analysis Server.

### CLI (`petitparser_tools`)

```bash
dart pub global activate petitparser_tools
petitparser_tools init
```

Additional commands: `configure`, `upgrade`, `doctor`, `remove`, and `import`.

To import an external grammar (ANTLR4 single or split lexer/parser `.g4`, RFC 5234 / RFC 7405 `.abnf`, Yacc/Bison `.y`/`.yacc`, or Tree-sitter `grammar.js`/`grammar.json`) into a Dart 3 `GrammarDefinition` or `GrammarModel` JSON IR:

```bash
petitparser_tools import MyParser.g4 MyLexer.g4 -o lib/my_grammar.dart
petitparser_tools import MyParser.g4 -I grammars/ --trivia trim --analyze
petitparser_tools import grammar.abnf --json --no-eliminate-left-recursion
```

Key flags: `--format` (`auto` | `antlr` | `abnf` | `yacc` | `tree-sitter` | `tree-sitter-json`), `--output` / `-o`, `--class-name`, `--start-rule`, `--include-dir` / `-I`, `--trivia` (`trim` | `preserve`), `--naming` (`camel` | `preserve`), `--[no-]eliminate-left-recursion`, `--[no-]end-on-start`, `--json`, `--analyze`, and `--dry-run`.

### Analyzer Plugin (`analysis_options.yaml`)

For CI, IntelliJ, Android Studio, or `dart mcp-server`, add the plugin to your root `analysis_options.yaml`:

```yaml
plugins:
  petitparser_tools: ^0.1.0
```

### MCP Server (`petitparser_mcp_server`)

VS Code registers `petitparser_mcp_server` automatically. For standalone MCP hosts, run `dart pub global activate petitparser_tools` and configure `petitparser_mcp_server` over stdio.

## Features

- **Analyzer Diagnostics & Assists:** 16 default-on correctness warnings with clickable related locations, 15 opt-in performance and style lints, 18 quick fixes, and 24 refactoring assists for `GrammarDefinition`, mixins, `ExpressionBuilder`, and standalone `Parser` expressions.
- **Visualizers & Parser Inspector:** Dedicated **Railroad** and **Dependencies** Webview panels (pan/zoom, follow-selection with Pin, SVG/DOT/Mermaid export), plus **Parsers** and **Parser Inspector** Activity Bar views (`FIRST`/`FOLLOW` consumers, incoming/outgoing references, cycles, and Problems-panel recommendations).
- **Interactive Run & Parser Debugger:** Safe **Static Mode** (result Text/Tree view, trace, profile, progress chart, backtrack heatmap), opt-in **Live Mode** in trusted workspaces, a time-travel step scrubber synced with editor highlights, and one-click **`Debug in Dart`**.
- **MCP Server:** Exposes parser discovery, grammar inspection, dependency graphs, parser Run execution, and external grammar import (`petitparser_import_grammar`) over standard MCP stdio.

## Screenshots

### Railroad Diagram (`JsonDefinition`)

![Railroad diagram of JsonDefinition with value highlighted](https://raw.githubusercontent.com/petitparser/dart-petitparser-tools/main/docs/images/railroad.png)

### Dependency Graph (`JsonDefinition`)

![Layered dependency graph of JsonDefinition highlighting recursive cycles](https://raw.githubusercontent.com/petitparser/dart-petitparser-tools/main/docs/images/dependencies.png)

### Run — Live Mode & Object Tree (`XmlEventParser`)

![Run panel in Live mode showing XmlStartElementEvent object fields in the Result tree](https://raw.githubusercontent.com/petitparser/dart-petitparser-tools/main/docs/images/run-live-tree.png)

### Run — Time-Travel Debugger (`JsonDefinition`)

![Run panel Debug tab showing step controls, progress chart, failure highlight, and call stack](https://raw.githubusercontent.com/petitparser/dart-petitparser-tools/main/docs/images/run-debug.png)

## Development

See [DEVELOPMENT.md](https://github.com/petitparser/dart-petitparser-tools/blob/main/DEVELOPMENT.md) for local testing, building, corpus validation, and publishing instructions, [DESIGN.md](https://github.com/petitparser/dart-petitparser-tools/blob/main/DESIGN.md) for the technical architecture, and [AGENTS.md](https://github.com/petitparser/dart-petitparser-tools/blob/main/AGENTS.md) for repository conventions.

## License

MIT License — see [LICENSE](https://github.com/petitparser/dart-petitparser-tools/blob/main/LICENSE). Copyright (c) 2006-2026 Lukas Renggli.
