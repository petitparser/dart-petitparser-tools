# petitparser_ide_server

Companion IDE JSON-RPC and MCP server for PetitParser visualizers, async
cross-library mixin resolution, program-wide parser discovery, and safe Static
Mode Playground execution.

## Architecture

A single shared service layer (`PetitParserIdeService`) powers two thin stdio
executables:

- `bin/petitparser_ide_server.dart` — IDE JSON-RPC server (LSP `Content-Length`
  or `--framing=line`, configurable `--idle-timeout`, also supporting `--mcp`).
- `bin/petitparser_mcp_server.dart` — Dedicated MCP stdio server for AI coding
  agents.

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
  Playground and Optimizer Diff jobs, immediately killable and respawnable on
  `$/cancelRequest` or wall-clock timeout.
- **Automatic idle shutdown (`IdleMonitor`)** pausing while Webviews, active
  editors, or in-flight requests are open.
