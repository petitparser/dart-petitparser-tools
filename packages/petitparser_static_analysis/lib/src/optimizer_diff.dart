import 'package:petitparser/petitparser.dart';
import 'package:petitparser/reflection.dart';

import 'fast_duplicate.dart';
import 'graph_linter.dart';
import 'parser_origin_map.dart';
import 'symbolic_evaluator.dart';

/// Semantic category of an optimization rewrite discovered via behavioral
/// probing (never `runtimeType.toString()`).
enum OptimizerRewriteKind {
  characterRepeater('Character repeater collapse', 'character_repeater'),
  flattenChoice('Flatten nested choice', 'nested_choice'),
  mergeCharacterChoice(
    'Merge adjacent character choice',
    'unmerged_character_choice',
  ),
  mergeStringSequence('Merge literal string sequence', 'merge_string_sequence'),
  pruneChoice('Prune duplicate or unreachable choice', 'repeated_choice'),
  removeDelegate('Remove redundant delegate', null),
  removeDuplicate('Deduplicate identical parser', 'duplicate_parser'),
  removeUnnecessaryFlatten('Remove unnecessary flatten', 'unnecessary_flatten'),
  simplifyCombinators(
    'Simplify redundant combinator',
    'redundant_skip_or_trim',
  ),
  other('Optimizer rewrite', null);

  const OptimizerRewriteKind(this.title, this.relatedLintRule);

  /// Human-readable title for the Optimizer Diff UI.
  final String title;

  /// Matching `petitparser_analyzer_plugin` rule name when a direct source
  /// diagnostic / quick fix corresponds to this optimization.
  final String? relatedLintRule;
}

/// A single rewrite performed during label-preserving optimization.
final class OptimizerRewrite {
  const OptimizerRewrite({
    required this.kind,
    required this.description,
    this.owningRule,
    this.span,
  });

  final OptimizerRewriteKind kind;
  final String description;
  final RuleKey? owningRule;
  final AstSpan? span;
}

/// Per-production summary of node-count reduction and rewrites.
final class OptimizerRuleSummary {
  const OptimizerRuleSummary({
    required this.ruleKey,
    required this.beforeNodeCount,
    required this.afterNodeCount,
    required this.rewrites,
  });

  final RuleKey ruleKey;
  final int beforeNodeCount;
  final int afterNodeCount;
  final List<OptimizerRewrite> rewrites;

  int get nodesRemoved => beforeNodeCount - afterNodeCount;
}

/// Result of running label-preserving optimization (using
/// [FastRemoveDuplicate]) on a cloned copy of an [EvaluatedGrammar] or
/// standalone [Parser].
final class OptimizerDiffResult {
  const OptimizerDiffResult({
    required this.beforeNodeCount,
    required this.afterNodeCount,
    required this.rewrites,
    required this.ruleSummaries,
    required this.optimizedRoot,
    required this.optimizedRules,
    required this.optimizedOrigins,
  });

  /// Total distinct parser nodes reachable before optimization.
  final int beforeNodeCount;

  /// Total distinct parser nodes reachable after optimization.
  final int afterNodeCount;

  /// Ordered list of individual optimization rewrites with Dart source spans.
  final List<OptimizerRewrite> rewrites;

  /// Per-production node counts and rewrites (for grammar diffs).
  final Map<RuleKey, OptimizerRuleSummary> ruleSummaries;

  /// Optimized root parser (cloned; original graph is untouched).
  final Parser<dynamic> optimizedRoot;

  /// Optimized rule boundary wrappers keyed by [RuleKey] (ready for before/
  /// after Railroad SVG comparison).
  final Map<RuleKey, LabeledParser<dynamic>> optimizedRules;

  /// Origin map for [optimizedRoot] / [optimizedRules] preserving rule wrapper
  /// identity and surviving node spans.
  final ParserOriginMap optimizedOrigins;

