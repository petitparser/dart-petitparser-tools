import 'package:analyzer/dart/ast/ast.dart';
import 'package:meta/meta.dart';
import 'package:petitparser/reflection.dart';

import 'graph_linter.dart';
import 'symbolic_evaluator.dart';

/// Shared per-library/per-unit cache storing the symbolically evaluated parser
/// graphs, single-`Analyzer` reflection state, and tiered Tier 2 diagnostics
/// inside an [Expando] keyed on the immutable resolved [CompilationUnit].
///
/// All Tier 2 rules in `petitparser_tools` query
/// [UnitGraphCache.forUnit] so symbolic evaluation and single-`Analyzer`
/// fixpoint computation execute **once per edit**, while opt-in performance and
/// expensive lints (`duplicate_parser`, `overlapping_choice`) compute **lazily
/// on demand** only when explicitly queried.
@internal
final class UnitGraphCache {
  UnitGraphCache._({
    required this.evaluation,
    required this.grammarAnalyses,
    required this.standaloneAnalyzers,
    required this.issues,
    required Map<GraphIssueKind, List<GraphIssue>> warningIssuesByKind,
  }) : _issuesByKind = warningIssuesByKind;

  static final Expando<UnitGraphCache> _cache = Expando<UnitGraphCache>(
    'petitparser_unit_graph_cache',
  );

  /// Full symbolic evaluation result (grammars, standalone parsers, origins).
  final SymbolicEvaluationResult evaluation;

  /// Shared single-`Analyzer` reflection state per evaluated grammar.
  final Map<EvaluatedGrammar, GrammarGraphAnalysis> grammarAnalyses;

  /// Shared `Analyzer` per evaluated standalone parser.
  final Map<EvaluatedStandaloneParser, Analyzer> standaloneAnalyzers;

  /// All deduplicated default-on Tier 2 warning issues across the cached
  /// library.
  final List<GraphIssue> issues;

  final Map<GraphIssueKind, List<GraphIssue>> _issuesByKind;
  bool _performanceLintsComputed = false;
  bool _duplicateLintComputed = false;
  bool _overlappingLintComputed = false;

  /// Warning issues indexed by [GraphIssueKind] (plus any lazily computed lint
  /// kinds already requested).
  Map<GraphIssueKind, List<GraphIssue>> get issuesByKind =>
      Map.unmodifiable(_issuesByKind);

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
    final grammarAnalyses = <EvaluatedGrammar, GrammarGraphAnalysis>{
      for (final grammar in evaluation.grammars)
        grammar: GrammarGraphAnalysis.build(grammar),
    };
    final standaloneAnalyzers = <EvaluatedStandaloneParser, Analyzer>{
      for (final standalone in evaluation.standaloneParsers)
        standalone: Analyzer(standalone.parser),
    };

    final issues = GraphCorrectnessLinter.lint(
      evaluation,
      grammarAnalyses: grammarAnalyses,
      standaloneAnalyzers: standaloneAnalyzers,
    );
    final byKind = <GraphIssueKind, List<GraphIssue>>{};
    for (final issue in issues) {
      (byKind[issue.kind] ??= []).add(issue);
    }

    final entry = UnitGraphCache._(
      evaluation: evaluation,
      grammarAnalyses: Map.unmodifiable(grammarAnalyses),
      standaloneAnalyzers: Map.unmodifiable(standaloneAnalyzers),
      issues: List.unmodifiable(issues),
      warningIssuesByKind: {
        for (final e in byKind.entries) e.key: List.unmodifiable(e.value),
      },
    );
    _cache[cacheKeyUnit] = entry;
    return entry;
  }

  /// Returns all issues of [kind], optionally filtered to those whose primary
  /// span resides in [filePath].
  ///
  /// Opt-in lint tiers are computed lazily on first access for that tier/kind.
  List<GraphIssue> issuesFor(GraphIssueKind kind, {String? filePath}) {
    _ensureComputed(kind);
    final matching = _issuesByKind[kind];
    if (matching == null || matching.isEmpty) return const [];
    if (filePath == null) return matching;
    return [
      for (final issue in matching)
        if (issue.primarySpan?.filePath == filePath) issue,
    ];
  }

  void _ensureComputed(GraphIssueKind kind) {
    switch (kind.tier) {
      case GraphIssueTier.warning:
        return;
      case GraphIssueTier.lint:
        if (_performanceLintsComputed) return;
        _performanceLintsComputed = true;
        _storeIssues(
          GraphCorrectnessLinter.lintPerformance(
            evaluation,
            grammarAnalyses: grammarAnalyses,
            standaloneAnalyzers: standaloneAnalyzers,
          ),
        );
      case GraphIssueTier.expensiveLint:
        if (kind == GraphIssueKind.duplicateParser) {
          if (_duplicateLintComputed) return;
          _duplicateLintComputed = true;
          _storeIssues(
            GraphCorrectnessLinter.lintDuplicates(
              evaluation,
              grammarAnalyses: grammarAnalyses,
              standaloneAnalyzers: standaloneAnalyzers,
            ),
          );
        } else if (kind == GraphIssueKind.overlappingChoice) {
          if (_overlappingLintComputed) return;
          _overlappingLintComputed = true;
          _storeIssues(
            GraphCorrectnessLinter.lintOverlappingChoices(
              evaluation,
              grammarAnalyses: grammarAnalyses,
              standaloneAnalyzers: standaloneAnalyzers,
            ),
          );
        }
    }
  }

  void _storeIssues(List<GraphIssue> computed) {
    final grouped = <GraphIssueKind, List<GraphIssue>>{};
    for (final issue in computed) {
      (grouped[issue.kind] ??= []).add(issue);
    }
    for (final entry in grouped.entries) {
      _issuesByKind[entry.key] = List.unmodifiable(entry.value);
    }
  }
}
