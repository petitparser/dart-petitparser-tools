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
- `GraphCorrectnessLinter`: All 10 Tier 2 correctness checks emitting structured `GraphIssue`s with exact primary spans and clickable secondary `GraphRelatedLocation`s.
- `UnitGraphCache`: `Expando<UnitGraphCache>` keyed on the library's defining `CompilationUnit` so all Tier 2 rules and `part` files share one evaluation and `Analyzer` pass per edit.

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
