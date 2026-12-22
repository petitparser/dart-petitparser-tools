# PetitParserTools

Clean-slate Dart tooling suite for [PetitParser](https://pub.dev/packages/petitparser) built directly on standard Dart source code (`GrammarDefinition`, mixins, `ExpressionBuilder`, and plain `Parser` expressions) with no separate `.peg` DSL.

See [DESIGN.md](DESIGN.md) for the full technical architecture and roadmap.

## Workspace Packages

| Package | Description |
| :--- | :--- |
| [`packages/petitparser_static_analysis`](packages/petitparser_static_analysis/README.md) | Shared pure-Dart static analysis, visualization, discovery, sample generation & Static Mode Playground core (`PetitParserTypeChecker`, `ConstantEval`, `PatternValidator`, `OpaqueParser`, `ParserOriginMap`, `SymbolicParserEvaluator`, `GraphCorrectnessLinter`, `DuplicateParserBucketIndex`, `UnitGraphCache`, lazy `RuleAnalysis`, `OptimizerDiff`, `RailroadSvgRenderer`, `DependencyGraphModel` + `FastLayeredLayout`, `StaticPlaygroundRunner`, `SampleGenerator`, `UnitTestEmitter`, `ParserDiscovery`). Zero `analysis_server_plugin` or IDE dependencies. |
| [`packages/petitparser_analyzer_plugin`](packages/petitparser_analyzer_plugin/README.md) | First-party Dart `analysis_server_plugin` delivering Tier 1 AST + Tier 2 symbolic-graph warnings (with clickable `contextMessages`), opt-in performance/graph lints, quick fixes ("Fix" & "Fix all in file"), and combinator/production assists across IDEs, CI (`dart analyze`), and `dart mcp-server`. |
| [`packages/petitparser_ide_server`](packages/petitparser_ide_server/README.md) | Companion IDE JSON-RPC & MCP stdio server (`bin/petitparser_ide_server.dart` + `bin/petitparser_mcp_server.dart`) with narrowly scoped `AnalysisContextCollection`, async cross-library mixin resolution, `OverlayResourceProvider` live edits, cancelable worker `Isolate` (Static Playground, Optimizer Diff, min-depth DP Sample Generation), warm resident Live Dart runner (`.dart_tool/petitparser_ide/`, static `ClassElement` eligibility checks, `Analyzer(liveParser)` reflection, opt-in `--allow-live-dart`), unit-test emission, automatic idle shutdown, and program-wide parser discovery. |
| [`packages/petitparser_tools`](packages/petitparser_tools/README.md) | Zero-analyzer-dependency CLI (`init`, `doctor`, `remove`) for comment-preserving `analysis_options.yaml` setup, Pub Workspace root discovery, and shadowing nested options detection. |
| [`vscode`](vscode/README.md) | Aligned VS Code extension (`esbuild`-bundled TypeScript) delivering one-click comment-preserving `analysis_options.yaml` onboarding, CodeLens (with incoming/outgoing references), Productions/Parsers & Rule Inspector TreeViews, Grammar Visualizer Webview, Dual-Mode Playground Webview (safe Static Mode + Workspace-Trust/opt-in Live Dart Mode with `petitparser.liveDart.factories`, live `Analyzer(liveParser)` reflection, structured AST previews, Generate Sample, and Save Sample as Unit Test), cached Dart SDK snapshots, and MCP server registration. |

## Development

```bash
# Resolve workspace dependencies
dart pub get

# Analyze all packages
dart analyze

# Run all Dart test suites
dart test packages/petitparser_static_analysis packages/petitparser_analyzer_plugin packages/petitparser_ide_server packages/petitparser_tools

# Typecheck, bundle, and test the VS Code extension
cd vscode && npm install && npm run typecheck && npm run build && npm test
```
