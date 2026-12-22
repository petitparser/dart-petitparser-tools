# PetitParserTools

Clean-slate Dart tooling suite for [PetitParser](https://pub.dev/packages/petitparser) built directly on standard Dart source code (`GrammarDefinition`, mixins, `ExpressionBuilder`, and plain `Parser` expressions) with no separate `.peg` DSL.

See [DESIGN.md](DESIGN.md) for the full technical architecture and roadmap.

## Workspace Packages

| Package | Description |
| :--- | :--- |
| [`packages/petitparser_static_analysis`](packages/petitparser_static_analysis/README.md) | Shared pure-Dart static analysis, visualization, discovery, sample generation & Static Mode Play core (`PetitParserTypeChecker`, `ConstantEval`, `PatternValidator`, `OpaqueParser`, `ParserOriginMap`, `SymbolicParserEvaluator` with direct variable/function production promotion and static parameterized helper + `switch`-expression resolution, `GraphCorrectnessLinter`, `DuplicateParserBucketIndex`, `UnitGraphCache`, lazy `RuleAnalysis`, `RailroadSvgRenderer`, `DependencyGraphModel` + `FastLayeredLayout`, `StaticPlayRunner`, `SampleGenerator`, `ParserDiscovery`). Zero `analysis_server_plugin` or IDE dependencies. |
| [`packages/petitparser_analyzer_plugin`](packages/petitparser_analyzer_plugin/README.md) | First-party Dart `analysis_server_plugin` delivering Tier 1 AST + Tier 2 symbolic-graph warnings (with clickable `contextMessages`), opt-in performance/graph lints, quick fixes ("Fix" & "Fix all in file"), and combinator/production assists across IDEs, CI (`dart analyze`), and `dart mcp-server`. |
| [`packages/petitparser_ide_server`](packages/petitparser_ide_server/README.md) | Companion IDE JSON-RPC & MCP stdio server (`bin/petitparser_ide_server.dart` + `bin/petitparser_mcp_server.dart`) with narrowly scoped `AnalysisContextCollection`, async cross-library mixin resolution, `OverlayResourceProvider` live edits, cancelable worker `Isolate` (Static Play & min-depth DP Sample Generation), warm resident Live Dart runner (`.dart_tool/petitparser_ide/`, static `ClassElement` eligibility checks, `Analyzer(liveParser)` reflection, opt-in `--allow-live-dart`), chronological time-travel debugger step streams (`debugSteps` / `debugSpans`, configurable `maxDebugSteps`), ephemeral Level 2 native Dart debug harness generation (`petitparser/prepareDebugHarness` / `cleanupDebugHarness`), automatic idle shutdown, and program-wide parser discovery. |
| [`packages/petitparser_tools`](packages/petitparser_tools/README.md) | Zero-analyzer-dependency CLI (`init`, `doctor`, `remove`) for comment-preserving `analysis_options.yaml` setup, Pub Workspace root discovery, and shadowing nested options detection. |
| [`vscode`](vscode/README.md) | Aligned VS Code extension (`esbuild`-bundled TypeScript) delivering one-click comment-preserving `analysis_options.yaml` onboarding, consistent CodeLens (`Railroad`, `Dependencies`, `Play`, `Inspect`, `Sample`, `Debug`), **Parsers & Productions** and **Production Inspector** sidebar TreeViews, Problems-panel recommendation diagnostics, separate **Railroad** and **Dependencies** Webviews (100% default zoom, follow-selection with Pin toggle), Dual-Mode **Play** & Two-Level Parser Debugger Webview (safe Static Mode + Workspace-Trust/opt-in Live Dart Mode, Level 1 time-travel step scrubber + Level 2 one-click `Debug in Dart`), cached Dart SDK snapshots, and MCP server registration. |

## Corpus Validation & Benchmarks (`../PetitParserExamples`)

Validated against all **24 configurations across all 17 grammar families** (`bibtex`, `json`, `lisp`, `math`, `pascal`, `prolog`, `regexp`, `smalltalk`, `tabular`, `uri`, `gedcom`, `workbench` PEG/ABNF/ANTLR, `markdown`, `dart`, `python`) in `packages/petitparser_static_analysis/test/corpus_validation_test.dart`:

- **0 crashes** across Tier 2 evaluation, `RuleAnalysis`, `RailroadSvgRenderer`, `DependencyGraphModel`, and `StaticPlayRunner`.
- **0 false-positive warnings** and **0 false-positive `PlayFatalError`s** across all 24 configurations.
- Direct top-level parser variables (`lib/src/uri/uri.dart`, `authority.dart`, `query.dart`) synthesize implicit multi-production grammars (`uri`, `_scheme`, `_authority`, `_path`, `_query`, `_fragment`).
- Full cross-library async evaluation resolves **0/245 opaque productions** on `DartGrammarDefinition` (`339 ms`), **12/200** on `PythonGrammarDefinition` (`297 ms`, only dynamic `Indent` parsers), and **2/85** on `MarkdownGrammarDefinition` (`145 ms`); single-library evaluation completes in `0–51 ms` cold (`0–2 µs` warm cache hit).
- **Cross-library mixins in `petitparser_analyzer_plugin`:** Benchmarked synchronous `session.getParsedUnit(path)` (`11–17 ms` on Dart/Python/Markdown), which returns unresolved ASTs (`declaredFragment == null`, resolving 0 additional productions without forfeiting type soundness), while full async `getResolvedLibrary` takes `339 ms` on `DartGrammarDefinition` (exceeding the `< 250 ms` analyzer-plugin budget and unavailable synchronously inside `AnalysisRule`). Accordingly, `petitparser_analyzer_plugin` retains its fast, sound conservative `OpaqueParser` default (`1–5 ms`), while `petitparser_ide_server` performs full async cross-library resolution for IDE views and MCP tools.

## Testing & Trying It Locally

```bash
# 1. Resolve workspace dependencies
dart pub get

# 2. Analyze all Dart packages
dart analyze

# 3. Run all Dart test suites (static core, analyzer plugin, IDE/MCP server & debugger, CLI)
dart test packages/petitparser_static_analysis/test packages/petitparser_analyzer_plugin/test packages/petitparser_ide_server/test packages/petitparser_tools/test

# 4. Typecheck, bundle, and test the VS Code extension (includes live .dill snapshot RPC/MCP integration + compiled Webview VM tests)
cd vscode && npm install && npm run build && npm run typecheck && npm test
```

### Interactive Smoke Testing

- **VS Code Extension Development Host:** Open the `vscode/` folder (or workspace root) in VS Code, run `npm run build` inside `vscode/`, and launch an Extension Development Host (`code --extensionDevelopmentPath=vscode <path-to-dart-petitparser-repo>` or press `F5` with an `extensionHost` launch config). Open any `.dart` file importing `package:petitparser/petitparser.dart` to test CodeLens, the **PetitParser** Activity Bar views (**Parsers & Productions** and **Production Inspector**), separate **Railroad** and **Dependencies** panels, Dual-Mode **Play**, Level 1 Time-Travel Debugger, and Level 2 **Debug in Dart**.
- **Analyzer Plugin in a Dart/Flutter Project:** Add a local `path:` entry under top-level `plugins:` in a project's root `analysis_options.yaml` pointing to `packages/petitparser_analyzer_plugin`, then run `dart analyze` or restart the Dart Analysis Server in VS Code (`Dart: Restart Analysis Server`).
- **Onboarding CLI:** Run `dart run packages/petitparser_tools/bin/petitparser_tools.dart doctor` or `init --dry-run` inside any Dart project.
