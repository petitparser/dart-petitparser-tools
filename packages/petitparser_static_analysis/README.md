# petitparser_static_analysis

Shared pure-Dart static analysis core for PetitParser tooling. Zero `analysis_server_plugin` or IDE dependencies.

## Core Surface

### Tier 1 — Resolved-AST Utilities
- `PetitParserTypeChecker`: Resolved `Element` and `DartType` checks for `package:petitparser`, including fast `usesPetitParser(LibraryElement)` early-exit gating (supporting direct, aliased, and re-exported barrel imports) and `importPrefixFor(...)`.
- `ConstantEval`: Pure public-API constant evaluation over resolved analyzer AST nodes (`String`, `int`, `bool`, `null`, `List<int>`).
- `PatternValidator`: Static validator for `pattern(...)`, `range(...)`, and `char(...)` arguments (empty patterns, reversed ranges, ambiguous middle dashes, duplicate/covered characters, invalid lengths, and `unicode: true` handling).

### Tier 2 — Symbolic Direct-to-`Parser` Evaluation & Graph Analysis
- `OpaqueParser`: Sound placeholder `Parser<Object?>` for dynamic/external expressions (non-nullable in `Analyzer`, unique per-site identity in `isEqualTo`, non-subsuming in `shadowed_choice`).
- `ParserOriginMap`: Collision-free side-table attributing evaluated `Parser` nodes, evaluator-owned production `LabelParser` boundary wrappers (checked by object identity so user `.labeled(...)` calls never hijack attribution), `refN(...)` call sites, and parent→child argument edges back to exact UTF-16 `AstSpan`s.
- `SymbolicParserEvaluator`: Direct replay of resolved Dart ASTs (`GrammarDefinition` subclasses, same-file & `part`-file mixins, `ref0`..`ref9` including `ref0(super.rule)` and depth-capped parameterized macros, `ExpressionBuilder` replay, and standalone `undefined()`/`.set()`/`resolve()` parsers) onto live `package:petitparser` `Parser` instances under hard evaluation budgets (`EvaluationBudgets`).
- `GrammarGraphAnalysis`: Single-`Analyzer` wrapper over `start()` with on-demand scoped `Analyzer`s for unreachable/mixin rules and boundary-aware `owningRuleOf`.
- `GraphCorrectnessLinter`: All 11 default-on Tier 2 graph warnings (including `unused_production`), 6 fast opt-in graph lints, and 2 lazy opt-in graph lints (`duplicate_parser`, `overlapping_choice`) emitting structured `GraphIssue`s with exact primary spans and clickable secondary `GraphRelatedLocation`s.
- `DuplicateParserBucketIndex` & `FastRemoveDuplicate`: Shallow structural bucket grouping cached per `Analyzer` via `Expando`, giving `O(N)` duplicate detection and optimization (~15–20× speedup on large grammars) with exact `isEqualTo` equivalence.
- `UnitGraphCache`: `Expando<UnitGraphCache>` keyed on the library's defining `CompilationUnit` so all Tier 2 rules and `part` files share one evaluation and `Analyzer` pass per edit, with lazy on-demand computation for opt-in and expensive lint tiers.

### Visual & Introspection Engines (Direct-from-`Parser`, Theme-Aware)
- `RuleAnalysis`: Tiered lazy rule inspector separating lightweight CodeLens/TreeView queries (`isRuleNullable`, `isReachableFromStart`, `isCyclic`, `directCallees`, `directCallers`, `hasOpaque`) from on-demand attributed `firstSet`/`followSet` computation, with explicit structured errors for parameterized macros and missing rule names.
- `OptimizerDiff`: Label-preserving optimization diff on a cloned parser graph using `FastRemoveDuplicate` and behavioral probing of `allOptimizerRules` (zero `runtimeType.toString()`), reporting node-count deltas, per-rule summaries, and rewrites with Dart `AstSpan`s.
- `RailroadSvgRenderer`: Direct-from-`Parser` compositional Railroad SVG renderer stopping at identity-checked production boundaries (`data-rule`, `data-origin-id`), deduplicated `<style>`, and zero inline hex colors (`--pp-*` CSS variables with light fallbacks).
- `DependencyGraphModel` & `FastLayeredLayout`: Rule dependency graph with Tarjan SCC cycle detection (`package:more/graph.dart`), `±1`/`±2`/All neighborhood focus scoping, scalable `FastLayeredLayout` (`maxDummyNodes = 2000`, `6`/`12` barycenter sweeps, `overlapRemovalCutoff = 150`) alongside `stress`/`tree`/`radial` layouts, theme-aware SVGs with namespaced `<marker>` IDs, plus Graphviz DOT and Mermaid exporters.

