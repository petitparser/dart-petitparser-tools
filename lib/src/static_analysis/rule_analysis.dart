import 'package:more/graph.dart' show StorageStrategy, tarjanStronglyConnected;
import 'package:petitparser/petitparser.dart';

import 'graph_linter.dart';
import 'opaque_parser.dart';
import 'parser_origin_map.dart';
import 'symbolic_evaluator.dart';

/// Structured outcome of looking up a rule by name in [RuleAnalysis].
///
/// Explicitly distinguishes parametrized parsers (`ref1`..`ref9`) and
/// unknown rule names rather than silently falling back to `start()`.
sealed class RuleLookupResult {
  /// Base constructor for [RuleLookupResult] subtypes.
  const RuleLookupResult();
}

/// The rule exists and is a callable non-parametrized parser.
final class RuleLookupFound extends RuleLookupResult {
  /// Creates a [RuleLookupFound] result for [key] and [wrapper].
  const RuleLookupFound(this.key, this.wrapper);

  /// Matched rule key.
  final RuleKey key;

  /// Evaluator-owned [LabeledParser] boundary wrapper for the rule.
  final LabeledParser<Object?> wrapper;
}

/// The rule exists but is a parametrized parser (`ref1`..`ref9`) and
/// cannot be executed or inspected as a standalone entry rule.
final class RuleLookupParametrized extends RuleLookupResult {
  /// Creates a [RuleLookupParametrized] result.
  const RuleLookupParametrized({
    required this.key,
    required this.parameterCount,
    required this.callSiteCount,
  });

  /// Matched parametrized rule key.
  final RuleKey key;

  /// Number of required parameters declared on the helper method.
  final int parameterCount;

  /// Number of `refN(...)` call sites referencing this helper in the grammar.
  final int callSiteCount;

  /// Actionable diagnostic explaining why the rule cannot run standalone.
  String get message =>
      "Parser '${key.name}' is a parametrized parser taking "
      '$parameterCount parameter${parameterCount == 1 ? '' : 's'} '
      '($callSiteCount call site${callSiteCount == 1 ? '' : 's'}) and cannot '
      'be invoked as a standalone entry parser.';
}

/// No rule with the requested name exists in the grammar.
final class RuleLookupNotFound extends RuleLookupResult {
  /// Creates a [RuleLookupNotFound] result.
  const RuleLookupNotFound({
    required this.requestedName,
    required this.availableRules,
  });

  /// Requested rule name that could not be found.
  final String requestedName;

  /// Sorted list of available non-parametrized rule names in the grammar.
  final List<String> availableRules;

  /// Actionable diagnostic listing available rules.
  String get message =>
      "Parser '$requestedName' was not found. Available parsers: "
      '${availableRules.join(', ')}.';
}

/// A terminal parser in a rule's FIRST or FOLLOW set, attributed to its owning
/// Dart parser and source span.
final class AttributedTerminal {
  /// Creates an [AttributedTerminal].
  const AttributedTerminal({
    required this.parser,
    required this.label,
    required this.isEpsilon,
    this.owningRule,
    this.span,
  });

  /// Underlying terminal [Parser] (or epsilon sentinel).
  final Parser<Object?> parser;

  /// Concise human-readable description (e.g., `'a'`, `digit`, `ε`, `$`).
  final String label;

  /// `true` if this entry represents the empty-string / end-of-input sentinel.
  final bool isEpsilon;

  /// Defining parser [RuleKey] that owns [parser], if known.
  final RuleKey? owningRule;

  /// Exact Dart source span for [parser], if recorded in [ParserOriginMap].
  final AstSpan? span;
}

/// Lightweight summary for a single parser rule (safe for CodeLens and
/// Parsers TreeView badges without forcing FIRST/FOLLOW fixpoints).
final class RuleSummary {
  /// Creates a [RuleSummary].
  const RuleSummary({
    required this.key,
    required this.isNullable,
    required this.isReachableFromStart,
    required this.isCyclic,
    required this.isLeftRecursive,
    required this.hasOpaque,
    required this.callees,
    required this.callers,
    this.definitionSpan,
    this.returnType,
  });

  /// Rule key summarized by this entry.
  final RuleKey key;

  /// Whether this rule can match empty input.
  final bool isNullable;

  /// Whether this rule is reachable from `start()`.
  final bool isReachableFromStart;

