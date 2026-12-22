import 'package:petitparser/petitparser.dart';
import 'package:petitparser/reflection.dart';

import 'parser_origin_map.dart';
import 'symbolic_evaluator.dart';

/// Classification of Tier 2 correctness graph warnings backed by
/// `package:petitparser`'s [Analyzer].
enum GraphIssueKind {
  leftRecursion('left_recursion'),
  nullableRepeater('nullable_repeater'),
  unresolvedSettable('unresolved_settable'),
  unnecessaryResolvable('unnecessary_resolvable'),
  unreachableChoice('unreachable_choice'),
  shadowedChoice('shadowed_choice'),
  repeatedChoice('repeated_choice'),
  nullableLimit('nullable_limit'),
  nullableLookahead('nullable_lookahead'),
  unreachableOptional('unreachable_optional');

  const GraphIssueKind(this.ruleName);

  /// Unprefixed diagnostic code name registered in `petitparser_analyzer_plugin`
  /// (namespaced by `analysis_server_plugin` as
  /// `petitparser_analyzer_plugin/<ruleName>`).
  final String ruleName;
}

/// Secondary clickable source location attached to a [GraphIssue] (surfaced as
/// `DiagnosticMessage` `contextMessages` in `petitparser_analyzer_plugin`).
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
  final Parser<dynamic> parser;

  /// Concise, user-facing problem message.
  final String message;

  /// Primary Dart source span to highlight.
  final AstSpan? primarySpan;

  /// Owning production [RuleKey], if inside a `GrammarDefinition` or mixin.
  final RuleKey? owningRule;

  /// Offending child index (for `ChoiceParser` / `LimitedRepeatingParser`), or
  /// `null` when the issue applies to [parser] directly.
  final int? primaryChildIndex;

  /// Related [Parser] nodes involved in the issue (e.g., shadowing branch,
  /// cycle members, nullable delegate).
  final List<Parser<dynamic>> relatedParsers;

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
  });

  /// Builds single-`Analyzer` reflection state for [grammar]:
  /// - One primary [Analyzer] rooted at `start()` (when present).
  /// - Scoped [Analyzer]s only for rules not reachable from `start()` (or all
  ///   rules in a `mixin ... on GrammarDefinition`).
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

    final scopedAnalyzers = <RuleKey, Analyzer>{};
    for (final entry in grammar.rules.entries) {
      if (startAnalyzer != null && reachedFromStart.contains(entry.value)) {
        continue;
      }
      scopedAnalyzers[entry.key] = Analyzer(entry.value);
    }

    final ownerByParser = _computeRuleOwnership(grammar);
    return GrammarGraphAnalysis._(
      grammar: grammar,
      startAnalyzer: startAnalyzer,
      scopedAnalyzers: scopedAnalyzers,
      ownerByParser: ownerByParser,
    );
  }

  /// Evaluated grammar this analysis covers.
  final EvaluatedGrammar grammar;

  /// Shared [Analyzer] rooted at `start()`, or `null` if the grammar has no
  /// `start()` production (e.g. a mixin or abstract base class).
  final Analyzer? startAnalyzer;

  /// On-demand scoped [Analyzer]s for rules not covered by [startAnalyzer].
  final Map<RuleKey, Analyzer> scopedAnalyzers;

  final Map<Parser<dynamic>, RuleKey> ownerByParser;

  /// Returns the true defining [RuleKey] that owns [parser] (walking stops at
  /// evaluator-owned [ParserOriginMap.ruleWrappers] boundaries).
  RuleKey? owningRuleOf(Parser<dynamic> parser) => ownerByParser[parser];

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
    yield* scopedAnalyzers.values;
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
        // Stop at nested production boundaries (checked by exact wrapper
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

