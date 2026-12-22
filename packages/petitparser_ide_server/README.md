# petitparser_ide_server

Companion IDE JSON-RPC and MCP server for PetitParser visualizers, async
cross-library mixin resolution, program-wide parser discovery, and safe Static
Mode Playground execution.

## Architecture

A single shared service layer (`PetitParserIdeService`) powers two thin stdio
executables:

- `bin/petitparser_ide_server.dart` — IDE JSON-RPC server (LSP `Content-Length`
  or `--framing=line`, configurable `--idle-timeout`, also supporting `--mcp`
  and opt-in `--allow-live-dart`).
- `bin/petitparser_mcp_server.dart` — Dedicated MCP stdio server for AI coding
  agents (strictly Static Mode by default; pass `--allow-live-dart` in a trusted
  workspace to permit `mode: "live"` on `petitparser_run_sample`).

## Core Capabilities

- **Narrowly scoped `AnalysisContextCollection`** keyed by package / Pub
  Workspace root.
- **Full async cross-library mixin resolution** via `getResolvedLibrary`.
- **In-memory `OverlayResourceProvider` sync** for unsaved editor buffers.
- **Program-wide parser discovery (`ParserDiscovery`)** locating grammars,
  mixins, standalone declarations, and inline/code-instantiated parsers (local
  variables, loops, closures, `.parse()` / `.build()` calls), resolving their
  dependencies and independent clusters, and emitting categorized
  recommendations.
- **Cancelable worker `Isolate` (`CancelableWorkerPool`)** for Static Mode
  Playground, Optimizer Diff, and min-depth DP Sample Generation
  (`petitparser/generateSamples` & `petitparser_generate_samples` MCP tool),
  immediately killable and respawnable on `$/cancelRequest` or wall-clock
  timeout.
- **Opt-in Warm Resident Live Dart Runner (`LiveDartRunnerPool` &
  `LiveDartEligibilityChecker`)**:
  - Purely static `ClassElement` / `LibraryElement` eligibility checks
    (`petitparser/checkLiveDartEligibility`) catching private classes/rules,
    abstract/generic/non-zero-arg constructors, mixins, missing
    `.dart_tool/package_config.json`, dirty buffers, and transitive `dart:ui` /
    `package:flutter` imports before spawning any child process.
  - Ephemeral warm resident harness under `.dart_tool/petitparser_ide/`
    reusing the Dart VM across sample edits and rule switches, invalidated
    automatically on saved file content-hash changes and killable on timeout or
    `$/cancelRequest`.
  - Executes real `.map()`, `.where()`, `.callCC()`, dynamic keyword sets, and
    custom `Parser<T>` subclasses with fused instrumentation, structured AST
    previews (`valueType`, `valueTree`, captured `print()` output), and live
    `Analyzer(liveParser)` reflection (`firstSet`, `followSet`, `linter()`).
- **Unit-test emission (`petitparser/emitSampleTest`)** auto-detecting
  `package:checks` vs. `package:test` from `pubspec.yaml` and computing
  surgical append edits into existing `test/..._test.dart` files.
- **Protocol compatibility handshake (`petitparser/ping`)** advertising
  `protocolVersion` (v2) and server `capabilities`.
- **Automatic idle shutdown (`IdleMonitor`)** pausing while Webviews, active
  editors, or in-flight requests are open.