  /// Whether this rule participates in a direct or mutual recursion cycle.
  final bool isCyclic;

  /// Whether this rule participates in a left-recursion cycle.
  final bool isLeftRecursive;

  /// Whether this rule's own body contains an [OpaqueParser].
  final bool hasOpaque;

  /// Rules directly referenced by this rule.
  final List<RuleKey> callees;

  /// Rules that directly reference this rule.
  final List<RuleKey> callers;

  /// Source span of the rule declaration, if recorded.
  final AstSpan? definitionSpan;

  /// Static Dart return type display string, if available.
  final String? returnType;
}

/// Tiered lazy rule inspector for an [EvaluatedGrammar].
///
/// Lightweight queries ([isRuleNullable], [isReachableFromStart],
/// [directCallees], [directCallers], [isCyclic], [summaryFor]) never trigger
/// expensive FOLLOW fixpoints (reusing `Analyzer` nullability/cycles when
/// queried); attributed [firstSet] and [followSet] lists are computed and
/// memoized per rule on demand.
final class RuleAnalysis {
  /// Creates a [RuleAnalysis] inspector for [grammar].
  RuleAnalysis(this.grammar, {GrammarGraphAnalysis? graphAnalysis})
    : graphAnalysis = graphAnalysis ?? GrammarGraphAnalysis.build(grammar);

  /// Evaluated grammar inspected by this instance.
  final EvaluatedGrammar grammar;

  /// Backing single-`Analyzer` graph analysis for [grammar].
  final GrammarGraphAnalysis graphAnalysis;

  final Map<RuleKey, bool> _nullableCache = {};
  final Map<RuleKey, bool> _hasOpaqueCache = {};
  final Map<RuleKey, List<RuleKey>> _calleesCache = {};
  Map<RuleKey, List<RuleKey>>? _callersCache;
  Set<RuleKey>? _cyclicRulesCache;
  final Map<RuleKey, List<RuleKey>> _leftCycleCache = {};
  final Map<RuleKey, List<AttributedTerminal>> _firstSetCache = {};
  final Map<RuleKey, List<AttributedTerminal>> _followSetCache = {};

  /// Looks up a rule by its unqualified [name], explicitly distinguishing
  /// parametrized parsers and missing names instead of falling back to
  /// `start`.
  ///
  /// When both a superclass rule (for `ref0(super.name)`) and a subclass
  /// override exist in [EvaluatedGrammar.rules], prefers the rule declared on
  /// this grammar.
  RuleLookupResult lookupByName(String name) {
    MapEntry<RuleKey, LabeledParser<dynamic>>? fallback;
    for (final entry in grammar.rules.entries) {
      if (entry.key.name == name) {
        if (grammar.declaredRuleKeys.contains(entry.key) ||
            entry.key.enclosingName == grammar.name) {
          return RuleLookupFound(entry.key, entry.value);
        }
        fallback ??= entry;
      }
    }
    if (fallback != null) {
      return RuleLookupFound(fallback.key, fallback.value);
    }
    for (final entry in grammar.parametrizedRules.entries) {
      if (entry.key.name == name) {
        return RuleLookupParametrized(
          key: entry.key,
          parameterCount: entry.value,
          callSiteCount: grammar.origins.refCallSites[entry.key]?.length ?? 0,
        );
      }
    }
    final uniqueNames = <String>{
      for (final key in grammar.rules.keys) key.name,
    }.toList()..sort();
    return RuleLookupNotFound(requestedName: name, availableRules: uniqueNames);
  }

  /// Memoized lightweight nullability check for [ruleKey] (does NOT compute
  /// FIRST/FOLLOW sets).
  bool isRuleNullable(RuleKey ruleKey) =>
      _nullableCache.putIfAbsent(ruleKey, () {
        final wrapper = grammar.rules[ruleKey];
        if (wrapper == null) return false;
        final analyzer = graphAnalysis.analyzerForRule(ruleKey);
        return analyzer?.isNullable(wrapper) ?? false;
      });

  /// Returns `true` if [ruleKey] is reachable from `start()` (or `false` if the
  /// grammar has no `start()` parser).
  bool isReachableFromStart(RuleKey ruleKey) {
    final startAnalyzer = graphAnalysis.startAnalyzer;
    final wrapper = grammar.rules[ruleKey];
    if (startAnalyzer == null || wrapper == null) return false;
    return startAnalyzer.parsers.contains(wrapper);
  }

