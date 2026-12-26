import 'package:meta/meta.dart';
import 'package:petitparser/petitparser.dart';
import 'package:petitparser/reflection.dart';

import 'opaque_parser.dart';
import 'parser_origin_map.dart';
import 'symbolic_evaluator.dart';

/// Execution cost & default-severity tier for a [GraphIssueKind].
enum GraphIssueTier {
  /// Default-on correctness warning (runs eagerly per unit).
  warning,

  /// Fast opt-in performance/style lint (computed lazily when queried).
  lint,

  /// Potentially expensive opt-in lint (computed lazily per kind when queried).
  expensiveLint,
}

/// Classification of Tier 2 graph warnings and lints backed by
/// `package:petitparser`'s [Analyzer].
enum GraphIssueKind {
  // Default-on correctness warnings.
  leftRecursion('left_recursion', GraphIssueTier.warning),
  nullableRepeater('nullable_repeater', GraphIssueTier.warning),
  unresolvedSettable('unresolved_settable', GraphIssueTier.warning),
  unnecessaryResolvable('unnecessary_resolvable', GraphIssueTier.warning),
  unreachableChoice('unreachable_choice', GraphIssueTier.warning),
  shadowedChoice('shadowed_choice', GraphIssueTier.warning),
  repeatedChoice('repeated_choice', GraphIssueTier.warning),
  nullableLimit('nullable_limit', GraphIssueTier.warning),
  nullableLookahead('nullable_lookahead', GraphIssueTier.warning),
  unreachableOptional('unreachable_optional', GraphIssueTier.warning),
  unusedParser('unused_parser', GraphIssueTier.warning),

  // Fast opt-in graph lints.
  unnecessaryFlatten('unnecessary_flatten', GraphIssueTier.lint),
  nestedChoice('nested_choice', GraphIssueTier.lint),
  unmergedCharacterChoice('unmerged_character_choice', GraphIssueTier.lint),
  mergeStringSequence('merge_string_sequence', GraphIssueTier.lint),
  unusedResult('unused_result', GraphIssueTier.lint),
  redundantSkipOrTrim('redundant_skip_or_trim', GraphIssueTier.lint),

  // Opt-in lazy/expensive graph lints.
  duplicateParser('duplicate_parser', GraphIssueTier.expensiveLint),
  overlappingChoice('overlapping_choice', GraphIssueTier.expensiveLint);

  const GraphIssueKind(this.ruleName, this.tier);

  /// Unprefixed diagnostic code name registered in `petitparser_tools`
  /// (namespaced by `analysis_server_plugin` as
  /// `petitparser_tools/<ruleName>`).
  final String ruleName;

  /// Execution tier controlling eager vs. lazy evaluation in `UnitGraphCache`.
  final GraphIssueTier tier;
}

/// Secondary clickable source location attached to a [GraphIssue] (surfaced as
/// `DiagnosticMessage` `contextMessages` in `petitparser_tools`).
final class GraphRelatedLocation {
  const GraphRelatedLocation({required this.span, required this.message});

  final AstSpan span;
  final String message;

  @override
  bool operator ==(Object other) =>
      other is GraphRelatedLocation &&
      span == other.span &&
      message == other.message;

  @override
  int get hashCode => Object.hash(span, message);
}

/// A structured graph-level diagnostic emitted by [GraphCorrectnessLinter].
final class GraphIssue {
  const GraphIssue({
    required this.kind,
    required this.parser,
    required this.message,
    this.primarySpan,
    this.owningRule,
    this.primaryChildIndex,
    this.relatedParsers = const [],
    this.relatedLocations = const [],
  });

  /// Diagnostic kind (`left_recursion`, `shadowed_choice`, etc.).
  final GraphIssueKind kind;

  /// Primary offending [Parser] node in the evaluated graph.
  final Parser<Object?> parser;

  /// Concise, user-facing problem message.
  final String message;

  /// Primary Dart source span to highlight.
  final AstSpan? primarySpan;

  /// Owning parser [RuleKey], if inside a `GrammarDefinition` or mixin.
  final RuleKey? owningRule;

  /// Offending child index (for `ChoiceParser` / `LimitedRepeatingParser`), or
  /// `null` when the issue applies to [parser] directly.
  final int? primaryChildIndex;

  /// Related [Parser] nodes involved in the issue (e.g., shadowing branch,
  /// cycle members, nullable delegate).
  final List<Parser<Object?>> relatedParsers;

  /// Clickable secondary source spans (`contextMessages`).
  final List<GraphRelatedLocation> relatedLocations;
}

/// Single-`Analyzer` reflection wrapper over an [EvaluatedGrammar], providing
/// boundary-aware [owningRuleOf] attribution and on-demand scoped [Analyzer]s
/// for unreachable or mixin rules.
final class GrammarGraphAnalysis {
  GrammarGraphAnalysis._({
    required this.grammar,
    required this.startAnalyzer,
    required this.scopedAnalyzers,
    required this.ownerByParser,
    required this._syntheticScopedRoot,
  });

  /// Builds single-`Analyzer` reflection state for [grammar]:
  /// - One primary [Analyzer] rooted at `start()` (when present).
  /// - One shared order-independent scoped [Analyzer] covering all rules not
  ///   reachable from `start()` (or all rules in a `mixin ... on
  ///   GrammarDefinition`).
  /// - Boundary-aware rule ownership stopping at evaluator-owned
  ///   [ParserOriginMap.ruleWrappers] so user `.labeled(...)` calls never hijack
  ///   attribution and shared callees are attributed to their true defining rule.
  factory GrammarGraphAnalysis.build(EvaluatedGrammar grammar) {
    final startParser = grammar.startParser;
    final startAnalyzer = startParser == null ? null : Analyzer(startParser);
    final reachedFromStart = Set<Parser<dynamic>>.identity();
    if (startAnalyzer != null) {
      reachedFromStart.addAll(startAnalyzer.parsers);
    }

    final uncoveredEntries = <MapEntry<RuleKey, LabeledParser<Object?>>>[
      for (final entry in grammar.rules.entries)
        if (startAnalyzer == null || !reachedFromStart.contains(entry.value))
          entry,
    ];

    final scopedAnalyzers = <RuleKey, Analyzer>{};
    Parser<Object?>? syntheticScopedRoot;
    if (uncoveredEntries.length == 1) {
      final only = uncoveredEntries.single;
      scopedAnalyzers[only.key] = Analyzer(only.value);
    } else if (uncoveredEntries.length > 1) {
      // Combine all uncovered roots under one synthetic ChoiceParser so
      // `followSet` reflects all callers regardless of declaration order and
      // at most one scoped `Analyzer` is constructed per grammar/mixin.
      final syntheticRoot = ChoiceParser<Object?>([
        for (final entry in uncoveredEntries) entry.value,
      ]);
      syntheticScopedRoot = syntheticRoot;
      final scopedAnalyzer = Analyzer(syntheticRoot);
      for (final entry in uncoveredEntries) {
        scopedAnalyzers[entry.key] = scopedAnalyzer;
      }
    }

    final ownerByParser = _computeRuleOwnership(grammar);
    return GrammarGraphAnalysis._(
      grammar: grammar,
      startAnalyzer: startAnalyzer,
      scopedAnalyzers: scopedAnalyzers,
      ownerByParser: ownerByParser,
      syntheticScopedRoot: syntheticScopedRoot,
    );
  }

  /// Evaluated grammar this analysis covers.
  final EvaluatedGrammar grammar;

  /// Shared [Analyzer] rooted at `start()`, or `null` if the grammar has no
  /// `start()` parser (e.g. a mixin or abstract base class).
  final Analyzer? startAnalyzer;

  /// On-demand scoped [Analyzer]s for rules not covered by [startAnalyzer].
  final Map<RuleKey, Analyzer> scopedAnalyzers;

  /// Identity map from each evaluated [Parser] node to its owning [RuleKey].
  final Map<Parser<Object?>, RuleKey> ownerByParser;

  final Parser<Object?>? _syntheticScopedRoot;

  /// Returns `true` if [parser] is the internal synthetic container joining
  /// multiple uncovered roots for scoped analysis.
  @internal
  bool isSyntheticRoot(Parser<Object?> parser) =>
      identical(parser, _syntheticScopedRoot);

  /// Returns the true defining [RuleKey] that owns [parser] (walking stops at
  /// evaluator-owned [ParserOriginMap.ruleWrappers] boundaries).
  RuleKey? owningRuleOf(Parser<Object?> parser) => ownerByParser[parser];

