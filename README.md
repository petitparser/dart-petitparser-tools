# PetitParserTools

Clean-slate Dart tooling suite for [PetitParser](https://pub.dev/packages/petitparser) built directly on standard Dart source code (`GrammarDefinition`, mixins, `ExpressionBuilder`, and plain `Parser` expressions) with no separate `.peg` DSL.

See [DESIGN.md](DESIGN.md) for the full technical architecture and roadmap.

## Workspace Packages

| Package | Description |
| :--- | :--- |
| [`packages/petitparser_static_analysis`](packages/petitparser_static_analysis/README.md) | Shared pure-Dart static analysis, visualization, discovery, sample generation & Static Mode Playground core (`PetitParserTypeChecker`, `ConstantEval`, `PatternValidator`, `OpaqueParser`, `ParserOriginMap`, `SymbolicParserEvaluator`, `GraphCorrectnessLinter`, `DuplicateParserBucketIndex`, `UnitGraphCache`, lazy `RuleAnalysis`, `OptimizerDiff`, `RailroadSvgRenderer`, `DependencyGraphModel` + `FastLayeredLayout`, `StaticPlaygroundRunner`, `SampleGenerator`, `UnitTestEmitter`, `ParserDiscovery`). Zero `analysis_server_plugin` or IDE dependencies. |
| [`packages/petitparser_analyzer_plugin`](packages/petitparser_analyzer_plugin/README.md) | First-party Dart `analysis_server_plugin` delivering Tier 1 AST + Tier 2 symbolic-graph warnings (with clickable `contextMessages`), opt-in performance/graph lints, quick fixes ("Fix" & "Fix all in file"), and combinator/production assists across IDEs, CI (`dart analyze`), and `dart mcp-server`. |
| [`packages/petitparser_ide_server`](packages/petitparser_ide_server/README.md) | Companion IDE JSON-RPC & MCP stdio server (`bin/petitparser_ide_server.dart` + `bin/petitparser_mcp_server.dart`) with narrowly scoped `AnalysisContextCollection`, async cross-library mixin resolution, `OverlayResourceProvider` live edits, cancelable worker `Isolate` (Static Playground, Optimizer Diff, min-depth DP Sample Generation), warm resident Live Dart runner (`.dart_tool/petitparser_ide/`, static `ClassElement` eligibility checks, `Analyzer(liveParser)` reflection, opt-in `--allow-live-dart`), chronological time-travel debugger step streams (`debugSteps` / `debugSpans`, configurable `maxDebugSteps`), ephemeral Level 2 native Dart debug harness generation (`petitparser/prepareDebugHarness` / `cleanupDebugHarness` writing auto-pruned `.dart_tool/petitparser_ide/debug_<hash>.dart` scripts), unit-test emission, automatic idle shutdown, and program-wide parser discovery. |
| [`packages/petitparser_tools`](packages/petitparser_tools/README.md) | Zero-analyzer-dependency CLI (`init`, `doctor`, `remove`) for comment-preserving `analysis_options.yaml` setup, Pub Workspace root discovery, and shadowing nested options detection. |
| [`vscode`](vscode/README.md) | Aligned VS Code extension (`esbuild`-bundled TypeScript) delivering one-click comment-preserving `analysis_options.yaml` onboarding, CodeLens (with incoming/outgoing references and `Debug in Dart`), Productions/Parsers & Rule Inspector TreeViews, Grammar Visualizer Webview, Dual-Mode Playground & Two-Level Parser Debugger Webview (safe Static Mode + Workspace-Trust/opt-in Live Dart Mode, Level 1 time-travel step scrubber with Progress SVG/Trace sync, synchronized input/heatmap/call-stack view, rule breakpoints, farthest-failure/worst-cliff jumps, live `.dart` editor highlight decorations, configurable `petitparser.playground.maxDebugSteps`, and Level 2 one-click `Debug in Dart` via `vscode.debug.startDebugging`), cached Dart SDK snapshots, and MCP server registration. |

## Testing & Trying It Locally

```bash
# 1. Resolve workspace dependencies
dart pub get

# 2. Analyze all Dart packages
dart analyze

# 3. Run all Dart test suites (static core, analyzer plugin, IDE/MCP server & debugger, CLI)
dart test packages/petitparser_static_analysis packages/petitparser_analyzer_plugin packages/petitparser_ide_server packages/petitparser_tools

# 4. Typecheck, bundle, and test the VS Code extension (includes live .dill snapshot RPC/MCP integration tests)
cd vscode && npm install && npm run typecheck && npm run build && npm test
```

### Interactive Smoke Testing

- **VS Code Extension Development Host:** Open the `vscode/` folder (or workspace root) in VS Code, run `npm run build` inside `vscode/`, and launch an Extension Development Host (`code --extensionDevelopmentPath=vscode <path-to-dart-petitparser-repo>` or press `F5` with a `extensionHost` launch config). Open any `.dart` file importing `package:petitparser/petitparser.dart` to test CodeLens, the **PetitParser** Activity Bar views, Grammar Visualizer, Dual-Mode Playground, Level 1 Time-Travel Debugger, and Level 2 **Debug in Dart**.
- **Analyzer Plugin in a Dart/Flutter Project:** Add a local `path:` entry under top-level `plugins:` in a project's root `analysis_options.yaml` pointing to `packages/petitparser_analyzer_plugin`, then run `dart analyze` or restart the Dart Analysis Server in VS Code (`Dart: Restart Analysis Server`).
- **Onboarding CLI:** Run `dart run packages/petitparser_tools/bin/petitparser_tools.dart doctor` or `init --dry-run` inside any Dart project.
