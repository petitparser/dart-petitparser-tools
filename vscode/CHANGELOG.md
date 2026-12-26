## 0.2.0

* Bundle `petitparser_tools` `0.2.0` (requiring `petitparser` `^7.4.0` and Dart `3.14+`, protocol v6 with compact `parentIndex`/`debugLabels` debugger history, `prefer_typed_map` lint/fix/assist, expanded sequence/choice quick fixes, and static `GrammarDefinition.build()` / `buildFrom(...)` evaluation).
* Polish Run panel workbench: labelled saved examples (`petitparser.run.examples`), full-width scrubbable Debug progress timeline with chronological enter/exit events, clearer dynamic/custom parser Static-mode notices with source links, `ExpressionBuilder` parse trees, fixed Live runner shadowing and implicit-class rule dispatch, and raised default `maxDebugSteps` (`100000`, max `500000`).
* Remove duplicate Problems-panel diagnostics (relying solely on the Dart analyzer plugin), remove the redundant `Debug` CodeLens action, and clean up unused helpers and legacy migrations.

## 0.1.0

* Initial release bundling `petitparser_tools` as a universal VSIX with workspace Dart SDK execution (Dart 3.14+), upfront SDK version checking, first-run progress feedback, and cached `.dill` kernel snapshots in `globalStorageUri`.
* Separate **Railroad** (full grammar/file diagram) and **Dependencies** Webview panels (100% default zoom, follow-selection with Pin toggle, SVG/DOT/Mermaid export).
* Dual-mode **Run** Webview (safe Static mode and opt-in Live mode with `dart:mirrors` object field inspection in the Result tree), Level 1 time-travel **Debug** controls (first/previous/next/last step, success, and failure, plus farthest failure and worst backtrack cliff), horizontally scrollable **Trace**, sortable **Diagnose**, **Profile**, and **Backtrack** tables, and Level 2 one-click **Debug in Dart**.
* **Parsers** and **Parser Inspector** sidebar TreeViews (persistent expansion state, Pin/Unpin), Problems-panel recommendation diagnostics, and inline CodeLens actions (`Run`, `Debug`, `Inspect`, `Railroad`, `Dependencies`).
* Grammar import (`PetitParser: Import Grammar...`) for ANTLR4, ABNF, Yacc/Bison, and Tree-sitter directly into Dart 3 `GrammarDefinition` files.
* Workspace-Trust-gated one-click `analysis_options.yaml` onboarding (`Enable in Project`, `Configure Analyzer Lints`, `Remove from Project`) and automatic read-only `petitparser_mcp_server` registration.