  /// Returns the [Analyzer] covering [ruleKey] (reusing [startAnalyzer] when
  /// reachable from `start()`).
  Analyzer? analyzerForRule(RuleKey ruleKey) {
    final wrapper = grammar.rules[ruleKey];
    if (wrapper == null) return null;
    if (startAnalyzer != null && startAnalyzer!.parsers.contains(wrapper)) {
      return startAnalyzer;
    }
    return scopedAnalyzers[ruleKey];
  }

  /// All distinct [Analyzer] instances needed to inspect every rule in
  /// [grammar].
  Iterable<Analyzer> get allAnalyzers sync* {
    if (startAnalyzer != null) yield startAnalyzer!;
    final seen = Set<Analyzer>.identity();
    for (final analyzer in scopedAnalyzers.values) {
      if (seen.add(analyzer)) yield analyzer;
    }
  }

  static Map<Parser<dynamic>, RuleKey> _computeRuleOwnership(
    EvaluatedGrammar grammar,
  ) {
    final owners = Map<Parser<dynamic>, RuleKey>.identity();
    final wrappers = grammar.origins.ruleWrappers;

    for (final entry in grammar.rules.entries) {
      final key = entry.key;
      final wrapper = entry.value;
      owners[wrapper] = key;

      final visited = Set<Parser<dynamic>>.identity()..add(wrapper);
      final stack = <Parser<dynamic>>[...wrapper.children];
      while (stack.isNotEmpty) {
        final current = stack.removeLast();
        // Stop at nested parser boundaries (checked by exact wrapper
        // identity, never by `.label` string).
        if (current is LabeledParser && wrappers.contains(current)) {
          continue;
        }
        if (!visited.add(current)) continue;
        owners.putIfAbsent(current, () => key);
        stack.addAll(current.children);
      }
    }

    return owners;
  }
}

/// Structured Tier 2 graph warnings and lints adapting exported
/// `package:petitparser/reflection.dart` [LinterRule]s onto exact AST spans,
/// clickable `contextMessages`, and static-evaluator guards
/// (`isSynthetic`, `isRuleWrapper`, `isParameterDerived`, `hasCustomMessage`).
abstract final class GraphCorrectnessLinter {
  /// Minimum local structural node count (excluding synthetic adapters and
  /// counting each parser reference boundary as 1 node) required for
  /// `duplicate_parser` to report a duplicate subtree.
  static const int minDuplicateParserSubtreeSize =
      DuplicateParserLinterRule.defaultMinSubtreeSize;

  /// Runs all default-on correctness graph warnings (11 rules, including
  /// `unused_parser`) over [evaluation], returning deduplicated
  /// [GraphIssue]s with exact primary and related spans.
  static List<GraphIssue> lint(
    SymbolicEvaluationResult evaluation, {
    Map<EvaluatedGrammar, GrammarGraphAnalysis>? grammarAnalyses,
    Map<EvaluatedStandaloneParser, Analyzer>? standaloneAnalyzers,
  }) {
    final issues = <GraphIssue>[];
    final origins = evaluation.origins;
    final visitedParsers = Set<Parser<dynamic>>.identity();
    final reportedCycles = <Set<Parser<dynamic>>>[];

    for (final grammar in evaluation.grammars) {
      final analysis =
          grammarAnalyses?[grammar] ?? GrammarGraphAnalysis.build(grammar);
      _lintGrammar(
        grammar,
        analysis,
        origins,
        issues,
        visitedParsers: visitedParsers,
        reportedCycles: reportedCycles,
      );
    }

    for (final standalone in evaluation.standaloneParsers) {
      final analyzer =
          standaloneAnalyzers?[standalone] ?? Analyzer(standalone.parser);
      _lintStandalone(
        standalone,
        analyzer,
        origins,
        issues,
        visitedParsers: visitedParsers,
        reportedCycles: reportedCycles,
      );
    }

    return _deduplicateIssues(issues);
  }

  /// Runs the 6 fast opt-in graph lints (`unnecessary_flatten`, `nested_choice`,
  /// `unmerged_character_choice`, `merge_string_sequence`, `unused_result`,
  /// `redundant_skip_or_trim`) over [evaluation], reusing precomputed
  /// [grammarAnalyses] and [standaloneAnalyzers] when provided.
  static List<GraphIssue> lintPerformance(
    SymbolicEvaluationResult evaluation, {
    Map<EvaluatedGrammar, GrammarGraphAnalysis>? grammarAnalyses,
    Map<EvaluatedStandaloneParser, Analyzer>? standaloneAnalyzers,
  }) {
    final issues = <GraphIssue>[];
    final origins = evaluation.origins;
    final visited = Set<Parser<dynamic>>.identity();

    for (final grammar in evaluation.grammars) {
      final analysis =
          grammarAnalyses?[grammar] ?? GrammarGraphAnalysis.build(grammar);
      if (analysis._syntheticScopedRoot != null) {
        visited.add(analysis._syntheticScopedRoot);
      }
      for (final analyzer in analysis.allAnalyzers) {
        _runPerformanceLintsOnAnalyzer(
          analyzer,
          origins: origins,
          owningRuleOf: analysis.owningRuleOf,
          visitedParsers: visited,
          output: issues,
        );
      }
    }

    for (final standalone in evaluation.standaloneParsers) {
      final analyzer =
          standaloneAnalyzers?[standalone] ?? Analyzer(standalone.parser);
      _runPerformanceLintsOnAnalyzer(
        analyzer,
        origins: origins,
        owningRuleOf: (_) => null,
        visitedParsers: visited,
        output: issues,
      );
    }

    return _deduplicateIssues(issues);
  }

  /// Runs the `duplicate_parser` opt-in lint over [evaluation].
  static List<GraphIssue> lintDuplicates(
    SymbolicEvaluationResult evaluation, {
    Map<EvaluatedGrammar, GrammarGraphAnalysis>? grammarAnalyses,
    Map<EvaluatedStandaloneParser, Analyzer>? standaloneAnalyzers,
  }) {
    final issues = <GraphIssue>[];
    final origins = evaluation.origins;

    for (final grammar in evaluation.grammars) {
      final analysis =
          grammarAnalyses?[grammar] ?? GrammarGraphAnalysis.build(grammar);
      for (final analyzer in analysis.allAnalyzers) {
        _checkDuplicateParsers(
          analyzer,
          origins: origins,
          owningRuleOf: analysis.owningRuleOf,
          syntheticRoot: analysis._syntheticScopedRoot,
          output: issues,
        );
      }
    }

    for (final standalone in evaluation.standaloneParsers) {
      final analyzer =
          standaloneAnalyzers?[standalone] ?? Analyzer(standalone.parser);
      _checkDuplicateParsers(
        analyzer,
        origins: origins,
        owningRuleOf: (_) => null,
        output: issues,
      );
    }

    return _deduplicateIssues(issues);
  }

  /// Runs the `overlapping_choice` opt-in lint over [evaluation].
  static List<GraphIssue> lintOverlappingChoices(
    SymbolicEvaluationResult evaluation, {
    Map<EvaluatedGrammar, GrammarGraphAnalysis>? grammarAnalyses,
    Map<EvaluatedStandaloneParser, Analyzer>? standaloneAnalyzers,
  }) {
    final issues = <GraphIssue>[];
    final origins = evaluation.origins;
    final visited = Set<Parser<dynamic>>.identity();

    for (final grammar in evaluation.grammars) {
      final analysis =
          grammarAnalyses?[grammar] ?? GrammarGraphAnalysis.build(grammar);
      if (analysis._syntheticScopedRoot != null) {
        visited.add(analysis._syntheticScopedRoot);
      }
      for (final analyzer in analysis.allAnalyzers) {
        _checkOverlappingChoicesOnAnalyzer(
          analyzer,
          origins: origins,
          owningRuleOf: analysis.owningRuleOf,
          visitedParsers: visited,
          output: issues,
        );
      }
    }

    for (final standalone in evaluation.standaloneParsers) {
      final analyzer =
          standaloneAnalyzers?[standalone] ?? Analyzer(standalone.parser);
      _checkOverlappingChoicesOnAnalyzer(
        analyzer,
        origins: origins,
        owningRuleOf: (_) => null,
        visitedParsers: visited,
        output: issues,
      );
    }

    return _deduplicateIssues(issues);
  }