### Static Mode Playground, Sample Generation & Program-Wide Discovery
- `StaticPlaygroundRunner` & `CompiledStaticPlayground`: Single-pass fused `callCC` instrumentation with swappable session slots and a 3-stage safety pipeline (Stage 1 static fatal-lint gate blocking `left_recursion`/`nullable_repeater`, Stage 2 step-budgeted instrumented pass preserving partial diagnostics on abort, Stage 3 clean uninstrumented timing pass), producing Result (full vs. partial match), collapsible Trace tree, leaf-level farthest-failure Diagnose stacks, recursive `activeDepth == 0` inclusive Profile, Backtrack hotspots + coalesced Input Heatmap runs, extrema-downsampled Progress timeline + scrubbable theme-aware Progress SVG, and chronological time-travel `PlaygroundDebugStep` streams (`maxDebugSteps`, default `20000`).
- `SampleGenerator`: Direct-from-`Parser` min-depth DP sample synthesizer with Tarjan SCC cycle detection (`package:more/graph.dart`), character-predicate subtraction for `!endChar any` and `LimitedRepeatingParser`, bounded lookahead retries, call-depth/step-guarded verification, and explicit `OpaqueParser` vs. uninhabited diagnostics.
- `UnitTestEmitter`: Pure-Dart unit-test emitter for "Save Sample as Unit Test" with automatic `package:checks` vs. `package:test` detection from `pubspec.yaml`, lossless Dart string escaping, and AST-guided minimal surgical edits for appending into existing `group(...)` or `main()` blocks.
- `ParserDiscovery`: Discovers all independent and inline-instantiated parsers across one or more libraries (`GrammarDefinition`s, mixins, top-level/class parsers, local variables, loops, closures, `.parse()` / `.build()` calls), resolves intra-file and cross-file dependencies, groups independent `ParserCluster`s, and produces categorized correctness/performance/architecture/verification recommendations.

## Structured Graph Checks over `Analyzer`: Why & How to Update

### Why we built thin structured checks directly over `Analyzer`

As of `package:petitparser` `7.3.0`, `LinterIssue` in `package:petitparser/reflection.dart` only carries `(rule, parser, description)`—branch indices, cycle hops, and related parsers are interpolated into human-readable English strings. Calling `linter()` and regex-parsing `LinterIssue.description` would be fragile against wording changes and still cannot recover exact child indices or related `Parser` references for multi-location IDE diagnostics (`contextMessages`).

Instead, `GraphCorrectnessLinter` (`lib/src/graph_linter.dart`) runs thin structured checks directly over a single shared `package:petitparser` `Analyzer` instance using only public `package:petitparser` APIs (zero `implementation_imports`). This yields:
- Exact `primaryChildIndex`, `relatedParsers`, and `relatedLocations` with zero string parsing.
- Single-`Analyzer` reuse per evaluated graph instead of allocating a new `Analyzer` per rule.
- Clean SCC cycle deduplication for `left_recursion` and reachability-bounded choice analysis.

### How to update once `package:petitparser` adds structured `LinterIssue` metadata

When upstream `package:petitparser` adds structured metadata to `LinterIssue` (e.g., `relatedParsers`, branch indices, and cycle members) and exports it from `package:petitparser/reflection.dart`:

1. Bump the `petitparser` constraint in `packages/petitparser_static_analysis/pubspec.yaml`.
2. In `packages/petitparser_static_analysis/lib/src/graph_linter.dart`, replace the per-rule check methods (`_checkLeftRecursion`, `_checkNullableRepeater`, `_checkChoiceRules`, `_checkNullableLimit`, `_checkNullableLookahead`, `_checkUnreachableOptional`, etc.) with thin adapters invoking each upstream `LinterRule.run(analyzer, parser, ...)` and reading the structured fields directly from `LinterIssue`.
3. Keep `GraphIssue`, `GraphIssueKind`, and `GraphRelatedLocation` unchanged—`petitparser_analyzer_plugin` and `petitparser_ide_server` consume only those types and require no downstream changes.
4. Run `dart test packages/petitparser_static_analysis packages/petitparser_analyzer_plugin` to verify identical spans, `contextMessages`, and `OpaqueParser` soundness invariants.