/// Thin structured Tier 2 correctness checks built directly over
/// `package:petitparser`'s [Analyzer].
///
/// ## Why thin structured checks instead of calling `linter()` directly?
///
/// As of `package:petitparser` `7.3.0`, `LinterIssue` in
/// `package:petitparser/src/reflection/linter.dart` only exposes
/// `(rule, parser, description)` where branch indices, cycle hops, and related
/// parsers are interpolated into human-readable English strings. To attach
/// exact AST spans and clickable multi-location `contextMessages` (for example,
/// highlighting shadowed choice branch `j` with a context link to earlier
/// branch `i`, or listing every production hop in a `left_recursion` cycle)
/// without brittle regex parsing of `description`, this class runs thin
/// structured checks directly against a single shared `Analyzer` instance per
/// graph.
///
/// ## How to update when `package:petitparser` adds structured `LinterIssue` metadata
///
/// Once upstream `package:petitparser` exposes structured fields on
/// `LinterIssue` (such as `relatedParsers`, choice branch indices, and cycle
/// members) and exports them from `package:petitparser/reflection.dart`:
///
/// 1. Raise the `petitparser` dependency constraint in
///    `packages/petitparser_static_analysis/pubspec.yaml`.
/// 2. Replace the per-rule body methods below (`_checkLeftRecursion`,
///    `_checkShadowedChoice`, `_checkRepeatedChoice`, `_checkUnreachableChoice`,
///    etc.) with thin adapters that invoke each `LinterRule.run(analyzer, ...)`
///    directly and translate the upstream structured fields into [GraphIssue].
/// 3. Keep [GraphIssue], [GraphIssueKind], and [GraphRelatedLocation] unchanged
///    so `petitparser_analyzer_plugin` and `petitparser_ide_server` require no
///    downstream changes.
abstract final class GraphCorrectnessLinter {
  /// Runs all 10 Milestone 2 correctness graph checks over [evaluation],
  /// returning deduplicated [GraphIssue]s with exact primary and related spans.
  static List<GraphIssue> lint(SymbolicEvaluationResult evaluation) {
    final issues = <GraphIssue>[];
    final origins = evaluation.origins;

    for (final grammar in evaluation.grammars) {
      final analysis = GrammarGraphAnalysis.build(grammar);
      _lintGrammar(grammar, analysis, origins, issues);
    }

    for (final standalone in evaluation.standaloneParsers) {
      _lintStandalone(standalone, origins, issues);
    }

    return _deduplicateIssues(issues);
  }

  /// Runs all 10 correctness checks on a single [Analyzer] graph (useful for
  /// direct unit testing of the graph linter and `OpaqueParser` invariants).
  static List<GraphIssue> lintAnalyzer(
    Analyzer analyzer, {
    required ParserOriginMap origins,
    RuleKey? Function(Parser<dynamic>)? owningRuleOf,
    bool checkUnnecessaryResolvable = false,
    Set<ResolvableParser<dynamic>> ignoredUnnecessaryResolvables = const {},
    AstSpan? rootSpan,
    Iterable<SettableParser<dynamic>> preResolvedUnsetSettables = const [],
  }) {
    final issues = <GraphIssue>[];
    _runChecksOnAnalyzer(
      analyzer,
      origins: origins,
      owningRuleOf: owningRuleOf ?? (_) => null,
      checkUnnecessaryResolvable: checkUnnecessaryResolvable,
      ignoredUnnecessaryResolvables: ignoredUnnecessaryResolvables,
      rootSpan: rootSpan,
      preResolvedUnsetSettables: preResolvedUnsetSettables,
      reportedParsers: Set<Parser<dynamic>>.identity(),
      reportedCycles: [],
      output: issues,
    );
    return _deduplicateIssues(issues);
  }

  static void _lintGrammar(
    EvaluatedGrammar grammar,
    GrammarGraphAnalysis analysis,
    ParserOriginMap origins,
    List<GraphIssue> output,
  ) {
    final visitedParsers = Set<Parser<dynamic>>.identity();
    final reportedCycles = <Set<Parser<dynamic>>>[];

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
    ParserOriginMap origins,
    List<GraphIssue> output,
  ) {
    final analyzer = Analyzer(standalone.parser);
    _runChecksOnAnalyzer(
      analyzer,
      origins: origins,
      owningRuleOf: (_) => null,
      checkUnnecessaryResolvable: !standalone.skipUnnecessaryResolvable,
      ignoredUnnecessaryResolvables: standalone.ignoredUnnecessaryResolvables,
      rootSpan: standalone.origin,
      preResolvedUnsetSettables: standalone.unresolvedUserSettables,
      reportedParsers: Set<Parser<dynamic>>.identity(),
      reportedCycles: [],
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
        origins: origins,
        owningRule: owner,
        emittedUnresolved: emittedUnresolved,
        output: output,
      );
      if (checkUnnecessaryResolvable) {
        _checkUnnecessaryResolvable(
          parser,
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
    final cycle = analyzer.cycleSet(parser).toList(growable: false);
    if (cycle.isEmpty) return;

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

    // Prefer labeling the cycle by participating grammar productions.
    final cycleRuleWrappers = <LabeledParser<dynamic>>[
      for (final node in cycle)
        if (node is LabeledParser && origins.ruleWrappers.contains(node)) node,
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
                "Cycle step ${i + 1}: production '${key?.name ?? wrapper.label}' "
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
            'Left recursion detected: parser directly or indirectly refers to '
            'itself without consuming input, causing an infinite loop or stack '
            'overflow at runtime.',
        primarySpan: primarySpan,
        owningRule: owningRuleOf(entry),
        relatedParsers: cycle,
        relatedLocations: relatedLocations,
      ),
    );
  }

  static void _checkNullableRepeater(
    Analyzer analyzer,
    Parser<dynamic> parser, {
    required ParserOriginMap origins,
    required RuleKey? owningRule,
    required List<GraphIssue> output,
  }) {
    if (parser is RepeatingParser && analyzer.isNullable(parser.delegate)) {
      if (parser is SeparatedRepeatingParser &&
          !analyzer.isNullable(parser.separator)) {
        return;
      }
      final primarySpan = origins.findSpanOrDescendant(parser);
      final relatedLocations = <GraphRelatedLocation>[];
      final relatedParsers = <Parser<dynamic>>[parser.delegate];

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
                    'nullable separator, causing an infinite loop when parsing.'
              : 'Repeater delegates to a nullable parser, causing an infinite '
                    'loop when parsing.',
          primarySpan: primarySpan,
          owningRule: owningRule,
          relatedParsers: relatedParsers,
          relatedLocations: relatedLocations,
        ),
      );
      return;
    }