  /// Runs all correctness checks (and optionally opt-in lints) on a single
  /// [Analyzer] graph (useful for direct unit testing).
  static List<GraphIssue> lintAnalyzer(
    Analyzer analyzer, {
    required ParserOriginMap origins,
    RuleKey? Function(Parser<dynamic>)? owningRuleOf,
    bool checkUnnecessaryResolvable = false,
    Set<ResolvableParser<dynamic>> ignoredUnnecessaryResolvables = const {},
    AstSpan? rootSpan,
    Iterable<SettableParser<dynamic>> preResolvedUnsetSettables = const [],
    bool includePerformanceLints = false,
    bool includeDuplicates = false,
    bool includeOverlappingChoices = false,
  }) {
    final issues = <GraphIssue>[];
    final ownerFn = owningRuleOf ?? (_) => null;
    _runChecksOnAnalyzer(
      analyzer,
      origins: origins,
      owningRuleOf: ownerFn,
      checkUnnecessaryResolvable: checkUnnecessaryResolvable,
      ignoredUnnecessaryResolvables: ignoredUnnecessaryResolvables,
      rootSpan: rootSpan,
      preResolvedUnsetSettables: preResolvedUnsetSettables,
      reportedParsers: Set<Parser<dynamic>>.identity(),
      reportedCycles: [],
      output: issues,
    );
    if (includePerformanceLints) {
      _runPerformanceLintsOnAnalyzer(
        analyzer,
        origins: origins,
        owningRuleOf: ownerFn,
        visitedParsers: Set<Parser<dynamic>>.identity(),
        output: issues,
      );
    }
    if (includeDuplicates) {
      _checkDuplicateParsers(
        analyzer,
        origins: origins,
        owningRuleOf: ownerFn,
        output: issues,
      );
    }
    if (includeOverlappingChoices) {
      _checkOverlappingChoicesOnAnalyzer(
        analyzer,
        origins: origins,
        owningRuleOf: ownerFn,
        visitedParsers: Set<Parser<dynamic>>.identity(),
        output: issues,
      );
    }
    return _deduplicateIssues(issues);
  }

  static void _lintGrammar(
    EvaluatedGrammar grammar,
    GrammarGraphAnalysis analysis,
    ParserOriginMap origins,
    List<GraphIssue> output, {
    required Set<Parser<dynamic>> visitedParsers,
    required List<Set<Parser<dynamic>>> reportedCycles,
  }) {
    // Check unreachable / unused parsers on concrete `GrammarDefinition`
    // subclasses that have a local `start()` and no opaque external mixins.
    _checkUnusedParsers(grammar, analysis, origins, output);

    // Emit unresolved user `undefined()` settables captured before internal
    // placeholder resolution.
    for (final settable in grammar.unresolvedUserSettables) {
      _emitUnresolvedSettable(
        settable,
        origins: origins,
        owningRule: analysis.owningRuleOf(settable),
        output: output,
      );
    }

    if (analysis._syntheticScopedRoot != null) {
      visitedParsers.add(analysis._syntheticScopedRoot);
    }

    for (final analyzer in analysis.allAnalyzers) {
      _runChecksOnAnalyzer(
        analyzer,
        origins: origins,
        owningRuleOf: analysis.owningRuleOf,
        // `GrammarDefinition.build()` calls `resolve()` automatically, so
        // `unnecessary_resolvable` does not apply to `GrammarDefinition`.
        checkUnnecessaryResolvable: false,
        ignoredUnnecessaryResolvables: const {},
        rootSpan: grammar.declarationSpan,
        preResolvedUnsetSettables: const [],
        reportedParsers: visitedParsers,
        reportedCycles: reportedCycles,
        output: output,
      );
    }
  }

  static void _lintStandalone(
    EvaluatedStandaloneParser standalone,
    Analyzer analyzer,
    ParserOriginMap origins,
    List<GraphIssue> output, {
    required Set<Parser<dynamic>> visitedParsers,
    required List<Set<Parser<dynamic>>> reportedCycles,
  }) {
    _runChecksOnAnalyzer(
      analyzer,
      origins: origins,
      owningRuleOf: (_) => null,
      checkUnnecessaryResolvable: !standalone.skipUnnecessaryResolvable,
      ignoredUnnecessaryResolvables: standalone.ignoredUnnecessaryResolvables,
      rootSpan: standalone.origin,
      preResolvedUnsetSettables: standalone.unresolvedUserSettables,
      reportedParsers: visitedParsers,
      reportedCycles: reportedCycles,
      output: output,
    );
  }

  static void _runChecksOnAnalyzer(
    Analyzer analyzer, {
    required ParserOriginMap origins,
    required RuleKey? Function(Parser<dynamic>) owningRuleOf,
    required bool checkUnnecessaryResolvable,
    required Set<ResolvableParser<dynamic>> ignoredUnnecessaryResolvables,
    required AstSpan? rootSpan,
    required Iterable<SettableParser<dynamic>> preResolvedUnsetSettables,
    required Set<Parser<dynamic>> reportedParsers,
    required List<Set<Parser<dynamic>>> reportedCycles,
    required List<GraphIssue> output,
  }) {
    final emittedUnresolved = Set<Parser<dynamic>>.identity();
    for (final settable in preResolvedUnsetSettables) {
      if (emittedUnresolved.add(settable)) {
        _emitUnresolvedSettable(
          settable,
          origins: origins,
          owningRule: owningRuleOf(settable),
          output: output,
        );
      }
    }

    for (final parser in analyzer.parsers) {
      if (!reportedParsers.add(parser)) continue;
      final owner = owningRuleOf(parser);

      _checkLeftRecursion(
        analyzer,
        parser,
        origins: origins,
        owningRuleOf: owningRuleOf,
        reportedCycles: reportedCycles,
        output: output,
      );
      _checkNullableRepeater(
        analyzer,
        parser,
        origins: origins,
        owningRule: owner,
        output: output,
      );
      _checkUnresolvedSettable(
        parser,
        analyzer: analyzer,
        origins: origins,
        owningRule: owner,
        emittedUnresolved: emittedUnresolved,
        output: output,
      );
      if (checkUnnecessaryResolvable) {
        _checkUnnecessaryResolvable(
          parser,
          analyzer: analyzer,
          origins: origins,
          ignoredResolvables: ignoredUnnecessaryResolvables,
          rootSpan: rootSpan,
          output: output,
        );
      }
      _checkChoiceRules(
        analyzer,
        parser,
        origins: origins,
        owningRule: owner,
        output: output,
      );
      _checkNullableLimit(
        analyzer,
        parser,
        origins: origins,
        owningRule: owner,
        output: output,
      );
      _checkNullableLookahead(
        analyzer,
        parser,
        origins: origins,
        owningRule: owner,
        output: output,
      );
      _checkUnreachableOptional(
        analyzer,
        parser,
        origins: origins,
        owningRule: owner,
        output: output,
      );
    }
  }