  /// Number of parser nodes eliminated (may be 0 if already optimal).
  int get nodesRemoved => beforeNodeCount - afterNodeCount;

  /// Percentage node reduction (`0.0..100.0`).
  double get reductionPercent =>
      beforeNodeCount == 0 ? 0.0 : (nodesRemoved * 100.0) / beforeNodeCount;
}

/// Computes label-preserving optimizer diffs using [FastRemoveDuplicate] and
/// behavioral probing of `package:petitparser`'s [allOptimizerRules].
abstract final class OptimizerDiff {
  /// Computes an [OptimizerDiffResult] for [grammar] (rooted at `start()` when
  /// present, or a synthetic root spanning all rules for mixins/abstract
  /// grammars).
  ///
  /// The original [grammar] graph is cloned before optimizing so no nodes are
  /// mutated in place.
  static OptimizerDiffResult computeGrammar(
    EvaluatedGrammar grammar, {
    GrammarGraphAnalysis? analysis,
  }) {
    final graphAnalysis = analysis ?? GrammarGraphAnalysis.build(grammar);
    final origins = grammar.origins;

    // Collect every rule wrapper so even unreachable or mixin rules are cloned
    // coherently in a single graph clone without introducing a synthetic
    // ChoiceParser (which `PruneChoice` would falsely prune on mixins with
    // nullable rules).
    final hasStart = grammar.startParser != null;
    final originalRoot =
        grammar.startParser ??
        (grammar.rules.isEmpty
            ? failure<Object?>(message: 'empty grammar')
            : grammar.rules.values.first);

    final clone = _cloneGrammarGraph(
      originalRoot: originalRoot,
      rules: grammar.rules,
      origins: origins,
    );

    final beforeTotal = hasStart
        ? _countDistinctNodes(clone.clonedRoot, clone.clonedRules.values)
        : (clone.clonedRules.isEmpty
              ? 0
              : _countDistinctNodes(
                  clone.clonedRules.values.first,
                  clone.clonedRules.values.skip(1),
                ));
    final beforeByRule = <RuleKey, int>{
      for (final entry in clone.clonedRules.entries)
        entry.key: _countRuleOwnedNodes(entry.value, clone.clonedRuleWrappers),
    };

    // Map each cloned node to its owning rule BEFORE optimization so rewrites
    // attribute cleanly to the rule that authored the pattern.
    final ownerByClonedNode = Map<Parser<dynamic>, RuleKey>.identity();
    for (final entry in clone.cloneToOriginal.entries) {
      final owner = graphAnalysis.owningRuleOf(entry.value);
      if (owner != null) {
        ownerByClonedNode[entry.key] = owner;
      }
    }

    final rewrites = <OptimizerRewrite>[];
    final rules = _buildLabelPreservingRules(
      protectedWrappers: clone.clonedRuleWrappers,
      onRewrite: (kind, source, target) {
        final origSource = clone.cloneToOriginal[source];
        final owner =
            ownerByClonedNode[source] ??
            (origSource == null
                ? null
                : graphAnalysis.owningRuleOf(origSource));
        final span = origSource == null
            ? null
            : origins.findSpanOrDescendant(origSource);

        // Carry ownership and span onto newly created target nodes so later
        // optimization iterations retain attribution.
        if (owner != null) {
          ownerByClonedNode.putIfAbsent(target, () => owner);
        }
        if (origSource != null && !clone.cloneToOriginal.containsKey(target)) {
          clone.cloneToOriginal[target] = origSource;
        }
        if (span != null && clone.clonedOrigins.spanFor(target) == null) {
          clone.clonedOrigins.recordNode(target, span);
        }

        rewrites.add(
          OptimizerRewrite(
            kind: kind,
            description: '${kind.title}: $source -> $target',
            owningRule: owner,
            span: span,
          ),
        );
      },
    );

    // Optimize the primary root (when `start()` exists), then any disconnected
    // or mixin rule roots directly.
    final optimizedRules = <RuleKey, LabeledParser<dynamic>>{};
    final visitedAfter = Set<Parser<dynamic>>.identity();
    Parser<dynamic> optimizedRoot;
    if (hasStart) {
      optimizedRoot = optimize(clone.clonedRoot, rules: rules);
      visitedAfter.addAll(allParser(optimizedRoot));
    } else {
      optimizedRoot = clone.clonedRoot;
    }

    for (final entry in clone.clonedRules.entries) {
      final wrapper = entry.value;
      if (visitedAfter.contains(wrapper)) {
        optimizedRules[entry.key] = wrapper;
      } else {
        final opt = optimize(wrapper, rules: rules);
        if (opt is LabeledParser) {
          optimizedRules[entry.key] = opt;
          visitedAfter.addAll(allParser(opt));
        } else {
          final rewrapped = LabelParser<dynamic>(opt, entry.key.name);
          clone.clonedOrigins.registerRuleWrapper(
            entry.key,
            rewrapped,
            origins.ruleDefinitions[entry.key] ?? grammar.declarationSpan,
          );
          optimizedRules[entry.key] = rewrapped;
          visitedAfter.addAll(allParser(rewrapped));
        }
      }
    }
    if (!hasStart && optimizedRules.isNotEmpty) {
      optimizedRoot = optimizedRules.values.first;
    }

    final afterTotal = hasStart
        ? _countDistinctNodes(optimizedRoot, optimizedRules.values)
        : (optimizedRules.isEmpty
              ? 0
              : _countDistinctNodes(
                  optimizedRules.values.first,
                  optimizedRules.values.skip(1),
                ));
    final rewritesByRule = <RuleKey, List<OptimizerRewrite>>{};
    for (final rewrite in rewrites) {
      if (rewrite.owningRule != null) {
        (rewritesByRule[rewrite.owningRule!] ??= []).add(rewrite);
      }
    }

    final ruleSummaries = <RuleKey, OptimizerRuleSummary>{};
    for (final entry in optimizedRules.entries) {
      final key = entry.key;
      ruleSummaries[key] = OptimizerRuleSummary(
        ruleKey: key,
        beforeNodeCount: beforeByRule[key] ?? 0,
        afterNodeCount: _countRuleOwnedNodes(
          entry.value,
          clone.clonedOrigins.ruleWrappers,
        ),
        rewrites: List.unmodifiable(rewritesByRule[key] ?? const []),
      );
    }

    return OptimizerDiffResult(
      beforeNodeCount: beforeTotal,
      afterNodeCount: afterTotal,
      rewrites: List.unmodifiable(rewrites),
      ruleSummaries: Map.unmodifiable(ruleSummaries),
      optimizedRoot: optimizedRoot,
      optimizedRules: Map.unmodifiable(optimizedRules),
      optimizedOrigins: clone.clonedOrigins,
    );
  }

