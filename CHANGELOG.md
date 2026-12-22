# Changelog

## 0.1.0

- Initial release of the unified `petitparser_tools` package combining:
  - First-party Dart `analysis_server_plugin` (`lib/main.dart`) with 16 default-on grammar warnings, 15 opt-in performance and idiomatic lints, 18 quick fixes, and 24 refactoring assists.
  - Pure-Dart static analysis core: resolved AST type checking, direct-to-`Parser` symbolic evaluator, `OpaqueParser` soundness, `ParserOriginMap`, bucketed `O(N)` duplicate detection, `RuleAnalysis`, Railroad SVG, Dependency Graph layouts, Static Mode Play, min-depth DP sample generator, and parser discovery.
  - Companion IDE JSON-RPC and MCP stdio servers (`petitparser_ide_server` and `petitparser_mcp_server`) with cross-library mixin resolution, cancelable worker `Isolate`, opt-in warm Live Dart runner, and Level 1 & Level 2 parser debugger support.
  - Onboarding and lifecycle CLI (`petitparser_tools init`, `configure`, `doctor`, `upgrade`, `remove`) with comment-preserving `analysis_options.yaml` patching and Pub Workspace support.