  /// Returns `true` if the body of [ruleKey] (within its own parser
  /// boundary) directly contains an [OpaqueParser].
  bool hasOpaque(RuleKey ruleKey) => _hasOpaqueCache.putIfAbsent(ruleKey, () {
    final wrapper = grammar.rules[ruleKey];
    if (wrapper == null) return false;
    final wrappers = grammar.origins.ruleWrappers;
    final visited = Set<Parser<dynamic>>.identity()..add(wrapper);
    final stack = <Parser<dynamic>>[...wrapper.children];
    while (stack.isNotEmpty) {
      final current = stack.removeLast();
      if (current is OpaqueParser) return true;
      if (current is LabeledParser && wrappers.contains(current)) continue;
      if (!visited.add(current)) continue;
      stack.addAll(current.children);
    }
    return false;
  });

  /// Direct parser callees referenced inside [ruleKey]'s own body
  /// (stopping at evaluator-owned `ruleWrappers` by exact identity).
  List<RuleKey> directCallees(RuleKey ruleKey) =>
      _calleesCache.putIfAbsent(ruleKey, () {
        final wrapper = grammar.rules[ruleKey];
        if (wrapper == null) return const [];
        final origins = grammar.origins;
        final wrappers = origins.ruleWrappers;
        final found = <RuleKey>{};
        final visited = Set<Parser<dynamic>>.identity()..add(wrapper);
        final stack = <Parser<dynamic>>[...wrapper.children];
        while (stack.isNotEmpty) {
          final current = stack.removeLast();
          if (current is LabeledParser && wrappers.contains(current)) {
            final targetKey = origins.ruleKeyOf(current);
            if (targetKey != null && grammar.rules.containsKey(targetKey)) {
              found.add(targetKey);
            }
            continue;
          }
          if (!visited.add(current)) continue;
          stack.addAll(current.children);
        }
        return List.unmodifiable(found);
      });

  /// Direct parser callers that reference [ruleKey].
  List<RuleKey> directCallers(RuleKey ruleKey) {
    final callers = _callersCache ??= _buildCallersIndex();
    return callers[ruleKey] ?? const [];
  }

  /// Returns `true` if [ruleKey] participates in any direct or mutual recursion
  /// cycle in the rule dependency graph (Tarjan SCC with size > 1 or self-edge).
  bool isCyclic(RuleKey ruleKey) {
    final cyclic = _cyclicRulesCache ??= _computeCyclicRules();
    return cyclic.contains(ruleKey);
  }

  /// Returns the ordered left-recursion cycle chain starting at [ruleKey], or
  /// an empty list if [ruleKey] is not left-recursive.
  List<RuleKey> leftRecursionCycle(RuleKey ruleKey) =>
      _leftCycleCache.putIfAbsent(ruleKey, () {
        final wrapper = grammar.rules[ruleKey];
        final analyzer = graphAnalysis.analyzerForRule(ruleKey);
        if (wrapper == null || analyzer == null) return const [];
        final cycle = analyzer.cycleSet(wrapper);
        if (cycle.isEmpty) return const [];
        final origins = grammar.origins;
        final rules = <RuleKey>[
          for (final node in cycle)
            if (node is LabeledParser && origins.ruleWrappers.contains(node))
              ?origins.ruleKeyOf(node),
        ];
        return List.unmodifiable(rules);
      });

  /// Returns `true` if [ruleKey] is directly or indirectly left-recursive.
  bool isLeftRecursive(RuleKey ruleKey) =>
      leftRecursionCycle(ruleKey).isNotEmpty;

  /// Returns lightweight badge & navigation metadata for [ruleKey].
  RuleSummary? summaryFor(RuleKey ruleKey) {
    if (!grammar.rules.containsKey(ruleKey)) return null;
    return RuleSummary(
      key: ruleKey,
      isNullable: isRuleNullable(ruleKey),
      isReachableFromStart: isReachableFromStart(ruleKey),
      isCyclic: isCyclic(ruleKey),
      isLeftRecursive: isLeftRecursive(ruleKey),
      hasOpaque: hasOpaque(ruleKey),
      callees: directCallees(ruleKey),
      callers: directCallers(ruleKey),
      definitionSpan: grammar.origins.ruleDefinitions[ruleKey],
      returnType: grammar.ruleTypes[ruleKey],
    );
  }