  /// Computes an [OptimizerDiffResult] for a standalone [Parser] graph without
  /// mutating [parser].
  static OptimizerDiffResult computeParser(
    Parser<dynamic> parser, {
    ParserOriginMap? origins,
  }) {
    final sourceOrigins = origins ?? ParserOriginMap();
    final clone = _cloneGrammarGraph(
      originalRoot: parser,
      rules: const {},
      origins: sourceOrigins,
    );
    final beforeTotal = allParser(clone.clonedRoot).length;
    final rewrites = <OptimizerRewrite>[];
    final rules = _buildLabelPreservingRules(
      protectedWrappers: clone.clonedRuleWrappers,
      onRewrite: (kind, source, target) {
        final origSource = clone.cloneToOriginal[source];
        final span = origSource == null
            ? null
            : sourceOrigins.findSpanOrDescendant(origSource);
        if (origSource != null && !clone.cloneToOriginal.containsKey(target)) {
          clone.cloneToOriginal[target] = origSource;
        }
        if (span != null && clone.clonedOrigins.spanFor(target) == null) {
          clone.clonedOrigins.recordNode(target, span);
        }
        rewrites.add(
          OptimizerRewrite(
            kind: kind,
            description: '${kind.title}: $source -> $target',
            span: span,
          ),
        );
      },
    );

    final optimizedRoot = optimize(clone.clonedRoot, rules: rules);
    final afterTotal = allParser(optimizedRoot).length;

    return OptimizerDiffResult(
      beforeNodeCount: beforeTotal,
      afterNodeCount: afterTotal,
      rewrites: List.unmodifiable(rewrites),
      ruleSummaries: const {},
      optimizedRoot: optimizedRoot,
      optimizedRules: const {},
      optimizedOrigins: clone.clonedOrigins,
    );
  }

