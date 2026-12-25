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
- Projects using the analyzer plugin should depend on `petitparser` `^7.4.0`.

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

See [Analyzer Rules & Quick Fixes](#analyzer-rules--quick-fixes) below to enable opt-in lints, disable default-on warnings, or customize severities.

### MCP Server (`petitparser_mcp_server`)

VS Code registers `petitparser_mcp_server` automatically. For standalone MCP hosts, run `dart pub global activate petitparser_tools` and configure `petitparser_mcp_server` over stdio.

## Features

- **Analyzer Diagnostics & Assists:** 16 default-on correctness warnings with clickable related locations, 16 opt-in performance and style lints, 19 quick fixes, and 25 refactoring assists for `GrammarDefinition`, mixins, `ExpressionBuilder`, and standalone `Parser` expressions.
- **Visualizers & Parser Inspector:** Dedicated **Railroad** and **Dependencies** Webview panels (pan/zoom, follow-selection with Pin, SVG/DOT/Mermaid export), plus **Parsers** and **Parser Inspector** Activity Bar views (`FIRST`/`FOLLOW` consumers, incoming/outgoing references, and cycles).
- **Interactive Run & Parser Debugger:** Safe **Static Mode** (result Text/Tree view, trace, profile, progress chart, backtrack heatmap), opt-in **Live Mode** in trusted workspaces, a time-travel step scrubber synced with editor highlights, and one-click **`Debug in Dart`**.
- **MCP Server:** Exposes parser discovery, grammar inspection, dependency graphs, parser Run execution, and external grammar import (`petitparser_import_grammar`) over standard MCP stdio.

## Analyzer Rules & Quick Fixes

Configure rules under `plugins.petitparser_tools.diagnostics` in your root `analysis_options.yaml` (`true` / `false`, or explicit severity `error`, `warning`, `info`, `ignore`):

```yaml
plugins:
  petitparser_tools:
    version: ^0.1.0
    diagnostics:
      # Enable recommended opt-in lint rules
      avoid_dynamic_parser_type: true
      avoid_single_char_string: true
      character_repeater: true
      merge_string_sequence: true
      nested_choice: true
      prefer_to_choice_parser: true
      prefer_typed_map: true
      prefer_typed_ref: true
      prefer_typed_sequence: true
      redundant_skip_or_trim: true
      unmerged_character_choice: true
      unnecessary_flatten: true
      unused_result: true

      # Promote a critical warning to error, or disable a warning
      left_recursion: error
      unused_parser: false
```

You can also suppress individual diagnostics inline with `// ignore: petitparser_tools/<rule>` or per file with `// ignore_for_file: petitparser_tools/<rule>`, or manage configuration interactively via `petitparser_tools init --recommended`, `petitparser_tools configure`, or **`PetitParser: Configure Analyzer Lints`** in VS Code.

### Default-On Warning Rules (16)

Enabled automatically whenever the plugin is active (`DiagnosticSeverity.WARNING`). Set a rule to `false` (or `ignore`) to disable it.

| Rule | Description | Quick Fix |
| :--- | :--- | :--- |
| `invalid_pattern` | Invalid or reversed character `pattern()` range. | — |
| `invalid_repeat_bounds` | Invalid `repeat()`/`times()` min/max bounds. | — |
| `invalid_pick_or_permute_index` | Out-of-bounds `pick()`/`permute()` index. | — |
| `direct_call_in_grammar` | Direct parser call instead of `ref0`..`ref9` inside a `GrammarDefinition`. | Wrap with `refN` *(fix all in file)* |
| `expression_builder_misuse` | Incomplete or unbuilt `ExpressionBuilder`. | — |
| `left_recursion` | Direct or indirect left-recursion cycle. | — |
| `nullable_repeater` | Repeater or `.trim()` over a nullable parser (infinite loop). | — |
| `unresolved_settable` | `undefined()` parser whose `.set()` is never called. | — |
| `unnecessary_resolvable` | Unresolved `ResolvableParser` outside `build()`. | — |
| `unreachable_choice` | Dead branch following a nullable choice alternative. | Remove unreachable branches *(fix all in file)* |
| `shadowed_choice` | Earlier choice branch subsumes a later branch. | Swap shadowed branches *(fix all in file)* |
| `repeated_choice` | Duplicate identical branches in a choice. | Remove duplicate branch *(fix all in file)* |
| `nullable_limit` | `lazy()`/`greedy()` limit parser can match empty input. | — |
| `nullable_lookahead` | `and()`/`not()` over a nullable parser. | Remove redundant `.and()` *(fix all in file)* |
| `unreachable_optional` | `optional()` wrapping an already-nullable parser. | Remove redundant `.optional()` *(fix all in file)* |
| `unused_parser` | Parser unreachable from `start()`. | Delete unused parser *(fix all in file)* |

### Opt-In Lint Rules (16)

Disabled by default (`DiagnosticSeverity.INFO`). Enable under `diagnostics:` in `analysis_options.yaml` (`true` or a severity).

| Rule | Preset | Description | Quick Fix |
| :--- | :---: | :--- | :--- |
| `character_repeater` | `recommended` | Use `.starString()`/`.plusString()`/`.timesString()`/`.repeatString()` instead of `.flatten()`. | Replace with string repeater *(fix all in file)* |
| `unoptimized_flatten` | — | Pass `message:` to `.flatten()` for fast parsing mode. | Add `message:` argument |
| `prefer_typed_ref` | `recommended` | Use typed `ref0`..`ref9` instead of untyped `ref()`. | Replace with `refN` *(fix all in file)* |
| `prefer_typed_sequence` | `recommended` | Use `seq2`..`seq9` instead of `[...].toSequenceParser()` or `p1 & p2 & ...` chains. | Replace with `seqN(...)` (and upgrade `.map()` to `.mapN()`) *(fix all in file)* |
| `avoid_single_char_string` | `recommended` | Use `char()` instead of single-character `string()`. | Replace with `char(...)` *(fix all in file)* |
| `prefer_typed_map` | `recommended` | Use `.map2()`..`.map9()` instead of `.map()` on positional record parsers. | Replace with `.mapN(...)` *(fix all in file)* |
| `prefer_to_choice_parser` | `recommended` | Use `[...].toChoiceParser()` instead of chained `\|` operators. | Replace with `[...].toChoiceParser()` *(fix all in file)* |
| `avoid_dynamic_parser_type` | `recommended` | Avoid raw `Parser` / `Parser<dynamic>` parser return types. | — |
| `unnecessary_flatten` | `recommended` | Remove redundant `.flatten()` on a `String`-producing parser. | Remove `.flatten()` *(fix all in file)* |
| `nested_choice` | `recommended` | Flatten nested `ChoiceParser` with compatible `failureJoiner`. | Flatten nested choice *(fix all in file)* |
| `unmerged_character_choice` | `recommended` | Merge adjacent `char()` alternatives into `anyOf()`/`pattern()`. | Merge into `anyOf(...)` / `pattern(...)` *(fix all in file)* |
| `merge_string_sequence` | `recommended` | Collapse flattened string/char sequence into `string()`. | Collapse into `string(...)` *(fix all in file)* |
| `unused_result` | `recommended` | Inner `map`/`pick`/`token` result discarded by outer parser. | — |
| `redundant_skip_or_trim` | `recommended` | No-op `.skip()` or duplicate nested `.trim()`. | Remove redundant `.skip()` / `.trim()` *(fix all in file)* |
| `duplicate_parser` | — | Structurally identical non-trivial parser built multiple times *(expensive)*. | — |
| `overlapping_choice` | — | Inline sequence choice branches sharing a leading prefix *(expensive)*. | — |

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
