# PetitParser Analyzer Plugin & Aligned VS Code Extension: Clean-Slate Technical Design

This document specifies a clean-slate Dart tooling suite for **PetitParser**—comprising a first-party Dart `analysis_server_plugin` (`petitparser_analyzer_plugin`) and an aligned **VS Code extension** (`vscode/` + `petitparser_ide_server`) sharing a single pure-Dart static analysis core (`petitparser_static_analysis`). Everything operates directly on standard Dart code—`GrammarDefinition` subclasses, multi-file mixins, `ExpressionBuilder` blocks, and plain `Parser` expressions—with **no custom `.peg` DSL** and **no reuse of or dependency on `PetitParserExamples`'s `lib/src/workbench/`**.

---

## 1. Executive Summary & Architectural Vision

Rather than asking Dart developers to adopt a separate `.peg` grammar language or maintain a second code editor, this tooling meets developers where they already write PetitParser code: normal `.dart` files with full static types, IDE navigation, debugging, and refactoring.

The suite splits cleanly into two complementary surfaces (plus a tiny zero-conflict onboarding CLI) housed in one **Dart Pub Workspace monorepo** (`PetitParserTools`):

1. **`petitparser_analyzer_plugin` (Always-On Static Diagnostics, Fixes & Assists):**
   Enabled under `plugins:` in a project's root `analysis_options.yaml`—with **zero `pubspec.yaml` / `dev_dependencies` edits** and **no `dart pub get`** on Dart 3.10+ / Flutter 3.38+—the exact same rules, quick fixes, and assists automatically surface across:
   - **VS Code** (`Dart-Code`), **IntelliJ / Android Studio**, and any LSP client using the Dart Analysis Server
   - **CI pipelines** via `dart analyze` and `flutter analyze`
   - **IDE quick fixes ("Fix" and "Fix all in file") & context-menu assists** (with bulk `dart fix --apply` support ready as soon as `analysis_server_plugin` enables plugin bulk fixes)
   - **AI coding agents** via the official Dart SDK `dart mcp-server` (`analyze_files`)
2. **Aligned VS Code Extension + Lazy `petitparser_ide_server` (Visual & Interactive Workbench on `.dart`):**
   Reclaims the rich visual and interactive capabilities that `analysis_server_plugin` cannot host—directly over native `.dart` buffers with zero `.peg` translation:
   - **Single-action workspace onboarding** (detects PetitParser projects, offers one-click **`Enable in Project`** patching root `analysis_options.yaml` + optional `.vscode/extensions.json`, and automatically restarts the Dart Analysis Server)
   - **CodeLens** on `GrammarDefinition` classes, mixins, rule methods, and top-level `Parser`s
   - **Bidirectional Railroad Diagram & Dependency Graph Webview** (pan/zoom, neighborhood focus, SCC cycle coloring, optimizer diff)
   - **Rule Inspector TreeView** (FIRST/FOLLOW sets, nullability, callers, callees, recursion cycles)
   - **Dual-Mode Playground** (instant safe **Static Mode** + opt-in **Live Dart Mode** executing real `.map`/`.where`/custom `Parser` subclasses and reflecting live `Analyzer(liveParser)`)
   - **Two-Level Parser Debugger** (grammar-level time-travel trace/progress/backtrack debugger + one-click native `Dart-Code` breakpoint debugging)
   - **Sample Generator & "Save Sample as Unit Test"** (generating real `package:test` / `package:checks` Dart tests)
   - **Optional Thin MCP Server Registration** (`McpServerDefinitionProvider`) for grammar-specific agent queries alongside `dart mcp-server`
3. **Frictionless Single-Action Installation (`vscode/` + `petitparser_tools` CLI):**
   - **VS Code-first:** Install the extension once from VS Code Marketplace / Open VSX, then click **`Enable in Project`** once per Dart/Flutter repository.
   - **Terminal-first:** Run `petitparser_tools init` (after a one-time `dart pub global activate petitparser_tools`)—or paste **two lines** into root `analysis_options.yaml` for CI/IntelliJ/Android Studio.
   - **Team multiplier:** Committing root `analysis_options.yaml` + `.vscode/extensions.json` propagates zero-config diagnostics to CI, IntelliJ/Android Studio, `dart mcp-server`, and one-click Marketplace install prompts to every VS Code teammate.

### Core Architectural Thesis

The entire suite rests on three architectural pillars:

1. **Tier 1 — Fast Local Resolved-AST Rules:** Zero-overhead checks on individual PetitParser constructor calls, extension methods, `GrammarDefinition` bodies, and `ExpressionBuilder` blocks using `package:analyzer` resolved elements and types. These catch compile-time bugs before runtime `linter()` can even execute (`pattern('z-a')`, out-of-bounds `.pick(3)` on `seq2(...)`, `foo()` instead of `ref0(foo)`, invalid repeat bounds).
2. **Tier 2 — Shared Direct-to-`Parser` Symbolic Evaluation (`petitparser_static_analysis`):** A single per-unit evaluator that symbolically interprets resolved Dart `Parser` expressions **directly into real `package:petitparser` `Parser` instances** (plus a sound `OpaqueParser` placeholder for unknown values and a collision-free `ParserOriginMap` side-table mapping nodes back to exact Dart `AstNode` spans). That same evaluated `Parser` graph drives:
   - `package:petitparser/reflection.dart` (`Analyzer` + `linter()`) for exact-range diagnostics with clickable multi-location `contextMessages`,
   - Direct-from-`Parser` Railroad SVG rendering, Dependency Graph extraction, FIRST/FOLLOW inspection, Sample Generation, and Instant Static Mode Playground execution—**without any intermediate PEG IR**.
3. **Opt-In Live Dart Execution (`petitparser_ide_server` only):** When static evaluation hits arbitrary user code (`.where` predicates, `.map` AST builders, dynamic keyword sets, custom `Parser<T>` subclasses), VS Code users in a trusted workspace can opt into a warm resident runner in `.dart_tool/petitparser_ide/` that imports and executes their real Dart parser—giving 100% behavioral fidelity, live `Analyzer(liveParser)` reflection, and native `Dart-Code` breakpoints.

---

## 2. Platform Realities & Process Topology

### 2.1 Dart 3.10+ `analysis_server_plugin` API Surface

Dart 3.10+ introduced the first-party `analysis_server_plugin` framework (superseding `custom_lint` and legacy analyzer plugins). A plugin package exposes a top-level `final plugin = PetitParserPlugin();` from `lib/main.dart`, overriding `Plugin.register(PluginRegistry registry)`:

- **`registry.registerWarningRule(AbstractAnalysisRule)`** — Diagnostics enabled by default (bugs, infinite loops, runtime crashes).
- **`registry.registerLintRule(AbstractAnalysisRule)`** — Diagnostics disabled by default and opted in under the plugin's `diagnostics:` section in the root `analysis_options.yaml` (performance, allocations, style).
- **`registry.registerFixForRule(DiagnosticCode, ProducerGenerator)`** — Quick fixes attached to a diagnostic code, implemented via `ResolvedCorrectionProducer` + `ChangeBuilder`.
- **`registry.registerAssist(ProducerGenerator)`** — Context-menu refactorings available even when no diagnostic is active, also via `ResolvedCorrectionProducer`.
- **`AnalysisRule` / `MultiAnalysisRule`** — Visits resolved AST nodes registered via `registerNodeProcessors(RuleVisitorRegistry, RuleContext)` using a `SimpleAstVisitor<void>`. Every `LintCode` **must** be a `static const` singleton (otherwise `// ignore: petitparser_analyzer_plugin/<rule>` fails to match).
- **`CorrectionApplicability`** — Controls whether a fix runs only at a single location (`singleLocation`) or across all matching diagnostics in the current file (`acrossSingleFile`, powering IDE "Fix all in file"). *(Verified in `analysis_server_plugin 0.3.26`: plugin fixes do **not** participate in cross-file bulk `dart fix --apply` yet, so plugin fixes should use `singleLocation` or `acrossSingleFile` only.)*
- **`contextMessages` (`DiagnosticMessage`)** — Secondary clickable source locations attached to a diagnostic (ideal for recursion cycles, shadowed pairs, and duplicate parsers).

Consumer configuration defaults to the **root** `analysis_options.yaml` of a package or workspace (required on Dart 3.10–3.12 where `plugins_in_inner_options` flags nested declarations; relaxed in `analyzer 14.7.0` / `analysis_server_plugin 0.3.23+` so nested `analysis_options.yaml` files can also declare or override plugins, though any nested `analysis_options.yaml` that does not `include:` the root file shadows root `plugins:`—see Section 7.4). Per-rule `diagnostics:` entries live under the plugin key and accept both booleans (`true`/`false`) and severities (`error`, `warning`, `info`, `ignore`):

```yaml
plugins:
  petitparser_analyzer_plugin:
    version: ^0.1.0
    diagnostics:
      # Warning rules are enabled by default; lint rules are opted in explicitly:
      petitparser_character_repeater: true
      petitparser_unoptimized_flatten: true
      petitparser_prefer_typed_sequence: true
      # Promote a critical warning to an error (e.g., for strict CI gating):
      petitparser_left_recursion: error
      # Downgrade or disable a default warning if desired:
      petitparser_shadowed_choice: false
```

Suppression comments are automatically namespaced by plugin name: `// ignore: petitparser_analyzer_plugin/<rule_code>` and `// ignore_for_file: petitparser_analyzer_plugin/<rule_code>`.

### 2.2 Explicit Platform Boundaries: `analysis_server_plugin` vs. Aligned VS Code Extension

| Capability | `analysis_server_plugin` | Aligned VS Code Extension (`petitparser_ide_server`) |
| :--- | :---: | :---: |
| Custom warnings & lints with exact spans and `contextMessages` | **Yes** (IDE, CI, `dart mcp-server`) | Delegates to Dart Analysis Server (no duplicate squiggles) |
| IDE quick fixes (single-location & "Fix all in file") | **Yes** | Delegates to Dart Analysis Server |
| Context-menu quick assists (refactorings without diagnostics) | **Yes** | Delegates to Dart Analysis Server |
| Asynchronous cross-library AST resolution (multi-file mixins) | **No** (synchronous visitors only) | **Yes** (`AnalysisContextCollection` + `session.getResolvedLibrary`) |
| CodeLens (nullable/cycle badges, Play/Debug/Railroad triggers) | **No** | **Yes** |
| Sidebar TreeViews (Productions outline, FIRST/FOLLOW Rule Inspector) | **No** | **Yes** |
| Focused Webviews (Railroad SVG, Dependency Graph, Optimizer Diff) | **No** | **Yes** |
| Interactive Playground & Time-Travel Trace/Profile/Backtrack Debugger | **No** | **Yes** (Static Mode + Opt-In Live Dart Mode) |
| Native Breakpoint Debugging inside `.map` / `.where` / `parseOn` | **No** | **Yes** (`vscode.debug.startDebugging` via `Dart-Code`) |
| Sample Generation & "Save Sample as Unit Test" | **No** | **Yes** |
| Custom Grammar MCP Tools (`McpServerDefinitionProvider`) | **No** | **Yes** (optional `--mcp` mode) |
| `print()` debugging / hot reload | **No** (detached isolate; requires Analysis Server restart) | Standard stdio JSON-RPC process (easy logging & restart) |

### 2.3 Why the VS Code Extension Cannot RPC Directly into `analysis_server_plugin`

`analysis_server_plugin` runs inside a detached isolate managed exclusively by the Dart Analysis Server. Its contract exposes only standard LSP diagnostics, code actions (fixes/assists), and configuration—there is **no** custom RPC channel from a VS Code extension (or from `Dart-Code`) into a registered analyzer plugin isolate, and plugins cannot register CodeLens, Webviews, or asynchronous commands.

Trying to tunnel visual data through diagnostic messages or hack around the Analysis Server isolate would be brittle and unsupported. Instead, the VS Code extension spawns a **lazy companion Dart backend (`petitparser_ide_server`)** over stdio JSON-RPC that imports the **exact same `petitparser_static_analysis` library** as `petitparser_analyzer_plugin`. This turns a platform limitation into two major architectural advantages:

1. **Zero behavioral drift:** Both the analyzer plugin and the VS Code visualizers share the exact same `PetitParserTypeChecker`, `SymbolicParserEvaluator`, `OpaqueParser`, `ParserOriginMap`, and `Analyzer` helpers.
2. **Full async cross-library analysis in the IDE server:** Because `petitparser_ide_server` runs its own async `AnalysisContextCollection`, it can call `await session.getResolvedLibrary(path)` to resolve multi-file `mixin ... on GrammarDefinition` hierarchies (like Dart's 7-file grammar, Python's 6-file grammar, and Markdown's 4-file grammar) completely—with zero `OpaqueParser` degradation across files!

### 2.4 End-to-End Process Topology

```text
┌────────────────────────────────────────────────────────────────────────────┐
│ VS Code Window (User edits standard .dart PetitParser files)               │
│                                                                            │
│  ┌──────────────────────────────┐   ┌───────────────────────────────────┐  │
│  │ Dart-Code Extension          │   │ PetitParser VS Code Extension     │  │
│  │ • Squiggles / Problems       │   │ • CodeLens & Editor Decorations   │  │
│  │ • Quick Fixes & Assists      │   │ • Productions & Rule Inspector    │  │
│  │ • Standard Dart Nav/Complete │   │ • Webview 1: Visualizer (SVG)     │  │
│  │ • Native Dart Debugger       │   │ • Webview 2: Playground & Trace   │  │
│  └──────────────┬───────────────┘   │ • Optional MCP Provider           │  │
│                 │ LSP               └──────────────┬────────────────────┘  │
└─────────────────┼──────────────────────────────────┼───────────────────────┘
                  ▼                                  │ stdio JSON-RPC (lazy)
┌──────────────────────────────────┐                 ▼
│ Dart Analysis Server             │   ┌───────────────────────────────────┐
│  └── Plugin Isolate              │   │ petitparser_ide_server (Dart)     │
│       └── petitparser_analyzer_  │   │  • Scoped AnalysisContextColl.    │
│           plugin                 │   │  • Full async cross-file mixins   │
│           (sync AST + Tier 1/2)  │   │  • SVG Railroad / DepGraph / Diff │
│                 │                │   │  • Static Mode Playground + Gen   │
└─────────────────┼────────────────┘   │  • Worker Isolate (cancelable)    │
                  │                    └──────────────┬────────────────────┘
                  │ shares                            │ opt-in + trusted WS
                  ▼                                   ▼
     ┌──────────────────────────┐      ┌───────────────────────────────────┐
     │ petitparser_static_      │      │ Warm Resident Live Dart Runner    │
     │ analysis (pure Dart)     │      │ (.dart_tool/petitparser_ide/)     │
     │ • TypeChecker            │      │  • Imports user GrammarDefinition │
     │ • SymbolicParserEvaluator│      │  • Runs real .map/.where/custom   │
     │ • OpaqueParser & Origin  │      │  • Live Analyzer(liveParser)      │
     │ • Fast Analyzer/SVG/Gen  │      │  • Launchable via Dart-Code debug │
     └──────────────────────────┘      └───────────────────────────────────┘
```

---

## 3. Comprehensive Learnings & Hard-Won Insights from Building the Workbench

Building `PetitParserExamples`'s web workbench (**21,375 LOC** across `lib/workbench.dart` + `lib/src/workbench/`, including 4,464 LOC across `dart_importer.dart` + `dart_import/`, plus **9,201 Dart LOC** across `web/workbench/*.dart` and 13,722 total lines with HTML/CSS/presets) and validating it against **24 real-world grammar configurations across 17 grammar families** (BibTeX, JSON, Lisp, Math, Pascal, Prolog, RegExp, Smalltalk, Tabular, URI, GEDCOM, Workbench PEG, Workbench ABNF, Workbench ANTLR4, 4-file Markdown, 7-file Dart, and 6-file Python) exposed both what to throw away and dozens of subtle engineering invariants that must be built in from day one.

### 3.1 What We Deliberately Leave Behind

1. **Syntactic Dart parser (`lib/dart.dart`):** `package:analyzer` gives us a fully resolved, type-checked AST, exact UTF-16 source spans on every node/token, resolved `Element`/`DartType` identities, and full handling of every Dart syntax construct without maintaining a shadow Dart grammar.
2. **PEG / `GrammarModel` intermediate IR (`model.dart`, `peg/`, `decompiler.dart`, `dart_exporter.dart`):** Translating Dart AST → PEG IR → `Parser` graph adds thousands of lines of lossy round-tripping, escaping bugs, and maintenance burden for zero benefit when the user's source of truth is already `.dart`.
3. **Manual literal/constant decoding (`literals.dart`, `constant_evaluator.dart`), custom type inference (`type_inference.dart`), and regex doc-comment scraping (`doc_comments.dart`):** `Expression.staticType`, `Expression.computeConstantValue()`, and `Declaration.documentationComment` already exist natively in `package:analyzer`.
4. **439-line `ExpressionBuilder` tier re-implementation (`expression_builder.dart`):** Re-stratifying `ExpressionBuilder` into synthetic rules required painstakingly replicating PetitParser's exact `primitive` / `wrapper` / `prefix > postfix > right > left > optional` precedence and asymmetric lower-prefix RHS semantics (e.g., `2 ^ -3`). Replaying calls directly onto a real `ExpressionBuilder<Object?>()` from `package:petitparser` and calling `.build()` eliminates all 439 lines with 100% fidelity.
5. **Custom browser editor chrome (`web/workbench/`):** Custom code editors, top menu bars, pane splitters, undo stacks, and problem lists are strictly inferior to VS Code's native editor, Problems panel, Outline, Quick Pick, Test Explorer, and Debug Adapter.

### 3.2 Dart Authoring Realities & Symbolic Evaluation Invariants

1. **Exact Element & Type Identity (`PetitParserTypeChecker`):**
   - Never match methods like `.trim()`, `.flatten()`, `.where()`, `.optional()`, `.end()`, or `.skip()` by name alone. Always verify the receiver's `staticType` is a subtype of `Parser` from `package:petitparser` and check defining library URIs for top-level factories (`char`, `string`, `pattern`, `range`, `anyOf`, `noneOf`, `seq2`..`seq9`, `ref0`..`ref9`, `undefined`, `resolve`). This guarantees zero false positives on `String.trim()`, `Iterable.where()`, or user-defined APIs, and handles aliased imports (`import 'package:petitparser/petitparser.dart' as pp;`) automatically.
2. **Three-Valued Soundness via `OpaqueParser`:**
   - Real Dart grammars inevitably contain runtime variables, helper calls, dynamic keyword sets, or custom `Parser<T>` subclasses (e.g., Python's `indent.dart`, BibTeX's `stream.dart`). Represent any statically unknown parser expression as `OpaqueParser extends Parser<Object?>` that violates **no** static assumptions:
     - **Non-nullable** in `Analyzer` (prevents false `NullableRepeater`, `UnreachableChoice`, `UnreachableOptional`, and `LeftRecursion`).
     - **Unique identity** in `isEqualTo` (two distinct opaque instances are never equal, preventing false `RepeatedChoice` and `DuplicateParser`).
     - **Non-subsuming** in `ShadowedChoice` (never matches `SingleCharacterParser`/`StringParser` checks, preventing false shadowing warnings).
   - *Design rule:* Precision over recall. Degrade cleanly to `OpaqueParser` rather than emitting noisy false positives.
3. **Direct Replay onto Real `package:petitparser` Combinators & Builders:**
   - Replaying directly onto `char()`, `string()`, `pattern()`, `range()`, `anyOf()`, `noneOf()`, `digit()`, `seq2`..`seq9`, `.toChoiceParser()`, `.star()`, `.plus()`, `.trim()`, `.flatten()`, `.skip()`, `.pick()`, `.permute()`, `.optionalWith()`, `epsilonWith()`, `.neg()`, `*Separated()`, `SettableParser`, and `ExpressionBuilder` guarantees 100% semantic fidelity.
   - *Concrete workbench traps avoided automatically by direct replay:*
     - `range('^', 'z', ignoreCase: true)` broke naive character-class serialization (`[^-z]` turned the leading `^` into negation!).
     - `anyOf('')` / `noneOf('')` edge cases, `ignoreCase: true` / `unicode: true` on character primitives (`char`, `anyOf`, `noneOf`, `range`, `pattern`), and `ignoreCase: true` on `string()` (note: `string()` has no `unicode:` parameter).
     - Multiple `ExpressionBuilder` instances inside one Dart block (`final mul = hex.group()..left(...)` alongside `final numBuilder = ExpressionBuilder()`) and `builder.loopback` references.
     - Negative `.pick(-1)` / `.permute([1, 0])` indices, Dart 3 `switch` expression dispatch (`switch (input) { final Parser<T> p => ..., final String s => ... }`), and constant collection transforms (`(_ops.toList()..sort(...)).map(string).toChoiceParser()`).
4. **Dynamic Runtime Patterns Static Analysis Cannot Fully Capture (Why Live Dart Mode Matters):**
   - Surveying the 24 real-world grammar configs revealed idioms that no pure static evaluator can execute faithfully:
     - **Dynamic keyword accumulation** (Pascal's `token(String s) { if (_isKeyword.accept(s)) { _keywords.add(s); ... } }` where `_keywords` is later tested inside `identifier()`).
     - **Polymorphic helper dispatch** (`token(Object input)` accepting either `String` or `Parser`).
     - **Stateful / custom `Parser<T>` subclasses** (Python indentation tracking `indent.dart`, BibTeX streaming `stream.dart`).
     - **Semantic `.where(...)` predicates** (e.g., rejecting reserved keywords or checking contextual invariants) and domain `.map(...)` AST constructors.
   - *Lesson:* Do **not** build a brittle embedded Dart lambda interpreter (`Tier 1` mini-interpreter—high maintenance, permanent semantic drift, still cannot instantiate workspace AST classes). Pair sound `OpaqueParser` static analysis with **explicit opt-in Live Dart Mode** in VS Code.
5. **Collision-Free `ParserOriginMap` Span Attribution:**
   - Do **not** store source spans in an `Expando<SourceSpan>` keyed solely on `Parser` objects:
     - `SettableParser` placeholders created for `ref0(rule)` are **shared across every call site** to `rule` and mutated in place by `resolve()`, overwriting earlier call-site spans.
     - `optimize()` and `transformParser()` clone nodes via `.copy()`, dropping `Expando` entries.
     - Canonicalized `const` instances share object identity.
   - Instead, maintain a side-table `ParserOriginMap` during symbolic evaluation recording:
     - `nodeOrigins: Map<Parser, AstSpan>.identity()` for freshly allocated combinators,
     - `ruleDefinitions: Map<RuleKey, AstSpan>` for method/variable names,
     - `refCallSites: Map<RuleKey, List<AstSpan>>` for every `refN(...)` call site, and
     - `childOrigins: Map<(Parser, int), AstSpan>` for parent→child call-site edges (e.g., which `ChoiceParser` branch came from which AST argument).
6. **Preserve `MapParser.hasSideEffects` & Explicit Parameterized Rule Handling:**
   - PetitParser's `UnusedResult` rule checks `parser is MapParser && !parser.hasSideEffects`; propagate the resolved `hasSideEffects` constant so intentional side-effecting maps are never falsely flagged.
   - Parameterized rules (`ref1`..`ref9`) are macro-expanded per `(ruleElement, argSignature)` with a hard recursion cap (`maxMacroDepth = 32`) and are **not** standalone callable entry rules. Never silently fall back to `start()` when a user or tool asks to run or inspect a nonexistent or parameterized rule—return an explicit structured error describing the rule's parameter signature and call-site count.

### 3.3 Reflection, `Analyzer`, Linter & Optimizer Performance Learnings

1. **Reuse One `Analyzer` Instance Across All Linter Rules:**
   - Calling PetitParser's top-level `linter(parser)` allocates a brand-new `Analyzer(parser)` internally on every call. Building one `Analyzer(root)` and invoking `rule.run(analyzer, node, issues.add)` directly eliminates redundant FIRST/FOLLOW/cycle fixpoint computations.
2. **Split Eager (`error`/`warning`) from Lazy/Opt-In (`info`) Linter Rules:**
   - Running `LinterType.error` and `LinterType.warning` eagerly while keeping `LinterType.info` (especially `DuplicateParser`, which is `O(N²)` over `allParser`) opt-in / lazy kept interactive response times crisp on 200+ rule grammars like Dart and Python.
3. **Bucketed `O(N)` Duplicate Detection (~15–20× Speedup on `DartGrammarDefinition`):**
   - PetitParser's default `DuplicateParser` lint and `RemoveDuplicate` optimizer compare every node pairwise via `isEqualTo`. Grouping nodes by a shallow structural bucket key `(runtimeType, children.length, shallowLeafKey, firstChildHint)` (cached in an `Expando` on `Analyzer`) before calling `isEqualTo` slashed `DartGrammarDefinition` deduplication time by **~15–20×** with identical results. This makes both `petitparser_duplicate_parser` and the Optimizer Diff practically instantaneous—and is a strong upstream contribution candidate for `package:petitparser`.
4. **Boundary-Aware Rule Ownership & Avoiding `O(R × N)` `resolve()`:**
   - Naively walking from `start()` attributes issues inside shared callee rules to whichever caller reached them first. Walking each labeled rule independently and stopping at nested production boundaries attributes every issue to its true owning rule.
   - Track rule wrappers by exact object identity (`Map<RuleKey, LabeledParser>` + `Set<LabeledParser>.identity()`) rather than by matching `parser.label` strings across **all** consumers (`owningRuleOf`, optimizer attribution, playground `isRule`, and railroad boundaries). In `PetitParserExamples`'s workbench, `labeledRules` used wrapper identity while `owningRuleOf` / `optimizer.dart` / `playground.dart` still checked `rules.containsKey(child.label)`, allowing a user calling `.labeled('foo')` inside another rule to hijack attribution; using the identity set everywhere closes that bug cleanly.
   - Maintain a `resolvedSet = Set<Parser>.identity()..addAll(allParser(resolved))` so analyzing unreachable rules only calls `resolve()` on nodes not already resolved via `start()`, avoiding `O(R × N)` full-graph traversals.
5. **Tiered `RuleAnalysis` & Unreachable/Mixin Fallbacks:**
   - `Analyzer(start)` only indexes parsers reachable from `start`. For unreachable rules or `mixin ... on GrammarDefinition` rules (which have no `start()`), construct a scoped `Analyzer(ruleParser)` on demand.
   - Memoize lightweight `isRuleNullable(rule)` separately from full `firstSet`/`followSet` so CodeLens and TreeView badges never trigger full FIRST/FOLLOW fixpoints until the user opens the Rule Inspector.
6. **Never Filter Rules by `runtimeType.toString()`:**
   - Checking rule identity via `runtimeType.toString()` breaks under minification/obfuscation (`dart2js` / AOT obfuscation). Always match by exported type or lightweight behavioral probes (e.g., probing whether an `OptimizeRule` strips a `LabeledParser` boundary when running label-preserving optimization).

### 3.4 Execution, Instrumentation, Tracing & Safety Learnings

1. **Single-Pass Fused Instrumentation (`transformParser` + `callCC` + Swappable Session):**
   - Wrapping a grammar once per `(ruleName, labeledOnly)` with a single fused `callCC` wrapper reading per-run flags from a swappable session object collects **all six diagnostic views in one pass** (collapsible Trace tree, Farthest-Failure Diagnose stacks, Inclusive Profile, Backtrack hotspots, Cursor Progress timeline, and per-offset Position Heatmap)—eliminating 5× repeated parsing and avoiding graph re-cloning on every sample edit.
2. **Three-Stage Safe Execution Pipeline:**
   - **Stage 1 — Static Fatal-Lint Gate:** Refuse to run any target whose `Analyzer` reports fatal errors (`LeftRecursion`, `NullableRepeater`) before entering `parse()`, preventing immediate stack overflows or infinite loops.
   - **Stage 2 — Step-Budgeted Instrumented Pass:** Guard every activation with a hard step cap (`maxSteps = 100,000`, throwing `_StepBudgetExceeded`). Crucially, build and return the partial trace tree, backtrack hotspots, progress chart, and position heatmap inside `finally` even when aborted—so runaway exponential backtracking immediately pinpoints the offending rule and input offset instead of returning a blank timeout.
   - **Stage 3 — Clean Uninstrumented Timing Pass:** Only *after* Stage 2 proves termination within the step budget, run a clean uninstrumented `cleanParser.parse(input)` pass to report accurate real-world microseconds.
3. **Recursive Inclusive Profiling Without Double-Counting (`activeDepth == 0`):**
   - For recursive rules (expressions, nested blocks), naive entry/exit timing sums nested self-invocations multiple times. Tracking `activeDepth` per parser and accumulating `stopwatch.elapsedMicroseconds - outerStartUs` only on `0 → 1` and `1 → 0` transitions produces accurate inclusive times.
4. **Labeled-Rule Traces Paired with Leaf-Level Farthest Failures:**
   - Tracing every intermediate combinator explodes to tens of thousands of nodes on real grammars. Defaulting traces to labeled production boundaries (`labeledOnly: true`) keeps trees scannable while still intercepting leaf parsers (`parser.children.isEmpty`) on failure to capture exact farthest-failure positions, messages, and active rule call stacks.
5. **True Backtrack Heatmaps & Extrema-Preserving Progress Downsampling:**
   - Counting every visit at an offset highlights normal sequential scanning. Tracking `seenAtPos` per `(parser, offset)` separates first visits (`1`) from redundant re-parses (`> 1`), revealing real backtracking hot zones; coalescing contiguous equal-bucket runs keeps overlay spans minimal while preserving 1:1 character alignment.
   - When progress traces exceed ~360 steps, naive stride sampling hides brief backtracking cliffs. Downsampling per bucket by picking the point with the **largest cursor movement delta** (`|pos - prevPos|`) preserves every backtracking peak and trough.
6. **Concurrency, Partial-Match Detection & Hard Cancellation Safety:**
   - Reusing a mutable `cached.session` slot on a cached instrumented parser is unsafe if concurrent requests arrive (e.g., an MCP tool call overlapping with user Playground typing). In `petitparser_ide_server`, serialize per-document runs or execute Playground/Optimizer/Generator jobs inside a reusable worker `Isolate` that can be killed and respawned immediately on `$/cancelRequest` or wall-clock timeout.
   - Always distinguish **full match** (`matchedPosition == input.length`) from **partial match** (`trailing = input.length - matchedPosition > 0`) in Playground and unit-test generation so rules without `.end()` never silently masquerade as matching the entire sample.

### 3.5 Visualization, Graph Layout & Sample Generation Learnings

1. **Direct-from-`Parser` Railroad SVG Layout:**
   - Walking the symbolically evaluated `Parser` graph directly with a compositional `_Box(width, height, entryY, draw)` layout (handling `SequenceParser`, `ChoiceParser`, `RepeatingParser`, `OptionalParser`, `SingleCharacterParser`, `StringParser`, `AndParser`, `NotParser`, `TrimmingParser`, `SkipParser`, `OpaqueParser`) and **stopping at `LabeledParser` rule boundaries** renders clickable non-terminal boxes (`data-rule="<rule>"`) with zero intermediate PEG model.
   - Deduplicating `<style>` blocks (`includeStyles: false` for multi-rule views) avoids duplicating CSS across hundreds of rules.
   - Carrying `ParserOriginMap` node IDs onto SVG elements allows clicking *any* box or branch—not just rule names—to jump to the exact Dart `AstNode` expression!
2. **Scalable Dependency Graph Layout (`_FastLayeredLayout`) + Neighborhood Focus:**
   - Standard Sugiyama adjacent-transposition crossing reduction blows up super-cubically on 200+ rule grammars (`DartGrammarDefinition`, `SmalltalkGrammarDefinition`).
   - Replacing it with bounded barycenter sweeps (`O(sweeps * (N log N + E))`, 6 sweeps above 300 nodes / 12 otherwise), capping dummy nodes (`maxDummyNodes = 2000`), disabling overlap removal above 150 vertices, computing Tarjan SCCs (`package:more/graph.dart`) for cycle highlighting, and adding a **1-hop / 2-hop neighborhood focus mode** (`scopeDependencyGraph`) makes 200-rule graphs both render in milliseconds and remain visually comprehensible.
3. **Theme-Aware & Collision-Free SVGs From Day One (Zero Inline Hex Colors):**
   - A subtle bug in `PetitParserExamples`'s workbench SVGs was hardcoding light-mode hex values not only in `<style>` blocks, but also in **inline SVG attributes** (`fill="#003962"` on railroad start circles, `<text fill="#64748b">` on empty states, and `<marker>` arrowhead paths `#64748b` / `#d9534f`).
   - From day one, style **every** SVG element—including markers and start/end glyphs—via CSS classes backed by custom properties with light-mode fallbacks (e.g., `var(--pp-term-bg, #e6f2fa)`), and namespace `<marker id="${idPrefix}-arrow">` IDs so multiple SVGs in the same Webview DOM never collide. Standalone exported SVGs look crisp everywhere, while VS Code Webviews map `--vscode-*` variables onto `--pp-*` for automatic Light, Dark, and High Contrast theme fidelity.
4. **Terminating Sample Synthesis (from `PetitParserExamples`'s `generator.dart`):**
   - Naive random expansion of recursive grammars diverges infinitely. Computing Tarjan SCC cyclic nodes plus **minimum-depth dynamic programming** across `ChoiceParser` branches forces clean termination once `depth >= maxDepth`.
   - Supporting character-predicate subtraction for common `!endChar any` patterns (strings, comments) and validating candidates through a step-guarded verifier yields high-quality valid test samples directly from the `Parser` graph.

### 3.6 Editor & Webview UX Learnings

1. **Native IDE Primitives First, Strictly 2 Focused Webviews Second:**
   - Use VS Code's native editor, Problems panel, Outline, Quick Pick, Sidebar TreeViews, and Debug Adapter for everything textual/structural. Reserve Webviews strictly for rich visual/interactive views (Visualizer and Playground/Debugger).
2. **Smooth Pan/Zoom SVG Canvas (`SvgCanvasController`):**
   - Cache intrinsic `viewBox` dimensions (`data-vb-w` / `data-vb-h`) before mutating CSS width/height so repeated zoom steps don't drift.
   - Anchor `Ctrl/Cmd+Wheel` zoom to the cursor's viewport coordinates `(anchorX, anchorY)`.
   - Implement drag-to-pan with a **4 px movement threshold** plus **capture-phase `click` suppression** after a drag so panning never triggers accidental rule-navigation clicks.
3. **Dirty-Flag Lazy Rendering, Keyboard Accessibility & Webview Hardening:**
   - Never eagerly render all 6 Playground subtabs or collapsed Webviews on every keystroke. Mark views dirty on grammar/sample updates and render only the currently visible tab on demand, wiring a single container-level delegated click/input listener per panel.
   - Preserve WAI-ARIA roving `tabindex` and `ArrowLeft`/`ArrowRight`/`Home`/`End` keyboard navigation across tablists (matching `PetitParserExamples`'s `tabs_a11y.dart`), enforce strict Webview CSP (`default-src 'none'; style-src 'nonce-...'; script-src 'nonce-...'`), and persist Webview UI state via `vscode.getState()/setState()`.
4. **UTF-16 Position Alignment & Minimal Surgical Edits:**
   - Dart `String` indices and `package:analyzer` `AstNode.offset`/`length` are UTF-16 code units, matching VS Code / LSP `PositionEncodingKind.UTF16` 1:1 (via `LineInfo` for `O(log L)` offset ↔ `(line, col)`).
   - Always generate minimal `ChangeBuilder` / `WorkspaceEdit` text edits rather than rewriting whole files so comments, formatting, cursor positions, and undo granularity stay intact.

---

## 4. Shared Static Core Architecture (`petitparser_static_analysis`)

`petitparser_static_analysis` is a pure-Dart package with **zero** `analysis_server_plugin` or VS Code dependencies. It exposes the symbolic evaluator, `Analyzer` performance helpers, direct-from-`Parser` SVG visualizers, fused playground runner, and sample generator.

```text
Resolved Dart CompilationUnit (from RuleContext OR AnalysisContextCollection)
  │
  ├── Early Exit: Does library import/export package:petitparser?
  │     └── No → return immediately (near-zero cost on non-PetitParser files)
  │
  ▼
PetitParserTypeChecker (resolved package:petitparser Element & DartType checks)
  │
  ├──► Tier 1: Local Resolved-AST Checks (instant, no graph needed)
  │      • invalid_pattern, invalid_repeat_bounds, invalid_pick_or_permute_index
  │      • direct_call_in_grammar, expression_builder_misuse
  │      • prefer_typed_ref, prefer_typed_sequence, avoid_single_char_string
  │      • unoptimized_flatten, missing_end_on_start, avoid_dynamic_parser_type
  │
  └──► Shared Per-Unit SymbolicGraphCache (Expando<UnitGraphCache> on CompilationUnit)
         │
         ▼
       SymbolicParserEvaluator
         • Resolves constants via analyzer's computeConstantValue()
         • Tracks local/final/field bindings within block & class scope
         • Evaluates GrammarDefinition + mixins + ExpressionBuilder + plain Parser
         • Emits OpaqueParser for unknown/custom/runtime expressions
         • Populates ParserOriginMap (nodeOrigins, ruleDefinitions, refCallSites, childOrigins)
         • Records skippedActionKinds (.where, .map, .callCC, .optionalWith, OpaqueParser)
         │
         ▼
       package:petitparser/reflection.dart (Single Shared Analyzer + Bucketed Helpers)
         │
         ├──► Tier 2: Graph-Backed Diagnostics (petitparser_analyzer_plugin)
         │      • Exact AstNode spans + clickable multi-location contextMessages
         │
         └──► Interactive Surfaces (petitparser_ide_server / VS Code / optional CLI & MCP)
                • Direct-from-Parser Railroad SVG & Dependency Graph SVG/DOT/Mermaid
                • Lazy RuleAnalysis (FIRST/FOLLOW/Callers/Callees/Cycles/Nullability)
                • Fused Static Playground (Result/Trace/Diagnose/Profile/Backtrack/Progress)
                • Label-Preserving Fast Optimizer Diff & Min-Depth Sample Generator
```

### 4.1 Handling All Four Dart Authoring Styles

| Authoring Style | Example | How `SymbolicParserEvaluator` Discovers & Builds Roots |
| :--- | :--- | :--- |
| **1. Concrete `GrammarDefinition<T>`** | `class JsonDefinition extends GrammarDefinition<Json>` | Root is `start()` (plus every non-parameterized production method checked for reachability and `unused_production`). `ref0`..`ref9` resolve against class + linearized mixin methods (`InterfaceElement.lookUpConcreteMethod` / `lookUpMethod`). |
| **2. `mixin Bar on GrammarDefinition<T>`** | `mixin DartLexicalGrammar on GrammarDefinition<CompilationUnitNode>` | Cannot assume `start()` is defined or that all productions are referenced within the mixin alone. Analyze each non-parameterized method as its own local root, **suppressing** `unused_production` and `missing_end_on_start` inside mixins. |
| **3. `ExpressionBuilder<T>` Blocks** | `final builder = ExpressionBuilder<Expression>(); builder.group()..left(...); return builder.build();` | Track local `ExpressionBuilder` instances (including multiple builders in one block) and their `.group()` handles in order within the enclosing block/cascade. Replay `.primitive(...)`, `.wrapper(...)`, `.prefix(...)`, `.postfix(...)`, `.left(...)`, `.right(...)`, `.optional(...)` onto a real `ExpressionBuilder<Object?>()` with `builder.loopback` mapped to a per-builder `SettableParser`, then call `.build()`. |
| **4. Plain Dart `Parser` Code** | `final p = undefined<int>(); p.set(...); return resolve(p);` or `seq2(a, b).parse(s)` | Analyze top-level/static/local `Parser` declarations (following `undefined()` → `.set(...)` assignments and `resolve(...)` wrappers within the enclosing block or library). Track whether `resolve(...)` is called on graphs containing `ResolvableParser` / `undefined()`. |

### 4.2 Cross-Library Mixin Resolution Strategy

Multi-file `GrammarDefinition` + `mixin ... on GrammarDefinition` hierarchies (Dart: 7 files, Python: 6 files, Markdown: 4 files) behave differently across the two hosts:

| Host | Execution Model | Same-File & `part` Mixins | Cross-Library Imported Mixins (`import 'grammar/lexical.dart'`) |
| :--- | :--- | :--- | :--- |
| **`petitparser_analyzer_plugin`** | Synchronous `AnalysisRule` AST visitors | Full cross-file resolution via `RuleContext.allUnits` (zero extra I/O). | **v0.2 baseline:** Resolve method existence & arity from `InterfaceElement`; evaluate imported mixin bodies as `OpaqueParser` (zero false positives, zero I/O). **v1.0 optional:** Guarded `libraryElement.session.getParsedUnit(path)` within same package, catching `InconsistentAnalysisException` and falling back to `OpaqueParser`. |
| **`petitparser_ide_server`** | Asynchronous `AnalysisContextCollection` | Full resolution via resolved library units. | **Full async resolution from day one** via `await session.getResolvedLibrary(mixinLibraryPath)`—giving complete Railroad diagrams, Dependency Graphs, FIRST/FOLLOW sets, and Static Playground execution across multi-file Dart/Python/Markdown grammars! |

### 4.3 Multi-Location Diagnostics (`contextMessages`) & Upstream Core Synergy

Single-span squiggles are frustrating on graph issues because the bug spans two or more locations. Attach clickable `DiagnosticMessage` entries whenever the graph exposes related nodes:

- **`left_recursion`:** Primary span on the offending cycle entry rule/call; `contextMessages` listing each hop in `analyzer.cycleSet(parser)` in cycle order.
- **`shadowed_choice`:** Primary span on the unreachable later branch `j`; `contextMessage` pointing to the earlier shadowing branch `i`.
- **`repeated_choice`:** Primary span on the duplicate branch `j`; `contextMessage` pointing to the first occurrence `i`.
- **`duplicate_parser`:** Primary span on the repeated parser instance; `contextMessages` pointing to the other identical instances.
- **`unused_result`:** Primary span on the outer discarding parser (`.flatten()`, `.trim()`, `.skip()`, `.not()`, `.constant()`); `contextMessage` pointing to the inner result-producing parser whose value is thrown away.

> **Upstream `package:petitparser` synergy:** Today `LinterIssue` in `package:petitparser/src/reflection/internal/linter_rules.dart` encodes branch indices and related parsers only inside human-readable `description` strings, and `DuplicateParser`/`RemoveDuplicate` scan `O(N²)`. Adding optional structured metadata (`relatedParsers`, branch indices) and bucketed duplicate detection upstream in `package:petitparser` eliminates fragile description parsing and accelerates every PetitParser consumer.

---

## 5. Analyzer Plugin Feature Catalog (`petitparser_analyzer_plugin`)

### 5.1 Warning Rules (Default On — Bugs, Infinite Loops & Runtime Crashes)

#### Graph-Backed Warnings (Tier 2 — via `Analyzer` & `linter()`)

| Rule Code | Backing | What It Detects | Primary Span |
| :--- | :--- | :--- | :--- |
| `petitparser_left_recursion` | `LeftRecursion` | Direct or indirect cycle consuming no input (guaranteed stack overflow). | Entry rule name or `refN` call + cycle `contextMessages` |
| `petitparser_nullable_repeater` | `NullableRepeater` | `star()`/`plus()`/`repeat()` over a nullable delegate, `SeparatedRepeatingParser` with nullable separator, or `trim()` with nullable trimmer (infinite loop). | Offending repeater / `.trim()` call |
| `petitparser_unresolved_settable` | `UnresolvedSettable` | `undefined()` parser whose `.set(...)` was never called (always fails). | `undefined()` declaration site |
| `petitparser_unnecessary_resolvable` | `UnnecessaryResolvable` | `ResolvableParser` / `undefined()` left un-resolved in a built parser outside `GrammarDefinition.build()` (runtime overhead / forgotten `resolve()`). | Variable declaration or `.parse()` call |
| `petitparser_unreachable_choice` | `UnreachableChoice` | Nullable branch `i` followed by branch `j > i` in ordered choice (dead branch). | Dead branch(es) after `i` + `contextMessage` on `i` |
| `petitparser_shadowed_choice` | `ShadowedChoice` | Earlier branch `i` subsumes later branch `j` (e.g. `string('=')` before `string('==')`, `letter()` before `char('a')`, `'a'` before `'ab'`). | Shadowed branch `j` + `contextMessage` on `i` |
| `petitparser_repeated_choice` | `RepeatedChoice` | Identical branches in the same `ChoiceParser`. | Duplicate branch `j` + `contextMessage` on `i` |
| `petitparser_nullable_limit` | `NullableLimit` | `lazy(limit)` / `greedy(limit)` where `limit` can match empty input. | `limit` argument expression |
| `petitparser_nullable_lookahead` | `NullableLookahead` | `.and()` over nullable parser (always succeeds) or `.not()` over nullable parser (always fails). | `.and()` / `.not()` call |
| `petitparser_unreachable_optional` | `UnreachableOptional` | `.optional()` / `.optionalWith(...)` wrapping an already-nullable parser. | `.optional()` / `.optionalWith()` call |
| `petitparser_unused_production` | Reachability from `start()` | Non-private rule method in a concrete `GrammarDefinition` never reachable from `start()` (skipped on `mixin ... on GrammarDefinition` and `@override` methods). | Unused method name |

#### Pure Resolved-AST Warnings (Tier 1 — Caught Before Runtime)

| Rule Code | What It Detects | Why Runtime `linter()` Cannot Catch It |
| :--- | :--- | :--- |
| `petitparser_invalid_pattern` | Constant `pattern(...)` strings that are empty, have reversed ranges (`z-a`), ambiguous unescaped `-`, or duplicate single characters. | `pattern()` throws `ArgumentError` only when constructed at runtime. |
| `petitparser_invalid_repeat_bounds` | Constant `repeat(min, max)` with `min < 0` or `max < min`, `times(0)` or negative `times(n)`, or `separatedBy` / `timesSeparated` with invalid bounds. | Throws `RangeError` or `ArgumentError` only at runtime. |
| `petitparser_invalid_pick_or_permute_index` | `.pick(i)` or `.permute([...])` with out-of-bounds indices relative to a statically known `seqN(...)` or `[...].toSequenceParser()` length (supporting valid negative indices). | Throws `RangeError` only at build/parse time. |
| `petitparser_direct_call_in_grammar` | Direct call `foo()` / `foo(arg)` to another production method inside a `GrammarDefinition` or mixin instead of `ref0(foo)` / `ref1(foo, arg)` (breaks lazy resolution and causes immediate stack overflow on recursion). | Causes a Dart stack overflow during `build()` before `linter()` can even run. |
| `petitparser_expression_builder_misuse` | `ExpressionBuilder` local variable missing `primitive(...)` / `wrapper(...)`, empty `group()`, or never finalized with `.build()`. | Throws or silently produces an empty/unused builder at runtime. |

### 5.2 Lint Rules (Configurable — Performance, Allocations & Idiomatic PetitParser 7)

*(Note: `CharacterRepeater` and `UnnecessaryFlatten` are `LinterType.warning` in `package:petitparser`, but are intentionally registered as opt-in lints here so default-on warnings stay focused strictly on correctness bugs and runtime crashes.)*

| Rule Code | Tier | What It Detects |
| :--- | :---: | :--- |
| `petitparser_character_repeater` | 1 & 2 | `SingleCharacterParser` wrapped in `.star()`/`.plus()`/`.times()`/`.repeat()` then `.flatten()` → allocates intermediate `List<String>` instead of `.starString()`/`.plusString()`/`.timesString()`/`.repeatString()`. |
| `petitparser_unnecessary_flatten` | 2 | `.flatten()` (without custom `message:`) wrapping a parser that already returns the matched `String` (`char`, `string`, `pattern`, `newline`, `predicate`, `flatten`, `RepeatingCharacterParser`). |
| `petitparser_unoptimized_flatten` | 1 & 2 | `.flatten()` without a `message:` argument (cannot enter PetitParser's fast parsing mode). |
| `petitparser_nested_choice` | 1 & 2 | `ChoiceParser` directly containing another `ChoiceParser` with compatible `failureJoiner` (avoidable dispatch overhead). *(Implementation note: PetitParser's built-in `NestedChoice` linter rule does **not** check `failureJoiner` compatibility, whereas `FlattenChoice` does—filter by matching `failureJoiner` before reporting so incompatible choices are not falsely flagged.)* |
| `petitparser_unmerged_character_choice` | 2 | Two or more adjacent `SingleCharacterParser` alternatives in a choice (can merge into a single `anyOf(...)` / `pattern(...)`). |
| `petitparser_merge_string_sequence` | 2 | `seqN(char('a'), string('bc'), ...).flatten(message: '...')` that can collapse into a single `string('abc', message: '...')`. |
| `petitparser_unused_result` | 2 | `.flatten()`, `.trim()`, `.skip()`, `.not()`, or `.constant()` discarding inner result-producing parsers (`.map`, `.where`, `.pick`, `.permute`, `.token`, `.cast`, `.flatten`) where `!hasSideEffects`. |
| `petitparser_overlapping_choice` | 2 *(opt-in)* | Choice branches sharing identical `firstSet`s (common-prefix factoring opportunity; opt-in due to quadratic cost on huge grammars). |
| `petitparser_duplicate_parser` | 2 *(opt-in)* | Structurally identical parser instances built multiple times in the same grammar (accelerated via bucketed `O(N)` grouping, still opt-in to avoid noisy refactoring churn by default). |
| `petitparser_redundant_skip_or_trim` | 2 | `.skip()` with both `before` and `after` omitted/epsilon, or doubly-nested `.trim()` with identical trimmers. |
| `petitparser_prefer_typed_sequence` | 1 | `[a, b].toSequenceParser()` (untyped `Parser<List<dynamic>>`) when `seq2(a, b)`..`seq9(...)` gives a strongly typed Dart record. |
| `petitparser_prefer_typed_ref` | 1 | Deprecated untyped `ref(fn, ...)` instead of strongly typed `ref0`..`ref9`. |
| `petitparser_avoid_single_char_string` | 1 | `string('x')` (or `string('x', ignoreCase: true)`) on a single UTF-16 character literal where `char('x')` avoids substring comparison overhead. |
| `petitparser_missing_end_on_start` | 1 | `start()` in a concrete `GrammarDefinition` missing `.end()` (silently accepts trailing unparsed garbage unless intentionally parsing a prefix). |
| `petitparser_avoid_dynamic_parser_type` | 1 | Raw `Parser` or `Parser<dynamic>` return types on `GrammarDefinition` rule methods where a concrete type improves downstream safety. |

### 5.3 IDE Quick Fixes (Single-Location & "Fix All in File")

*(Verified against `analysis_server_plugin 0.3.26`: plugin fixes currently support `CorrectionApplicability.singleLocation` and `CorrectionApplicability.acrossSingleFile`, not cross-file bulk `dart fix --apply`. Rules marked **Yes** below use `acrossSingleFile` today and are ready for `automatically` once `analysis_server_plugin` enables plugin bulk fixes.)*

| Associated Rule | Quick Fix Action | Fix-All-in-File (`acrossSingleFile`)? | Notes |
| :--- | :--- | :---: | :--- |
| `petitparser_character_repeater` | Replace `.star().flatten()` → `.starString()` (and `plus`/`times`/`repeat` variants, forwarding `message:` when `min <= 1`) | **Yes** | Strictly semantics-preserving and allocation-free. |
| `petitparser_unnecessary_flatten` | Remove redundant `.flatten()` | **Yes** | Only offered when `message == null`. |
| `petitparser_unoptimized_flatten` | Add `message: '...'` named argument placeholder | No (`singleLocation`) | User must supply a meaningful error message. |
| `petitparser_direct_call_in_grammar` | Wrap `foo()` → `ref0(foo)` / `foo(a)` → `ref1(foo, a)` | **Yes** | Matches `ref0`..`ref9` arity automatically. |
| `petitparser_prefer_typed_ref` | Rewrite `ref(foo, a)` → `ref1(foo, a)` | **Yes** | Handles `0..9` arguments cleanly. |
| `petitparser_prefer_typed_sequence` | Rewrite `[a, b].toSequenceParser()` → `seq2(a, b)` (and `.pick(i)` / `.map(...)` if simple) | No (`singleLocation`) | Return type changes from `List<dynamic>` to a record, so downstream callers may need updating. |
| `petitparser_avoid_single_char_string` | Rewrite `string('a')` → `char('a')` (preserving `message:` and `ignoreCase:`) | **Yes** | `string()` has no `unicode:` parameter; restrict lint/fix to single BMP UTF-16 code units (`length == 1`), or emit `unicode: true` when converting a single astral rune (`length == 2 && runes.length == 1`, e.g. `'😀'`). |
| `petitparser_shadowed_choice` | Swap branch `i` and branch `j` | No (`singleLocation`) | Changes parse order intentionally; requires user review. |
| `petitparser_repeated_choice` | Remove duplicate branch `j` | **Yes** | Safe unless `failureJoiner == selectFarthestJoined`. |
| `petitparser_unreachable_choice` | Remove dead branches after nullable branch `i` | No (`singleLocation`) | Flags potentially unintended nullability rather than silently deleting code. |
| `petitparser_unreachable_optional` | Unwrap redundant `.optional()` | **Yes** | Only when `optionalWith` default is not used. |
| `petitparser_nested_choice` | Flatten inner choice list into parent choice | **Yes** | Preserves order when `failureJoiner` matches. |
| `petitparser_unmerged_character_choice` | Merge adjacent `char(...)` alternatives into `anyOf('...')` / `pattern('...')` | No (`singleLocation`) | Requires preserving custom `message:` carefully. |
| `petitparser_unused_production` | Delete unused production method | No (`singleLocation`) | May be called externally via `buildFrom(ref0(d.rule))`. |
| `petitparser_missing_end_on_start` | Append `.end()` to `start()` return expression | No (`singleLocation`) | Intentional prefix parsers exist (e.g., streaming BibTeX). |
| `petitparser_nullable_lookahead` | Remove always-succeeding `.and()` or clarify | No (`singleLocation`) | Usually signals a grammar logic bug. |

### 5.4 Quick Assists (Context-Menu Refactorings — No Diagnostic Required)

1. **`[a, b, c].toSequenceParser()` ↔ `seq3(a, b, c)`** (upgrading `.map((v) => ...)` to `.map3(...)` when `v[i]` indexing is used).
2. **`a | b | c` ↔ `[a, b, c].toChoiceParser()`** (and vice versa for readability on multi-line choices).
3. **`a & b` ↔ `seq2(a, b)`** (modernizing operator-based sequences to typed records).
4. **Wrap / Unwrap Combinator:** `.trim()`, `.flatten()`, `.token()`, `.optional()`, `.star()`, `.plus()`, `.end()`, `.skip(...)`, `.and()`, `.not()`.
5. **Extract Expression to `GrammarDefinition` Production:** Select any `Parser<T>` expression inside a `GrammarDefinition` or mixin, create a sibling method `Parser<T> newRule(...)`, replace the selection with `ref0(newRule)` (or `ref1`/`ref2` automatically passing captured local `Parser` parameters).
6. **Inline Non-Recursive Production:** Replace a `ref0(helper)` call site (or all call sites) with the target method body when non-recursive.
7. **Move Choice Branch Up / Down:** Reorder alternatives in `[...].toChoiceParser()` or `a | b` safely with comma/formatting preservation.
8. **`.plus().flatten()` ↔ `.plusString()`** (and `.star()`, `.times()`, `.repeat()` variants).
9. **`seq3(left, inner, right).pick(1)` ↔ `inner.skip(before: left, after: right)`** (and 2-element `.pick(0)` / `.pick(1)`).
10. **Convert `GrammarDefinition` Production to Parameterized Macro / Back:** Add or remove a `Parser` parameter and update call sites between `ref0` and `ref1`.
11. **Wrap Standalone `Parser` in `GrammarDefinition` Scaffold:** Convert a top-level `Parser<T> myParser()` function into `class MyGrammarDefinition extends GrammarDefinition<T>`.

---

## 6. Aligned VS Code Extension & IDE Server (`vscode/` + `petitparser_ide_server`)

Following the workbench UX principle (**native IDE primitives first, strictly 2 focused Webviews second**), the VS Code extension layers visual and interactive grammar tools directly on top of standard `.dart` files without duplicating Dart's editor, Problems panel, or analyzer diagnostics.

### 6.1 Native VS Code Surfaces

1. **CodeLens (Inline Actions & Badges on `.dart` Declarations):**
   - Above `GrammarDefinition` classes, mixins, and top-level `Parser` functions: `Railroad` · `Dependency Graph` · `Playground` · `Live Debug`.
   - Above individual production methods: `Railroad` · `Play` · `FIRST/FOLLOW` · `Generate Sample`, plus compact computed status badges (`nullable ε`, `cyclic`, `macro (2)`, `2 warnings`) powered by fast lazy `isRuleNullable` + cached counts.
   - Configurable (`petitparser.codeLens.enabled`) so users who prefer a minimal editor can trigger everything from the Command Palette or editor context menu.
2. **PetitParser Activity Bar — Two Native Sidebar TreeViews:**
   - **Productions Tree:** Filterable list of all rules across the active `GrammarDefinition` (including imported mixin productions, grouped by file/mixin if desired) with status icons (`error`, `warning`, `ε` nullable, `cycle`, `unreachable`, `macro(...)`, `opaque`). Clicking jumps directly to the Dart declaration.
   - **Rule Inspector Tree (Cursor-Synced):** Updates automatically as the cursor moves between Dart rule methods, displaying:
     - **Properties:** Nullability (`ε`), reachability, direct/indirect recursion cycle chain, `OpaqueParser` / skipped-action indicators.
     - **FIRST Set & FOLLOW Set:** Each terminal attributed via `owningRuleOf` to its defining Dart production; clicking jumps to the exact terminal expression in `.dart`.
     - **Callers & Callees:** Every incoming and outgoing `refN(...)` call site via `ParserOriginMap.refCallSites` with one-click jump.

### 6.2 Focused Webview 1 — Grammar Visualizer (`ViewColumn.Beside`)

A single pan/zoom SVG panel (`SvgCanvasController` semantics: cursor-anchored `Ctrl/Cmd+Wheel`, 4 px threshold drag-to-pan with capture-phase click suppression, `Fit` / `100%`, theme-aware `--vscode-*` → `--pp-*` CSS variables) with three tabs:

1. **Railroad Diagram:**
   - Toggle between **Active Rule** and **All Rules** (stacked view with deduplicated `<style>`).
   - Rendered **directly from the evaluated `Parser` graph** (no PEG IR).
   - **Bidirectional sync:** Moving the Dart editor cursor highlights and scrolls to the active rule; clicking any non-terminal box (`data-rule`) or combinator node (`data-origin-id`) reveals and highlights the exact Dart `AstNode` span in the editor.
   - One-click **Export SVG**.
2. **Dependency Graph:**
   - Four layouts from `package:more/graph.dart` + `_FastLayeredLayout` (`layered`, `stress`, `tree`, `radial`).
   - **Neighborhood Focus Toggle (`±1 hop` / `±2 hops` / `All`):** Essential for 100–250 rule grammars (`DartGrammarDefinition`, `PythonGrammarDefinition`, `SmalltalkGrammarDefinition`).
   - Tarjan SCC cycle coloring (crimson edges/nodes), `start` root emphasis, unreachable/undefined dashed nodes, bidirectional click-to-jump.
   - One-click **Export SVG / Graphviz DOT / Mermaid**.
3. **Optimizer Diff:**
   - Runs label-preserving `optimize()` (using `_FastRemoveDuplicate`) over a clone of the evaluated `Parser` graph.
   - Displays node-count delta (`before → after`, % reduction), rule-by-rule list of rewrites (e.g., character repeater collapse, nested choice flattening, dead delegate removal, duplicate sharing), and before/after railroad comparison—with clickable links back to the Dart lines that produced each optimizable pattern (and direct triggers for matching `petitparser_analyzer_plugin` quick fixes where applicable).

### 6.3 Focused Webview 2 — Dual-Mode Playground & Profiler

An interactive parser workbench synced to the active `.dart` grammar, supporting any non-parameterized rule as the start rule, an "Optimized" toggle, sample history, and six lazy-rendered diagnostic tabs (**Result**, **Trace**, **Diagnose**, **Profile**, **Backtrack + Input Heatmap**, **Progress SVG Chart**).

#### Mode 1 — Instant Static Mode *(Default, Zero Arbitrary Code Execution)*

- Executes the symbolically evaluated `Parser` graph directly inside `petitparser_ide_server`'s cancelable worker `Isolate` using the single-pass fused `callCC` instrumentation + 3-stage safety pipeline (fatal-lint gate → step-budgeted instrumented pass → clean timing pass).
- **Instant feedback (`< 5 ms`):** Works immediately on every keystroke—even when unrelated files in the Dart project do not compile yet, and safe on untrusted workspaces.
- **Full transparency:** Displays an explicit banner/badge listing any `skippedActionKinds` (`.where`, `.map`, `.callCC`, `.optionalWith`) or `OpaqueParser` nodes encountered in the active rule graph so developers immediately know if a `.where` predicate wasn't enforced or a custom `Parser` subclass was stubbed.

#### Mode 2 — Opt-In Live Dart Mode *(100% Faithful Execution & Live Reflection)*

- Executes the developer's **real Dart code**—including `.map(...)` AST constructors, `.where(...)` predicates, `.callCC(...)`, dynamic keyword sets (Pascal), and custom `Parser<T>` subclasses (Python indentation, BibTeX streams).
- **Warm Resident Runner (`.dart_tool/petitparser_ide/`):**
  - Rather than paying a `0.5–1.5 s` cold `dart run` penalty on every sample keystroke, `petitparser_ide_server` generates a tiny ephemeral harness in `.dart_tool/petitparser_ide/runner_<hash>.dart` that imports the user's library (using the workspace's `.dart_tool/package_config.json`), instantiates their `GrammarDefinition` (via zero-arg constructor or user-configured factory snippet) or top-level `Parser`, and runs a persistent stdio JSON-RPC loop.
  - Sample edits re-run in **`< 5 ms`** against the warm runner; the runner only restarts when the target Dart library's content hash changes.
- **Live `Analyzer(liveParser)` Reflection Bonus:**
  - Once the real `Parser` graph is instantiated at runtime, the warm runner also runs `Analyzer(liveParser)` and feeds live FIRST/FOLLOW, nullability, and `linter()` findings back to the Playground/Rule Inspector—closing the final static-analysis blind spot for dynamically constructed grammars!
- **Same Fused Instrumentation:** The runner wraps `liveParser` with the exact same single-pass `callCC` trace/diagnose/profile/backtrack/progress/heatmap instrumentation and step budget, so all six Playground tabs work identically in both modes (plus showing real Dart AST `.toString()` / structured object trees in the Result tab).
- **Real-World Runner Edge Cases (Handled Explicitly Upfront via Resolved `ClassElement`):**
  - **Package-private definitions (`class _MyGrammar extends GrammarDefinition`):** Cannot be imported by an external harness in `.dart_tool/petitparser_ide/`. Detect statically and surface an actionable banner ("Private class cannot be imported by Live Dart runner—make it public or expose a top-level factory, or stay in Static Mode") instead of an opaque compile error.
  - **Non-zero-arg, abstract, or generic `GrammarDefinition` classes:** Inspect the default/named constructors via `ClassElement`; instantiate concrete zero-arg classes automatically, and for parameterized/abstract classes allow a workspace setting (`petitparser.liveDart.factories` mapping library+class to a Dart factory expression) or Quick Pick prompt.
  - **Flutter-only transitive imports (`package:flutter/...` / `dart:ui`):** Plain `dart run` cannot execute `dart:ui`. Detect `package:flutter` / `dart:ui` in the target library's transitive import graph and fall back cleanly to Static Mode with an explicit explanation (leaving a Flutter-tester runner as a future enhancement).
  - **Saved vs. unsaved buffers:** Unlike Static Mode (which reads `OverlayResourceProvider` in-memory overlays live on every keystroke), Live Dart Mode compiles the user's workspace files from disk, displays a "Save file to refresh Live Dart runner" indicator when dirty, and restarts the warm runner only when the saved dependency hash changes.
- **Non-Negotiable Security & Trust Policy:**
  - Strictly gated behind **both** VS Code Workspace Trust (`vscode.workspace.isTrusted === true`) **and** explicit user opt-in (`petitparser.playground.allowLiveDart` or explicit "Switch to Live Dart Mode" click).
  - Protected by wall-clock timeout, parser step budget (`maxSteps`), and immediate process kill on cancellation.

### 6.4 Two-Level Parser Debugger

Debugging why a complex PEG grammar backtracked or rejected an input requires two complementary levels of inspection:

1. **Level 1 — Grammar-Level Time-Travel Debugger (Webview + Native Editor Decorations):**
   - Step **forward/backward** (or scrub along the Progress SVG chart / Trace tree) through every recorded parser activation in either Static Mode or Live Dart Mode.
   - Simultaneously displays:
     - Current input cursor highlight + matched/failed range + backtrack heatmap overlay in the sample editor,
     - Active rule call stack and matched value preview / failure message,
     - Live highlight decoration on the corresponding `.dart` rule/expression span in the VS Code editor (using `ParserOriginMap`).
   - Supports grammar-level "break on rule" / "jump to farthest failure" / "jump to worst backtrack cliff" navigation.
2. **Level 2 — Native Dart Breakpoint Debugging (`Dart-Code` Integration):**
   - Clicking **Debug in Dart** in the Playground or CodeLens invokes `vscode.debug.startDebugging(...)` with a `dart` launch configuration targeting the generated `.dart_tool/petitparser_ide/` runner pre-loaded with the current sample input and target rule.
   - Developers use standard VS Code red breakpoints, watch expressions, call stacks, and stepping inside their own `.map(...)` callbacks, `.where(...)` predicates, and custom `Parser.parseOn(Context)` implementations—zero custom debug adapter required!

### 6.5 Synthesized Samples & "Save Sample as Unit Test"

- **Synthesized Sample Generation:** Runs minimum-depth DP sample generation directly over the evaluated `Parser` graph (in Static Mode or on `liveParser` in Live Dart Mode) to populate the Playground with valid sample inputs for any non-parameterized rule in one click.
- **"Save Sample as Unit Test":**
  - Converts the current Playground `(targetRule, sampleInput, expectedSuccess, optionalExpectedValue/failurePosition)` into a clean, idiomatic Dart unit test in the corresponding `test/..._test.dart` file (or appends a `test(...)` block to an existing group).
  - Automatically inspects `pubspec.yaml` to match the repository's assertion style: emits `package:checks` (`check(result).isA<Success>()...`) when `checks` is present, or `package:test` `expect(...)` otherwise.

### 6.6 Optional Thin MCP Server Registration (`McpServerDefinitionProvider`)

The official Dart SDK `dart mcp-server` already surfaces all `petitparser_analyzer_plugin` diagnostics via `analyze_files`. To give AI coding agents deep grammar introspection without duplicating Dart's analyzer, `petitparser_ide_server` can expose a thin `--mcp` stdio mode registered optionally by the VS Code extension via `vscode.lm.registerMcpServerDefinitionProvider`:

- **`petitparser_inspect_grammar`** — Lists rules, nullability, cycles, unreachable rules, parameterized macros, and `OpaqueParser` / skipped-action sites for a `.dart` grammar.
- **`petitparser_rule_sets`** — Returns FIRST/FOLLOW sets (with owning Dart productions) and caller/callee `refN` spans for a rule.
- **`petitparser_dependency_graph`** — Returns SCC cycles, topological layers, or 1/2-hop neighborhood edges (JSON / Mermaid / DOT).
- **`petitparser_run_sample`** — Runs Static Mode (never Live Dart Mode unless explicitly launched with `--allow-live-dart` in a trusted workspace) with trace, farthest-failure diagnosis, backtrack hotspots, and explicit `skippedActionKinds` metadata.
- **`petitparser_generate_samples`** — Synthesizes verified valid inputs for a rule.

### 6.7 Engineering Trade-Offs & Resource Mitigations

1. **Memory & CPU Cost of a Second `AnalysisContextCollection`:**
   - Running `petitparser_ide_server` alongside the Dart Analysis Server adds a second analyzer context if loaded carelessly across a huge monorepo.
   - **Four concrete mitigations:**
     1. **Lazy startup:** Do *not* spawn `petitparser_ide_server` on VS Code activation unless the user opens a PetitParser Webview/command or opens a `.dart` file importing `package:petitparser` (checked with a fast text scan before spawning).
     2. **Narrowly scoped `includedPaths`:** Scope `AnalysisContextCollection` to the specific Dart package root containing the active grammar file(s), not the entire multi-package workspace.
     3. **In-memory overlay sync:** Push unsaved VS Code editor edits via `OverlayResourceProvider` (`setOverlay` + `context.changeFile(path)`) so diagrams and Static Mode update smoothly while typing without waiting for disk saves.
     4. **Automatic idle shutdown:** Shut down `petitparser_ide_server` after a configurable idle timeout (default 10 minutes with no open PetitParser Webviews and no active PetitParser editor) and respawn transparently on demand.
2. **Warm Resident Runner Lifecycle (Live Dart Mode):**
   - Key the runner by `(packageRoot, libraryUri, contentHash)`. Only spawn when the user explicitly selects Live Dart Mode; terminate on idle timeout, workspace close, or hard execution timeout; always gitignore/isolate under `.dart_tool/petitparser_ide/`.
3. **Why a Monorepo Workspace Beats a Single `pubspec.yaml`:**
   - Putting analyzer plugin code, IDE server RPC plumbing, and VS Code TypeScript assets inside one `pubspec.yaml` would bloat `petitparser_analyzer_plugin`'s dependency graph for CI-only consumers on `pub.dev` (dragging in JSON-RPC, SVG/graph/more dependencies, and process runners).
   - A **Dart Pub Workspace** (`resolution: workspace`) keeps `petitparser_analyzer_plugin` lean for `pub.dev` while letting all packages evolve in lockstep inside one repository with shared fixtures and CI.
4. **VS Code Extension Packaging Strategy:**
   - Because every target user is already a Dart developer with a local Dart SDK installed (unlike a multi-language `.peg` tool), **Phase 1** can invoke the workspace/configured Dart SDK (`dart run` or cached `.aot`/`.jit` snapshot compiled once into `globalStorageUri` per SDK version for `~30–50 ms` startup).
   - **Phase 2 (v1.0 polish)** can optionally ship pre-compiled native AOT binaries (`dart compile exe`) via platform-specific VSIX builds (`darwin-arm64`, `darwin-x64`, `linux-x64`, `linux-arm64`, `win32-x64`) with automatic fallback to the user's Dart SDK on Alpine/`musl` or exotic architectures.

---

## 7. Frictionless Installation, Onboarding & Lifecycle

### 7.1 The Two-Surface Reality & Real Platform Constraints

Ideally, adding PetitParser tooling to any Dart or Flutter project feels like **a single action**. Achieving that cleanly requires designing *with*—rather than fighting—two hard platform boundaries:

1. **Two Distinct Installation Scopes:**
   - The **VS Code extension** (`vscode/`) is **user/machine-scoped** (installed once per developer from VS Code Marketplace / Open VSX and shared across every repo they open).
   - The **analyzer plugin** (`petitparser_analyzer_plugin`) is **repository/project-scoped** (declared in root `analysis_options.yaml` and committed to Git so CI, teammates, IntelliJ/Android Studio, and `dart mcp-server` all share identical rules).
2. **No Silent Cross-Installation or Unconsented File Mutation:**
   - Neither `pub.dev` nor `dart analyze` can silently install a VS Code extension. A CLI *can* write `.vscode/extensions.json` (`recommendations`) and optionally invoke `code --install-extension <publisher>.petitparser-tools` when explicitly requested (`--install-vscode`).
   - Conversely, a VS Code extension must **never** silently edit committed files (`analysis_options.yaml`, `.vscode/extensions.json`) on startup without explicit user action—that creates surprise `git diff`s and erodes trust. Instead, it detects PetitParser usage and surfaces a **single-click action** that performs the entire repository setup atomically.

#### Why Dart 3.10+ / Flutter 3.38+ Makes Project Setup Exceptionally Light

Verified directly against `analysis_server_plugin 0.3.26` (`doc/using_plugins.md`, `lib/src/plugin_server.dart`), `analyzer 14.7.0` (`lib/src/analysis_options/analysis_options_parse_model.dart`, `analysis_options_parser.dart`), and live `dart analyze` runs on Dart `3.14.3`:

- **Zero `pubspec.yaml` / `dev_dependencies` edits and zero `dart pub get`:** When the Dart Analysis Server sees a top-level `plugins:` entry in `analysis_options.yaml`, it creates an isolated synthetic pub package and runs `dart pub upgrade` into `~/.pub-cache` automatically. The consumer's `pubspec.yaml` and `pubspec.lock` are untouched—meaning **zero dependency version conflicts** with the project's own packages (including Flutter SDK-pinned packages such as `meta`, `collection`, and `test_api`).
- **Two-line minimal enablement:** Because correctness rules are registered as default-on warnings (`registerWarningRule`), full crash/bug detection + quick fixes + quick assists require just:
  ```yaml
  plugins:
    petitparser_analyzer_plugin: ^0.1.0
  ```
- **All standard pub source formats & severity overrides work:** Shorthand pub.dev constraint (`^0.1.0`), expanded map (`version:` + `diagnostics:` + optional `hosted:` private mirror), `git:` (`url`, optional `ref`, `path`, `tag_pattern`), `path:` (relative paths are normalized against the `analysis_options.yaml` parent directory by `analyzer 14.7.0`), and the reserved `plugins: dependency_overrides:` map. Under `diagnostics:`, each rule accepts `true`, `false`, `ignore`, `info`, `warning`, or `error` (so teams can promote fatal bugs like `petitparser_left_recursion` to `error` in CI).
- **Why we do NOT use `include: package:petitparser_analyzer_plugin/...` for onboarding:** Resolving a `package:` URI in `include:` forces adding `petitparser_analyzer_plugin` to `pubspec.yaml` `dev_dependencies` and running `pub get`—sacrificing the biggest zero-friction advantage of Dart 3.10+ plugins. Furthermore, in `analyzer 14.7.0`:
  - Re-declaring a plugin name in the root file replaces the included `PluginConfiguration` wholesale (`_applyPlugins`) rather than deep-merging `diagnostics:`, and a source-less override block (defining only `diagnostics:` without `version:`/`path:`/`git:`) is silently ignored by `_parsePluginSource`.
  - Writing a bare empty `plugins:` key (null scalar) sets `clearsExisting: true`, silently wiping out **all** plugins inherited via `include:` (verified live on Dart `3.14.3`).
  Keeping warnings enabled by default (2-line setup) and letting the single-action installer emit an optional `diagnostics:` preset directly into `analysis_options.yaml` avoids every one of these pitfalls.

### 7.2 Four Single-Action Onboarding Paths

| Path | Best For | One-Time Machine Step | Single Action Per Project | What Gets Installed / Enabled |
| :--- | :--- | :--- | :--- | :--- |
| **A. VS Code-First** *(Primary IDE path)* | VS Code / Cursor / Windsurf developers | Install extension once (Marketplace / Open VSX or `vscode:extension/...` badge) | Click **`Enable in Project`** toast or Command Palette **`PetitParser: Enable in Project`** | Root `analysis_options.yaml` patched (+ nested shadow check) + optional `.vscode/extensions.json` + automatic `dart.restartAnalysisServer` |
| **B. CLI-First (`petitparser_tools`)** | Terminal-first devs, scripts, multi-repo rollouts | `dart pub global activate petitparser_tools` | `petitparser_tools init` *(or `dart pub global run petitparser_tools init`; optional `--recommended`, `--vscode`, `--install-vscode`)* | Root `analysis_options.yaml` patched (+ nested shadow check) + optional `.vscode/extensions.json` + optional editor CLI extension install |
| **C. Two-Line Manual** | IntelliJ / Android Studio, CI-only, minimalists | None | Add 2 lines under `plugins:` in root `analysis_options.yaml` + restart Analysis Server | Diagnostics, quick fixes & assists in IDE, CI, and `dart mcp-server` |
| **D. Team & CI Propagation** | Every teammate & CI runner after first adopter commits | None | Open repo (click native VS Code recommendation toast, or **zero clicks** in Dev Containers / Codespaces) | Zero-config CI (`dart analyze` / `flutter analyze`), IntelliJ/Android Studio, `dart mcp-server`, and one-click/auto VS Code Marketplace install |

#### Path A — VS Code-First (Install Once → One-Click Enable in Any Project)

1. **Frictionless discovery & dependency chaining:**
   - Place a direct **`Install in VS Code`** badge (`vscode:extension/<publisher>.petitparser-tools`) in `package:petitparser`'s README / `pub.dev` page so developers jump straight from documentation to VS Code's Install button.
   - Declare `"extensionDependencies": ["Dart-Code.dart-code"]` in `vscode/package.json` so VS Code Marketplace automatically ensures `Dart-Code` (LSP diagnostics, `dart.restartAnalysisServer`, SDK discovery, native Dart debugger) is installed alongside the extension.
2. **Smart, non-nagging, Workspace-Trust-gated prompt:**
   - Only when `vscode.workspace.isTrusted === true` (because enabling an analyzer plugin executes plugin code inside the Analysis Server isolate and triggers `dart pub upgrade`), a workspace contains a `pubspec.yaml` depending on `petitparser`, and its effective `analysis_options.yaml` does not yet configure `petitparser_analyzer_plugin`, show a once-per-workspace notification (suppressed if dismissed via `workspaceState` or `petitparser.onboarding.promptToEnableAnalyzerPlugin: false`):
     > *"This project uses PetitParser. Enable the PetitParser Analyzer Plugin for live grammar diagnostics, quick fixes, and CI checks?"*
     > `[Enable in Project]` · `[Enable + Recommend for Team]` · `[Not Now]` · `[Don't Ask Again]`
   - Always expose the same actions explicitly in the Command Palette and the PetitParser Sidebar Welcome view:
     - **`PetitParser: Enable in Project`** — Patches root `analysis_options.yaml` with the minimal default-warning config, checks for shadowing nested `analysis_options.yaml` files (Section 7.4), and restarts the Dart Analysis Server.
     - **`PetitParser: Enable in Project (With Team VS Code Recommendation)`** — Same as above plus adds `"<publisher>.petitparser-tools"` to `.vscode/extensions.json`.
     - **`PetitParser: Configure Analyzer Lints`** — Multi-select Quick Pick to toggle opt-in performance/idiomatic lint rules (or apply the *Recommended* preset / promote critical warnings to `error`) under `plugins: petitparser_analyzer_plugin: diagnostics:` and restart the Analysis Server.
3. **Zero-file-edit fallback (including untrusted workspaces):** Even if the developer clicks **`[Not Now]`** or opens an untrusted third-party repository they do not want to modify, the extension's **CodeLens, Productions Tree, Rule Inspector, Railroad Diagram, Dependency Graph, Optimizer Diff, and Static Playground all work immediately** via `petitparser_ide_server` without touching a single project file—and without emitting duplicate squiggles into VS Code's Problems panel (a quiet Sidebar banner offers one-click enablement of Problems/Quick Fixes/CI whenever the user chooses).

#### Path B — CLI / Terminal-First (`petitparser_tools init`)

Because Dart has no unactivated `npx`-equivalent (`dart pub global run` requires prior `dart pub global activate`), terminal-first onboarding uses a **tiny, zero-analyzer-dependency CLI package** (`packages/petitparser_tools`):

```bash
# One-time machine setup (< 1 second, no analyzer/SDK lockstep conflict):
dart pub global activate petitparser_tools

# Single action inside any Dart or Flutter project:
petitparser_tools init

# Same command if ~/.pub-cache/bin is not on PATH:
dart pub global run petitparser_tools init

# Single command enabling both analyzer plugin AND installing the VS Code extension:
petitparser_tools init --install-vscode
```

- **Why a tiny standalone `petitparser_tools` package instead of `bin/init.dart` inside `petitparser_analyzer_plugin`:**
  - `petitparser_analyzer_plugin` pins `analysis_server_plugin` + `analyzer` (e.g., `14.7.0` / Dart `^3.13.0`–`^3.14.0`). Globally activating `petitparser_analyzer_plugin` would pull heavy analyzer dependencies and fail pub resolution on slightly older Dart/Flutter SDKs (`3.10`–`3.12`) before the CLI can even run.
  - A lean `petitparser_tools` CLI depending only on `args`, `path`, `yaml`, and `yaml_edit` (broad SDK constraint `^3.6.0`, matching Pub Workspace's `resolution: workspace` minimum and verified standalone in CI on the floor SDK) activates almost instantaneously on any Dart/Flutter toolchain and can cleanly diagnose SDKs below `3.10` / Flutter `3.38` with a helpful message instead of a pub solver crash.
- **Core CLI surface:**
  - `petitparser_tools init` — Patches root `analysis_options.yaml` cleanly (default: minimal 2-line warnings-on config) and checks for shadowing nested `analysis_options.yaml` files.
    - `--recommended` — Also enables curated performance & idiomatic lint rules under `diagnostics:`.
    - `--vscode` — Creates/updates `.vscode/extensions.json` with `"<publisher>.petitparser-tools"`.
    - `--install-vscode` — Implies `--vscode` and detects the first available compatible editor CLI on `PATH` (`code`, `code-insiders`, `cursor`, `windsurf`, `codium`) to run `<cli> --install-extension <publisher>.petitparser-tools`; if none is found, prints the `vscode:extension/<publisher>.petitparser-tools` deep link.
    - `--all` — In a non-workspace multi-package repo, patches every independent package root depending on `petitparser`.
    - `--dry-run` — Prints the exact unified diff without modifying disk.
  - `petitparser_tools configure` — Interactive toggle of opt-in lint presets, individual rules, and severity overrides (`error` / `warning` / `info` / `ignore`).
  - `petitparser_tools doctor` — Verifies Dart/Flutter SDK version (`>= 3.10` / `>= 3.38`), `analysis_options.yaml` placement (flagging both nested `plugins:` on SDKs `< 3.13` and **shadowing nested `analysis_options.yaml` files** that omit `include:` of the root file on *any* SDK), `petitparser` dependency presence, pub cache / plugin resolution status, and VS Code / `Dart-Code` installation.
  - `petitparser_tools upgrade` — Checks the latest compatible `petitparser_analyzer_plugin` release on `pub.dev` and updates the constraint in `analysis_options.yaml`.
  - `petitparser_tools remove` — Cleanly uninstalls the plugin configuration (and optionally the `.vscode/extensions.json` entry).

### 7.3 Safe Comment-Preserving `analysis_options.yaml` Patching & Analysis Server Restart

Automated edits to `analysis_options.yaml` must **never** reformat existing keys, strip comments, or break existing `include: package:flutter_lints/flutter.yaml` / `include: package:lints/recommended.yaml` (scalar or Dart 3.6+ list-form `include:`) setups. Both `petitparser_tools` (via `package:yaml_edit`) and `vscode/src/onboarding.ts` (using a lightweight comment-preserving YAML AST edit so onboarding does not even need to boot `petitparser_ide_server`) follow identical invariants:

| Existing `analysis_options.yaml` State | Exact Patching Behavior |
| :--- | :--- |
| File does not exist | Create minimal root `analysis_options.yaml` containing only the `plugins:` block. |
| Exists with `include:` (scalar or list), `analyzer:`, `linter:`, comments, no `plugins:` | Append top-level `plugins:` block at the end while preserving all existing lines, indentation, and comments verbatim. |
| Bare empty `plugins:` (null scalar) exists | Replace the null value with a YAML map containing `petitparser_analyzer_plugin` (never append a duplicate `plugins:` key). |
| Top-level `plugins:` already exists with other plugins or `dependency_overrides:` | Insert `petitparser_analyzer_plugin` as a sibling key inside `plugins:` without modifying other plugins or `dependency_overrides:`. |
| Legacy `analyzer: plugins:` exists | **Never** write under `analyzer: plugins:`; insert top-level `plugins:` and emit a clear warning explaining Dart 3.10+ top-level `plugins:` vs. legacy plugins. |
| Included file (`include:` scalar or list) already declares `petitparser_analyzer_plugin` | Detect before writing and warn the user (because `analyzer 14.7.0`'s `_applyPlugins` replaces `PluginConfiguration` wholesale per plugin name rather than deep-merging `diagnostics:`, and source-less overrides are silently ignored by `_parsePluginSource`). |
| Nested `analysis_options.yaml` exists in a member package / `test/` / `example/` without transitively including root | Warn explicitly that Dart does **not** implicitly inherit root `plugins:` across nested `analysis_options.yaml` files, and offer to add the relative root file to that nested file's `include:` list (or declare `plugins:` directly on SDKs supporting nested plugins). |
| `petitparser_analyzer_plugin` already present | Idempotent no-op (in VS Code, offer to open **`Configure Analyzer Lints`** or check for upgrades instead). |

**Automatic Analysis Server Restart (VS Code):**
- Because modifying `plugins:` in `analysis_options.yaml` does not hot-load a plugin, `vscode/src/onboarding.ts` checks `vscode.commands.getCommands(true)` for `dart.restartAnalysisServer` and invokes it immediately.
- Note that `dart.restartAnalysisServer` resolves as soon as restart is *initiated*—not after the Analysis Server's background synthetic `dart pub upgrade` completes (typically a few seconds on a cold cache, requiring network access or a warm pub cache). The notification states this honestly (*"Restarted Dart Analysis Server—resolving `petitparser_analyzer_plugin` in the background…"*), offers a direct **`Open Analyzer Diagnostics`** troubleshooting button (invoking `Dart: Open Analyzer Diagnostics` when available) if the user hits offline/SDK resolution issues, and falls back to a clear reload prompt if `dart.restartAnalysisServer` is unavailable (e.g., `Dart-Code` disabled).

### 7.4 Monorepo, Pub Workspace & Multi-Root Workspace Nuances

1. **Dart Pub Workspaces (`resolution: workspace`) & Nested `analysis_options.yaml` Shadowing:**
   - **Root `analysis_options.yaml` as the universal default:** Both the VS Code onboarding action and `petitparser_tools init` walk upward from the active file / working directory to find the enclosing `pubspec.yaml`, check for `resolution: workspace`, and continue upward until locating the workspace root `pubspec.yaml` (declaring `workspace:`)—targeting that workspace root `analysis_options.yaml` by default. This works across the entire Dart `3.10+` / Flutter `3.38+` compatibility matrix (including Dart `3.10`–`3.12` where `plugins_in_inner_options` forbids nested `plugins:`), keeps configuration centralized, and imposes near-zero overhead on non-PetitParser sibling packages thanks to `petitparser_analyzer_plugin`'s early-exit library check.
   - **Critical shadowing nuance (verified live with `dart analyze` on Dart `3.14.3`):** Dart `analysis_options.yaml` files do **not** implicitly inherit from parent `analysis_options.yaml` files. If a workspace member (e.g., `packages/app/analysis_options.yaml` containing `include: package:flutter_lints/flutter.yaml`) or a subdirectory (`test/analysis_options.yaml`, `example/analysis_options.yaml`) defines its own `analysis_options.yaml` without transitively `include:`-ing the root `analysis_options.yaml`, `petitparser_analyzer_plugin` **silently produces zero diagnostics** on that subtree even when enabled at the workspace root!
   - **Automated detection & clean remediation:** Both `vscode/src/onboarding.ts` and `petitparser_tools init` / `doctor` scan below the target root for nested `analysis_options.yaml` files covering PetitParser-using packages or subdirectories, parse their `include:` chains (both scalar and Dart 3.6+ list syntax), and if any nested file shadows the root:
     - **Recommended fix (works on all Dart 3.10+ SDKs):** Offer one-click / CLI patching to add the relative root `analysis_options.yaml` to the nested file's `include:` list (e.g., `include: [../../analysis_options.yaml, package:flutter_lints/flutter.yaml]`).
     - **Per-package override option (newer SDKs):** On Dart SDKs where `plugins_in_inner_options` was removed (`analyzer 14.7.0` / `analysis_server_plugin 0.3.23+`, verified live on Dart `3.14.3`), nested `analysis_options.yaml` files *can* declare `plugins:` or override per-package `diagnostics:` severities directly—provided the plugin's source (`version:`/`path:`/`git:`) is repeated in the nested block (since `_parsePluginSource` ignores source-less entries).
2. **Non-Workspace Multi-Package Monorepos (e.g., Melos / Independent Packages):**
   - When packages do not opt into `resolution: workspace`, each package root is an independent analysis context root.
   - VS Code scans workspace folders for packages depending on `petitparser` and offers a Multi-Select Quick Pick (pre-selecting all PetitParser package roots without the plugin); `petitparser_tools init` targets the enclosing package root by default or every PetitParser package root with `--all`.
3. **VS Code Multi-Root Workspaces (`.code-workspace`):**
   - Resolve each workspace folder's analysis context root independently rather than assuming `vscode.workspace.workspaceFolders[0]`.

### 7.5 Flutter vs. Pure Dart Nuances

- **Minimum SDK Floor (`Dart >= 3.10.0` / `Flutter >= 3.38.0`):** Both installers inspect the active Dart/Flutter SDK version—in VS Code via `Dart-Code`'s public extension API (`vscode.extensions.getExtension('Dart-Code.dart-code')?.exports.sdks` + `onSdksChanged`, falling back to `dart.sdkPath`/`dart.flutterSdkPath` settings and `PATH`), and in the CLI via `dart --version` / `flutter --version`—before mutating `analysis_options.yaml`, reporting a clear minimum-version message if the project targets an older SDK.
- **Bundled Dart SDK & `analysis_server_plugin` Lockstep Matrix:** Flutter bundles its own Dart SDK (`flutter/bin/cache/dart-sdk`), which can trail standalone Dart releases by a minor version. Because each `analysis_server_plugin` patch release pins an exact `analyzer` version (e.g., `0.3.0` pinned `analyzer: 8.2.0` on Dart 3.10 while `0.3.26` pins `analyzer: 14.7.0` on Dart 3.13+/3.14+) and each Dart/Flutter SDK sets its own `analysis_server_plugin` constraint inside the Analysis Server's synthetic plugin package, `petitparser_analyzer_plugin` must publish compatible `pub.dev` releases spanning active Dart and Flutter stable channels so a single `^0.1.0` constraint resolves cleanly via `dart pub upgrade` on both toolchains.
- **Identical Static Analysis & Zero Flutter Dependency Collisions:** `flutter analyze` and `dart analyze` execute `petitparser_analyzer_plugin` identically with no Flutter-specific YAML keys and no `pubspec.yaml` changes, completely avoiding Flutter SDK version-pin conflicts (`meta`, `collection`, `test_api`).
- **VS Code IDE Server in Flutter Projects:** `petitparser_ide_server` discovers the `dart` executable through `Dart-Code`'s `exports.sdks.dart` (automatically using Flutter's bundled Dart SDK in Flutter workspaces). All static visualizers (Railroad, Dependency Graph, Rule Inspector, Optimizer Diff) and **Static Mode Playground** work identically on Flutter projects; **Live Dart Mode** works on any pure-Dart grammar library inside a Flutter repo and degrades gracefully to Static Mode with an explicit notice when a library transitively imports `dart:ui` or `package:flutter`.

### 7.6 Team Propagation, CI & Offline / Air-Gapped Environments

- **Zero-Config Team & CI Rollout:** Once one developer commits root `analysis_options.yaml` (+ optional `.vscode/extensions.json`), every CI run (`dart analyze` / `flutter analyze`), IntelliJ / Android Studio checkout, and `dart mcp-server` session automatically enforces PetitParser rules (including any `diagnostics:` rules promoted to `error` for strict CI gating), while every VS Code teammate receives VS Code's native one-click *"Install recommended extension"* prompt. Teams using **VS Code Dev Containers / GitHub Codespaces** can additionally list `"<publisher>.petitparser-tools"` under `.devcontainer/devcontainer.json` → `customizations.vscode.extensions` for literally **zero-click** automatic installation of both surfaces.
- **CI Caching:** Standard GitHub Actions / CI pub-cache caching (`~/.pub-cache` / `$PUB_CACHE`) caches the synthetic plugin resolution automatically—no extra CI job step is required.
- **Offline / Air-Gapped & Corporate Proxy CI:** Because the Analysis Server runs `dart pub upgrade` for plugins on a cold cache, air-gapped CI environments must either pre-warm `$PUB_CACHE` in the build image (by running `dart analyze` once during image build) or point the plugin entry to an internal pub mirror via `hosted:`.
- **Supply-Chain Hygiene:** Teams can pin an exact version (`version: 0.1.2`) or a pinned `git:` `ref` in `analysis_options.yaml` instead of a caret constraint when strict reproducibility is required, and should treat `plugins:` under the same code-review trust boundary as `build_runner` or `pub` scripts because analyzer plugins execute inside the Analysis Server isolate.

### 7.7 Upgrade, Disable & Uninstall Ergonomics

1. **One-Action Clean Uninstall (`PetitParser: Remove from Project` / `petitparser_tools remove`):**
   - Removes `petitparser_analyzer_plugin` from `analysis_options.yaml`.
   - **Critical empty-`plugins:` & `dependency_overrides:` invariant:** If sibling plugins **or** a `dependency_overrides:` entry remain under `plugins:`, keep the `plugins:` map intact; if `petitparser_analyzer_plugin` was the *only* key under `plugins:`, delete the entire `plugins:` key cleanly—**never** leave a bare empty `plugins:` key (which sets `clearsExisting: true` in `analyzer 14.7.0` and silently disables every plugin inherited from `include:`).
   - Optionally removes `"<publisher>.petitparser-tools"` from `.vscode/extensions.json` (pruning the file only if empty).
   - Deletes ephemeral `.dart_tool/petitparser_ide/` runner artifacts if present.
   - Automatically triggers `dart.restartAnalysisServer` in VS Code so diagnostics clear immediately.
2. **Temporary Disable or Severity Tuning Without Uninstalling:**
   - Individual rules can be silenced per-line (`// ignore: petitparser_analyzer_plugin/<rule>`), per-file (`// ignore_for_file: ...`), or configured project-wide (`diagnostics: <rule>: false` / `ignore` / `info` / `warning` / `error`) without removing the plugin.
3. **Smooth, Independent Upgrades:**
   - **Analyzer plugin:** Caret constraints (`^0.1.0` / `^1.0.0`) pick up compatible bug fixes and improvements automatically when the Analysis Server refreshes its synthetic package; major/minor constraint updates are a single action via **`PetitParser: Upgrade Analyzer Plugin`** or `petitparser_tools upgrade` (plus Analysis Server restart).
   - **VS Code extension:** Auto-updates via Marketplace / Open VSX; cached `petitparser_ide_server` snapshots in `globalStorageUri` are keyed by `(extensionVersion, dartSdkVersion)` with automatic pruning of stale snapshots so upgrades never execute stale bytecode.
   - **Version-skew tolerance:** Because `pub.dev` and VS Code Marketplace update independently, the VS Code extension never hard-couples to a specific `petitparser_analyzer_plugin` version, and diagnostic code names / YAML keys stay stable within minor releases.

---

## 8. Monorepo Workspace Layout & Dependencies

### 8.1 Workspace Root (`PetitParserTools/pubspec.yaml`)

```yaml
name: petitparser_tools_workspace
publish_to: none

environment:
  sdk: ^3.14.0

workspace:
  - packages/petitparser_static_analysis
  - packages/petitparser_analyzer_plugin
  - packages/petitparser_ide_server
  - packages/petitparser_tools
```

### 8.2 Per-Package Dependency Footprint

| Package | Published To | Core Dependencies | Purpose |
| :--- | :---: | :--- | :--- |
| `petitparser_static_analysis` | `pub.dev` (or internal workspace lib) | `analyzer`, `collection`, `meta`, `more`, `petitparser` | Shared symbolic evaluator, `OpaqueParser`, `ParserOriginMap`, `PetitParserTypeChecker`, bucketed `Analyzer` helpers, SVG Railroad/DepGraph/Progress renderers, fused Playground runner, sample generator. **Zero** `analysis_server_plugin` or JSON-RPC imports. |
| `petitparser_analyzer_plugin` | `pub.dev` | `analysis_server_plugin` (`^0.3.26` on Dart `3.14+`, maintaining SDK-compatible pub releases across active Dart `3.10+` / Flutter `3.38+` channels), `analyzer` (`14.7.0` lockstep with `analysis_server_plugin`), `analyzer_plugin` (`0.14.20`), `meta`, `petitparser`, `petitparser_static_analysis` | Lean `lib/main.dart` plugin entrypoint, Tier 1 & Tier 2 `AnalysisRule`s, `ResolvedCorrectionProducer` quick fixes & assists. |
| `petitparser_ide_server` | Bundled in VSIX / `dart pub global` | `analyzer`, `json_rpc_2` (`^4.1.0`), `meta`, `path`, `petitparser`, `petitparser_static_analysis`, `stream_channel` (+ optional `dart_mcp` `^0.5.2` for `--mcp`) | Lazy stdio JSON-RPC server, scoped async `AnalysisContextCollection`, cancelable worker `Isolate`, warm `.dart_tool/petitparser_ide/` Live Dart runner, test-code generator, optional `--mcp` mode. |
| `petitparser_tools` | `pub.dev` (`dart pub global`) | `args`, `path`, `yaml`, `yaml_edit` (**zero** `analyzer` or `petitparser` deps; SDK floor `^3.6.0` verified standalone in CI outside the `^3.14.0` workspace lockfile) | Fast, conflict-free onboarding & lifecycle CLI (`init`, `configure`, `doctor`, `upgrade`, `remove`) with comment-preserving `analysis_options.yaml` patching, Pub Workspace root & nested-shadow discovery, and optional `.vscode/extensions.json` / editor CLI extension install. |
| `vscode/` | VS Code Marketplace / Open VSX | TypeScript + VS Code Extension API (`extensionDependencies: ["Dart-Code.dart-code"]`; minimal runtime deps, lightweight comment-preserving YAML edit, vanilla Webview JS/CSS) | One-click project onboarding (`Enable in Project`, `Configure Lints`, `Remove from Project`, auto `dart.restartAnalysisServer`), CodeLens, Productions & Rule Inspector TreeViews, 2 focused Webviews (Visualizer & Playground/Debugger), `Dart-Code` debug launcher, optional `McpServerDefinitionProvider`. |

### 8.3 Directory Structure

```text
PetitParserTools/
├── DESIGN.md                                  # This technical design document
├── pubspec.yaml                               # Dart Pub Workspace root
├── analysis_options.yaml
├── packages/
│   ├── petitparser_static_analysis/
│   │   ├── lib/
│   │   │   ├── petitparser_static_analysis.dart
│   │   │   └── src/
│   │   │       ├── type_checker.dart          # Exact Element / DartType identity checks
│   │   │       ├── symbolic/
│   │   │       │   ├── opaque_parser.dart     # Sound unknown-value placeholder Parser
│   │   │       │   ├── origin_map.dart        # ParserOriginMap (spans, refCallSites, childOrigins)
│   │   │       │   ├── evaluator.dart         # Direct AST -> Parser symbolic evaluator
│   │   │       │   ├── expression_builder.dart# Replays ExpressionBuilder onto real builder
│   │   │       │   ├── constant_eval.dart     # Thin adapter over computeConstantValue()
│   │   │       │   └── unit_cache.dart        # Expando<UnitGraphCache> per CompilationUnit
│   │   │       ├── analysis/
│   │   │       │   ├── fast_analyzer.dart     # Single-Analyzer runner, owningRuleOf, lazy RuleAnalysis
│   │   │       │   └── fast_duplicate.dart    # Bucketed O(N) duplicate detection & optimization
│   │   │       ├── visual/
│   │   │       │   ├── railroad_svg.dart      # Direct-from-Parser theme-aware Railroad SVG
│   │   │       │   ├── dependency_graph.dart  # _FastLayeredLayout, SCCs, ±hop scoping, DOT/Mermaid
│   │   │       │   └── diagnostics_svg.dart   # Extrema-downsampled Progress SVG & Heatmap HTML
│   │   │       └── runtime/
│   │   │           ├── playground.dart        # Single-pass fused callCC instrumentation & 3-stage safety
│   │   │           └── generator.dart         # Min-depth DP sample synthesis & guarded verifier
│   │   └── test/
│   ├── petitparser_analyzer_plugin/
│   │   ├── lib/
│   │   │   ├── main.dart                      # Top-level `final plugin = PetitParserPlugin();`
│   │   │   └── src/
│   │   │       ├── rules/
│   │   │       │   ├── ast/                   # Tier 1 pure resolved-AST warnings & lints
│   │   │       │   └── graph/                 # Tier 2 reflection/linter()-backed rules
│   │   │       ├── fixes/                     # ResolvedCorrectionProducer quick fixes
│   │   │       └── assists/                   # ResolvedCorrectionProducer refactorings
│   │   └── test/
│   │       ├── rules/                         # AnalysisRuleTest span + contextMessages tests
│   │       ├── fixes/                         # Quick fix before/after assertions
│   │       ├── assists/                       # Quick assist before/after assertions
│   │       └── corpus/                        # Zero-false-positive suite on 24 real grammars
│   ├── petitparser_ide_server/
│   │   ├── bin/
│   │   │   └── petitparser_ide_server.dart    # CLI entrypoint (--rpc, --mcp)
│   │   ├── lib/src/
│   │   │   ├── workspace_manager.dart         # Scoped AnalysisContextCollection + overlays
│   │   │   ├── rpc_server.dart                # JSON-RPC protocol handlers & cancellation
│   │   │   ├── worker_isolate.dart            # Killable Isolate for Playground/Optimizer/Generator
│   │   │   ├── live_runner.dart               # Warm .dart_tool/petitparser_ide/ runner manager
│   │   │   ├── test_emitter.dart              # "Save Sample as Unit Test" Dart emitter
│   │   │   └── mcp_server.dart                # Optional thin MCP tool surface
│   │   └── test/
│   └── petitparser_tools/
│       ├── bin/
│       │   └── petitparser_tools.dart         # CLI entrypoint (init, configure, doctor, upgrade, remove)
│       ├── lib/src/
│       │   ├── root_resolver.dart             # Package/workspace root & shadowing nested-options discovery
│       │   ├── options_patcher.dart           # Comment-preserving yaml_edit patcher + include/override checks
│       │   ├── vscode_helper.dart             # .vscode/extensions.json & editor CLI extension install
│       │   └── doctor.dart                    # SDK, placement, pub cache & IDE health diagnostics
│       └── test/
└── vscode/
    ├── package.json
    ├── tsconfig.json
    ├── src/
    │   ├── extension.ts                       # Lazy activation, commands, Workspace Trust gate
    │   ├── onboarding.ts                      # One-click Enable/Configure/Remove, YAML patching, server restart
    │   ├── serverClient.ts                    # Spawns/restarts/idle-stops petitparser_ide_server
    │   ├── codeLensProvider.ts                # Inline badges & quick actions
    │   ├── treeViews.ts                       # Productions & cursor-synced Rule Inspector
    │   ├── visualizerPanel.ts                 # Webview 1: Railroad, DepGraph, Optimizer Diff
    │   ├── playgroundPanel.ts                 # Webview 2: Dual-Mode Playground & Time-Travel Debugger
    │   ├── debugLauncher.ts                   # Native Dart-Code breakpoint debugging handoff
    │   └── mcpProvider.ts                     # Optional McpServerDefinitionProvider
    └── webview/
        ├── canvasController.ts                # Anchor-preserving zoom + 4px drag-pan
        ├── visualizer.ts                      # Bidirectional SVG interaction & theme bindings
        └── playground.ts                      # Lazy 6-tab Playground & time-travel scrubber
```

---

## 9. Performance, Caching, Concurrency & Security Budgets

1. **Zero-Cost Early Exit on Non-PetitParser Files:**
   - In `petitparser_analyzer_plugin`: check whether the library references `package:petitparser` before registering expression visitors or building any symbolic graph.
   - In `vscode/`: never spawn `petitparser_ide_server` until a PetitParser command/view is opened or an active `.dart` file references `package:petitparser`.
2. **One Symbolic Evaluation Per `CompilationUnit`:**
   - Cache `UnitGraphCache` (built parser graphs, single shared `Analyzer`, `linter()` results, and `ParserOriginMap`) inside an `Expando<UnitGraphCache>` keyed on the immutable resolved `CompilationUnit`. All ~18 Tier 2 rules reuse the exact same graph and `Analyzer` pass per edit.
3. **Hard Evaluation & Execution Budgets:**
   - `maxMacroDepth = 32` for parameterized `ref1`..`ref9` expansion.
   - `maxCollectionUnroll = 256` for `const` lists / collection-`for` loops.
   - `maxNodesPerGrammar = 5000` (degrade deeper helper calls to `OpaqueParser` if exceeded).
   - `maxSteps = 100,000` activation cap in Static & Live Playground (preserving partial diagnostics on abort).
   - `maxDummyNodes = 2000` and `overlapRemovalCutoff = 150` vertices in Dependency Graph layout.
4. **Opt-In Cost Control for Expensive Lints:**
   - Keep `petitparser_duplicate_parser` (even with bucketed `O(N)` grouping) and `petitparser_overlapping_choice` as opt-in lints—never enabled by default—so huge grammars remain fast and noise-free.
5. **Graceful Failure Under Churn & Isolate Cancellation:**
   - Catch `InconsistentAnalysisException` cleanly on any synchronous lookup in `petitparser_analyzer_plugin`.
   - Execute Playground/Optimizer/Generator work in a killable worker `Isolate` in `petitparser_ide_server` so rapid typing or request cancellation never blocks JSON-RPC responsiveness or leaks mutable session state.
6. **Strict Security Boundary:**
   - `petitparser_analyzer_plugin` and Static Mode **never** execute arbitrary user Dart code.
   - Live Dart Mode requires `vscode.workspace.isTrusted === true` + explicit user opt-in + hard wall-clock/step limits, and is disabled by default for MCP calls.

---

## 10. Testing & Quality Strategy

1. **Shared Core Unit Tests (`petitparser_static_analysis`, using `package:checks`):**
   - Every PetitParser combinator, `OpaqueParser` soundness invariants (never triggers false `LeftRecursion`/`NullableRepeater`/`RepeatedChoice`/`ShadowedChoice`), `ExpressionBuilder` replay (including multiple builders per block & `2 ^ -3` lower-prefix RHS), parameterized `refN` memoization & depth cap, `MapParser.hasSideEffects`, `ParserOriginMap` uniqueness across shared `SettableParser` call sites, bucketed `FastRemoveDuplicate` equivalence, direct-from-`Parser` Railroad & Dependency Graph SVGs (asserting zero inline hex colors), fused single-pass Playground (incl. recursive `activeDepth` profiling and `_StepBudgetExceeded` partial output), and min-depth DP sample generator.
2. **Analyzer Plugin Diagnostic Tests (`AnalysisRuleTest`):**
   - Exact diagnostic offset/length, severity, message clarity, and `contextMessages` for positive cases and negative cases (including unrelated classes defining `.trim()`, `.flatten()`, `.where()`, `.end()`).
3. **Quick Fix & Assist Tests (`computeFixes` / `computeAssists` harness):**
   - Exact before/after Dart source assertions plus idempotency checks (running the fix once clears the diagnostic).
4. **IDE Server & Live Runner Integration Tests (`petitparser_ide_server`):**
   - Cross-library mixin resolution (`Dart`, `Python`, `Markdown` fixture patterns), in-memory overlay edits, worker `Isolate` cancellation under runaway backtracking, warm resident Live Dart runner execution (testing real `.where`, `.map`, dynamic keyword sets, and live `Analyzer(liveParser)`), and `package:checks` vs `package:test` unit-test emission.
5. **Onboarding & Lifecycle Tests (`petitparser_tools` + `vscode/src/onboarding.ts`):**
   - Comment- and formatting-preserving `analysis_options.yaml` patching across all states: missing file, existing scalar and list-form `include:` (`flutter_lints`/`lints`), bare empty `plugins:` scalar, sibling plugins and `plugins: dependency_overrides:`, legacy `analyzer: plugins:` warning, included-file plugin collision & source-less override warning, `diagnostics:` severities (`true`/`false`/`ignore`/`info`/`warning`/`error`), idempotent re-run, and clean `remove` (verifying `dependency_overrides:` preservation AND verifying an emptied `plugins:` key is deleted completely rather than left as a null scalar that triggers `clearsExisting: true`).
   - Context-root & shadowing resolution across single Dart packages, Flutter apps, Pub Workspaces (`resolution: workspace` upward walk + detecting shadowing nested `analysis_options.yaml` files in member packages, `test/`, and `example/`), non-workspace multi-package monorepos (`--all`), and multi-root VS Code workspaces.
   - SDK floor checks (`< Dart 3.10` / `< Flutter 3.38`), standalone CI verification of `petitparser_tools` on its `^3.6.0` SDK floor, Workspace Trust gating of VS Code onboarding prompts, `.vscode/extensions.json` merge/prune, and `dart.restartAnalysisServer` / diagnostics fallback.
6. **VS Code Extension & Webview E2E Tests:**
   - One-click onboarding prompt & commands, CodeLens actions, TreeView syncing, Webview bidirectional click-to-reveal messages, Workspace Trust gating for Live Dart Mode, and `Dart-Code` debug launch configuration generation.
7. **24-Configuration Real-World Corpus Regression Suite:**
   - Run all default warning rules, opt-in lints, Railroad/Dependency Graph renderers, and Static/Live Playground smoke checks across all 24 real-world grammar configurations from `PetitParserExamples` (BibTeX, JSON, Lisp, Math, Pascal, Prolog, RegExp, Smalltalk, Tabular, URI, GEDCOM, PEG, ABNF, ANTLR4, 4-file Markdown, 7-file Dart, 6-file Python). Track:
     - **False-positive count:** target `0` on all default-on warning rules
     - **Analyzer plugin latency:** target `< 50 ms` on typical grammars, `< 250 ms` on `DartGrammarDefinition`
     - **Visual layout latency:** target `< 30 ms` for 200-rule `_FastLayeredLayout` and Railroad SVG
     - **Unhandled-exception / crash count:** `0`.

---

## 11. Phased Implementation Roadmap

### Milestone 1 (v0.1) — Workspace Scaffold, Tier 1 Analyzer Plugin & CLI Onboarding

- Initialize the `PetitParserTools` Dart Pub Workspace (`petitparser_static_analysis`, `petitparser_analyzer_plugin`, `petitparser_tools`).
- Implement `PetitParserTypeChecker`, early-exit library gating, and Tier 1 warnings & lints (`invalid_pattern`, `invalid_repeat_bounds`, `invalid_pick_or_permute_index`, `direct_call_in_grammar`, `expression_builder_misuse`, `prefer_typed_ref`, `prefer_typed_sequence`, `avoid_single_char_string`, `unoptimized_flatten`, `missing_end_on_start`, `avoid_dynamic_parser_type`, syntactic `character_repeater`).
- Ship core `acrossSingleFile` / `singleLocation` fixes and high-frequency assists (`toSequenceParser` ↔ `seqN`, `|` ↔ `toChoiceParser`, wrap/unwrap combinators, `.plus().flatten()` ↔ `.plusString()`).
- Ship `petitparser_tools` CLI (`init`, `doctor`, `remove`, comment-preserving `yaml_edit` patching, Pub Workspace root & shadowing nested `analysis_options.yaml` discovery, `.vscode/extensions.json` support) so any Dart 3.10+ / Flutter 3.38+ project can adopt the plugin in one command from day one.
- **Value:** Immediate CI and IDE wins with zero symbolic evaluator complexity and zero manual YAML editing.

### Milestone 2 (v0.2) — Symbolic Core & Tier 2 Crash/Correctness Warnings

- Implement `OpaqueParser`, `ParserOriginMap`, `SymbolicParserEvaluator` (local bindings, `computeConstantValue()`, `GrammarDefinition` + same-file/`part` mixins, `ExpressionBuilder` replay, plain `undefined()`/`set()`/`resolve()`), `Expando<UnitGraphCache>`, and single-`Analyzer` helpers (`owningRuleOf`, `resolvedSet`).
- Ship all correctness graph warnings with clickable `contextMessages`: `left_recursion`, `nullable_repeater`, `unresolved_settable`, `unnecessary_resolvable`, `unreachable_choice`, `shadowed_choice`, `repeated_choice`, `nullable_limit`, `nullable_lookahead`, `unreachable_optional`.

### Milestone 3 (v0.3) — Graph Performance Lints, Production Assists & VS Code Visualizer MVP

- Ship remaining graph lints (`unused_production`, `unnecessary_flatten`, `nested_choice`, `unmerged_character_choice`, `merge_string_sequence`, `unused_result`, `redundant_skip_or_trim`, bucketed `duplicate_parser`, `overlapping_choice`), graph quick fixes, and production assists (Extract production with auto-`refN`, Inline non-recursive production, Swap choice branch, Scaffold `GrammarDefinition`).
- Build direct-from-`Parser` theme-aware Railroad SVG, `_FastLayeredLayout` Dependency Graph (`±1`/`±2`/All scope, SCC cycles, DOT/Mermaid export), Optimizer Diff, and lazy `RuleAnalysis` in `petitparser_static_analysis`.
- Ship `petitparser_ide_server` (lazy startup, scoped `AnalysisContextCollection`, async cross-library mixins, in-memory overlays, idle shutdown, cancelable worker `Isolate`) + `vscode/` MVP (one-click **`Enable in Project`** / **`Configure Analyzer Lints`** / **`Remove from Project`** onboarding with automatic `dart.restartAnalysisServer`, CodeLens, Productions & Rule Inspector TreeViews, Grammar Visualizer Webview, and Static Mode Playground).

### Milestone 4 (v0.4) — Live Dart Mode, Two-Level Debugger, Sample Generator & Optional MCP

- Implement warm resident Live Dart runner in `.dart_tool/petitparser_ide/` (strictly gated behind Workspace Trust + opt-in setting) with live `Analyzer(liveParser)` reflection and real AST previews.
- Add Two-Level Debugger: Webview time-travel step scrubber with Dart editor decorations + one-click native `Dart-Code` breakpoint debugging (`vscode.debug.startDebugging`).
- Add min-depth DP Sample Generator, "Save Sample as Unit Test" (`package:checks` / `package:test` auto-detection), and optional `--mcp` mode registered via `McpServerDefinitionProvider`.

### Milestone 5 (v1.0) — Corpus Validation, Polish & Release

- Evaluate guarded synchronous cross-library mixin resolution (`session.getParsedUnit(path)`) inside `petitparser_analyzer_plugin` vs. conservative `OpaqueParser` default.
- Complete zero-false-positive audit, latency/memory benchmarks across all 24 real-world grammar configurations, and upstream `package:petitparser` reflection improvements (`LinterIssue` structured metadata + bucketed duplicate detection).
- Finalize packaging (`pub.dev` for `petitparser_analyzer_plugin` & `petitparser_tools`, VS Code Marketplace / Open VSX for `vscode/` with cached snapshot or native AOT distribution), validate multi-SDK compatibility across active Dart `3.10+` and Flutter `3.38+` stable channels, ship `petitparser_tools upgrade` / `configure`, and add the one-click `vscode:extension/...` badge and single-action onboarding guide to `package:petitparser`'s README.

---

## 12. Open Questions & Pre-Implementation Spikes

1. **Pin & compile-check `analyzer_testing` + fix/assist test harness for Dart `^3.14.0`:**
   - Verified locally against Dart `3.14.3`: `analysis_server_plugin 0.3.26` pins `analyzer: 14.7.0` and `analyzer_plugin: 0.14.20`, exposes `Plugin`, `PluginRegistry`, `ResolvedCorrectionProducer`, `CorrectionApplicability` (`singleLocation` / `acrossSingleFile`), `AnalysisRule` / `MultiAnalysisRule`, `RuleContext.allUnits`, and `LibraryElement.session` (`getParsedUnit` sync, `getResolvedLibrary` async). Run a minimal spike package inside `PetitParserTools` to pin `analyzer_testing` / `test_reflective_loader` and verify how fix & assist tests are structured cleanly (e.g., whether `analyzer_testing` exports fix/assist base classes or requires a thin helper over `computeFixes`/`computeAssists`).
2. **Upstream `package:petitparser` reflection synergies:**
   - Decide whether to land structured `LinterIssue` metadata (`relatedParsers`, branch indices) and bucketed `O(N)` `DuplicateParser`/`RemoveDuplicate` upstream in `package:petitparser` before Milestone 2/3, or shim them temporarily in `petitparser_static_analysis`.
3. **`petitparser_ide_server` memory & incremental overlay latency:**
   - Benchmark a scoped `AnalysisContextCollection` + `OverlayResourceProvider` on 7-file `DartGrammarDefinition` to confirm memory overhead and keystroke-to-SVG latency stay within budget (`< 150 ms`).
4. **Warm resident Live Dart runner reload & `Dart-Code` debug handoff:**
   - Prototype generating `.dart_tool/petitparser_ide/runner.dart`, handling non-zero-arg `GrammarDefinition` constructors cleanly (e.g., offering a quick-pick or config for constructor args), and verifying seamless `vscode.debug.startDebugging` breakpoint hits inside user `.map`/`.where` lambdas.
5. **Cross-library mixin default in `petitparser_analyzer_plugin`:**
   - Decide whether synchronous `session.getParsedUnit(path)` is rock-solid under heavy editor churn or whether `petitparser_analyzer_plugin` should keep cross-library mixins as `OpaqueParser` by default (relying on `petitparser_ide_server` for full cross-file visual/interactive analysis).
6. **Distribution, Rule Naming, Onboarding & Multi-SDK Compatibility:**
   - Confirm final public names (`petitparser_analyzer_plugin` vs. `petitparser_lint`, `petitparser_tools` vs. `petitparser_cli` on `pub.dev`, and VS Code Marketplace publisher/extension ID for `.vscode/extensions.json` and `vscode:extension/...` deep links).
   - Decide whether rule codes should drop the `petitparser_` prefix (e.g., `left_recursion` instead of `petitparser_left_recursion`) since `analysis_server_plugin` already namespaces rules under `plugins: petitparser_analyzer_plugin: diagnostics:` and `// ignore: petitparser_analyzer_plugin/<rule>`.
   - Confirm whether `vscode/src/onboarding.ts` performs comment-preserving `analysis_options.yaml` patching directly in TypeScript (via a small YAML CST/AST library so one-click onboarding runs instantly without spawning `petitparser_ide_server`) or invokes a fast non-analyzer subcommand.
   - Verify in a live VS Code + `Dart-Code` window: `Dart-Code`'s public `exports.sdks` / `onSdksChanged` API, the exact `Dart: Open Analyzer Diagnostics` command ID, and user-facing feedback when `dart.restartAnalysisServer` triggers a cold or offline synthetic `dart pub upgrade`.
   - Verify the exact `analysis_server_plugin` constraint matrix across active Dart (`3.10`–`3.14+`) and Flutter (`3.38`–`3.50+`) stable channels so `petitparser_tools init` and VS Code onboarding emit a version constraint that resolves reliably across both Dart and Flutter toolchains.
   - Confirm whether Phase 1 VSIX uses cached workspace-SDK snapshots before adding multi-OS AOT binary builds.