  /// Classifies an upstream [OptimizeRule] via lightweight behavioral probes
  /// (never `runtimeType.toString()`, making it safe under minification and
  /// obfuscation).
  static OptimizerRewriteKind classifyOptimizeRule(OptimizeRule rule) {
    // 1. RemoveDelegate: strips a `LabelParser` wrapper.
    final probeLabeled = char('a').labeled('probe');
    if (_ruleReplaces(rule, probeLabeled, probeLabeled)) {
      return OptimizerRewriteKind.removeDelegate;
    }
    // 2. RemoveDuplicate: replaces second identical leaf in a sequence.
    final probeDup = seq2(char('a'), char('a'));
    if (_ruleReplaces(rule, probeDup, probeDup.children[1])) {
      return OptimizerRewriteKind.removeDuplicate;
    }
    // 3. CharacterRepeater: collapses `char('a').star().flatten()`.
    final probeCharRep = char('a').star().flatten();
    if (_ruleReplaces(rule, probeCharRep, probeCharRep)) {
      return OptimizerRewriteKind.characterRepeater;
    }
    // 4. FlattenChoice: flattens nested string choices (using `string(...)` so
    //    `MergeCharacterChoice` cannot trigger on the same probe).
    final probeNestedChoice = [
      string('aa'),
      [string('bb'), string('cc')].toChoiceParser(),
    ].toChoiceParser();
    if (_ruleReplaces(rule, probeNestedChoice, probeNestedChoice)) {
      return OptimizerRewriteKind.flattenChoice;
    }
    // 5. MergeCharacterChoice: merges `[char('a'), char('b')].toChoiceParser()`.
    final probeCharChoice = [char('a'), char('b')].toChoiceParser();
    if (_ruleReplaces(rule, probeCharChoice, probeCharChoice)) {
      return OptimizerRewriteKind.mergeCharacterChoice;
    }
    // 6. MergeStringSequence: collapses `seq2(char('a'), string('bc')).flatten(message: 'abc')`.
    final probeStringSeq = seq2(
      char('a'),
      string('bc'),
    ).flatten(message: 'abc');
    if (_ruleReplaces(rule, probeStringSeq, probeStringSeq)) {
      return OptimizerRewriteKind.mergeStringSequence;
    }
    // 7. PruneChoice: removes duplicate branch in `[string('aa'), string('aa')].toChoiceParser()`.
    final probePrune = [string('aa'), string('aa')].toChoiceParser();
    if (_ruleReplaces(rule, probePrune, probePrune)) {
      return OptimizerRewriteKind.pruneChoice;
    }
    // 8. RemoveUnnecessaryFlatten: strips `char('a').flatten()`.
    final probeFlatten = char('a').flatten();
    if (_ruleReplaces(rule, probeFlatten, probeFlatten)) {
      return OptimizerRewriteKind.removeUnnecessaryFlatten;
    }
    // 9. SimplifyCombinators: strips `char('a').skip()`.
    final probeSkip = char('a').skip();
    if (_ruleReplaces(rule, probeSkip, probeSkip)) {
      return OptimizerRewriteKind.simplifyCombinators;
    }
    return OptimizerRewriteKind.other;
  }