  static void _checkLeftRecursion(
    Analyzer analyzer,
    Parser<dynamic> parser, {
    required ParserOriginMap origins,
    required RuleKey? Function(Parser<dynamic>) owningRuleOf,
    required List<Set<Parser<dynamic>>> reportedCycles,
    required List<GraphIssue> output,
  }) {
    const LeftRecursionLinterRule().run(analyzer, parser, (issue) {
      final cycle = issue.related;
      // Deduplicate by SCC member set so each left-recursive cycle emits one
      // crisp diagnostic with all cycle hops as clickable `contextMessages`.
      final cycleIdentitySet = Set<Parser<dynamic>>.identity()..addAll(cycle);
      for (final existing in reportedCycles) {
        if (existing.length == cycleIdentitySet.length &&
            existing.every(cycleIdentitySet.contains)) {
          return;
        }
      }
      reportedCycles.add(cycleIdentitySet);

      // Prefer labeling the cycle by participating grammar parsers.
      final cycleRuleWrappers = <LabeledParser<dynamic>>[
        for (final node in cycle)
          if (node is LabeledParser && origins.ruleWrappers.contains(node))
            node,
      ];

      if (cycleRuleWrappers.isNotEmpty) {
        final entryWrapper = cycleRuleWrappers.first;
        final entryKey = origins.ruleKeyOf(entryWrapper);
        final primarySpan = origins.spanFor(entryWrapper);
        final ruleNames = [
          for (final w in cycleRuleWrappers)
            origins.ruleKeyOf(w)?.name ?? w.label,
        ];
        final chainText = [...ruleNames, ruleNames.first].join(' -> ');

        final relatedLocations = <GraphRelatedLocation>[];
        for (var i = 0; i < cycleRuleWrappers.length; i++) {
          final wrapper = cycleRuleWrappers[i];
          final key = origins.ruleKeyOf(wrapper);
          final span = origins.spanFor(wrapper);
          if (span == null) continue;
          final nextName = ruleNames[(i + 1) % ruleNames.length];
          relatedLocations.add(
            GraphRelatedLocation(
              span: span,
              message:
                  "Cycle step ${i + 1}: parser '${key?.name ?? wrapper.label}' "
                  "reaches '$nextName' without consuming input.",
            ),
          );
        }

        output.add(
          GraphIssue(
            kind: GraphIssueKind.leftRecursion,
            parser: entryWrapper,
            message:
                'Left recursion detected ($chainText): parser refers to itself '
                'without consuming input, causing a stack overflow at runtime.',
            primarySpan: primarySpan,
            owningRule: entryKey,
            relatedParsers: cycleRuleWrappers,
            relatedLocations: relatedLocations,
          ),
        );
        return;
      }

      // Standalone (non-GrammarDefinition) left-recursive cycle (e.g., via
      // `undefined()` + `.set(...)`).
      Parser<dynamic> entry = cycle.first;
      for (final node in cycle) {
        if (node is SettableParser && origins.spanFor(node) != null) {
          entry = node;
          break;
        }
        if (origins.spanFor(entry) == null && origins.spanFor(node) != null) {
          entry = node;
        }
      }
      final primarySpan = origins.spanFor(entry);
      final seenSpans = <AstSpan>{?primarySpan};
      final relatedLocations = <GraphRelatedLocation>[];
      for (final node in cycle) {
        final span = origins.spanFor(node);
        if (span != null && seenSpans.add(span)) {
          relatedLocations.add(
            GraphRelatedLocation(
              span: span,
              message: 'Part of left-recursive cycle without consuming input.',
            ),
          );
        }
      }

      output.add(
        GraphIssue(
          kind: GraphIssueKind.leftRecursion,
          parser: entry,
          message:
              'Left recursion detected: parser directly or indirectly refers '
              'to itself without consuming input, causing an infinite loop or '
              'stack overflow at runtime.',
          primarySpan: primarySpan,
          owningRule: owningRuleOf(entry),
          relatedParsers: cycle,
          relatedLocations: relatedLocations,
        ),
      );
    });
  }

  static void _checkNullableRepeater(
    Analyzer analyzer,
    Parser<dynamic> parser, {
    required ParserOriginMap origins,
    required RuleKey? owningRule,
    required List<GraphIssue> output,
  }) {
    const NullableRepeaterLinterRule().run(analyzer, parser, (issue) {
      if (parser is RepeatingParser) {
        final primarySpan = origins.findSpanOrDescendant(parser);
        final relatedLocations = <GraphRelatedLocation>[];
        final relatedParsers = <Parser<dynamic>>[...issue.related];

        final delegateSpan = origins.childSpanFor(parser, 0);
        if (delegateSpan != null && delegateSpan != primarySpan) {
          relatedLocations.add(
            GraphRelatedLocation(
              span: delegateSpan,
              message: 'Repeated parser can match empty input.',
            ),
          );
        }
        if (parser is SeparatedRepeatingParser) {
          relatedParsers.add(parser.separator);
          final sepSpan = origins.childSpanFor(parser, 1);
          if (sepSpan != null && sepSpan != primarySpan) {
            relatedLocations.add(
              GraphRelatedLocation(
                span: sepSpan,
                message: 'Separator parser can also match empty input.',
              ),
            );
          }
        }

        output.add(
          GraphIssue(
            kind: GraphIssueKind.nullableRepeater,
            parser: parser,
            message: parser is SeparatedRepeatingParser
                ? 'Separated repeater delegates to a nullable parser with a '
                      'nullable separator, causing an infinite loop when '
                      'parsing.'
                : 'Repeater delegates to a nullable parser, causing an '
                      'infinite loop when parsing.',
            primarySpan: primarySpan,
            owningRule: owningRule,
            relatedParsers: relatedParsers,
            relatedLocations: relatedLocations,
          ),
        );
        return;
      }

      if (parser is TrimmingParser) {
        final primarySpan = origins.findSpanOrDescendant(parser);
        final relatedLocations = <GraphRelatedLocation>[];
        final relatedParsers = <Parser<dynamic>>[];
        final leftNullable = issue.related.any(
          (p) => identical(p, parser.left),
        );
        final rightNullable = issue.related.any(
          (p) => identical(p, parser.right),
        );
        if (leftNullable) {
          relatedParsers.add(parser.left);
          final leftSpan = origins.childSpanFor(parser, 1);
          if (leftSpan != null && leftSpan != primarySpan) {
            relatedLocations.add(
              GraphRelatedLocation(
                span: leftSpan,
                message: 'Left trimmer can match empty input.',
              ),
            );
          }
        }
        if (rightNullable) {
          relatedParsers.add(parser.right);
          final rightSpan = origins.childSpanFor(parser, 2);
          if (rightSpan != null &&
              rightSpan != primarySpan &&
              !relatedLocations.any((l) => l.span == rightSpan)) {
            relatedLocations.add(
              GraphRelatedLocation(
                span: rightSpan,
                message: 'Right trimmer can match empty input.',
              ),
            );
          }
        }

        output.add(
          GraphIssue(
            kind: GraphIssueKind.nullableRepeater,
            parser: parser,
            message:
                'Trimming parser uses a nullable trimmer, causing an infinite '
                'loop when parsing.',
            primarySpan: primarySpan,
            owningRule: owningRule,
            relatedParsers: relatedParsers,
            relatedLocations: relatedLocations,
          ),
        );
      }
    });
  }

  static void _checkUnresolvedSettable(
    Parser<dynamic> parser, {
    required Analyzer analyzer,
    required ParserOriginMap origins,
    required RuleKey? owningRule,
    required Set<Parser<dynamic>> emittedUnresolved,
    required List<GraphIssue> output,
  }) {
    const UnresolvedSettableLinterRule().run(analyzer, parser, (_) {
      if (parser is SettableParser && emittedUnresolved.add(parser)) {
        _emitUnresolvedSettable(
          parser,
          origins: origins,
          owningRule: owningRule,
          output: output,
        );
      }
    });
  }

  static void _emitUnresolvedSettable(
    SettableParser<dynamic> parser, {
    required ParserOriginMap origins,
    required RuleKey? owningRule,
    required List<GraphIssue> output,
  }) {
    output.add(
      GraphIssue(
        kind: GraphIssueKind.unresolvedSettable,
        parser: parser,
        message:
            'Unresolved `undefined()` parser whose `.set(...)` was never '
            'called; it will always fail at runtime.',
        primarySpan: origins.spanFor(parser),
        owningRule: owningRule,
      ),
    );
  }

  static void _checkUnnecessaryResolvable(
    Parser<dynamic> parser, {
    required Analyzer analyzer,
    required ParserOriginMap origins,
    required Set<ResolvableParser<dynamic>> ignoredResolvables,
    required AstSpan? rootSpan,
    required List<GraphIssue> output,
  }) {
    if (ignoredResolvables.contains(parser)) return;
    // Do not stack `unnecessary_resolvable` on top of `unresolved_settable` for
    // an unset `undefined()` parser.
    if (parser is SettableParser && parser.delegate is FailureParser) return;

    const UnnecessaryResolvableLinterRule().run(analyzer, parser, (_) {
      final primarySpan = origins.spanFor(parser) ?? rootSpan;
      final relatedLocations = <GraphRelatedLocation>[];
      if (rootSpan != null && rootSpan != primarySpan) {
        relatedLocations.add(
          GraphRelatedLocation(
            span: rootSpan,
            message: 'Built parser root does not call `resolve(...)`.',
          ),
        );
      }

      output.add(
        GraphIssue(
          kind: GraphIssueKind.unnecessaryResolvable,
          parser: parser,
          message:
              'Resolvable parser left unresolved in a standalone parser graph; '
              'wrap the built parser with `resolve(...)` to eliminate dispatch '
              'indirection.',
          primarySpan: primarySpan,
          relatedLocations: relatedLocations,
        ),
      );
    });
  }

