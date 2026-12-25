# Changelog

## 0.2.0 (Unpublished)

- Require `petitparser` `^7.4.0` and adopt its built-in linter, analyzer equality, and labeled-resolution APIs.
- Add `prefer_typed_map` lint, quick fix, and assist, expand sequence/choice quick fixes, and sort diagnostics consistently.
- Remove the `missing_end_on_start` lint rule and refine the recommended lint preset.
- Improve static evaluation accuracy (super calls, generic settables, tear-offs, and list sequences) and tighten the public API surface.

## 0.1.0

- Initial release of the unified `petitparser_tools` package combining:
  - First-party Dart `analysis_server_plugin` (`lib/main.dart`) with 16 default-on grammar warnings, 15 opt-in performance and style lints, 18 quick fixes, and 24 refactoring assists.
  - Pure-Dart static analysis core: resolved AST type checking, direct-to-`Parser` symbolic evaluator (supporting `GrammarDefinition`, cross-library mixins, `ExpressionBuilder`, implicit variable/function/class parsers, and `ref`/`ref0`..`ref9`), intention-revealing `OpaqueParser` soundness diagnostics, `ParserOriginMap`, bucketed `O(N)` duplicate detection, `RuleAnalysis`, Railroad SVG, Dependency Graph layouts, Static Mode Run, and parser discovery.
  - Grammar import and code generation pipeline for ANTLR4 (`.g4`), RFC 5234 / RFC 7405 ABNF (`.abnf`), Yacc/Bison (`.y`/`.yacc`), and Tree-sitter (`grammar.js`/`grammar.json`), including left-recursion elimination and Dart 3 `GrammarDefinition` export.
  - Companion IDE JSON-RPC and MCP stdio servers (`petitparser_ide_server` and `petitparser_mcp_server`) with cross-library mixin resolution, cancelable worker `Isolate`, opt-in warm Live runner (with `dart:mirrors` Dart object field inspection in the Result tree), and Level 1 & Level 2 parser debugger support.
  - Lifecycle and import CLI (`petitparser_tools init`, `configure`, `doctor`, `upgrade`, `remove`, `import`) with comment-preserving `analysis_options.yaml` patching and Pub Workspace support.