  static bool _ruleReplaces(
    OptimizeRule rule,
    Parser<dynamic> root,
    Parser<dynamic> target,
  ) {
    var replaced = false;
    final _ = optimize(
      root,
      rules: [rule],
      callback: (a, b) {
        if (identical(a, target) && !identical(a, b)) {
          replaced = true;
        }
      },
    );
    return replaced;
  }

  static final List<(OptimizerRewriteKind, OptimizeRule)> _probedDefaultRules =
      [
        for (final rule in allOptimizerRules)
          (classifyOptimizeRule(rule), rule),
      ];

  static List<OptimizeRule> _buildLabelPreservingRules({
    required Set<LabeledParser<dynamic>> protectedWrappers,
    required void Function(
      OptimizerRewriteKind kind,
      Parser<dynamic> source,
      Parser<dynamic> target,
    )
    onRewrite,
  }) {
    final result = <OptimizeRule>[];
    for (final (kind, rule) in _probedDefaultRules) {
      final OptimizeRule effective = switch (kind) {
        OptimizerRewriteKind.removeDelegate => _LabelPreservingRemoveDelegate(
          protectedWrappers,
        ),
        OptimizerRewriteKind.removeDuplicate => FastRemoveDuplicate(
          protectedNodes: protectedWrappers,
        ),
        _ => rule,
      };
      result.add(_TrackingOptimizeRule(kind, effective, onRewrite));
    }
    return result;
  }

  static int _countDistinctNodes(
    Parser<dynamic> root,
    Iterable<Parser<dynamic>> extraRoots,
  ) {
    final seen = Set<Parser<dynamic>>.identity()..addAll(allParser(root));
    for (final extra in extraRoots) {
      if (!seen.contains(extra)) {
        seen.addAll(allParser(extra));
      }
    }
    return seen.length;
  }

  static int _countRuleOwnedNodes(
    LabeledParser<dynamic> wrapper,
    Set<LabeledParser<dynamic>> ruleWrappers,
  ) {
    final visited = Set<Parser<dynamic>>.identity()..add(wrapper);
    final stack = <Parser<dynamic>>[...wrapper.children];
    while (stack.isNotEmpty) {
      final current = stack.removeLast();
      if (current is LabeledParser && ruleWrappers.contains(current)) continue;
      if (!visited.add(current)) continue;
      stack.addAll(current.children);
    }
    // Exclude the boundary wrapper itself so node counts reflect rule content.
    return visited.length - 1;
  }