  static void _checkChoiceRules(
    Analyzer analyzer,
    Parser<dynamic> parser, {
    required ParserOriginMap origins,
    required RuleKey? owningRule,
    required List<GraphIssue> output,
  }) {
    if (parser is! ChoiceParser) return;
    final children = parser.children;
    if (children.length < 2) return;

    // 1. `unreachable_choice`: capture only the first nullable branch `i`
    // which renders all subsequent branches `j > i` unreachable.
    int? firstNullableIndex;
    Parser<dynamic>? nullableBranch;
    const UnreachableChoiceLinterRule().run(analyzer, parser, (issue) {
      if (firstNullableIndex != null || issue.indexes.isEmpty) return;
      firstNullableIndex = issue.indexes.first;
      nullableBranch = issue.related.first;
    });

    if (firstNullableIndex != null && nullableBranch != null) {
      final nullableIdx = firstNullableIndex!;
      final nullableChild = nullableBranch!;
      final nullableSpan = origins.childSpanFor(parser, nullableIdx);
      final choiceSpan = origins.spanFor(parser);

      // Report each dead branch when distinct child spans exist; otherwise
      // report once on the ChoiceParser itself.
      var reportedPerBranch = false;
      for (var j = nullableIdx + 1; j < children.length; j++) {
        final deadSpan =
            origins.childOrigins[parser]?[j] ??
            origins.findSpanOrDescendant(children[j]);
        if (deadSpan != null) {
          reportedPerBranch = true;
          output.add(
            GraphIssue(
              kind: GraphIssueKind.unreachableChoice,
              parser: parser,
              message:
                  'Unreachable choice branch at index $j: earlier branch '
                  '$nullableIdx can match empty input, so this branch '
                  'can never be reached.',
              primarySpan: deadSpan,
              owningRule: owningRule,
              primaryChildIndex: j,
              relatedParsers: [nullableChild],
              relatedLocations: [
                if (nullableSpan != null && nullableSpan != deadSpan)
                  GraphRelatedLocation(
                    span: nullableSpan,
                    message: 'Earlier branch $nullableIdx is nullable.',
                  ),
              ],
            ),
          );
        }
      }
      if (!reportedPerBranch) {
        output.add(
          GraphIssue(
            kind: GraphIssueKind.unreachableChoice,
            parser: parser,
            message:
                'Choice branch at index $nullableIdx is nullable, '
                'making all subsequent branches unreachable.',
            primarySpan: choiceSpan,
            owningRule: owningRule,
            primaryChildIndex: nullableIdx,
            relatedParsers: [nullableChild],
            relatedLocations: [
              if (nullableSpan != null && nullableSpan != choiceSpan)
                GraphRelatedLocation(
                  span: nullableSpan,
                  message: 'Nullable branch at index $nullableIdx.',
                ),
            ],
          ),
        );
      }
    }

    // Limit pairwise duplicate/shadowing checks to branches that can actually
    // be reached (before/up to `firstNullableIndex`).
    final activeLimit = firstNullableIndex == null
        ? children.length
        : firstNullableIndex! + 1;
    if (activeLimit < 2) return;

    final activeRaw = activeLimit == children.length
        ? children
        : children.sublist(0, activeLimit);
    var hasWrappedBranch = false;
    final unwrapped = List<Parser<Object?>>.generate(activeLimit, (i) {
      final raw = activeRaw[i];
      final inner = origins.unwrapRuleWrappers(raw);
      if (!identical(raw, inner)) hasWrappedBranch = true;
      return inner;
    }, growable: false);
    // Every `activeRaw[i]` and every `unwrapped[i]` (delegate of a rule wrapper
    // already in `analyzer.parsers`) belongs to `analyzer`, so we reuse
    // `analyzer` directly instead of constructing new `Analyzer` graphs per
    // choice.
    final activeUnwrapped = !hasWrappedBranch && activeLimit == children.length
        ? parser
        : ChoiceParser<Object?>(unwrapped);

    final reportedDuplicate = <int>{};
    final reportedShadowed = <int>{};

    // 2. `repeated_choice`.
    const RepeatedChoiceLinterRule().run(analyzer, activeUnwrapped, (issue) {
      if (issue.indexes.length < 2) return;
      final i = issue.indexes[0];
      final j = issue.indexes[1];
      if (!reportedDuplicate.add(j)) return;
      final firstSpan = origins.childSpanFor(parser, i);
      final secondSpan = origins.childSpanFor(parser, j);
      output.add(
        GraphIssue(
          kind: GraphIssueKind.repeatedChoice,
          parser: parser,
          message:
              'Duplicate choice branch at index $j is identical to '
              'earlier branch $i and can never succeed.',
          primarySpan: secondSpan,
          owningRule: owningRule,
          primaryChildIndex: j,
          relatedParsers: [children[i]],
          relatedLocations: [
            if (firstSpan != null && firstSpan != secondSpan)
              GraphRelatedLocation(
                span: firstSpan,
                message: 'First occurrence at branch index $i.',
              ),
          ],
        ),
      );
    });

    // 3. `shadowed_choice`.
    void emitShadowed(LinterIssue issue) {
      if (issue.indexes.length < 2) return;
      final i = issue.indexes[0];
      final j = issue.indexes[1];
      if (reportedDuplicate.contains(j) || !reportedShadowed.add(j)) return;
      final firstSpan = origins.childSpanFor(parser, i);
      final secondSpan = origins.childSpanFor(parser, j);
      output.add(
        GraphIssue(
          kind: GraphIssueKind.shadowedChoice,
          parser: parser,
          message:
              'Choice branch at index $j is shadowed by earlier branch $i '
              'and can never match; reorder the more specific branch first.',
          primarySpan: secondSpan,
          owningRule: owningRule,
          primaryChildIndex: j,
          relatedParsers: [children[i]],
          relatedLocations: [
            if (firstSpan != null && firstSpan != secondSpan)
              GraphRelatedLocation(
                span: firstSpan,
                message: 'Earlier branch $i shadows this branch.',
              ),
          ],
        ),
      );
    }

    const ShadowedChoiceLinterRule().run(
      analyzer,
      activeUnwrapped,
      emitShadowed,
    );
    if (hasWrappedBranch) {
      final activeRawChoice = activeLimit == children.length
          ? parser
          : ChoiceParser<Object?>(activeRaw);
      const ShadowedChoiceLinterRule().run(
        analyzer,
        activeRawChoice,
        emitShadowed,
      );
    }
  }

  static void _checkNullableLimit(
    Analyzer analyzer,
    Parser<dynamic> parser, {
    required ParserOriginMap origins,
    required RuleKey? owningRule,
    required List<GraphIssue> output,
  }) {
    const NullableLimitLinterRule().run(analyzer, parser, (issue) {
      final limitSpan = origins.childSpanFor(parser, 1);
      final repeaterSpan = origins.spanFor(parser);
      final relatedLocations = <GraphRelatedLocation>[];
      if (repeaterSpan != null && repeaterSpan != limitSpan) {
        relatedLocations.add(
          GraphRelatedLocation(
            span: repeaterSpan,
            message:
                'Limited repeater terminates immediately on nullable limit.',
          ),
        );
      }

      output.add(
        GraphIssue(
          kind: GraphIssueKind.nullableLimit,
          parser: parser,
          message:
              'Limited repeating parser has a nullable limit that matches '
              'immediately without consuming elements.',
          primarySpan: limitSpan ?? repeaterSpan,
          owningRule: owningRule,
          primaryChildIndex: 1,
          relatedParsers: issue.related,
          relatedLocations: relatedLocations,
        ),
      );
    });
  }

  static void _checkNullableLookahead(
    Analyzer analyzer,
    Parser<dynamic> parser, {
    required ParserOriginMap origins,
    required RuleKey? owningRule,
    required List<GraphIssue> output,
  }) {
    const NullableLookaheadLinterRule().run(analyzer, parser, (issue) {
      final isPositive = parser is AndParser;
      final primarySpan = origins.findSpanOrDescendant(parser);
      final delegateSpan = origins.childSpanFor(parser, 0);
      final relatedLocations = <GraphRelatedLocation>[];
      if (delegateSpan != null && delegateSpan != primarySpan) {
        relatedLocations.add(
          GraphRelatedLocation(
            span: delegateSpan,
            message: 'Lookahead target can match empty input.',
          ),
        );
      }

      output.add(
        GraphIssue(
          kind: GraphIssueKind.nullableLookahead,
          parser: parser,
          message: isPositive
              ? 'Positive lookahead (`.and()`) delegating to a nullable parser '
                    'always succeeds.'
              : 'Negative lookahead (`.not()`) delegating to a nullable parser '
                    'always fails.',
          primarySpan: primarySpan,
          owningRule: owningRule,
          relatedParsers: issue.related,
          relatedLocations: relatedLocations,
        ),
      );
    });
  }