  /// On-demand attributed FIRST set for [ruleKey] (memoized).
  List<AttributedTerminal> firstSet(RuleKey ruleKey) =>
      _firstSetCache.putIfAbsent(ruleKey, () {
        final wrapper = grammar.rules[ruleKey];
        final analyzer = graphAnalysis.analyzerForRule(ruleKey);
        if (wrapper == null || analyzer == null) return const [];
        return _attributeTerminals(analyzer.firstSet(wrapper));
      });

  /// On-demand attributed FOLLOW set for [ruleKey] (memoized).
  List<AttributedTerminal> followSet(RuleKey ruleKey) =>
      _followSetCache.putIfAbsent(ruleKey, () {
        final wrapper = grammar.rules[ruleKey];
        final analyzer = graphAnalysis.analyzerForRule(ruleKey);
        if (wrapper == null || analyzer == null) return const [];
        return _attributeTerminals(analyzer.followSet(wrapper));
      });

  /// All `refN(...)` call-site spans targeting [ruleKey].
  List<AstSpan> callSitesOf(RuleKey ruleKey) =>
      List.unmodifiable(grammar.origins.refCallSites[ruleKey] ?? const []);

  Map<RuleKey, List<RuleKey>> _buildCallersIndex() {
    final map = <RuleKey, Set<RuleKey>>{
      for (final key in grammar.rules.keys) key: <RuleKey>{},
    };
    for (final caller in grammar.rules.keys) {
      for (final callee in directCallees(caller)) {
        map[callee]?.add(caller);
      }
    }
    return {
      for (final entry in map.entries)
        entry.key: List.unmodifiable(entry.value),
    };
  }

  Set<RuleKey> _computeCyclicRules() {
    final vertices = grammar.rules.keys.toList(growable: false);
    final sccs = tarjanStronglyConnected<RuleKey>(
      vertices,
      successorsOf: directCallees,
      vertexStrategy: StorageStrategy.defaultStrategy(),
    );
    final cyclic = <RuleKey>{};
    for (final scc in sccs) {
      if (scc.length > 1) {
        cyclic.addAll(scc);
      } else if (scc.length == 1) {
        final single = scc.single;
        if (directCallees(single).contains(single)) {
          cyclic.add(single);
        }
      }
    }
    return cyclic;
  }

  List<AttributedTerminal> _attributeTerminals(
    Iterable<Parser<dynamic>> terminals,
  ) {
    final origins = grammar.origins;
    final results = <AttributedTerminal>[];
    for (final parser in terminals) {
      final isEpsilon = parser is EpsilonParser;
      results.add(
        AttributedTerminal(
          parser: parser,
          label: describeTerminal(parser),
          isEpsilon: isEpsilon,
          owningRule: graphAnalysis.owningRuleOf(parser),
          span: origins.findSpanOrDescendant(parser),
        ),
      );
    }
    return List.unmodifiable(results);
  }

  /// Concise display label for a terminal parser in FIRST/FOLLOW/Railroad views.
  static String describeTerminal(Parser<Object?> parser) {
    if (parser is OpaqueParser) return '<opaque: ${parser.description}>';
    if (parser is EpsilonParser) return 'ε';
    if (parser is EndOfInputParser) return r'$ (EOF)';
    if (parser is NewlineParser) return r'\n';
    if (parser is StringIgnoreCaseParser) {
      return '"${parser.literal}"i';
    }
    if (parser is StringParser) {
      return '"${parser.literal}"';
    }
    if (parser is SingleCharacterParser) {
      return parser.message;
    }
    if (parser is CharacterParser) {
      return parser.message;
    }
    if (parser is RepeatingCharacterParser) {
      final quant = _quantifierSuffix(parser.min, parser.max);
      return '${parser.message}$quant';
    }
    if (parser is PredicateParser) {
      return parser.message;
    }
    if (parser is FailureParser) {
      return 'fail(${parser.message})';
    }
    return parser.toString();
  }

  static String _quantifierSuffix(int min, int max) {
    if (min == 0 && max == unbounded) return '*';
    if (min == 1 && max == unbounded) return '+';
    if (min == max) return '{$min}';
    if (max == unbounded) return '{$min,}';
    return '{$min,$max}';
  }
}