  static _ClonedGraph _cloneGrammarGraph({
    required Parser<dynamic> originalRoot,
    required Map<RuleKey, LabeledParser<dynamic>> rules,
    required ParserOriginMap origins,
  }) {
    final originalToClone = Map<Parser<dynamic>, Parser<dynamic>>.identity();
    final cloneToOriginal = Map<Parser<dynamic>, Parser<dynamic>>.identity();

    void cloneAll(Parser<dynamic> start) {
      for (final node in allParser(start)) {
        if (originalToClone.containsKey(node)) continue;
        final copy = node.copy();
        originalToClone[node] = copy;
        cloneToOriginal[copy] = node;
      }
    }

    cloneAll(originalRoot);
    for (final wrapper in rules.values) {
      cloneAll(wrapper);
    }

    // Rewire every cloned node's child pointers to the cloned instances.
    for (final entry in originalToClone.entries) {
      final original = entry.key;
      final cloned = entry.value;
      for (final child in original.children) {
        final clonedChild = originalToClone[child];
        if (clonedChild != null && !identical(child, clonedChild)) {
          cloned.replace(child, clonedChild);
        }
      }
    }

    final clonedOrigins = ParserOriginMap();
    final clonedRules = <RuleKey, LabeledParser<dynamic>>{};
    final clonedRuleWrappers = Set<LabeledParser<dynamic>>.identity();

    for (final entry in rules.entries) {
      final clonedWrapper = originalToClone[entry.value];
      if (clonedWrapper is LabeledParser) {
        clonedRules[entry.key] = clonedWrapper;
        clonedRuleWrappers.add(clonedWrapper);
        final defSpan =
            origins.ruleDefinitions[entry.key] ??
            origins.spanFor(entry.value) ??
            const AstSpan(filePath: '', offset: 0, length: 0);
        clonedOrigins.registerRuleWrapper(entry.key, clonedWrapper, defSpan);
      }
    }

    for (final entry in originalToClone.entries) {
      final span = origins.spanFor(entry.key);
      if (span != null && !clonedOrigins.isRuleWrapper(entry.value)) {
        clonedOrigins.recordNode(entry.value, span);
      }
      if (origins.isSynthetic(entry.key)) {
        clonedOrigins.markSynthetic(entry.value);
      }
      final childrenMap = origins.childOrigins[entry.key];
      if (childrenMap != null) {
        for (final childEntry in childrenMap.entries) {
          clonedOrigins.recordChild(
            entry.value,
            childEntry.key,
            childEntry.value,
          );
        }
      }
    }

    return _ClonedGraph(
      clonedRoot: originalToClone[originalRoot]!,
      clonedRules: clonedRules,
      clonedRuleWrappers: clonedRuleWrappers,
      cloneToOriginal: cloneToOriginal,
      clonedOrigins: clonedOrigins,
    );
  }
}

final class _ClonedGraph {
  const _ClonedGraph({
    required this.clonedRoot,
    required this.clonedRules,
    required this.clonedRuleWrappers,
    required this.cloneToOriginal,
    required this.clonedOrigins,
  });

  final Parser<dynamic> clonedRoot;
  final Map<RuleKey, LabeledParser<dynamic>> clonedRules;
  final Set<LabeledParser<dynamic>> clonedRuleWrappers;
  final Map<Parser<dynamic>, Parser<dynamic>> cloneToOriginal;
  final ParserOriginMap clonedOrigins;
}

/// Strips `SettableParser` and non-boundary `LabelParser` delegates while
/// preserving evaluator-owned production boundary wrappers ([protectedWrappers])
/// by exact object identity.
final class _LabelPreservingRemoveDelegate extends OptimizeRule {
  const _LabelPreservingRemoveDelegate(this.protectedWrappers);

  final Set<Parser<dynamic>> protectedWrappers;

  @override
  void run<R>(Analyzer analyzer, Parser<R> parser, ReplaceParser<R> replace) {
    if (protectedWrappers.contains(parser)) return;
    if (parser is DelegateParser<R, R> &&
        (parser is SettableParser<R> || parser is LabelParser<R>)) {
      final seen = Set<Parser<dynamic>>.identity()..add(parser);
      var target = parser.delegate;
      while (target is DelegateParser<R, R> &&
          (target is SettableParser<R> ||
              (target is LabelParser<R> &&
                  !protectedWrappers.contains(target))) &&
          seen.add(target)) {
        target = target.delegate;
      }
      if (!identical(target, parser)) {
        replace(parser, target);
      }
    }
  }
}

final class _TrackingOptimizeRule extends OptimizeRule {
  const _TrackingOptimizeRule(this.kind, this.inner, this.onRewrite);

  final OptimizerRewriteKind kind;
  final OptimizeRule inner;
  final void Function(
    OptimizerRewriteKind kind,
    Parser<dynamic> source,
    Parser<dynamic> target,
  )
  onRewrite;

  @override
  void run<R>(Analyzer analyzer, Parser<R> parser, ReplaceParser<R> replace) {
    inner.run<R>(analyzer, parser, (source, target) {
      if (!identical(source, target)) {
        onRewrite(kind, source, target);
      }
      replace(source, target);
    });
  }
}
