# Development Charter

## General Instructions

- When generating new Dart code, strictly follow the style conventions defined in [Effective Dart](https://dart.dev/effective-dart).
- Systematically prefer using `const` constructors and literals whenever possible to optimize runtime performance.
- Prefer using the Dart MCP tool instead of running commands manually when available.
- Keep all paths in code, tests, documentation, and artifacts portable: use relative paths from the repository root and never hardcode machine-specific absolute paths.

## Repository Architecture

This repository contains **one root Dart package (`petitparser_tools`)** alongside the **VS Code extension (`vscode/`)**:

- `lib/main.dart`: Top-level analyzer plugin entrypoint (`final plugin = PetitParserPlugin();`) discovered by the Dart Analysis Server.
- `lib/petitparser_tools.dart`: Public Dart API exports.
- `lib/src/static_analysis/`: Pure-Dart static analysis core (resolved AST type checking, symbolic evaluator, `OpaqueParser`, `ParserOriginMap`, graph linter, `RuleAnalysis`, Railroad SVG, Dependency Graph layout, Static Mode Run, and parser discovery).
- `lib/src/plugin/`: First-party `analysis_server_plugin` rules, quick fixes, and refactoring assists.
- `lib/src/grammar/`: ANTLR4, ABNF, Yacc/Bison, and Tree-sitter importers, left-recursion elimination, and Dart 3 `GrammarDefinition` exporter.
- `lib/src/server/`: Companion IDE JSON-RPC and MCP stdio server (`bin/petitparser_ide_server.dart`, `bin/petitparser_mcp_server.dart`), cross-library mixin resolver, cancelable worker `Isolate`, opt-in warm Live runner, and debug harness.
- `lib/src/cli/`: Onboarding, lifecycle, and import CLI (`bin/petitparser_tools.dart` — `init`, `configure`, `doctor`, `upgrade`, `remove`, `import`).
- `vscode/`: Universal VS Code extension (TypeScript + esbuild) bundling the root `petitparser_tools` Dart package into `vscode/server/petitparser_tools/` during packaging.

Keep the root `lib/` directory clean (`lib/main.dart` and `lib/petitparser_tools.dart` only). Place implementation details in `lib/src/`; external users should not import files from `lib/src/` directly.

## Comments, Documentation, and Examples

- Use triple-slash (`///`) doc comments for all public Dart members.
- Use square brackets (`[Name]`) to link to other members within doc comments. Use markdown sparingly.
- Start with a concise, single-sentence summary. If more detail is required, follow with a blank line and a deeper explanation (edge cases, parameters, error handling, invariants).
- Include code examples for non-trivial public APIs and verify they compile.

## Dart Coding Style and Conventions

### Naming

- File names must use `snake_case` (e.g., `symbolic_evaluator.dart`).
- Class names, enums, typedefs, and extensions must use `UpperCamelCase` (e.g., `SymbolicParserEvaluator`).
- Private class members, variables, and functions must be prefixed with an underscore `_`.

### Imports

- Adhere to the `directives_ordering` linter rule: `dart:` imports first, then `package:` imports, then relative imports.
- Within `lib/`, prefer relative imports (e.g., `import '../static_analysis/static_analysis.dart';`) over `package:petitparser_tools/...` imports.

### Code Quality

- Auto-format all Dart code with `dart format .` (verified in CI via `dart format --output=none --set-exit-if-changed .`).
- Keep the codebase free of analyzer warnings and infos (`dart analyze --fatal-infos .`).
- Embrace strict null safety, `strict-casts`, `strict-inference`, and `strict-raw-types`. Avoid `!` and `dynamic` wherever possible.
- Avoid introducing new external dependencies in `pubspec.yaml` unless strictly necessary and no SDK/existing alternative exists.

### Logic and Patterns

- Prefer `async` / `await` over chaining `Future.then` / `Future.catchError`, and always return `Future<void>` instead of `void` for asynchronous functions.
- Throw specific exceptions (`ArgumentError`, `StateError`, `FormatException`) rather than generic `Exception`, and catch specific exceptions where appropriate.
- Preserve three-valued static soundness: unknown/dynamic parser expressions must degrade cleanly to `OpaqueParser` rather than emitting false positives.
- Never match PetitParser combinators by method name alone; always verify resolved types and declaring libraries via `PetitParserTypeChecker`.
- Never auto-execute user project Dart code without explicit Workspace Trust and opt-in consent (Static Mode is always the safe default).

### Analyzer Rule Design Principles

- **Respect parser reference boundaries (`origins.isRuleWrapper`)**: Hygiene and performance lints (`unnecessary_flatten`, `unused_result`, `nested_choice`, `redundant_skip_or_trim`, `overlapping_choice`, `duplicate_parser`) must not unwrap or traverse into `ref0`..`ref9` targets or parameterized helper arguments; reusable rules must not be blamed on their callers.
- **Treat filtering and side-effectful combinators as consuming**: `WhereParser`, `MapParser` with `hasSideEffects: true`, and `ContinuationParser` affect the accepted language or perform effects — never flag them as unused results and never descend through them.
- **Track explicit AST arguments independently of constant evaluation**: Record explicit non-`null` arguments (such as `message:` via `ParserOriginMap.customMessageNodes`) directly from the AST so dynamic expressions are not conflated with omitted or `null` arguments.
- **Guard structural/stylistic lints with named thresholds and maximal-subtree suppression**: Put minimum size thresholds in named constants (e.g., `GraphCorrectnessLinter.minDuplicateParserSubtreeSize`) to skip leaf noise and trivial single wrappers, and report only maximal duplicate subtrees so inner children are not re-reported.
- **Respect PEG semantics and grammar reusability**: Do not require `.end()` on `GrammarDefinition.start()` (definitions are routinely reused in composite contexts), and do not treat LL(1) `FIRST`-set overlap across named productions as a defect.
- **Suppress overlapping diagnostics**: When a more specific rule provides the preferred fix (e.g., `character_repeater` over `unoptimized_flatten`), suppress the broader rule.
- **Dogfood and audit before promoting**: Keep `test/plugin/self_lint_test.dart` and `analysis_options.yaml` (`path: .`) enforcing all warning and recommended lint rules, and audit rule changes against `../PetitParserExamples` before promoting a rule to recommended.

## VS Code Extension (`vscode/`) Conventions

- Write strict TypeScript (`npm run typecheck` with zero errors) using 2-space indentation.
- Keep pure logic decoupled from the `vscode` runtime API (e.g., `onboardingCore.ts`, `codeLensFormat.ts`, `cursorMatch.ts`, `livePolicy.ts`, `debugLaunchConfig.ts`, `webview/canvasController.ts`, `webview/timeTravel.ts`) so it can be unit-tested directly with Node's test runner.
- Maintain strict Webview security: nonce-based CSP (`default-src 'none'`), zero inline `style="..."` or inline scripts, sanitized SVG CSS, and `--vscode-*` to `--pp-*` theme bindings.
- Every interactive button and control in Webview templates and scripts must define a clear, non-empty tooltip (`title` attribute), enforced by `vscode/test/webview_and_navigation.test.ts`.
- Never mutate read-only extension bundle directories at runtime; resolve bundled server dependencies and `.dill` kernel snapshots exclusively inside `globalStorageUri`.
- Never implement linters, diagnostic rules, or Problems-panel error/warning/info reporting in TypeScript (no `DiagnosticCollection` publishing in `vscode/`). All grammar diagnostics, warnings, lints, quick fixes, and assists must live exclusively in the Dart `analysis_server_plugin` (`lib/src/plugin/`) as the single source of truth.
- Keep all Dart ↔ TypeScript JSON-RPC and MCP payload contracts verified by `vscode/test/server_integration.test.ts`.

## Testing & Verification

- All Dart code must be accompanied by unit tests in `test/`, mirroring the `lib/src/` folder structure (`test/static_analysis/`, `test/plugin/`, `test/server/`, `test/cli/`).
- Use `package:checks` (`check(result).equals(...)`, `check(list).isEmpty`) alongside `package:test` for new Dart assertions.
- Group tests logically with `group('description', () { ... })` and avoid wrapping an entire file in a single top-level group.
- Before finishing changes, run the full verification suite:
  - Dart: `dart format --output=none --set-exit-if-changed . && dart analyze --fatal-infos . && dart test && dart pub publish --dry-run`
  - VS Code: `cd vscode && npm run typecheck && npm run vscode:prepublish && npm test && npx --yes @vscode/vsce package --no-dependencies`