  static void _checkUnreachableOptional(
    Analyzer analyzer,
    Parser<dynamic> parser, {
    required ParserOriginMap origins,
    required RuleKey? owningRule,
    required List<GraphIssue> output,
  }) {
    const UnreachableOptionalLinterRule().run(analyzer, parser, (issue) {
      final primarySpan = origins.findSpanOrDescendant(parser);
      final delegateSpan = origins.childSpanFor(parser, 0);
      final relatedLocations = <GraphRelatedLocation>[];
      if (delegateSpan != null && delegateSpan != primarySpan) {
        relatedLocations.add(
          GraphRelatedLocation(
            span: delegateSpan,
            message: 'Inner parser is already nullable.',
          ),
        );
      }

      output.add(
        GraphIssue(
          kind: GraphIssueKind.unreachableOptional,
          parser: parser,
          message:
              'Optional parser wraps an already-nullable parser that never '
              'fails, making the optional wrapper redundant.',
          primarySpan: primarySpan,
          owningRule: owningRule,
          relatedParsers: issue.related,
          relatedLocations: relatedLocations,
        ),
      );
    });
  }

  static void _checkUnusedParsers(
    EvaluatedGrammar grammar,
    GrammarGraphAnalysis analysis,
    ParserOriginMap origins,
    List<GraphIssue> output,
  ) {
    if (grammar.isMixin ||
        grammar.isAbstract ||
        grammar.isImplicit ||
        grammar.hasExternalMixin) {
      return;
    }
    final startKey = grammar.startRuleKey;
    final startAnalyzer = analysis.startAnalyzer;
    if (startKey == null || startAnalyzer == null) return;

    final startWrapper = grammar.rules[startKey];
    if (startWrapper is LabelParser && startWrapper.delegate is OpaqueParser) {
      return;
    }

    final reachable = Set<Parser<dynamic>>.identity()
      ..addAll(startAnalyzer.parsers);
    final startSpan = origins.ruleDefinitions[startKey];

    for (final key in grammar.declaredRuleKeys) {
      if (key == startKey) continue;
      if (key.name.startsWith('_')) continue;
      if (grammar.overriddenRuleKeys.contains(key)) continue;
      if (grammar.externallyReferencedRuleKeys.contains(key)) continue;
      if (grammar.astReachableRuleKeys.contains(key)) continue;
      final wrapper = grammar.rules[key];
      if (wrapper == null || reachable.contains(wrapper)) continue;

      final defSpan = origins.ruleDefinitions[key];
      output.add(
        GraphIssue(
          kind: GraphIssueKind.unusedParser,
          parser: wrapper,
          message:
              "Parser '${key.name}' in '${grammar.name}' is never "
              "reachable from 'start()'.",
          primarySpan: defSpan,
          owningRule: key,
          relatedParsers: [?startWrapper],
          relatedLocations: [
            if (startSpan != null && startSpan != defSpan)
              GraphRelatedLocation(
                span: startSpan,
                message:
                    "Grammar entry point 'start()' does not reach '${key.name}'.",
              ),
          ],
        ),
      );
    }
  }

  static void _runPerformanceLintsOnAnalyzer(
    Analyzer analyzer, {
    required ParserOriginMap origins,
    required RuleKey? Function(Parser<dynamic>) owningRuleOf,
    required Set<Parser<dynamic>> visitedParsers,
    required List<GraphIssue> output,
  }) {
    for (final parser in analyzer.parsers) {
      if (!visitedParsers.add(parser)) continue;
      if (origins.isSynthetic(parser)) continue;
      final owner = owningRuleOf(parser);

      _checkUnnecessaryFlatten(
        analyzer,
        parser,
        origins: origins,
        owningRule: owner,
        output: output,
      );
      _checkNestedChoice(
        analyzer,
        parser,
        origins: origins,
        owningRule: owner,
        output: output,
      );
      _checkUnmergedCharacterChoice(
        analyzer,
        parser,
        origins: origins,
        owningRule: owner,
        output: output,
      );
      _checkMergeStringSequence(
        parser,
        origins: origins,
        owningRule: owner,
        output: output,
      );
      _checkUnusedResult(
        analyzer,
        parser,
        origins: origins,
        owningRule: owner,
        output: output,
      );
      _checkRedundantSkipOrTrim(
        parser,
        origins: origins,
        owningRule: owner,
        output: output,
      );
    }
  }

  static void _checkUnnecessaryFlatten(
    Analyzer analyzer,
    Parser<dynamic> parser, {
    required ParserOriginMap origins,
    required RuleKey? owningRule,
    required List<GraphIssue> output,
  }) {
    if (origins.hasCustomMessage(parser)) return;
    if (parser is FlattenParser &&
        origins.isParameterDerived(parser.delegate)) {
      return;
    }

    const UnnecessaryFlattenLinterRule().run(analyzer, parser, (issue) {
      final delegate = issue.related.first;
      if (delegate is OpaqueParser) return;
      final primarySpan = origins.findSpanOrDescendant(parser);
      final delegateSpan = origins.findSpanOrDescendant(delegate);
      output.add(
        GraphIssue(
          kind: GraphIssueKind.unnecessaryFlatten,
          parser: parser,
          message:
              'Redundant `.flatten()`: inner parser already returns the '
              'matched input string.',
          primarySpan: primarySpan,
          owningRule: owningRule,
          relatedParsers: [delegate],
          relatedLocations: [
            if (delegateSpan != null && delegateSpan != primarySpan)
              GraphRelatedLocation(
                span: delegateSpan,
                message:
                    'Inner parser already returns the accepted input string.',
              ),
          ],
        ),
      );
    });
  }

  static void _checkNestedChoice(
    Analyzer analyzer,
    Parser<dynamic> parser, {
    required ParserOriginMap origins,
    required RuleKey? owningRule,
    required List<GraphIssue> output,
  }) {
    const NestedChoiceLinterRule().run(analyzer, parser, (issue) {
      final i = issue.indexes.single;
      final child = issue.related.single;
      final parentSpan = origins.spanFor(parser);
      final childSpan = origins.childSpanFor(parser, i);
      output.add(
        GraphIssue(
          kind: GraphIssueKind.nestedChoice,
          parser: parser,
          message:
              'Nested choice at branch index $i with matching failure joiner '
              'adds avoidable dispatch overhead; flatten its alternatives '
              'into the enclosing choice.',
          primarySpan: childSpan,
          owningRule: owningRule,
          primaryChildIndex: i,
          relatedParsers: [child],
          relatedLocations: [
            if (parentSpan != null && parentSpan != childSpan)
              GraphRelatedLocation(
                span: parentSpan,
                message: 'Enclosing choice with compatible failure joiner.',
              ),
          ],
        ),
      );
    });
  }

  static void _checkUnmergedCharacterChoice(
    Analyzer analyzer,
    Parser<dynamic> parser, {
    required ParserOriginMap origins,
    required RuleKey? owningRule,
    required List<GraphIssue> output,
  }) {
    final children = parser.children;
    const UnmergedCharacterChoiceLinterRule().run(analyzer, parser, (issue) {
      var runStart = -1;
      for (var k = 0; k <= issue.indexes.length; k++) {
        final hasIdx = k < issue.indexes.length;
        final isMergeable =
            hasIdx && !origins.hasCustomMessage(children[issue.indexes[k]]);
        if (isMergeable) {
          if (runStart < 0) runStart = k;
        } else if (runStart >= 0) {
          final runLen = k - runStart;
          if (runLen >= 2) {
            final start = issue.indexes[runStart];
            final end = issue.indexes[k - 1];
            final firstSpan = origins.childSpanFor(parser, start);
            final lastSpan = origins.childSpanFor(parser, end);
            AstSpan? primarySpan;
            if (firstSpan != null &&
                lastSpan != null &&
                firstSpan.filePath == lastSpan.filePath &&
                firstSpan.offset < lastSpan.end) {
              primarySpan = AstSpan(
                filePath: firstSpan.filePath,
                offset: firstSpan.offset,
                length: lastSpan.end - firstSpan.offset,
              );
            } else {
              primarySpan = origins.spanFor(parser) ?? firstSpan;
            }
            final relatedLocations = <GraphRelatedLocation>[];
            final choiceSpan = origins.spanFor(parser);
            if (choiceSpan != null && choiceSpan != primarySpan) {
              relatedLocations.add(
                GraphRelatedLocation(
                  span: choiceSpan,
                  message:
                      'Adjacent character alternatives ($start..$end) inside '
                      'this choice can be merged.',
                ),
              );
            }
            output.add(
              GraphIssue(
                kind: GraphIssueKind.unmergedCharacterChoice,
                parser: parser,
                message:
                    'Adjacent single-character choice branches ($start..$end) '
                    'can be merged into a single `anyOf(...)` or `pattern(...)` '
                    'parser.',
                primarySpan: primarySpan,
                owningRule: owningRule,
                primaryChildIndex: start,
                relatedParsers: children.sublist(start, end + 1),
                relatedLocations: relatedLocations,
              ),
            );
          }
          runStart = -1;
        }
      }
    });
  }