    if (parser is TrimmingParser) {
      final leftNullable = analyzer.isNullable(parser.left);
      final rightNullable = analyzer.isNullable(parser.right);
      if (!leftNullable && !rightNullable) return;

      final primarySpan = origins.findSpanOrDescendant(parser);
      final relatedLocations = <GraphRelatedLocation>[];
      final relatedParsers = <Parser<dynamic>>[];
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
  }

  static void _checkUnresolvedSettable(
    Parser<dynamic> parser, {
    required ParserOriginMap origins,
    required RuleKey? owningRule,
    required Set<Parser<dynamic>> emittedUnresolved,
    required List<GraphIssue> output,
  }) {
    if (parser is SettableParser &&
        parser.delegate is FailureParser &&
        emittedUnresolved.add(parser)) {
      _emitUnresolvedSettable(
        parser,
        origins: origins,
        owningRule: owningRule,
        output: output,
      );
    }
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
    required ParserOriginMap origins,
    required Set<ResolvableParser<dynamic>> ignoredResolvables,
    required AstSpan? rootSpan,
    required List<GraphIssue> output,
  }) {
    if (parser is! ResolvableParser) return;
    if (ignoredResolvables.contains(parser)) return;
    // Do not stack `unnecessary_resolvable` on top of `unresolved_settable` for
    // an unset `undefined()` parser.
    if (parser is SettableParser && parser.delegate is FailureParser) return;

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

    // 1. `unreachable_choice`: first nullable branch `i < children.length - 1`
    // renders all subsequent branches `j > i` unreachable.
    int? firstNullableIndex;
    for (var i = 0; i < children.length - 1; i++) {
      if (analyzer.isNullable(children[i])) {
        firstNullableIndex = i;
        break;
      }
    }

    if (firstNullableIndex != null) {
      final nullableBranch = children[firstNullableIndex];
      final nullableSpan = origins.childSpanFor(parser, firstNullableIndex);
      final choiceSpan = origins.spanFor(parser);

      // Report each dead branch when distinct child spans exist; otherwise
      // report once on the ChoiceParser itself.
      var reportedPerBranch = false;
      for (var j = firstNullableIndex + 1; j < children.length; j++) {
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
                  '$firstNullableIndex can match empty input, so this branch '
                  'can never be reached.',
              primarySpan: deadSpan,
              owningRule: owningRule,
              primaryChildIndex: j,
              relatedParsers: [nullableBranch],
              relatedLocations: [
                if (nullableSpan != null && nullableSpan != deadSpan)
                  GraphRelatedLocation(
                    span: nullableSpan,
                    message: 'Earlier branch $firstNullableIndex is nullable.',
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
                'Choice branch at index $firstNullableIndex is nullable, '
                'making all subsequent branches unreachable.',
            primarySpan: choiceSpan,
            owningRule: owningRule,
            primaryChildIndex: firstNullableIndex,
            relatedParsers: [nullableBranch],
            relatedLocations: [
              if (nullableSpan != null && nullableSpan != choiceSpan)
                GraphRelatedLocation(
                  span: nullableSpan,
                  message: 'Nullable branch at index $firstNullableIndex.',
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
        : firstNullableIndex + 1;

    final unwrapped = [
      for (var i = 0; i < activeLimit; i++)
        origins.unwrapRuleWrappers(children[i]),
    ];

    final reportedDuplicate = <int>{};
    final reportedShadowed = <int>{};

    // 2. `repeated_choice` and 3. `shadowed_choice`.
    for (var i = 0; i < activeLimit; i++) {
      final firstRaw = children[i];
      final first = unwrapped[i];
      final firstNullable = analyzer.isNullable(firstRaw);
      final firstSpan = origins.childSpanFor(parser, i);

      for (var j = i + 1; j < activeLimit; j++) {
        final second = unwrapped[j];
        final secondSpan = origins.childSpanFor(parser, j);

        if (first.isEqualTo(second)) {
          if (reportedDuplicate.add(j)) {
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
                relatedParsers: [firstRaw],
                relatedLocations: [
                  if (firstSpan != null && firstSpan != secondSpan)
                    GraphRelatedLocation(
                      span: firstSpan,
                      message: 'First occurrence at branch index $i.',
                    ),
                ],
              ),
            );
          }
          continue;
        }

        if (!firstNullable &&
            !reportedDuplicate.contains(j) &&
            !reportedShadowed.contains(j) &&
            _isShadowed(first, second, origins)) {
          reportedShadowed.add(j);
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
              relatedParsers: [firstRaw],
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
      }
    }
  }

  static void _checkNullableLimit(
    Analyzer analyzer,
    Parser<dynamic> parser, {
    required ParserOriginMap origins,
    required RuleKey? owningRule,
    required List<GraphIssue> output,
  }) {
    if (parser is! LimitedRepeatingParser) return;
    if (!analyzer.isNullable(parser.limit)) return;

    final limitSpan = origins.childSpanFor(parser, 1);
    final repeaterSpan = origins.spanFor(parser);
    final relatedLocations = <GraphRelatedLocation>[];
    if (repeaterSpan != null && repeaterSpan != limitSpan) {
      relatedLocations.add(
        GraphRelatedLocation(
          span: repeaterSpan,
          message: 'Limited repeater terminates immediately on nullable limit.',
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
        relatedParsers: [parser.limit],
        relatedLocations: relatedLocations,
      ),
    );
  }

  static void _checkNullableLookahead(
    Analyzer analyzer,
    Parser<dynamic> parser, {
    required ParserOriginMap origins,
    required RuleKey? owningRule,
    required List<GraphIssue> output,
  }) {
    final bool isPositive;
    final Parser<dynamic> delegate;
    if (parser is AndParser && analyzer.isNullable(parser.delegate)) {
      isPositive = true;
      delegate = parser.delegate;
    } else if (parser is NotParser && analyzer.isNullable(parser.delegate)) {
      isPositive = false;
      delegate = parser.delegate;
    } else {
      return;
    }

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
        relatedParsers: [delegate],
        relatedLocations: relatedLocations,
      ),
    );
  }

  static void _checkUnreachableOptional(
    Analyzer analyzer,
    Parser<dynamic> parser, {
    required ParserOriginMap origins,
    required RuleKey? owningRule,
    required List<GraphIssue> output,
  }) {
    if (parser is! OptionalParser) return;
    if (!analyzer.isNullable(parser.delegate)) return;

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
        relatedParsers: [parser.delegate],
        relatedLocations: relatedLocations,
      ),
    );
  }

  /// Mirrors `package:petitparser`'s `ShadowedChoice._isShadowed` using only
  /// public `package:petitparser` APIs (zero internal imports).
  static bool _isShadowed(
    Parser<dynamic> first,
    Parser<dynamic> second,
    ParserOriginMap origins,
  ) {
    if (first is StringIgnoreCaseParser && second is StringParser) {
      return _startsWithIgnoreCase(second.literal, first.literal);
    }
    if (first is StringParser && second is StringParser) {
      return second is! StringIgnoreCaseParser &&
          second.literal.startsWith(first.literal);
    }
    if (first is SingleCharacterParser &&
        second is StringParser &&
        second.literal.isNotEmpty) {
      final code = second.literal.codeUnitAt(0);
      if (second is StringIgnoreCaseParser) {
        final lower = code | 0x20;
        if (0x61 <= lower && lower <= 0x7a) {
          return first.predicate.test(lower) &&
              first.predicate.test(lower & ~0x20);
        }
      }
      return first.predicate.test(code);
    }
    if (first is SingleCharacterParser && second is SingleCharacterParser) {
      return characterPredicateSubsumes(first.predicate, second.predicate);
    }
    if (second is SequentialParser && second.children.isNotEmpty) {
      final secondHead = origins.unwrapRuleWrappers(second.children.first);
      return first.isEqualTo(secondHead);
    }
    return false;
  }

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

  static bool _startsWithIgnoreCase(String value, String prefix) {
    if (prefix.length > value.length) return false;
    for (var i = 0; i < prefix.length; i++) {
      final a = prefix.codeUnitAt(i);
      final b = value.codeUnitAt(i);
      if (a == b) continue;
      final lower = a | 0x20;
      if (0x61 <= lower && lower <= 0x7a && lower == (b | 0x20)) continue;
      return false;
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
