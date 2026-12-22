# PetitParser Tools for VS Code

Visual and interactive workbench for Dart [PetitParser](https://pub.dev/packages/petitparser) grammars operating directly on standard `.dart` source files (`GrammarDefinition` classes, cross-library mixins, `ExpressionBuilder` blocks, implicit multi-production variable/function parsers, standalone declarations, and inline parsers) — with no custom `.peg` DSL.

## Capabilities

- **One-Click Analyzer Plugin Onboarding (`analysis_options.yaml`):**
  - Detects PetitParser projects (single packages, Flutter apps, Pub Workspaces with `resolution: workspace`, and independent multi-package repos) and offers a Workspace-Trust-gated, non-nagging prompt to enable `petitparser_analyzer_plugin`.
  - Performs comment- and formatting-preserving YAML patching directly in TypeScript (no IDE server startup required), checks for shadowing nested `analysis_options.yaml` files, optionally updates `.vscode/extensions.json`, and restarts the Dart Analysis Server automatically.
  - Commands:
    - `PetitParser: Enable in Project`
    - `PetitParser: Enable in Project (With Team VS Code Recommendation)`
    - `PetitParser: Configure Analyzer Lints`
    - `PetitParser: Remove from Project`
- **Inline CodeLens:**
  - Consistent quick actions (`Railroad`, `Dependencies`, `Play`, `Inspect`, `Sample`, `Debug`), incoming & outgoing reference counts (`N in · M out`, `macro (N) · M in`), and compact status badges (`nullable ε`, `cyclic`, `left-recursive`, `N warnings`) above grammar classes, mixins, productions, macros, and standalone parsers.
- **Two Native Sidebar TreeViews + Problems Panel Integration:**
  - **Parsers & Productions:** Lists grammars, mixins, implicit multi-production parsers (such as `uri.dart` with `uri`, `_scheme`, `_authority`, `_path`, `_query`, `_fragment`), parameterized macros, standalone/inline parsers, and workspace scan results (`PetitParser: Scan Workspace for Parsers`). Recommendations are published directly to VS Code's standard **Problems** panel (deduplicated against `petitparser_analyzer_plugin` diagnostics).
  - **Production Inspector (Cursor-Synced):** Automatically updates as the cursor moves across Dart productions to display **Calling productions**, **Called productions**, **First consumers** (`>|`), **Following consumers** (`|>`), and **Properties** (production name, nullability, reachability, recursion/cycles, and `OpaqueParser` fidelity) with one-click navigation.
- **Separate Railroad & Dependencies Webviews (`ViewColumn.Beside`):**
  - Both panels default to **100% zoom** (with cursor-anchored pan/zoom and click-to-reset 100%) and **follow editor/sidebar selection automatically** across files, grammars, and productions, with a **Pin** toggle in the toolbar to lock onto the current target.
  - **Railroad:** Minimal toolbar with **All productions**, **Pin**, and **Export SVG**, plus bidirectional click-to-jump to Dart source spans.
  - **Dependencies:** Minimal toolbar with **Layout** (`Layered`, `Stress`, `Tree`, `Radial`), **Focus** (`All productions`, `±1 hop`, `±2 hops`), **Pin**, and **Exports** (`Export SVG`, `Export DOT`, `Export Mermaid`), with Tarjan SCC cycle highlighting and click-to-jump navigation.
- **Dual-Mode Play Webview (`ViewColumn.Beside`):**
  - **Static Mode (Default):** Safe zero-arbitrary-code-execution mode powered by `petitparser_ide_server`'s cancelable worker `Isolate`, with explicit transparency banners for `OpaqueParser` / skipped runtime actions (`.where`, `.map`, `.callCC`, `.optionalWith`).
  - **Opt-In Live Dart Mode:** Strictly gated behind **both** VS Code Workspace Trust and explicit opt-in (`petitparser.play.allowLiveDart` or per-session consent). Runs static `ClassElement` eligibility checks upfront (surfacing actionable notices and a one-click **Configure Factory...** QuickPick backed by `petitparser.liveDart.factories` for non-zero-arg, abstract, or generic classes, and clean fallback for Flutter/private targets), executes real `.map`/`.where`/custom `Parser` code inside a warm resident runner under `.dart_tool/petitparser_ide/`, displays structured Dart AST trees + captured `print()` output + live `Analyzer(liveParser)` reflection, and shows an explicit **Save & Refresh** reminder when Dart buffers are dirty.
  - **Generate Sample:** Min-depth DP synthesis directly over the evaluated `Parser` graph, populating a selectable batch of verified samples in one click.
  - Six lazy-rendered diagnostic tabs: **Result**, **Trace**, **Diagnose**, **Profile**, **Backtrack & Heatmap**, and **Progress Chart**.
- **Two-Level Parser Debugger:**
  - **Level 1 — Grammar-Level Time-Travel Debugger (Static Mode & Live Dart Mode):** Step forward/backward (`Alt+Left` / `Alt+Right`), drag the scrubber slider, click any Trace tree row, or click/drag directly across the Progress SVG chart to scrub parser activations. Simultaneously synchronizes the input cursor + matched/failed range + backtrack heatmap overlay, active production call stack, value/failure preview, and persistent live `.dart` editor highlight decorations via `ParserOriginMap`. Includes production breakpoints (`Break on production` + `Prev BP` / `Next BP`), **Farthest Failure** jump, **Worst Cliff** jump, and a configurable event cap (`petitparser.play.maxDebugSteps`, default `20000`).
  - **Level 2 — Native Dart Breakpoint Debugging (`Debug in Dart`):** One-click **Debug in Dart** in the Play toolbar, CodeLens, context menus, or Command Palette (`PetitParser: Debug in Dart`). Reuses `LiveDartEligibilityChecker`, Workspace Trust + opt-in gating, and `petitparser.liveDart.factories` to generate an auto-pruned `.dart_tool/petitparser_ide/debug_<hash>.dart` harness pre-loaded with the current target, production, factory, and sample input, and launches `vscode.debug.startDebugging` with a `dart` launch configuration for native `Dart-Code` breakpoints inside `.map()`, `.where()`, and `parseOn()`.
- **MCP Server Registration (`McpServerDefinitionProvider`):**
  - Registers `petitparser_mcp_server` lazily with VS Code MCP hosts (enabled by default via `petitparser.mcp.enabled` in strictly read-only Static Mode), exposing `petitparser_discover_parsers`, `petitparser_inspect_grammar`, `petitparser_rule_sets`, `petitparser_dependency_graph`, `petitparser_run_sample`, and `petitparser_generate_samples`.
  - Optionally passes `--allow-live-dart` only when **both** Workspace Trust and the restricted setting `petitparser.mcp.allowLiveDart` are enabled.

## Settings

| Setting | Default | Description |
| :--- | :---: | :--- |
| `petitparser.codeLens.enabled` | `true` | Enable inline CodeLens actions and badges on PetitParser Dart declarations. |
| `petitparser.onboarding.promptToEnableAnalyzerPlugin` | `true` | Prompt once per trusted workspace when `petitparser_analyzer_plugin` is not yet configured. |
| `petitparser.onboarding.pluginVersion` | `^0.1.0` | Default version constraint written to `analysis_options.yaml`. |
| `petitparser.play.allowLiveDart` | `false` | *(Restricted — requires Workspace Trust)* Allow opt-in Live Dart Mode execution in Play and `Debug in Dart`. |
| `petitparser.play.maxDebugSteps` | `20000` | Maximum chronological time-travel debugger step events retained per Play run (`0` disables recording; max `200000`). |
| `petitparser.liveDart.factories` | `{}` | *(Restricted — requires Workspace Trust)* Map from target key (`package:pkg/file.dart#MyGrammar`, `lib/file.dart#MyGrammar`, or `MyGrammar`) to a Dart factory expression for Live Dart Mode. |
| `petitparser.mcp.enabled` | `true` | Register `petitparser_mcp_server` lazily with VS Code MCP hosts. |
| `petitparser.mcp.allowLiveDart` | `false` | *(Restricted — requires Workspace Trust)* Pass `--allow-live-dart` to `petitparser_mcp_server` so AI agents can request `mode: "live"` in `petitparser_run_sample`. |
| `petitparser.server.idleTimeoutSeconds` | `600` | Idle shutdown timeout for `petitparser_ide_server` (seconds; `0` disables). |
| `petitparser.server.useCachedSnapshot` | `true` | Compile and cache Dart kernel snapshots (`.dill`) in `globalStorageUri` keyed by extension and SDK version. |
| `petitparser.server.dartExecutable` | `""` | Optional override path to the Dart SDK executable. |
| `petitparser.server.packagePath` | `""` | Optional override path to a local `packages/petitparser_ide_server` checkout. |

## Development

```bash
cd vscode
npm install
npm run build
npm run typecheck
npm test
```