  static void _checkMergeStringSequence(
    Parser<dynamic> parser, {
    required ParserOriginMap origins,
    required RuleKey? owningRule,
    required List<GraphIssue> output,
  }) {
    if (parser is! FlattenParser || parser.message == null) return;
    final delegate = parser.delegate;
    if (delegate is! SequentialParser || delegate.children.length < 2) return;

    final buffer = StringBuffer();
    for (final child in delegate.children) {
      if (child is StringParser && child is! StringIgnoreCaseParser) {
        buffer.write(child.literal);
      } else if (child is SingleCharacterParser) {
        final singleCode = _singleExactCodeUnit(child.predicate);
        if (singleCode == null) return;
        buffer.writeCharCode(singleCode);
      } else {
        return;
      }
    }

    final merged = buffer.toString();
    final primarySpan = origins.findSpanOrDescendant(parser);
    output.add(
      GraphIssue(
        kind: GraphIssueKind.mergeStringSequence,
        parser: parser,
        message:
            'Flattened literal sequence can be collapsed into a single '
            "`string('${_escapeSingleQuoted(merged)}', message: ...)`.",
        primarySpan: primarySpan,
        owningRule: owningRule,
        relatedParsers: [delegate],
      ),
    );
  }

  static void _checkUnusedResult(
    Analyzer analyzer,
    Parser<dynamic> parser, {
    required ParserOriginMap origins,
    required RuleKey? owningRule,
    required List<GraphIssue> output,
  }) {
    const UnusedResultLinterRule().run(analyzer, parser, (issue) {
      final discardedProducers = _resolveDiscardedProducers(
        issue.related,
        parser,
        origins,
      );
      if (discardedProducers.isEmpty) return;

      final primarySpan = origins.findSpanOrDescendant(parser);
      final relatedLocations = <GraphRelatedLocation>[];
      final seenSpans = <AstSpan>{?primarySpan};
      for (final producer in discardedProducers) {
        final span = origins.findSpanOrDescendant(producer);
        if (span != null && seenSpans.add(span)) {
          relatedLocations.add(
            GraphRelatedLocation(
              span: span,
              message:
                  'Result produced here is discarded by the enclosing parser.',
            ),
          );
        }
      }

      output.add(
        GraphIssue(
          kind: GraphIssueKind.unusedResult,
          parser: parser,
          message:
              'Outer parser discards the result of an inner result-producing '
              'parser (`.map`, `.pick`, `.permute`, `.token`, `.cast`, '
              '`.constant`, or `.flatten`).',
          primarySpan: primarySpan,
          owningRule: owningRule,
          relatedParsers: discardedProducers,
          relatedLocations: relatedLocations,
        ),
      );
    });
  }

  static List<Parser<dynamic>> _resolveDiscardedProducers(
    List<Parser<dynamic>> related,
    Parser<dynamic> root,
    ParserOriginMap origins,
  ) {
    if (!related.any(origins.isSynthetic)) return related;

    final resolved = <Parser<dynamic>>[];
    final visited = Set<Parser<dynamic>>.identity()..add(root);
    final queue = <Parser<dynamic>>[];
    for (final node in related) {
      if (origins.isSynthetic(node)) {
        queue.addAll(node.children);
      } else if (visited.add(node)) {
        resolved.add(node);
      }
    }
    for (var i = 0; i < queue.length; i++) {
      final current = queue[i];
      if (!visited.add(current)) continue;
      if (current is OpaqueParser ||
          origins.isRuleWrapper(current) ||
          current is WhereParser ||
          (current is MapParser && current.hasSideEffects) ||
          current is ContinuationParser) {
        continue;
      }
      if (!origins.isSynthetic(current) && _isResultProducing(current)) {
        resolved.add(current);
        continue;
      }
      queue.addAll(current.children);
    }
    return resolved;
  }

  static bool _isResultProducing(Parser<dynamic> parser) =>
      parser is CastParser ||
      parser is CastListParser ||
      parser is ConstantParser ||
      parser is FlattenParser ||
      (parser is MapParser && !parser.hasSideEffects) ||
      parser is PermuteParser ||
      parser is PickParser ||
      parser is TokenParser;

  static void _checkRedundantSkipOrTrim(
    Parser<dynamic> parser, {
    required ParserOriginMap origins,
    required RuleKey? owningRule,
    required List<GraphIssue> output,
  }) {
    if (parser is SkipParser &&
        parser.before is EpsilonParser &&
        parser.after is EpsilonParser) {
      output.add(
        GraphIssue(
          kind: GraphIssueKind.redundantSkipOrTrim,
          parser: parser,
          message:
              'Redundant `.skip()` with neither `before` nor `after` consuming '
              'input; remove the `.skip()` wrapper.',
          primarySpan: origins.findSpanOrDescendant(parser),
          owningRule: owningRule,
        ),
      );
      return;
    }

    if (parser is TrimmingParser) {
      final inner = parser.delegate;
      if (inner is TrimmingParser &&
          parser.left.isEqualTo(inner.left) &&
          parser.right.isEqualTo(inner.right)) {
        final primarySpan = origins.findSpanOrDescendant(parser);
        final innerSpan = origins.findSpanOrDescendant(inner);
        output.add(
          GraphIssue(
            kind: GraphIssueKind.redundantSkipOrTrim,
            parser: parser,
            message:
                'Redundant nested `.trim()` with identical left and right '
                'trimmers; remove the outer `.trim()`.',
            primarySpan: primarySpan,
            owningRule: owningRule,
            relatedParsers: [inner],
            relatedLocations: [
              if (innerSpan != null && innerSpan != primarySpan)
                GraphRelatedLocation(
                  span: innerSpan,
                  message: 'Inner `.trim()` already uses identical trimmers.',
                ),
            ],
          ),
        );
      }
    }
  }

