# PetitParser Tools: Technical Design

This document describes the architecture, invariants, and implementation of **PetitParser Tools**—a unified Dart package (`petitparser_tools`) and aligned **VS Code extension** (`vscode/`) providing real-time static diagnostics, quick fixes, refactoring assists, visualizers, interactive Play, a two-level parser debugger, an onboarding CLI, and an MCP server for [PetitParser](https://github.com/petitparser/dart-petitparser).

Everything operates directly on plain Dart source code—`GrammarDefinition` classes, multi-file `mixin ... on GrammarDefinition` hierarchies, `ExpressionBuilder` blocks, implicit multi-production variable/function parsers, and standalone/inline `Parser` expressions—with **no custom `.peg` DSL** and **zero `pubspec.yaml` dependency conflicts** for consumers.

---

## 1. Executive Summary & Repository Architecture

Rather than asking Dart developers to adopt an external grammar DSL or a separate workbench editor, PetitParser Tools integrates directly into standard `.dart` authoring workflows with full static types, IDE navigation, CI analysis, and native Dart debugging.

### 1.1 Single Root Dart Package (`petitparser_tools`) + VS Code Extension (`vscode/`)

All Dart functionality lives in **one root Dart package (`petitparser_tools`)** alongside the TypeScript VS Code extension (`vscode/`):

```text
.
├── pubspec.yaml                  # Single root Dart package: name: petitparser_tools
├── bin/
│   ├── petitparser_tools.dart    # Onboarding & lifecycle CLI (init/configure/doctor/upgrade/remove)
│   ├── petitparser_ide_server.dart   # Companion JSON-RPC IDE server (and --mcp mode)
│   └── petitparser_mcp_server.dart   # Standalone MCP stdio server for AI coding assistants
├── lib/
│   ├── main.dart                 # Top-level analyzer plugin entrypoint (`final plugin = PetitParserPlugin();`)
│   ├── petitparser_tools.dart    # Public Dart API exports
│   └── src/
│       ├── static_analysis/      # Pure-Dart static core (symbolic evaluator, graph linter, SVG, Play, samples)
│       ├── plugin/               # First-party Dart analysis_server_plugin (rules, fixes, assists)
│       ├── server/               # Companion IDE JSON-RPC & MCP server, Live Dart runner, debug harness
│       └── cli/                  # Comment-preserving analysis_options.yaml patcher & CLI commands
├── test/                         # Mirrored Dart test suites (static_analysis, plugin, server, cli)
└── vscode/                       # Universal VS Code extension (TypeScript + esbuild + bundled server/)
```

Collapsing all Dart surfaces into one package eliminates multi-package version coordination on `pub.dev`, simplifies universal VSIX bundling (`vscode/scripts/bundle-server.mjs` stages a single self-contained `vscode/server/petitparser_tools/` copy with zero workspace path rewriting), and lets local testing use a single `path:` entry in `analysis_options.yaml` with zero `dependency_overrides`.

### 1.2 Three Architectural Pillars

1. **Tier 1 — Fast Local Resolved-AST Rules (`lib/src/plugin/rules/ast/`):**
   Zero-overhead checks on individual PetitParser constructor calls, combinators, `GrammarDefinition` bodies, and `ExpressionBuilder` blocks using resolved `package:analyzer` elements and types. These catch compile-time and runtime-construction bugs before `linter()` can even execute (`pattern('z-a')`, out-of-bounds `.pick(3)` on `seq2(...)`, direct `foo()` calls instead of `ref0(foo)`, invalid repeat bounds, misused `ExpressionBuilder` blocks).
2. **Tier 2 — Shared Direct-to-`Parser` Symbolic Evaluation (`lib/src/static_analysis/`):**
   A single per-unit evaluator that symbolically interprets resolved Dart `Parser` expressions **directly into real `package:petitparser` `Parser` instances** (paired with a sound `OpaqueParser` placeholder for statically unknown values and a collision-free `ParserOriginMap` side-table mapping parser nodes back to exact Dart `AstNode` spans). That same evaluated `Parser` graph drives:
   - `package:petitparser/reflection.dart` (`Analyzer`) and `GraphCorrectnessLinter` for exact-range diagnostics with clickable multi-location `contextMessages`,
   - Direct-from-`Parser` **Railroad** SVG rendering, **Dependencies** graph layout (`Layered`, `Stress`, `Tree`, `Radial`), **Production Inspector** (`FIRST` / `FOLLOW`, callers, callees, cycles, nullability), **Static Mode Play**, min-depth DP **Sample Generation**, and **Parser Discovery**—with zero intermediate PEG IR.
3. **Opt-In Live Dart Execution (`lib/src/server/` only):**
   When static analysis encounters arbitrary user code (`.where` predicates, `.map` AST constructors, dynamic keyword sets, custom `Parser<T>` subclasses), VS Code users in a trusted workspace can opt into a warm resident Dart runner under `.dart_tool/petitparser_ide/` that imports and executes their real Dart parser—providing 100% behavioral fidelity, live `Analyzer(liveParser)` reflection, and native `Dart-Code` breakpoint debugging.

---

## 2. Platform Realities & Process Topology

### 2.1 Dart 3.10+ `analysis_server_plugin` API Surface

`petitparser_tools` implements Dart's first-party `analysis_server_plugin` contract via `lib/main.dart`:

```dart
import 'src/plugin/plugin.dart';

/// Required top-level plugin entrypoint discovered by the Dart Analysis Server.
final plugin = PetitParserPlugin();
```

`PetitParserPlugin` reports `name => 'petitparser_tools'` and registers:

- **`registry.registerWarningRule(...)`** — 16 default-on correctness/crash/infinite-loop warnings (`DiagnosticSeverity.WARNING`).
- **`registry.registerLintRule(...)`** — 15 opt-in performance and idiomatic lints (`DiagnosticSeverity.INFO`), enabled under `plugins: petitparser_tools: diagnostics:`.
- **`registry.registerFixForRule(...)`** — 18 quick fixes (`CorrectionApplicability.singleLocation` and `CorrectionApplicability.acrossSingleFile` for IDE "Fix all in file").
- **`registry.registerAssist(...)`** — 24 context-menu refactoring assists available without an active diagnostic.

Every `LintCode` is a `static const` singleton using an unprefixed rule name (e.g., `left_recursion`, `character_repeater`). `analysis_server_plugin` automatically namespaces codes under the plugin name, so suppressions take the form:

```dart
// ignore: petitparser_tools/left_recursion
// ignore_for_file: petitparser_tools/shadowed_choice
```

Because Dart 3.10+ resolves analyzer plugins into an isolated synthetic pub package managed by the Dart Analysis Server, consumers enable the plugin solely in root `analysis_options.yaml` with **zero `pubspec.yaml` edits** and **zero dependency version conflicts**:

```yaml
plugins:
  petitparser_tools:
    version: ^0.1.0
    diagnostics:
      # Opt-in performance & idiomatic lints:
      character_repeater: true
      unoptimized_flatten: true
      prefer_typed_sequence: true
      # Promote critical warnings to errors for strict CI gating:
      left_recursion: error
      # Disable a default-on warning if desired:
      shadowed_choice: false
```

### 2.2 Explicit Boundaries: Analyzer Plugin vs. Companion IDE Server

`analysis_server_plugin` executes synchronously inside a detached isolate controlled exclusively by the Dart Analysis Server. It exposes only LSP diagnostics, fixes, and assists—there is no custom RPC channel, no CodeLens/Webview API, and no asynchronous cross-library AST loading.

Therefore, the VS Code extension spawns a **lazy companion Dart server (`bin/petitparser_ide_server.dart`)** over stdio JSON-RPC that imports the **exact same `lib/src/static_analysis/` code** as the analyzer plugin:

| Capability | Analyzer Plugin (`lib/main.dart`) | VS Code Extension + `petitparser_ide_server` |
| :--- | :---: | :---: |
| Warnings, opt-in lints, clickable `contextMessages` | **Yes** (VS Code, IntelliJ, CI, `dart mcp-server`) | Deduplicates Problems-panel recommendations against plugin diagnostics |
| Quick fixes (single-location & "Fix all in file") | **Yes** (18 fixes) | Delegates to Dart Analysis Server |
| Context-menu refactoring assists | **Yes** (24 assists) | Delegates to Dart Analysis Server |
| Async cross-library mixin resolution | **No** (synchronous visitors; imported mixins degrade safely to `OpaqueParser`) | **Yes** (`AnalysisContextCollection` + `session.getResolvedLibrary`) |
| CodeLens (counts, badges, quick actions) | **No** | **Yes** |
| Native TreeViews (`Parsers & Productions`, `Production Inspector`) | **No** | **Yes** |
| Dedicated Webviews (`Railroad`, `Dependencies`, `Play`) | **No** | **Yes** |
| Two-Level Parser Debugger (Time-Travel + `Debug in Dart`) | **No** | **Yes** |
| Min-Depth DP Sample Generation | **No** | **Yes** |
| Custom Grammar MCP Tools (`petitparser_mcp_server`) | **No** | **Yes** (`McpServerDefinitionProvider` + standalone CLI) |

### 2.3 End-to-End Process Topology

```text
┌────────────────────────────────────────────────────────────────────────────┐
│ VS Code Window (User edits standard .dart PetitParser files)               │
│                                                                            │
│  ┌──────────────────────────────┐   ┌───────────────────────────────────┐  │
│  │ Dart-Code Extension          │   │ PetitParser Tools Extension       │  │
│  │ • Squiggles / Problems       │   │ • One-Click Onboarding & Lints UI │  │
│  │ • Quick Fixes & Assists      │   │ • CodeLens & Editor Decorations   │  │
│  │ • Dart Navigation & Debug    │   │ • Parsers & Productions TreeView  │  │
│  └──────────────┬───────────────┘   │ • Production Inspector TreeView   │  │
│                 │ LSP               │ • Railroad Webview (SVG)          │  │
│                 │                   │ • Dependencies Webview (SVG/DOT)  │  │
│                 │                   │ • Play & Time-Travel Webview      │  │
│                 │                   │ • MCP Server Definition Provider  │  │
│                 │                   └──────────────┬────────────────────┘  │
└─────────────────┼──────────────────────────────────┼───────────────────────┘
                  ▼                                  │ stdio JSON-RPC (lazy)
┌──────────────────────────────────┐                 ▼
│ Dart Analysis Server             │   ┌───────────────────────────────────┐
│  └── Plugin Isolate              │   │ petitparser_ide_server (Dart)     │
│       └── petitparser_tools      │   │  • Scoped AnalysisContextColl.    │
│           (lib/main.dart)        │   │  • Full async cross-file mixins   │
│           (sync AST + Tier 1/2)  │   │  • Railroad SVG & Dep Graphs      │
│                 │                │   │  • Cancelable Worker Isolate      │
└─────────────────┼────────────────┘   │    (Static Play & Sample Gen)     │
                  │                    └──────────────┬────────────────────┘
                  │ shares                            │ opt-in + trusted WS
                  ▼                                   ▼
     ┌──────────────────────────┐      ┌───────────────────────────────────┐
     │ lib/src/static_analysis/ │      │ Warm Resident Live Dart Runner    │
     │ • PetitParserTypeChecker │      │ (.dart_tool/petitparser_ide/)     │
     │ • SymbolicParserEvaluator│      │  • Imports user GrammarDefinition │
     │ • OpaqueParser & Origins │      │  • Runs real .map/.where/custom   │
     │ • Fast Duplicate & Lint  │      │  • Live Analyzer(liveParser)      │
     │ • RuleAnalysis & SVG/Gen │      │  • Launchable via Dart-Code debug │
     └──────────────────────────┘      └───────────────────────────────────┘
```

---

## 3. Shared Static Analysis Core (`lib/src/static_analysis/`)

The static analysis core has zero VS Code or `analysis_server_plugin` dependencies. It is cached per `CompilationUnit` via `Expando<UnitGraphCache>` so all Tier 2 analyzer rules share one symbolic evaluation and one `Analyzer` instance per file analysis pass.

### 3.1 Core Soundness & Engineering Invariants

1. **Exact Element & Type Identity (`PetitParserTypeChecker`):**
   Combinators are never matched by name alone. Every method and factory checks `staticType` against `Parser` / `GrammarDefinition` / `ExpressionBuilder` from `package:petitparser` and verifies defining library URIs. This handles aliased imports (`as pp`) and prevents false positives on `String.trim()`, `Iterable.where()`, or unrelated user APIs.
2. **Three-Valued Soundness via `OpaqueParser`:**
   Any statically unknown parser expression (runtime variables, helper methods, dynamic keyword sets, custom `Parser<T>` subclasses) degrades to `OpaqueParser extends Parser<Object?>`:
   - **Non-nullable** in `Analyzer` (no false `nullable_repeater`, `unreachable_choice`, `unreachable_optional`, or `left_recursion`).
   - **Unique identity** in `isEqualTo` (no false `repeated_choice` or `duplicate_parser`).
   - **Non-subsuming** in `shadowed_choice`.
   *Rule:* Precision over recall—never emit noisy false positives when runtime behavior is opaque.
3. **Direct Replay onto Real `package:petitparser` Combinators:**
   Evaluating directly onto `char()`, `string()`, `pattern()`, `range()`, `anyOf()`, `noneOf()`, `seq2`..`seq9`, `.toChoiceParser()`, `.star()`, `.plus()`, `.trim()`, `.flatten()`, `.skip()`, `.pick()`, `.permute()`, `.optionalWith()`, `epsilonWith()`, `.neg()`, `*Separated()`, `SettableParser`, and `ExpressionBuilder<Object?>` guarantees 100% semantic fidelity (including `ignoreCase`, `unicode`, `ExpressionBuilder` precedence tiers and `loopback`, negative `.pick(-1)` indices, and `MapParser.hasSideEffects`).
4. **Collision-Free `ParserOriginMap`:**
   Source spans are tracked in a dedicated side-table rather than an `Expando` on `Parser` objects (avoiding shared `SettableParser` overwrites and `.copy()` loss):
   - `nodeOrigins`: identity map `Parser -> AstSpan`
   - `ruleDefinitions`: `RuleKey -> AstSpan` for declarations
   - `refCallSites`: `RuleKey -> List<AstSpan>` for every `refN(...)` call site
   - `childOrigins`: `(Parser, int) -> AstSpan` for exact branch/element attribution
5. **Identity-Keyed Production Boundaries & Bucketed `O(N)` Duplicate Detection:**
   Production wrapper nodes (`LabeledParser`) are tracked by object identity (`Set<LabeledParser>.identity()`) rather than label strings so user `.labeled(...)` calls cannot hijack ownership attribution. `DuplicateParser` and duplicate discovery use an `Expando`-cached shallow structural bucket index (`fast_duplicate.dart`), delivering a **~15–20× speedup** on 200+ production grammars such as `DartGrammarDefinition` with identical results.
6. **Parameterized Macro Handling:**
   Parameterized methods (`ref1`..`ref9`) are macro-expanded per `(methodElement, argSignature)` with a recursion cap (`maxMacroDepth = 32`). Requesting Play, Sample Generation, or `RuleAnalysis` directly on a parameterized macro returns an explicit structured `parameterized_macro` error with arity and call-site information rather than silently falling back to `start()`.

### 3.2 Supported Dart Authoring Styles (All Five)

| Authoring Style | Example | Discovery & Evaluation Behavior |
| :--- | :--- | :--- |
| **1. Concrete `GrammarDefinition<T>`** | `class JsonDefinition extends GrammarDefinition<Json>` | Root is `start()`; all non-parameterized productions checked for reachability and `unused_production`. `ref0`..`ref9` resolve across class + linearized mixins. |
| **2. `mixin Bar on GrammarDefinition<T>`** | `mixin DartLexicalGrammar on GrammarDefinition<...>` | Each non-parameterized production is evaluated as a local root; `unused_production` and `missing_end_on_start` are suppressed. |
| **3. `ExpressionBuilder<T>` Blocks** | `final b = ExpressionBuilder<num>(); b.group()..left(...); return b.build();` | Tracks multiple builders and `.group()` handles in order, replays onto a real `ExpressionBuilder<Object?>()` with `loopback`, and calls `.build()`. |
| **4. Implicit Multi-Production Variable/Function Parsers** | `final uri = seq2(_scheme, _authority); final _scheme = ...;` (e.g., `uri.dart`) | Detects top-level `Parser` variables/functions that reference sibling top-level `Parser` productions within the library and synthesizes an implicit grammar grouping (so `uri`, `_scheme`, `_authority`, `_path`, `_query`, `_fragment` get full Railroad, Dependencies, Production Inspector, and Play support). |
| **5. Standalone & Inline `Parser` Expressions** | `final p = undefined<int>(); p.set(...); return resolve(p);` | Evaluates top-level, static, and local `Parser` declarations (following `undefined()` → `.set(...)` and `resolve(...)`), plus inline parsers discovered during workspace scans. |

### 3.3 Cross-Library Mixin Resolution

| Host | Same-File & `part` Mixins | Cross-Library Imported Mixins |
| :--- | :--- | :--- |
| **Analyzer Plugin (`lib/main.dart`)** | Full synchronous resolution via `RuleContext.allUnits`. | Resolves method existence & arity from `InterfaceElement`; imported mixin bodies degrade cleanly to `OpaqueParser` (`1–5 ms` cold, `0–2 µs` warm cache hit, 0 false positives). |
| **IDE / MCP Server (`lib/src/server/`)** | Full resolution via resolved library units. | Full async cross-library resolution via `await session.getResolvedLibrary(...)` (0/245 opaque productions on `DartGrammarDefinition`). |

### 3.4 Visualization, Play, and Sample Synthesis Engines

- **Direct-from-`Parser` Railroad SVG (`railroad_svg.dart`):** Compositional `_Box(width, height, entryY, draw)` layout stopping at identity-tracked `LabeledParser` production boundaries. All colors use CSS custom properties (`var(--pp-*, fallback)`) with namespaced `<marker>` IDs—zero hardcoded inline hex attributes—so standalone exported SVGs stay clean and VS Code Webviews automatically adapt to Light, Dark, and High Contrast themes.
- **Scalable Dependency Graph (`dependency_graph.dart`):** Supports `layered` (`_FastLayeredLayout` with bounded barycenter sweeps and dummy-node capping for 200+ production grammars), `stress`, `tree`, and `radial` layouts; Tarjan SCC cycle highlighting via `package:more/graph.dart`; `±1 hop` / `±2 hops` / `All productions` focus scoping; and SVG, Graphviz DOT, and Mermaid export.
- **Fused Single-Pass Static Play (`static_play.dart`):** Wraps a parser once with a fused `callCC` session collecting all six diagnostic views in one pass (Result, Trace, Farthest-Failure Diagnose, Inclusive `activeDepth == 0` Profile, Backtrack Hotspots + 1..4 Position Heatmap, and Extrema-Preserving Progress SVG) plus chronological Level 1 debugger step events (`debugSteps` + `debugSpans`). Runs through a 3-stage safety pipeline: static fatal-lint gate → step-budgeted instrumented pass (`maxSteps = 100,000`, still returning partial trace/heatmap on abort) → clean uninstrumented timing pass. Distinguishes full match (`matchedPosition == input.length`) from partial match.
- **Terminating Min-Depth DP Sample Generator (`sample_generator.dart`):** Computes Tarjan SCCs and minimum derivation depth across `ChoiceParser` branches so recursive grammars always terminate cleanly, subtracts negative lookahead character predicates for common delimited patterns, and verifies every generated sample through a step-guarded parser pass.

---

## 4. Analyzer Plugin Catalog (`lib/src/plugin/`)

All 31 rules are registered under plugin name `petitparser_tools`. Warning rules are enabled by default; lint rules are opt-in under `plugins: petitparser_tools: diagnostics:`.

### 4.1 Default-On Warning Rules (16 Rules)

#### Tier 1 — Pure Resolved-AST Warnings (5)

| Rule Code | What It Detects |
| :--- | :--- |
| `invalid_pattern` | Empty, reversed (`z-a`), ambiguous unescaped `-`, or duplicate character `pattern(...)` strings. |
| `invalid_repeat_bounds` | Constant `repeat(min, max)` with `min < 0` or `max < min`, non-positive `times(n)`, or invalid separated repeat bounds. |
| `invalid_pick_or_permute_index` | Out-of-bounds `.pick(i)` or `.permute([...])` indices on statically known sequence lengths (supporting valid negative indices). |
| `direct_call_in_grammar` | Direct call `foo()` / `foo(arg)` to another production inside a `GrammarDefinition` or mixin instead of `ref0(foo)` / `ref1(foo, arg)`. |
| `expression_builder_misuse` | `ExpressionBuilder` missing `primitive(...)`/`wrapper(...)`, empty `group()`, or never finalized with `.build()`. |

#### Tier 2 — Symbolic-Graph Warnings (11)

| Rule Code | Backing | What It Detects |
| :--- | :--- | :--- |
| `left_recursion` | `LeftRecursion` | Direct or indirect left-recursion cycle (with cycle-hop `contextMessages`). |
| `nullable_repeater` | `NullableRepeater` | Repeater, separated repeater separator, or `.trim()` over a nullable parser (infinite loop). |
| `unresolved_settable` | `UnresolvedSettable` | `undefined()` parser whose `.set(...)` is never called. |
| `unnecessary_resolvable` | `UnnecessaryResolvable` | Unresolved `ResolvableParser` / `undefined()` left outside `GrammarDefinition.build()`. |
| `unreachable_choice` | `UnreachableChoice` | Dead choice branches following a nullable earlier alternative (with `contextMessage`). |
| `shadowed_choice` | `ShadowedChoice` | Earlier branch subsumes a later branch (with `contextMessage` on the shadowing branch). |
| `repeated_choice` | `RepeatedChoice` | Structurally identical branches in the same choice (with `contextMessage`). |
| `nullable_limit` | `NullableLimit` | `lazy(limit)` / `greedy(limit)` where `limit` can match empty input. |
| `nullable_lookahead` | `NullableLookahead` | `.and()` or `.not()` over a nullable parser. |
| `unreachable_optional` | `UnreachableOptional` | `.optional()` / `.optionalWith(...)` wrapping an already-nullable parser. |
| `unused_production` | Reachability from `start()` | Concrete `GrammarDefinition` production unreachable from `start()` (skipped on mixins and `@override` methods). |

### 4.2 Opt-In Lint Rules (15 Rules)

| Rule Code | Tier | Recommended Preset | What It Detects |
| :--- | :---: | :---: | :--- |
| `character_repeater` | 1 & 2 | Yes | Character repeater followed by `.flatten()` instead of `.starString()` / `.plusString()` / `.timesString()` / `.repeatString()`. |
| `unoptimized_flatten` | 1 | Yes | `.flatten()` without a `message:` argument (disables fast parsing mode). |
| `prefer_typed_ref` | 1 | Yes | Untyped `ref(fn, ...)` instead of strongly typed `ref0`..`ref9`. |
| `prefer_typed_sequence` | 1 | Yes | `[a, b].toSequenceParser()` instead of typed `seq2`..`seq9`. |
| `avoid_single_char_string` | 1 | Yes | Single-character `string('x')` instead of `char('x')`. |
| `missing_end_on_start` | 1 | Yes | Concrete `GrammarDefinition.start()` missing `.end()`. |
| `avoid_dynamic_parser_type` | 1 | — | Raw `Parser` or `Parser<dynamic>` return types on production methods. |
| `unnecessary_flatten` | 2 | — | `.flatten()` (without `message:`) wrapping a parser that already returns `String`. |
| `nested_choice` | 2 | — | Nested `ChoiceParser` with compatible `failureJoiner`. |
| `unmerged_character_choice` | 2 | — | Adjacent `SingleCharacterParser` alternatives mergeable into `anyOf()` / `pattern()`. |
| `merge_string_sequence` | 2 | — | Flattened sequence of `char`/`string` literals collapsible into a single `string(...)`. |
| `unused_result` | 2 | — | Inner `.map`/`.where`/`.pick`/`.permute`/`.token`/`.cast`/`.flatten` result discarded by outer parser (`!hasSideEffects`). |
| `redundant_skip_or_trim` | 2 | — | No-op `.skip()` or redundant nested `.trim()`. |
| `duplicate_parser` | 2 | — *(opt-in)* | Structurally identical parser built multiple times (bucketed `O(N)` index, with `contextMessages`). |
| `overlapping_choice` | 2 | — *(opt-in)* | Choice branches sharing identical `firstSet` prefixes. |

### 4.3 Quick Fixes (18) & Refactoring Assists (24)

- **18 Quick Fixes:** `ReplaceWithStringRepeater`, `AddFlattenMessage`, `WrapWithRef`, `ReplaceRefWithTypedRef`, `ReplaceWithTypedSequence`, `ReplaceStringWithChar`, `AddEndToStart`, `RemoveUnnecessaryFlatten`, `SwapShadowedChoiceBranches`, `RemoveRepeatedChoiceBranch`, `RemoveUnreachableChoiceBranches`, `RemoveUnreachableOptional`, `FlattenNestedChoice`, `MergeCharacterChoiceBranches`, `DeleteUnusedProduction`, `RemoveNullableLookahead`, `CollapseStringSequence`, and `RemoveRedundantSkipOrTrim`. Safe semantics-preserving fixes support `CorrectionApplicability.acrossSingleFile` ("Fix all in file").
- **24 Refactoring Assists:**
  - Style conversions (8): `[...].toSequenceParser()` ↔ `seqN(...)` (with `.map` → `.mapN` upgrade), `a & b` ↔ `seq2(a, b)`, `a | b` ↔ `[a, b].toChoiceParser()`, `.plus().flatten()` ↔ `.plusString()` (and `star`/`times`/`repeat`).
  - Wrap / unwrap combinators (11): `.trim()`, `.flatten()`, `.token()`, `.optional()`, `.star()`, `.plus()`, `.end()`, `.and()`, `.not()`, `.skip(...)`, and unwrap combinator.
  - Production & branch refactorings (5): Extract expression to production, inline non-recursive production, move choice branch up/down, and scaffold standalone `Parser` into `GrammarDefinition`.

---

## 5. VS Code Extension & Companion IDE/MCP Server (`vscode/` + `lib/src/server/`)

The extension pairs native VS Code primitives (CodeLens, Sidebar TreeViews, Problems panel, Quick Picks, native `Dart-Code` debugger) with **three focused Webviews** (`Railroad`, `Dependencies`, and `Play`).

### 5.1 Native VS Code Surfaces

1. **Inline CodeLens (`codeLensProvider.ts` / `codeLensFormat.ts`):**
   Consistent actions (`Railroad`, `Dependencies`, `Play`, `Inspect`, `Sample`, `Debug`), incoming/outgoing reference counts (`N in · M out`, `macro (N) · M in`), and compact badges (`nullable ε`, `cyclic`, `left-recursive`, `N warnings`) above grammar classes, mixins, productions, macros, and standalone parsers.
2. **Activity Bar — Two Native TreeViews (`treeViews.ts`):**
   - **Parsers & Productions:** Lists `GrammarDefinition` classes, mixins, implicit multi-production variable/function parsers (such as `uri.dart`), parameterized macros, standalone/inline parsers, and workspace scan results (`PetitParser: Scan Workspace for Parsers`).
   - **Production Inspector (Cursor-Synced):** Updates automatically as the cursor moves across productions to show **Calling productions**, **Called productions**, **First consumers** (`>|`), **Following consumers** (`|>`), and **Properties** (nullability, reachability, cycle chain, `OpaqueParser` fidelity) with one-click source jumps.
3. **Problems-Panel Recommendations (`diagnostics.ts` / `diagnosticSpecs.ts`):**
   Discovery recommendations are published to VS Code's standard **Problems** panel (`DiagnosticCollection('petitparser')`) rather than cluttering TreeViews, and are automatically deduplicated against diagnostics emitted by the Dart Analysis Server (`petitparser_tools`).

### 5.2 Separate Railroad & Dependencies Webviews (`ViewColumn.Beside`)

Splitting **Railroad** (`railroadPanel.ts`) and **Dependencies** (`dependenciesPanel.ts`) into independent Webviews allows viewing diagrams side-by-side and keeps each toolbar minimal:

- **Shared Canvas & Selection Behavior:** Both panels default to **100% zoom** (with cursor-anchored `Ctrl/Cmd+Wheel` zoom, 4 px drag-to-pan with capture-phase click suppression, click-to-reset `100%`, and strict nonce-based CSP + `--vscode-*` theme bindings). Both **automatically follow editor and sidebar selection** across files, grammars, and productions, with a **Pin** toggle in the toolbar to lock the current target.
- **Railroad Webview:** Minimal toolbar with **All productions**, **Pin**, and **Export SVG**, plus bidirectional click-to-jump on non-terminal boxes (`data-rule`) and combinator expressions (`data-origin-id`).
- **Dependencies Webview:** Minimal toolbar with **Layout** (`Layered`, `Stress`, `Tree`, `Radial`), **Focus** (`All productions`, `±1 hop`, `±2 hops`), **Pin**, and **Exports** (`Export SVG`, `Export DOT`, `Export Mermaid`), with Tarjan SCC cycle highlighting and click-to-jump navigation.

### 5.3 Dual-Mode Play Webview & Two-Level Parser Debugger (`playPanel.ts`)

1. **Static Mode (Default, Safe in Untrusted Workspaces):**
   Executes the symbolically evaluated `Parser` graph inside `petitparser_ide_server`'s cancelable worker `Isolate` (`worker_isolate.dart`) with explicit transparency banners for any `OpaqueParser` nodes or `skippedActionKinds` (`.where`, `.map`, `.callCC`, `.optionalWith`).
2. **Opt-In Live Dart Mode (`live_dart_runner.dart` & `live_dart_eligibility.dart`):**
   Strictly gated behind **both** VS Code Workspace Trust and explicit user opt-in (`petitparser.play.allowLiveDart` or per-session consent).
   - Performs upfront static `ClassElement` eligibility checks—detecting private classes, non-zero-arg/abstract/generic constructors (offering a one-click **Configure Factory...** Quick Pick backed by `petitparser.liveDart.factories`), and `package:flutter` / `dart:ui` imports cleanly before spawning Dart.
   - Runs a warm resident harness in `.dart_tool/petitparser_ide/` keyed by `(packageRoot, libraryUri, contentHash)` for `< 5 ms` warm re-runs, capturing real Dart AST object trees (`valueTree`), `print()` output, and live `Analyzer(liveParser)` reflection, while surfacing a **Save & Refresh** reminder whenever Dart buffers have unsaved edits.
3. **Six Lazy-Rendered Diagnostic Tabs & Generate Sample:**
   **Result**, **Trace**, **Diagnose**, **Profile**, **Backtrack & Heatmap**, and **Progress Chart**, plus one-click **Generate Sample** powered by min-depth DP synthesis.
4. **Two-Level Parser Debugger:**
   - **Level 1 — Grammar-Level Time-Travel Debugger (Static & Live Dart Mode):** Step forward/backward (`Alt+Left` / `Alt+Right`), drag the step scrubber, click any Trace row, or scrub along the Progress SVG chart. Synchronizes input cursor + matched/failed range + backtrack heatmap overlay, active production call stack, value/failure preview, and live `.dart` editor decorations via `ParserOriginMap`, with production breakpoints (`Break on production`, `Prev BP`, `Next BP`), **Farthest Failure**, **Worst Cliff**, and configurable event cap (`petitparser.play.maxDebugSteps`, default `20000`).
   - **Level 2 — Native Dart Breakpoint Debugging (`Debug in Dart`):** Reuses `LiveDartEligibilityChecker`, Workspace Trust + opt-in gating, and `petitparser.liveDart.factories` to generate an auto-pruned `.dart_tool/petitparser_ide/debug_<hash>.dart` harness (`live_dart_debug_harness.dart`) and invokes `vscode.debug.startDebugging` with a `dart` launch configuration so native `Dart-Code` breakpoints fire inside `.map()`, `.where()`, and `parseOn()`.

### 5.4 MCP Server (`bin/petitparser_mcp_server.dart` & `mcpProvider.ts`)

VS Code lazily registers `petitparser_mcp_server` via `vscode.lm.registerMcpServerDefinitionProvider` (enabled by default in read-only Static Mode via `petitparser.mcp.enabled`; `--allow-live-dart` is only passed when both Workspace Trust and `petitparser.mcp.allowLiveDart` are enabled). Standalone MCP hosts can also invoke `petitparser_mcp_server` directly over stdio.

Exposed tools (6):

- `petitparser_discover_parsers` — Discovers grammars, mixins, implicit variable/function productions, standalone/inline parsers, clusters, SCCs, and recommendations.
- `petitparser_inspect_grammar` — Lists grammars, productions, nullability, cycles, macros, and `OpaqueParser`/skipped-action fidelity.
- `petitparser_rule_sets` — Returns `FIRST`/`FOLLOW` consumers, callers, callees, call-site spans, and properties for a production.
- `petitparser_dependency_graph` — Returns production dependency graph (`json`, `svg`, `dot`, `mermaid`, or `all`) with optional focus hops and layout.
- `petitparser_run_sample` — Executes Static Mode (or opt-in Live Dart Mode when `--allow-live-dart` is enabled) returning result, trace, farthest-failure diagnosis, profile, backtrack hotspots, and progress metrics.
- `petitparser_generate_samples` — Synthesizes verified valid inputs via min-depth DP.

### 5.5 Universal VSIX Bundling & Resource Lifecycle (`bundle-server.mjs` & `sdkResolver.ts`)

Because every PetitParser user already has a Dart SDK installed, the VS Code extension ships as a single **universal (platform-independent) VSIX**:

1. **Packaging (`vscode/scripts/bundle-server.mjs`):** Copies `bin/`, `lib/`, `LICENSE`, and a stripped `pubspec.yaml` (without `dev_dependencies`, marked `publish_to: none`) from the root `petitparser_tools` package into `vscode/server/petitparser_tools/`, writing an isolated `vscode/server/analysis_options.yaml` (excluded via `.vscodeignore`) so repo-level `dart format .` and `dart analyze .` stay clean.
2. **Read-Only Execution & Cached `.dill` Snapshots (`vscode/src/sdkResolver.ts`):**
   - Resolves the Dart SDK in order: `petitparser.server.dartExecutable` → `Dart-Code` `exports.sdks.dart` → `dart.sdkPath` / `dart.flutterSdkPath` → `PATH`.
   - Locates `petitparser_tools` in order: `petitparser.server.packagePath` → sibling repo checkout (`<extensionPath>/..`) → bundled VSIX copy (`<extensionPath>/server/petitparser_tools`) → open workspace folder → `dart pub global run petitparser_tools:<binary>`.
   - When executing from a read-only installed VSIX (no local `.dart_tool/package_config.json`), materializes a writable resolution environment in `globalStorageUri/server-env/<cacheKey>/`, runs `dart pub get --no-precompile` once, compiles a cached Dart kernel snapshot (`globalStorageUri/snapshots/<cacheKey>/<binary>.dill`), prunes stale caches on extension/SDK/source upgrades, and falls back to `dart --packages=...` (never mutating the read-only extension directory).
3. **Low Footprint:** `petitparser_ide_server` starts lazily only on files matching a fast PetitParser syntactic probe (`looksLikePetitParserDart`) or explicit commands, scopes `AnalysisContextCollection` narrowly to the active package root, syncs unsaved edits via `OverlayResourceProvider`, and shuts down automatically after `petitparser.server.idleTimeoutSeconds` (default `600 s`).

---

## 6. Onboarding, Configuration & CLI (`lib/src/cli/` & `vscode/src/onboarding*.ts`)

Both the VS Code onboarding manager (`onboardingCore.ts` / `onboarding.ts`) and the `petitparser_tools` CLI (`cli_runner.dart`, `options_patcher.dart`, `root_resolver.dart`, `doctor.dart`, `pub_dev_client.dart`, `vscode_helper.dart`) share identical semantics for patching `analysis_options.yaml`:

- **Pub Workspace & Shadowing Awareness:** Walks upward from member packages with `resolution: workspace` to patch the workspace root `analysis_options.yaml`, scans downward for independent non-workspace packages, and detects nested `analysis_options.yaml` files that shadow root `plugins:` (offering to insert relative `include:` links using Dart 3.6+ list syntax when needed).
- **Comment- & Formatting-Preserving YAML Editing:** Preserves comments, sibling plugins, and `dependency_overrides:`; warns on legacy `analyzer: plugins:`, source-less plugin blocks, and included-file plugin collisions; deletes the entire `plugins:` key when removing the sole plugin so a bare null `plugins:` scalar (which clears inherited plugins in `package:analyzer`) is never left behind.
- **CLI Commands:**
  - `petitparser_tools init [--recommended] [--vscode] [--install-vscode]`
  - `petitparser_tools configure [--preset default|recommended|strict] [--enable <rule>] [--disable <rule>] [--severity <rule>=<level>]`
  - `petitparser_tools upgrade [--check]` (queries `pub.dev` API and updates version constraint)
  - `petitparser_tools doctor` (verifies Dart SDK floor, plugin placement, valid source, and nested shadowing)
  - `petitparser_tools remove [--vscode]`

---

## 7. Corpus Validation & Verification

The full analysis pipeline is audited against all **24 real-world grammar configurations across 17 language families** from `dart-petitparser-examples` (`bibtex`, `json`, `lisp`, `math`, `pascal`, `prolog`, `regexp`, `smalltalk`, `tabular`, `uri`, `gedcom`, `workbench` PEG/ABNF/ANTLR, `markdown`, `dart`, `python`):

- **0 crashes** across symbolic evaluation, `RuleAnalysis`, Railroad SVG, Dependency Graph, Static Mode Play, and Sample Generation.
- **0 false-positive warnings** and **0 false-positive fatal errors** across all 24 configurations.
- Full cross-library async evaluation resolves **0/245 opaque productions** on `DartGrammarDefinition`, while single-library analyzer plugin evaluation runs in `1–5 ms` (`0–2 µs` warm cache hit).
- Strict Dart ↔ TypeScript contract tests (`vscode/test/server_integration.test.ts`) verify every JSON-RPC and MCP payload schema, cached `.dill` snapshot compilation/pruning, Live Dart eligibility and execution, Level 1 & Level 2 debugger harnesses, and read-only VSIX execution with spaces in paths.
