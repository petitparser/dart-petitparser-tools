# PetitParser Tools for VS Code

Visual and interactive workbench for Dart [PetitParser](https://pub.dev/packages/petitparser) grammars operating directly on standard `.dart` source files (`GrammarDefinition` classes, cross-library mixins, `ExpressionBuilder` blocks, implicit multi-parser variable/function grammars, and standalone/inline parsers) — with no custom `.peg` DSL.

## Requirements

- **VS Code 1.102 or newer**
- **[Dart-Code](https://marketplace.visualstudio.com/items?itemName=Dart-Code.dart-code)** extension (`Dart-Code.dart-code`)
- **Dart SDK 3.14 or newer** (auto-detected via Dart-Code, `dart.sdkPath`, `dart.flutterSdkPath`, `PATH`, or `petitparser.server.dartExecutable`)

## Capabilities

- **One-Click Analyzer Plugin Onboarding (`analysis_options.yaml`):**
  - Detects PetitParser projects (single packages, Flutter apps, Pub Workspaces with `resolution: workspace`, and independent multi-package repos) and offers a Workspace-Trust-gated, non-nagging prompt to enable `petitparser_tools`.
  - Performs comment- and formatting-preserving YAML patching directly in TypeScript (no IDE server startup required), checks for shadowing nested `analysis_options.yaml` files, optionally updates `.vscode/extensions.json`, and restarts the Dart Analysis Server automatically.
  - Commands:
    - `PetitParser: Enable in Project`
    - `PetitParser: Enable in Project (With Team VS Code Recommendation)`
    - `PetitParser: Configure Analyzer Lints`
    - `PetitParser: Remove from Project`
- **Inline CodeLens:**
  - Consistent quick actions (`Run`, `Inspect`, `Railroad`, `Dependencies`), `parametrized parser (N)` labels, and compact status badges (`ε`, `↻`, `N warnings`) above grammars and parsers.
- **Two Native Sidebar TreeViews:**
  - **Parsers:** Lists workspace Dart files containing PetitParser grammars and parser declarations lazily (`Files → Grammar definitions → Parsers / Parametrized parsers`, plus top-level parser declarations directly under each file), auto-expanding the active editor's file.
  - **Parser Inspector (Cursor-Synced, Pinnable):** Automatically updates as the cursor moves across Dart parsers to display top-level properties (**Name**, **Type**, **Nullable**, **Recursion**, **Reachable**, **Fidelity**), followed by four collapsed-by-default groups (**First consumers**, **Following consumers**, **Incoming references**, and **Outgoing references**) with one-click navigation and a **Pin** toggle.
- **Separate Railroad & Dependencies Webviews (`ViewColumn.Beside`):**
  - Both panels default to **100% zoom** (with cursor-anchored pan/zoom and click-to-reset 100%) and **follow editor/sidebar selection automatically** across files, grammars, and parsers, with a **Pin** toggle in the toolbar to lock onto the current target.
  - **Railroad:** Always renders the full grammar/file diagram with a minimal toolbar (**Pin** and **Export SVG**), plus bidirectional click-to-jump to Dart source spans.
  - **Dependencies:** Minimal toolbar with **Layout** (`Layered`, `Stress`, `Tree`, `Radial`), **Focus** (`All parsers`, `±1 hop`, `±2 hops`), **Pin**, and **Exports** (`Export SVG`, `Export DOT`, `Export Mermaid`), with Tarjan SCC cycle highlighting and click-to-jump navigation.
- **Dual-Mode Run Webview (`ViewColumn.Beside`):**
  - **Static mode (default):** Safe zero-arbitrary-code-execution mode powered by `petitparser_ide_server`'s cancelable worker `Isolate`, with `OpaqueParser` and skipped runtime action notes surfaced in the **Static** button tooltip.
  - **Opt-in Live mode:** Strictly gated behind **both** VS Code Workspace Trust and explicit opt-in (`petitparser.run.allowLive` or per-session consent). Runs static `ClassElement` eligibility checks upfront (surfacing actionable notices and a one-click **Configure Factory...** QuickPick backed by `petitparser.live.factories` for non-zero-arg, abstract, or generic classes, and clean fallback for Flutter/private targets), executes real `.map`/`.where`/custom `Parser` code inside a warm resident runner under `.dart_tool/petitparser_ide/`, displays structured Dart AST trees + captured `print()` output + live `Analyzer(liveParser)` reflection, and shows an explicit **Save & Refresh** reminder when Dart buffers are dirty.
  - Synchronized highlighting directly inside the input box across **Result** (matched / trailing / failure position), **Debug** (active step range & cursor caret), and **Backtrack** (visit heatmap).
  - Six lazy-rendered diagnostic tabs: **Result** (full-height **Tree** (default) and **Text** views), **Debug** (time-travel step controls, `200px` scrubbable Progress timeline with stepped stack-depth area background, status summary, and call stack), **Trace** (compact status icons and single-line ellipsized locations), **Diagnose** (middle-ellipsized parser stack with full tooltip), **Profile** (sortable metrics with responsive stacked bar chart), and **Backtrack** (hotspots + input heatmap).
- **Two-Level Parser Debugger:**
  - **Level 1 — Grammar-Level Time-Travel Debugger (Static & Live mode):** Step forward/backward (`Alt+Left` / `Alt+Right`), drag the Debug scrubber slider, click a Trace row's Debug icon, or click/drag directly across the **Debug** tab's Progress SVG chart to scrub parser activations. Simultaneously synchronizes the input cursor + matched/failed range directly in the shared input box, active parser call stack, value/failure preview, and persistent live `.dart` editor highlight decorations via `ParserOriginMap`, with **Farthest Failure** jump, **Worst Cliff** jump, and a configurable event cap (`petitparser.run.maxDebugSteps`, default `100000`).
  - **Level 2 — Native Dart Breakpoint Debugging (`Debug in Dart`):** One-click **Debug in Dart** in the Run toolbar, context menus, or Command Palette (`PetitParser: Debug in Dart`). Reuses `LiveEligibilityChecker`, Workspace Trust + opt-in gating, and `petitparser.live.factories` to generate an auto-pruned `.dart_tool/petitparser_ide/debug_<hash>.dart` harness pre-loaded with the current target, parser, factory, and input, and launches `vscode.debug.startDebugging` with a `dart` launch configuration for native `Dart-Code` breakpoints inside `.map()`, `.where()`, and `parseOn()`.
- **Grammar Import (`PetitParser: Import Grammar...`):**
  - Imports ANTLR4 (`.g4`, single or split lexer/parser via Explorer multi-select), RFC 5234 / RFC 7405 ABNF (`.abnf`), Yacc / Bison (`.y`, `.yacc`), and Tree-sitter (`grammar.js`, `src/grammar.json`) directly into a Dart 3 `GrammarDefinition` saved inside your workspace (or previewed if no workspace is open).
  - Available from the Command Palette, the **Parsers** welcome view, the Explorer and Editor context menus, and the editor title bar on supported grammar files.
- **MCP Server Registration (`McpServerDefinitionProvider`):**
  - Registers `petitparser_mcp_server` lazily with VS Code MCP hosts (enabled by default via `petitparser.mcp.enabled` in strictly read-only Static Mode), exposing `petitparser_discover_parsers`, `petitparser_inspect_grammar`, `petitparser_rule_sets`, `petitparser_dependency_graph`, `petitparser_run`, and `petitparser_import_grammar`.
  - Optionally passes `--allow-live` only when **both** Workspace Trust and the restricted setting `petitparser.mcp.allowLive` are enabled.

## Screenshots

### Railroad Diagram (`JsonDefinition`)

![Railroad diagram of JsonDefinition with value highlighted](https://raw.githubusercontent.com/petitparser/dart-petitparser-tools/main/docs/images/railroad.png)

### Dependency Graph (`JsonDefinition`)

![Layered dependency graph of JsonDefinition highlighting recursive cycles](https://raw.githubusercontent.com/petitparser/dart-petitparser-tools/main/docs/images/dependencies.png)

### Run — Live Mode & Object Tree (`XmlEventParser`)

![Run panel in Live mode showing XmlStartElementEvent object fields in the Result tree](https://raw.githubusercontent.com/petitparser/dart-petitparser-tools/main/docs/images/run-live-tree.png)

### Run — Time-Travel Debugger (`JsonDefinition`)

![Run panel Debug tab showing step controls, progress chart, failure highlight, and call stack](https://raw.githubusercontent.com/petitparser/dart-petitparser-tools/main/docs/images/run-debug.png)

## Settings

| Setting | Default | Description |
| :--- | :---: | :--- |
| `petitparser.codeLens.enabled` | `true` | Enable inline CodeLens actions and badges on PetitParser Dart declarations. |
| `petitparser.onboarding.promptToEnableAnalyzerPlugin` | `true` | Prompt once per trusted workspace when `petitparser_tools` is not yet configured. |
| `petitparser.onboarding.pluginVersion` | `^0.2.0` | Default version constraint written to `analysis_options.yaml`. |
| `petitparser.run.allowLive` | `false` | *(Restricted — requires Workspace Trust)* Allow opt-in Live Mode execution in Run and `Debug in Dart`. |
| `petitparser.run.maxDebugSteps` | `100000` | Maximum chronological time-travel debugger step events retained per Run (`0` disables recording; max `500000`). |
| `petitparser.run.examples` | `{}` | Saved labelled example inputs per parser target (e.g. `"lib/file.dart#MyGrammar": { "Simple": "1 + 2" }`). The first example loads automatically when opened in the Run panel. |
| `petitparser.live.factories` | `{}` | *(Restricted — requires Workspace Trust)* Map from target key (`package:pkg/file.dart#MyGrammar`, `lib/file.dart#MyGrammar`, or `MyGrammar`) to a Dart factory expression for Live Mode. |
| `petitparser.mcp.enabled` | `true` | Register `petitparser_mcp_server` lazily with VS Code MCP hosts. |
| `petitparser.mcp.allowLive` | `false` | *(Restricted — requires Workspace Trust)* Pass `--allow-live` to `petitparser_mcp_server` so AI agents can request `mode: "live"` in `petitparser_run`. |
| `petitparser.server.idleTimeoutSeconds` | `600` | Idle shutdown timeout for `petitparser_ide_server` (seconds; `0` disables). |
| `petitparser.server.useCachedSnapshot` | `true` | Compile and cache Dart kernel snapshots (`.dill`) in `globalStorageUri` keyed by extension and SDK version. |
| `petitparser.server.dartExecutable` | `""` | Optional override path to the Dart SDK executable. |
| `petitparser.server.packagePath` | `""` | Optional override path to a local `petitparser_tools` checkout. |

## Development

```bash
cd vscode
npm install
npm run build
npm run typecheck
npm test
```
