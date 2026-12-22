import 'package:analyzer/dart/ast/ast.dart';

import 'graph_linter.dart';
import 'symbolic_evaluator.dart';

/// Shared per-library/per-unit cache storing the symbolically evaluated parser
/// graphs and Tier 2 correctness diagnostics inside an [Expando] keyed on the
/// immutable resolved [CompilationUnit].
///
/// All Tier 2 rules in `petitparser_analyzer_plugin` query
/// [UnitGraphCache.forUnit] so symbolic evaluation and single-`Analyzer`
/// fixpoint computation execute **once per edit**, rather than once per rule or
/// once per `part` file.
final class UnitGraphCache {
  UnitGraphCache._({
    required this.evaluation,
    required this.issues,
    required this.issuesByKind,
  });

  static final Expando<UnitGraphCache> _cache = Expando<UnitGraphCache>(
    'petitparser_unit_graph_cache',
  );

  /// Full symbolic evaluation result (grammars, standalone parsers, origins).
  final SymbolicEvaluationResult evaluation;

  /// All deduplicated Tier 2 correctness issues across the cached library.
  final List<GraphIssue> issues;

  /// Issues indexed by [GraphIssueKind] for `O(1)` rule lookup.
  final Map<GraphIssueKind, List<GraphIssue>> issuesByKind;

  /// Returns (computing and caching on first access) the [UnitGraphCache] for
  /// [cacheKeyUnit].
  ///
  /// When analyzing a multi-part library, pass the library's defining
  /// [CompilationUnit] as [cacheKeyUnit] and all library units as [allUnits] so
  /// all `part` files share a single evaluation pass.
  static UnitGraphCache forUnit(
    CompilationUnit cacheKeyUnit, {
    Iterable<CompilationUnit>? allUnits,
  }) {
    final existing = _cache[cacheKeyUnit];
    if (existing != null) return existing;

    final evaluation = SymbolicParserEvaluator.evaluate(
      cacheKeyUnit,
      allUnits: allUnits,
    );
    final issues = GraphCorrectnessLinter.lint(evaluation);
    final byKind = <GraphIssueKind, List<GraphIssue>>{};
    for (final issue in issues) {
      (byKind[issue.kind] ??= []).add(issue);
    }

    final entry = UnitGraphCache._(
      evaluation: evaluation,
      issues: List.unmodifiable(issues),
      issuesByKind: {
        for (final e in byKind.entries) e.key: List.unmodifiable(e.value),
      },
    );
    _cache[cacheKeyUnit] = entry;
    return entry;
  }

  /// Returns all issues of [kind], optionally filtered to those whose primary
  /// span resides in [filePath].
  List<GraphIssue> issuesFor(GraphIssueKind kind, {String? filePath}) {
    final matching = issuesByKind[kind];
    if (matching == null || matching.isEmpty) return const [];
    if (filePath == null) return matching;
    return [
      for (final issue in matching)
        if (issue.primarySpan?.filePath == filePath) issue,
    ];
  }
}