  static void _checkDuplicateParsers(
    Analyzer analyzer, {
    required ParserOriginMap origins,
    required RuleKey? Function(Parser<dynamic>) owningRuleOf,
    Parser<Object?>? syntheticRoot,
    required List<GraphIssue> output,
  }) {
    final hasRecordedOrigins = origins.nodeOrigins.isNotEmpty;
    final seenGroups = Set<List<Parser<dynamic>>>.identity();

    final candidates =
        <
          ({
            int size,
            List<Parser<dynamic>> instances,
            List<MapEntry<AstSpan, Parser<dynamic>>>? spanEntries,
            List<Parser<dynamic>> rawGroup,
          })
        >[];

    for (final parser in analyzer.parsers) {
      if (identical(parser, syntheticRoot) ||
          parser is ResolvableParser ||
          parser is OpaqueParser ||
          origins.isSynthetic(parser) ||
          origins.isRuleWrapper(parser)) {
        continue;
      }
      final rawGroup = analyzer.equalParsers(parser);
      if (rawGroup is! List<Parser<dynamic>> ||
          rawGroup.length < 2 ||
          !seenGroups.add(rawGroup)) {
        continue;
      }
      final group = [
        for (final node in rawGroup)
          if (!identical(node, syntheticRoot) &&
              !origins.isSynthetic(node) &&
              !origins.isRuleWrapper(node))
            node,
      ];
      if (group.length < 2) continue;
      final size = _localSubtreeSize(group.first, origins);
      if (size < minDuplicateParserSubtreeSize) continue;

      if (hasRecordedOrigins) {
        // Deduplicate by exact `AstSpan` so parametrized parser expansions of
        // the exact same source node are never flagged as duplicates of
        // themselves, and skip internal unattributed default nodes (such as
        // implicit `EpsilonParser` inside `SkipParser`).
        final bySpan = <AstSpan, Parser<dynamic>>{};
        for (final node in group) {
          final span = origins.spanFor(node);
          if (span == null) continue;
          bySpan.putIfAbsent(span, () => node);
        }
        if (bySpan.length < 2) continue;
        final entries = bySpan.entries.toList(growable: false);
        candidates.add((
          size: size,
          instances: [for (final e in entries) e.value],
          spanEntries: entries,
          rawGroup: group,
        ));
      } else {
        candidates.add((
          size: size,
          instances: group,
          spanEntries: null,
          rawGroup: group,
        ));
      }
    }

    // Report maximal duplicate subtrees first and suppress child groups whose
    // instances are all strict local descendants of already-reported groups.
    candidates.sort((a, b) => b.size.compareTo(a.size));
    final coveredDescendants = Set<Parser<dynamic>>.identity();

    for (final candidate in candidates) {
      if (candidate.instances.every(coveredDescendants.contains)) continue;

      final entries = candidate.spanEntries;
      if (entries != null) {
        final firstSpan = entries.first.key;
        final repeated = entries[1];
        final relatedLocations = <GraphRelatedLocation>[
          GraphRelatedLocation(
            span: firstSpan,
            message: 'First identical parser instance declared here.',
          ),
          for (var i = 2; i < entries.length; i++)
            GraphRelatedLocation(
              span: entries[i].key,
              message: 'Another identical parser instance declared here.',
            ),
        ];

        output.add(
          GraphIssue(
            kind: GraphIssueKind.duplicateParser,
            parser: repeated.value,
            message:
                '${entries.length} structurally identical instances of this '
                'parser exist in the grammar; extract and reuse a shared '
                'parser instance.',
            primarySpan: repeated.key,
            owningRule: owningRuleOf(repeated.value),
            relatedParsers: [
              entries.first.value,
              for (var i = 2; i < entries.length; i++) entries[i].value,
            ],
            relatedLocations: relatedLocations,
          ),
        );
      } else {
        // Direct raw `Analyzer` test without AST spans.
        final group = candidate.rawGroup;
        final repeated = group[1];
        output.add(
          GraphIssue(
            kind: GraphIssueKind.duplicateParser,
            parser: repeated,
            message:
                '${group.length} structurally identical instances of this '
                'parser exist in the grammar; reuse a shared parser instance.',
            owningRule: owningRuleOf(repeated),
            relatedParsers: [group.first, ...group.skip(2)],
          ),
        );
      }

      for (final instance in candidate.instances) {
        _collectStrictLocalDescendants(instance, origins, coveredDescendants);
      }
    }
  }

  /// Counts non-synthetic nodes in [root]'s local subtree, treating each nested
  /// parser reference boundary (`origins.isRuleWrapper`) as a single atomic
  /// node so `ref0(x)` does not inflate the size with `x`'s body.
  ///
  /// When AST origins are recorded, unattributed internal default
  /// [EpsilonParser] nodes (such as the implicit `after` parser inside a
  /// one-sided `.skip(before: ...)`) are excluded from the count.
  static int _localSubtreeSize(Parser<dynamic> root, ParserOriginMap origins) {
    final hasRecordedOrigins = origins.nodeOrigins.isNotEmpty;
    final visited = Set<Parser<dynamic>>.identity();
    final stack = <Parser<dynamic>>[root];
    var count = 0;
    while (stack.isNotEmpty) {
      final current = stack.removeLast();
      if (!visited.add(current)) continue;
      final isImplicitEpsilon =
          hasRecordedOrigins &&
          current is EpsilonParser &&
          origins.spanFor(current) == null;
      if (!origins.isSynthetic(current) && !isImplicitEpsilon) count++;
      if (!identical(current, root) && origins.isRuleWrapper(current)) continue;
      if (current is SettableParser && current.delegate is FailureParser) {
        continue;
      }
      stack.addAll(current.children);
    }
    return count;
  }

  static void _collectStrictLocalDescendants(
    Parser<dynamic> root,
    ParserOriginMap origins,
    Set<Parser<dynamic>> out,
  ) {
    final stack = <Parser<dynamic>>[...root.children];
    final visited = Set<Parser<dynamic>>.identity()..add(root);
    while (stack.isNotEmpty) {
      final current = stack.removeLast();
      if (!visited.add(current)) continue;
      out.add(current);
      if (origins.isRuleWrapper(current)) continue;
      stack.addAll(current.children);
    }
  }

  static void _checkOverlappingChoicesOnAnalyzer(
    Analyzer analyzer, {
    required ParserOriginMap origins,
    required RuleKey? Function(Parser<dynamic>) owningRuleOf,
    required Set<Parser<dynamic>> visitedParsers,
    required List<GraphIssue> output,
  }) {
    for (final parser in analyzer.parsers) {
      if (!visitedParsers.add(parser)) continue;
      final owner = owningRuleOf(parser);
      const OverlappingChoiceLinterRule().run(analyzer, parser, (issue) {
        if (issue.indexes.length < 2 || issue.related.length < 2) return;
        final i = issue.indexes[0];
        final j = issue.indexes[1];
        final branchI = issue.related[0];
        final branchJ = issue.related[1];
        if (origins.isSynthetic(branchI) || origins.isSynthetic(branchJ)) {
          return;
        }
        if (branchI.children.isEmpty || branchJ.children.isEmpty) return;
        if (branchI.children.first is OpaqueParser ||
            branchJ.children.first is OpaqueParser) {
          return;
        }
        final firstSpan = origins.childSpanFor(parser, i);
        final secondSpan = origins.childSpanFor(parser, j);
        output.add(
          GraphIssue(
            kind: GraphIssueKind.overlappingChoice,
            parser: parser,
            message:
                'Choice branches at index $i and $j share an identical '
                'leading prefix; factor out the common prefix.',
            primarySpan: secondSpan,
            owningRule: owner,
            primaryChildIndex: j,
            relatedParsers: [branchI],
            relatedLocations: [
              if (firstSpan != null && firstSpan != secondSpan)
                GraphRelatedLocation(
                  span: firstSpan,
                  message: 'Earlier branch $i shares the same leading prefix.',
                ),
            ],
          ),
        );
      });
    }
  }

  /// Returns the unique BMP UTF-16 code unit matched by [predicate], or `null`
  /// if [predicate] matches zero or more than one code unit.
  static int? _singleExactCodeUnit(CharacterPredicate predicate) {
    int? matched;
    for (var code = 0; code < 0x80; code++) {
      if (predicate.test(code)) {
        if (matched != null) return null;
        matched = code;
      }
    }
    for (var code = 0x80; code <= 0xffff; code++) {
      if (predicate.test(code)) {
        if (matched != null) return null;
        matched = code;
      }
    }
    return matched;
  }

  static String _escapeSingleQuoted(String value) => value
      .replaceAll(r'\', r'\\')
      .replaceAll("'", r"\'")
      .replaceAll('\n', r'\n')
      .replaceAll('\r', r'\r')
      .replaceAll('\t', r'\t');

  /// Pure public-API subsumption test over any two UTF-16 [CharacterPredicate]s:
  /// returns `true` iff every code unit matched by [inner] is also matched by
  /// [outer].
  static bool characterPredicateSubsumes(
    CharacterPredicate outer,
    CharacterPredicate inner,
  ) {
    if (outer.isEqualTo(inner)) return true;
    // Fast ASCII rejection path (`0x00..0x7F`) catches nearly all non-subsuming
    // pairs immediately before scanning the full BMP.
    for (var code = 0; code < 0x80; code++) {
      if (inner.test(code) && !outer.test(code)) return false;
    }
    for (var code = 0x80; code <= 0xffff; code++) {
      if (inner.test(code) && !outer.test(code)) return false;
    }
    return true;
  }

  static List<GraphIssue> _deduplicateIssues(List<GraphIssue> issues) {
    final seenSpans = <(GraphIssueKind, AstSpan)>{};
    final result = <GraphIssue>[];
    for (final issue in issues) {
      final span = issue.primarySpan;
      if (span != null && !seenSpans.add((issue.kind, span))) {
        continue;
      }
      result.add(issue);
    }
    return result;
  }
}
