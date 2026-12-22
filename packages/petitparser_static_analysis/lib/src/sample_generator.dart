import 'dart:math' as math;

import 'package:more/graph.dart';
import 'package:petitparser/petitparser.dart';
import 'package:petitparser/reflection.dart';

import 'opaque_parser.dart';
import 'rule_analysis.dart';
import 'symbolic_evaluator.dart';

const int _infDepth = 1 << 28;
const int _defaultMaxCallDepth = 512;
const int _lookaheadStepBudget = 5000;

/// Configuration for min-depth DP sample synthesis.
final class SampleGenerationConfig {
  const SampleGenerationConfig({
    this.count = 5,
    this.seed = 42,
    this.maxDepth = 6,
    this.maxRepeat = 4,
    this.maxLookaheadRetries = 16,
    this.maxVerificationSteps = 50000,
    this.maxCallDepth = _defaultMaxCallDepth,
  });

  /// Maximum number of distinct sample strings to synthesize.
  final int count;

  /// Deterministic PRNG seed.
  final int seed;

  /// Maximum recursion depth before biasing choices toward minimum-depth
  /// terminating branches.
  final int maxDepth;

  /// Upper bound on synthesized repetition counts for unbounded repeaters.
  final int maxRepeat;

  /// Retry budget when synthesizing strings that must satisfy `NotParser`,
  /// `AndParser`, or `LimitedRepeatingParser` constraints.
  final int maxLookaheadRetries;

  /// Maximum parser invocations allowed while verifying each synthesized
  /// candidate.
  final int maxVerificationSteps;

  /// Maximum nested parser call depth allowed during verification (prevents
  /// stack overflow on left-recursive grammars).
  final int maxCallDepth;
}

/// A single synthesized input sample with verification status and metadata.
final class GeneratedSample {
  const GeneratedSample({
    required this.text,
    required this.verified,
    required this.seed,
    required this.attempts,
  });

  /// Synthesized input text.
  final String text;

  /// `true` if the target parser consumed the entire [text] cleanly within the
  /// verification step/depth budget.
  final bool verified;

  /// Deterministic PRNG seed that produced [text].
  final int seed;

  /// 1-based trial number on which [text] was produced.
  final int attempts;

  /// Length of [text] in UTF-16 code units.
  int get length => text.length;
}

/// Result of synthesizing samples for a grammar rule or standalone parser.
final class SampleGenerationResult {
  const SampleGenerationResult({
    required this.targetLabel,
    required this.samples,
    required this.hasOpaque,
    required this.skippedActionKinds,
    required this.uninhabited,
    this.reason,
  });

  /// Human-readable label of the target grammar rule or standalone parser.
  final String targetLabel;

  /// Synthesized distinct samples (verified samples prioritized first).
  final List<GeneratedSample> samples;

  /// Whether the target parser graph contains any [OpaqueParser] placeholder.
  final bool hasOpaque;

  /// Runtime action combinators skipped during static evaluation (`.where`,
  /// `.map`, `.callCC`, etc.).
  final Set<String> skippedActionKinds;

  /// `true` when the target parser graph is provably uninhabited (produces no
  /// finite terminal strings without opaque placeholders).
  final bool uninhabited;

  /// Optional human-readable diagnostic explaining why no verified samples
  /// could be synthesized.
  final String? reason;
}

/// Direct-from-[Parser] terminating sample synthesizer using Tarjan SCC cycle
/// detection and bottom-up minimum-depth dynamic programming.
///
/// Works directly over symbolically evaluated [Parser] graphs (Static Mode) or
/// live [Parser] instances without requiring an intermediate PEG model.
final class SampleGenerator {
  const SampleGenerator._();

  /// Synthesizes up to [SampleGenerationConfig.count] distinct sample inputs
  /// for [ruleName] (or `grammar.startRuleKey` if omitted) in [grammar].
  ///
  /// Throws [ArgumentError] if [ruleName] refers to a parameterized macro
  /// (`ref1`..`ref9`) or an unknown production.
  static SampleGenerationResult generateForGrammar(
    EvaluatedGrammar grammar, {
    String? ruleName,
    SampleGenerationConfig config = const SampleGenerationConfig(),
  }) {
    final analysis = RuleAnalysis(grammar);
    final Parser<dynamic> target;
    final String label;

    if (ruleName != null) {
      final lookup = analysis.lookupByName(ruleName);
      switch (lookup) {
        case RuleLookupFound(:final key, :final wrapper):
          target = wrapper;
          label = '${grammar.name}.${key.name}';
        case RuleLookupParameterized(:final message):
          throw ArgumentError.value(ruleName, 'ruleName', message);
        case RuleLookupNotFound(:final message):
          throw ArgumentError.value(ruleName, 'ruleName', message);
      }
    } else if (grammar.startRuleKey != null &&
        grammar.rules.containsKey(grammar.startRuleKey)) {
      final startKey = grammar.startRuleKey!;
      target = grammar.rules[startKey]!;
      label = '${grammar.name}.${startKey.name}';
    } else if (grammar.rules.isNotEmpty) {
      final firstKey = grammar.rules.keys.first;
      target = grammar.rules[firstKey]!;
      label = '${grammar.name}.${firstKey.name}';
    } else {
      return SampleGenerationResult(
        targetLabel: grammar.name,
        samples: const [],
        hasOpaque: false,
        skippedActionKinds: grammar.skippedActionKinds,
        uninhabited: true,
        reason:
            "Grammar '${grammar.name}' has no non-parameterized productions.",
      );
    }

    return generateForParser(
      target,
      targetLabel: label,
      config: config,
      skippedActionKinds: grammar.skippedActionKinds,
    );
  }

  /// Synthesizes sample inputs for a standalone evaluated parser declaration.
  static SampleGenerationResult generateForStandalone(
    EvaluatedStandaloneParser standalone, {
    SampleGenerationConfig config = const SampleGenerationConfig(),
  }) {
    final label = standalone.enclosingName != null
        ? '${standalone.enclosingName}.${standalone.name}'
        : standalone.name;
    return generateForParser(
      standalone.parser,
      targetLabel: label,
      config: config,
      skippedActionKinds: standalone.skippedActionKinds,
    );
  }

  /// Synthesizes up to [SampleGenerationConfig.count] distinct sample inputs
  /// directly from [parser].
  static SampleGenerationResult generateForParser(
    Parser<dynamic> parser, {
    String targetLabel = 'parser',
    SampleGenerationConfig config = const SampleGenerationConfig(),
    Set<String> skippedActionKinds = const {},
  }) {
    final allNodes = allParser(parser).toList(growable: false);
    final hasOpaque = allNodes.any((n) => n is OpaqueParser);

    if (config.count <= 0) {
      return SampleGenerationResult(
        targetLabel: targetLabel,
        samples: const [],
        hasOpaque: hasOpaque,
        skippedActionKinds: skippedActionKinds,
        uninhabited: false,
      );
    }

    final poolCache = <(CharacterPredicate, bool), List<int>>{};
    final cyclicNodes = _computeCyclicNodes(allNodes);
    final minDepths = _computeMinDepths(allNodes, cyclicNodes, poolCache);

    if ((minDepths[parser] ?? _infDepth) >= _infDepth) {
      if (hasOpaque) {
        return SampleGenerationResult(
          targetLabel: targetLabel,
          samples: const [],
          hasOpaque: true,
          skippedActionKinds: skippedActionKinds,
          uninhabited: false,
          reason:
              'Cannot statically synthesize verified samples because every '
              'derivation path depends on an OpaqueParser (dynamic expression, '
              'external helper, or custom Parser subclass).',
        );
      }
      return SampleGenerationResult(
        targetLabel: targetLabel,
        samples: const [],
        hasOpaque: false,
        skippedActionKinds: skippedActionKinds,
        uninhabited: true,
        reason:
            'Parser produces no finite terminal strings (uninhabited production, '
            'explicit failure(), or ungrounded recursion).',
      );
    }

    final generator = _ParserSampleEngine(
      cyclicNodes: cyclicNodes,
      minDepths: minDepths,
      maxDepth: math.max(1, config.maxDepth),
      maxRepeat: math.max(0, config.maxRepeat),
      maxLookaheadRetries: math.max(1, config.maxLookaheadRetries),
      maxCallDepth: math.max(32, config.maxCallDepth),
      poolCache: poolCache,
    );
    final (guarded, guard) = _buildVerifier(
      parser,
      config.maxVerificationSteps,
      math.max(32, config.maxCallDepth),
    );

    final verified = <GeneratedSample>[];
    final unverified = <GeneratedSample>[];
    final seen = <String>{};
    final maxTrials = math.max(config.count * 32, 96);
    final maxConsecutiveStale = math.max(config.count * 10, 32);
    var staleTrials = 0;

    for (
      var trial = 0;
      trial < maxTrials && verified.length < config.count;
      trial++
    ) {
      final trialSeed = config.seed + trial * 104729;
      final rng = math.Random(trialSeed);
      final candidate = generator.generate(parser, rng);
      if (candidate == null || !seen.add(candidate)) {
        if (++staleTrials >= maxConsecutiveStale) break;
        continue;
      }
      staleTrials = 0;
      final ok = _verifyWithGuard(guarded, guard, candidate);
      final sample = GeneratedSample(
        text: candidate,
        verified: ok,
        seed: trialSeed,
        attempts: trial + 1,
      );
      if (ok) {
        verified.add(sample);
      } else if (unverified.length < config.count) {
        unverified.add(sample);
      }
    }

    final combined = verified.length >= config.count
        ? verified
        : <GeneratedSample>[
            ...verified,
            ...unverified.take(config.count - verified.length),
          ];

    String? reason;
    if (combined.isEmpty) {
      reason =
          'No sample candidates satisfied lookahead or verification '
          'constraints within the synthesis budget.';
    } else if (verified.isEmpty) {
      reason =
          'Generated ${combined.length} candidate(s), but none passed '
          'full-input verification (possible left recursion, strict lookahead, '
          'or end-of-input placement).';
    }

    return SampleGenerationResult(
      targetLabel: targetLabel,
      samples: combined,
      hasOpaque: hasOpaque,
      skippedActionKinds: skippedActionKinds,
      uninhabited: false,
      reason: reason,
    );
  }
}

final class _VerifyBudgetExceeded implements Exception {
  const _VerifyBudgetExceeded();
}

final class _StepGuard {
  int steps = 0;
  int depth = 0;
}

(Parser<dynamic>, _StepGuard) _buildVerifier(
  Parser<dynamic> target,
  int maxSteps,
  int maxCallDepth,
) {
  final guard = _StepGuard();
  final guarded = transformParser(
    target,
    <P>(parser) => parser.callCC((continuation, context) {
      if (++guard.steps > maxSteps) throw const _VerifyBudgetExceeded();
      if (++guard.depth > maxCallDepth) throw const _VerifyBudgetExceeded();
      try {
        return continuation(context);
      } finally {
        guard.depth--;
      }
    }),
  );
  return (guarded, guard);
}

bool _verifyWithGuard(Parser<dynamic> guarded, _StepGuard guard, String text) {
  guard.steps = 0;
  guard.depth = 0;
  try {
    final result = guarded.parse(text);
    return result is Success && result.position == text.length;
  } on _VerifyBudgetExceeded {
    return false;
  } on StackOverflowError {
    return false;
  } finally {
    guard.steps = 0;
    guard.depth = 0;
  }
}

/// Computes the set of parser nodes that participate in a recursion cycle
/// using `tarjanStronglyConnected` from `package:more/graph.dart`.
Set<Parser<dynamic>> _computeCyclicNodes(List<Parser<dynamic>> allNodes) {
  final cyclic = Set<Parser<dynamic>>.identity();
  for (final component in tarjanStronglyConnected<Parser<dynamic>>(
    allNodes,
    successorsOf: (p) => p.children,
    vertexStrategy: StorageStrategy<Parser<dynamic>>.identity(),
  )) {
    if (component.length > 1 ||
        (component.length == 1 &&
            component.first.children.any(
              (c) => identical(c, component.first),
            ))) {
      cyclic.addAll(component);
    }
  }
  return cyclic;
}

/// Computes minimum recursion depth required for each parser node to produce a
/// finite terminal string via bottom-up fixed-point relaxation.
Map<Parser<dynamic>, int> _computeMinDepths(
  List<Parser<dynamic>> nodes,
  Set<Parser<dynamic>> cyclicNodes,
  Map<(CharacterPredicate, bool), List<int>> poolCache,
) {
  final depths = Map<Parser<dynamic>, int>.identity();
  for (final node in nodes) {
    depths[node] = _infDepth;
  }

  for (var iter = 0; iter <= nodes.length + 1; iter++) {
    var changed = false;
    for (final node in nodes) {
      final next = _nodeMinDepth(node, depths, cyclicNodes, poolCache);
      if (next < (depths[node] ?? _infDepth)) {
        depths[node] = next;
        changed = true;
      }
    }
    if (!changed) break;
  }
  return depths;
}

int _nodeMinDepth(
  Parser<dynamic> node,
  Map<Parser<dynamic>, int> depths,
  Set<Parser<dynamic>> cyclicNodes,
  Map<(CharacterPredicate, bool), List<int>> poolCache,
) {
  int d(Parser<dynamic> child) => depths[child] ?? _infDepth;
  List<int> poolFor(
    CharacterPredicate predicate, {
    bool includeAstral = false,
  }) => poolCache.putIfAbsent((
    predicate,
    includeAstral,
  ), () => _samplePoolForPredicate(predicate, includeAstral: includeAstral));

  if (node is FailureParser || node is OpaqueParser) return _infDepth;
  if (node is StringParser ||
      node is EndOfInputParser ||
      node is EpsilonParser ||
      node is NewlineParser ||
      node is PositionParser) {
    return 0;
  }
  if (node is CharacterParser) {
    return poolFor(
          node.predicate,
          includeAstral: node is UnicodeCharacterParser,
        ).isEmpty
        ? _infDepth
        : 0;
  }
  if (node is RepeatingCharacterParser) {
    if (node.min == 0) return 0;
    return poolFor(node.predicate).isEmpty ? _infDepth : 0;
  }
  if (node is PredicateParser) {
    return _sampleForPredicateParser(node) == null ? _infDepth : 0;
  }
  if (node is PatternParser) {
    return _sampleForPatternParser(node) == null ? _infDepth : 0;
  }
  if (node is OptionalParser) return 0;
  if (node is NotParser) {
    final inner = _unwrapTransparent(node.delegate);
    if (inner is EpsilonParser ||
        (inner is StringParser && inner.literal.isEmpty)) {
      return _infDepth;
    }
    return 0;
  }
  if (node is AndParser) return d(node.delegate);
  if (node is LabeledParser) {
    final child = node.children.firstOrNull;
    if (child == null) return 0;
    final cd = d(child);
    if (cd >= _infDepth) return _infDepth;
    return cyclicNodes.contains(node) ? cd + 1 : cd;
  }
  if (node is SettableParser) {
    final child = node.delegate;
    final cd = d(child);
    if (cd >= _infDepth) return _infDepth;
    return (child is! LabeledParser && cyclicNodes.contains(node))
        ? cd + 1
        : cd;
  }
  if (node is ChoiceParser) {
    var best = _infDepth;
    for (final child in node.children) {
      final cd = d(child);
      if (cd < best) best = cd;
    }
    return best;
  }
  if (node is SeparatedRepeatingParser) {
    if (node.min == 0) return 0;
    final elemDepth = d(node.delegate);
    if (elemDepth >= _infDepth) return _infDepth;
    if (node.min == 1) return elemDepth;
    final sepDepth = d(node.separator);
    if (sepDepth >= _infDepth) return _infDepth;
    return math.max(elemDepth, sepDepth);
  }
  if (node is TrimmingParser) {
    return d(node.delegate);
  }
  // Must precede SequentialParser because SkipParser implements
  // SequentialParser.
  if (node is SkipParser) {
    final bd = d(node.before);
    final dd = d(node.delegate);
    final ad = d(node.after);
    if (bd >= _infDepth || dd >= _infDepth || ad >= _infDepth) {
      return _infDepth;
    }
    return math.max(bd, math.max(dd, ad));
  }
  if (node is SequentialParser) {
    var worst = 0;
    for (final child in node.children) {
      final cd = d(child);
      if (cd >= _infDepth) return _infDepth;
      if (cd > worst) worst = cd;
    }
    return worst;
  }
  if (node is RepeatingParser) {
    if (node.min == 0) return 0;
    return d(node.delegate);
  }
  if (node is DelegateParser) {
    return d(node.delegate);
  }
  return 0;
}

final class _ParserSampleEngine {
  _ParserSampleEngine({
    required this.cyclicNodes,
    required this.minDepths,
    required this.maxDepth,
    required this.maxRepeat,
    required this.maxLookaheadRetries,
    required this.maxCallDepth,
    required this.poolCache,
  });

  final Set<Parser<dynamic>> cyclicNodes;
  final Map<Parser<dynamic>, int> minDepths;
  final int maxDepth;
  final int maxRepeat;
  final int maxLookaheadRetries;
  final int maxCallDepth;
  final Map<(CharacterPredicate, bool), List<int>> poolCache;
  final Map<Parser<dynamic>, (Parser<dynamic>, _StepGuard)> _verifierCache =
      Map.identity();

  static const int _hardCallLimit = 8000;
  int _calls = 0;
  bool _prevEndedWithRightTrim = false;

  String? generate(Parser<dynamic> root, math.Random rng) {
    _calls = 0;
    _prevEndedWithRightTrim = false;
    return _gen(root, rng, 0);
  }

  String? _gen(Parser<dynamic> node, math.Random rng, int depth) {
    if (++_calls > _hardCallLimit) return null;

    if (node is FailureParser || node is OpaqueParser) return null;
    if (node is EndOfInputParser ||
        node is EpsilonParser ||
        node is PositionParser) {
      return '';
    }
    if (node is NewlineParser) {
      _prevEndedWithRightTrim = false;
      return '\n';
    }

    if (node is StringIgnoreCaseParser) {
      final lit = node.literal;
      if (lit.isEmpty) return '';
      _prevEndedWithRightTrim = false;
      final out = StringBuffer();
      for (final code in lit.codeUnits) {
        final ch = String.fromCharCode(code);
        out.write(rng.nextBool() ? ch.toLowerCase() : ch.toUpperCase());
      }
      return out.toString();
    }

    if (node is StringParser) {
      if (node.literal.isNotEmpty) _prevEndedWithRightTrim = false;
      return node.literal;
    }

    if (node is CharacterParser) {
      final pool = _poolFor(
        node.predicate,
        includeAstral: node is UnicodeCharacterParser,
      );
      if (pool.isEmpty) return null;
      _prevEndedWithRightTrim = false;
      return String.fromCharCode(pool[rng.nextInt(pool.length)]);
    }

    if (node is RepeatingCharacterParser) {
      final pool = _poolFor(node.predicate);
      if (pool.isEmpty) {
        return node.min == 0 ? '' : null;
      }
      final count = _chooseRepeatCount(
        node.min,
        node.max,
        depth,
        rng,
        allowAtMaxDepth: true,
      );
      if (count == 0) return '';
      _prevEndedWithRightTrim = false;
      final out = StringBuffer();
      for (var i = 0; i < count; i++) {
        out.writeCharCode(pool[rng.nextInt(pool.length)]);
      }
      return out.toString();
    }

    if (node is PredicateParser) {
      final res = _sampleForPredicateParser(node, rng: rng);
      if (res != null && res.isNotEmpty) _prevEndedWithRightTrim = false;
      return res;
    }

    if (node is PatternParser) {
      final res = _sampleForPatternParser(node, rng: rng);
      if (res != null && res.isNotEmpty) _prevEndedWithRightTrim = false;
      return res;
    }

    if (node is LabeledParser) {
      final child = node.children.firstOrNull;
      if (child == null) return '';
      final nextDepth = cyclicNodes.contains(node) ? depth + 1 : depth;
      return _gen(child, rng, nextDepth);
    }

    if (node is SettableParser) {
      final child = node.delegate;
      final nextDepth = (child is! LabeledParser && cyclicNodes.contains(node))
          ? depth + 1
          : depth;
      return _gen(child, rng, nextDepth);
    }

    if (node is OptionalParser) {
      final isTerminal = (minDepths[node.delegate] ?? 1) == 0;
      if (depth >= maxDepth && !isTerminal) return '';
      if (rng.nextInt(3) == 0) return '';
      return _gen(node.delegate, rng, depth) ?? '';
    }

    if (node is AndParser) {
      // Standalone/end-of-sequence positive lookahead can only succeed if the
      // delegate matches the empty string.
      return _acceptBounded(node.delegate, '', _verifierCache, maxCallDepth)
          ? ''
          : null;
    }

    if (node is NotParser) {
      // Standalone/end-of-sequence negative lookahead succeeds iff the delegate
      // rejects the empty string.
      return _acceptBounded(node.delegate, '', _verifierCache, maxCallDepth)
          ? null
          : '';
    }

    if (node is ChoiceParser) {
      return _genChoice(node, rng, depth);
    }

    if (node is SeparatedRepeatingParser) {
      final elemInhabited = (minDepths[node.delegate] ?? _infDepth) < _infDepth;
      if (!elemInhabited) {
        return node.min == 0 ? '' : null;
      }
      final sepInhabited = (minDepths[node.separator] ?? _infDepth) < _infDepth;
      final effectiveMax = sepInhabited
          ? node.max
          : (node.max == unbounded ? 1 : math.min(node.max, 1));
      final isTerminal =
          (minDepths[node.delegate] ?? 1) == 0 &&
          (minDepths[node.separator] ?? 1) == 0;
      final count = _chooseRepeatCount(
        node.min,
        effectiveMax,
        depth,
        rng,
        allowAtMaxDepth: isTerminal,
      );
      if (count == 0) return '';
      final out = StringBuffer();
      for (var i = 0; i < count; i++) {
        if (i > 0) {
          final sep = _gen(node.separator, rng, depth);
          if (sep == null) return null;
          out.write(sep);
        }
        final elem = _gen(node.delegate, rng, depth);
        if (elem == null) return null;
        out.write(elem);
      }
      return out.toString();
    }

    if (node is TrimmingParser) {
      final prevTrimmed = _prevEndedWithRightTrim;
      _prevEndedWithRightTrim = false;
      final inner = _gen(node.delegate, rng, depth);
      if (inner == null) return null;
      final canPadLeft = _acceptBounded(
        node.left,
        ' ',
        _verifierCache,
        maxCallDepth,
      );
      final padLeft =
          (inner.isNotEmpty && prevTrimmed && canPadLeft) ||
          (depth == 0 && rng.nextInt(5) == 0 && canPadLeft);
      if (inner.isNotEmpty &&
          _acceptBounded(node.right, ' ', _verifierCache, maxCallDepth)) {
        _prevEndedWithRightTrim = true;
      }
      return padLeft ? ' $inner' : inner;
    }

    if (node is SkipParser) {
      final before = _gen(node.before, rng, depth);
      if (before == null) return null;
      final middle = _gen(node.delegate, rng, depth);
      if (middle == null) return null;
      final after = _gen(node.after, rng, depth);
      if (after == null) return null;
      return '$before$middle$after';
    }

    if (node is SequentialParser) {
      return _genSequence(node.children, rng, depth);
    }

    if (node is LimitedRepeatingParser) {
      if ((minDepths[node.delegate] ?? _infDepth) >= _infDepth) {
        return node.min == 0 ? '' : null;
      }
      final isTerminal = (minDepths[node.delegate] ?? 1) == 0;
      final count = _chooseRepeatCount(
        node.min,
        node.max,
        depth,
        rng,
        allowAtMaxDepth: isTerminal,
      );
      if (count == 0) return '';
      final forbiddenPred = _extractSingleCharPredicate(node.limit);
      final unwrappedDelegate = _unwrapTransparent(node.delegate);
      final out = StringBuffer();
      for (var i = 0; i < count; i++) {
        String? part;
        if (forbiddenPred != null && unwrappedDelegate is CharacterParser) {
          part = _genSubtractedChar(
            unwrappedDelegate.predicate,
            forbiddenPred,
            rng,
            includeAstral: unwrappedDelegate is UnicodeCharacterParser,
          );
          if (part != null) _prevEndedWithRightTrim = false;
        } else {
          final soFar = out.toString();
          for (var retry = 0; retry < maxLookaheadRetries; retry++) {
            final candidate = _gen(node.delegate, rng, depth);
            if (candidate == null) break;
            if (candidate.isEmpty) {
              part = candidate;
              break;
            }
            if (!_acceptBounded(
                  node.limit,
                  candidate,
                  _verifierCache,
                  maxCallDepth,
                ) &&
                !_createsLimitMatch(
                  soFar,
                  candidate,
                  node.limit,
                  _verifierCache,
                  maxCallDepth,
                )) {
              part = candidate;
              break;
            }
          }
        }
        if (part == null) {
          if (i >= node.min) break;
          return null;
        }
        out.write(part);
      }
      return out.toString();
    }

    if (node is RepeatingParser) {
      if ((minDepths[node.delegate] ?? _infDepth) >= _infDepth) {
        return node.min == 0 ? '' : null;
      }
      final isTerminal = (minDepths[node.delegate] ?? 1) == 0;
      final count = _chooseRepeatCount(
        node.min,
        node.max,
        depth,
        rng,
        allowAtMaxDepth: isTerminal,
      );
      final out = StringBuffer();
      for (var i = 0; i < count; i++) {
        final part = _gen(node.delegate, rng, depth);
        if (part == null) {
          if (i >= node.min) break;
          return null;
        }
        out.write(part);
      }
      return out.toString();
    }

    if (node is DelegateParser) {
      return _gen(node.delegate, rng, depth);
    }

    return '';
  }

  String? _genChoice(ChoiceParser<dynamic> node, math.Random rng, int depth) {
    final viable = <Parser<dynamic>>[];
    var bestMin = _infDepth;
    for (final child in node.children) {
      final d = minDepths[child] ?? _infDepth;
      if (d < _infDepth) {
        viable.add(child);
        if (d < bestMin) bestMin = d;
      }
    }
    if (viable.isEmpty) return null;

    final List<Parser<dynamic>> candidates;
    if (depth >= maxDepth) {
      candidates = [
        for (final c in viable)
          if ((minDepths[c] ?? _infDepth) == bestMin) c,
      ];
    } else {
      final withinBudget = [
        for (final c in viable)
          if (depth + (minDepths[c] ?? _infDepth) <= maxDepth) c,
      ];
      candidates = withinBudget.isNotEmpty ? withinBudget : viable;
    }

    final startIdx = rng.nextInt(candidates.length);
    for (var offset = 0; offset < candidates.length; offset++) {
      final choice = candidates[(startIdx + offset) % candidates.length];
      final res = _gen(choice, rng, depth);
      if (res != null) return res;
    }
    return null;
  }

  String? _genSequence(
    List<Parser<dynamic>> children,
    math.Random rng,
    int depth,
  ) {
    final out = StringBuffer();
    var i = 0;
    while (i < children.length) {
      final current = children[i];
      final unwrappedCurrent = _unwrapTransparent(current);

      if (_prevEndedWithRightTrim &&
          unwrappedCurrent is! EndOfInputParser &&
          unwrappedCurrent is! EpsilonParser &&
          unwrappedCurrent is! PositionParser &&
          unwrappedCurrent is! TrimmingParser) {
        // The immediately preceding sibling ended with a TrimmingParser whose
        // right trimmer accepts `' '`. Inserting a single space prevents greedy
        // token merging with non-trimmed following siblings (e.g.
        // `letter().plus().trim() & letter().plus()`).
        out.write(' ');
        _prevEndedWithRightTrim = false;
      }

      if (unwrappedCurrent is NotParser && i + 1 < children.length) {
        final next = _unwrapTransparent(children[i + 1]);
        final forbiddenPred = _extractSingleCharPredicate(
          unwrappedCurrent.delegate,
        );
        if (forbiddenPred != null && next is CharacterParser) {
          final ch = _genSubtractedChar(
            next.predicate,
            forbiddenPred,
            rng,
            includeAstral: next is UnicodeCharacterParser,
          );
          if (ch == null) return null;
          _prevEndedWithRightTrim = false;
          out.write(ch);
          i += 2;
          continue;
        }
        if (forbiddenPred != null &&
            (next is RepeatingCharacterParser ||
                (next is RepeatingParser &&
                    next is! LimitedRepeatingParser &&
                    next is! SeparatedRepeatingParser &&
                    _unwrapTransparent(next.delegate) is CharacterParser))) {
          final int repMin;
          final int repMax;
          final CharacterPredicate repPredicate;
          final bool includeAstral;
          if (next is RepeatingCharacterParser) {
            repMin = next.min;
            repMax = next.max;
            repPredicate = next.predicate;
            includeAstral = false;
          } else {
            final rep = next as RepeatingParser;
            final charDel = _unwrapTransparent(rep.delegate) as CharacterParser;
            repMin = rep.min;
            repMax = rep.max;
            repPredicate = charDel.predicate;
            includeAstral = charDel is UnicodeCharacterParser;
          }
          var count = _chooseRepeatCount(
            repMin,
            repMax,
            depth,
            rng,
            allowAtMaxDepth: true,
          );
          if (count == 0 &&
              _acceptBounded(
                unwrappedCurrent.delegate,
                '',
                _verifierCache,
                maxCallDepth,
              )) {
            if (repMax == unbounded || repMax >= 1) {
              count = 1;
            } else {
              return null;
            }
          }
          if (count > 0) {
            final first = _genSubtractedChar(
              repPredicate,
              forbiddenPred,
              rng,
              includeAstral: includeAstral,
            );
            if (first == null) return null;
            final pool = _poolFor(repPredicate, includeAstral: includeAstral);
            if (count > 1 && pool.isEmpty) return null;
            out.write(first);
            for (var k = 1; k < count; k++) {
              out.writeCharCode(pool[rng.nextInt(pool.length)]);
            }
            _prevEndedWithRightTrim = false;
          }
          i += 2;
          continue;
        }

        final remaining = children.sublist(i + 1);
        String? tail;
        for (var retry = 0; retry < maxLookaheadRetries; retry++) {
          final candidate = _genSequence(remaining, rng, depth);
          if (candidate == null) continue;
          if (!_acceptBounded(
            unwrappedCurrent.delegate,
            candidate,
            _verifierCache,
            maxCallDepth,
          )) {
            tail = candidate;
            break;
          }
        }
        if (tail == null) return null;
        out.write(tail);
        return out.toString();
      }

      if (unwrappedCurrent is AndParser && i + 1 < children.length) {
        final remaining = children.sublist(i + 1);
        String? tail;
        for (var retry = 0; retry < maxLookaheadRetries; retry++) {
          final candidate = _genSequence(remaining, rng, depth);
          if (candidate == null) continue;
          if (_acceptBounded(
            unwrappedCurrent.delegate,
            candidate,
            _verifierCache,
            maxCallDepth,
          )) {
            tail = candidate;
            break;
          }
        }
        if (tail == null) {
          final remainingParser = remaining.length == 1
              ? remaining.first
              : remaining.toSequenceParser();
          for (var retry = 0; retry < maxLookaheadRetries; retry++) {
            final candidate = _gen(unwrappedCurrent.delegate, rng, depth);
            if (candidate == null) continue;
            final res = _parseBounded(
              remainingParser,
              candidate,
              _verifierCache,
              maxCallDepth,
            );
            if (res is Success && res.position == candidate.length) {
              tail = candidate;
              break;
            }
          }
        }
        if (tail == null) return null;
        out.write(tail);
        return out.toString();
      }

      final part = _gen(current, rng, depth);
      if (part == null) return null;
      out.write(part);
      i++;
    }
    return out.toString();
  }

  int _chooseRepeatCount(
    int min,
    int max,
    int depth,
    math.Random rng, {
    bool allowAtMaxDepth = false,
  }) {
    final cappedMax = max == unbounded
        ? math.max(min, maxRepeat)
        : math.min(max, math.max(min, maxRepeat));
    if ((!allowAtMaxDepth && depth >= maxDepth) || cappedMax <= min) return min;
    return min + rng.nextInt(cappedMax - min + 1);
  }

  List<int> _poolFor(
    CharacterPredicate predicate, {
    bool includeAstral = false,
  }) => poolCache.putIfAbsent((
    predicate,
    includeAstral,
  ), () => _samplePoolForPredicate(predicate, includeAstral: includeAstral));

  String? _genSubtractedChar(
    CharacterPredicate allowed,
    bool Function(int code) forbidden,
    math.Random rng, {
    bool includeAstral = false,
  }) {
    final filtered = _samplePoolForTest(
      (code) => allowed.test(code) && !forbidden(code),
      includeAstral: includeAstral,
    );
    if (filtered.isEmpty) return null;
    return String.fromCharCode(filtered[rng.nextInt(filtered.length)]);
  }
}

bool _acceptBounded(
  Parser<dynamic> parser,
  String input,
  Map<Parser<dynamic>, (Parser<dynamic>, _StepGuard)> cache,
  int maxCallDepth,
) => _parseBounded(parser, input, cache, maxCallDepth) is Success;

Result<dynamic>? _parseBounded(
  Parser<dynamic> parser,
  String input,
  Map<Parser<dynamic>, (Parser<dynamic>, _StepGuard)> cache,
  int maxCallDepth,
) {
  final (guarded, guard) = cache.putIfAbsent(
    parser,
    () => _buildVerifier(parser, _lookaheadStepBudget, maxCallDepth),
  );
  guard.steps = 0;
  guard.depth = 0;
  try {
    return guarded.parse(input);
  } on _VerifyBudgetExceeded {
    return null;
  } on StackOverflowError {
    return null;
  } finally {
    guard.steps = 0;
    guard.depth = 0;
  }
}

bool _createsLimitMatch(
  String prefix,
  String candidate,
  Parser<dynamic> limit,
  Map<Parser<dynamic>, (Parser<dynamic>, _StepGuard)> cache,
  int maxCallDepth,
) {
  final start = math.max(0, prefix.length - 8);
  final combined = '${prefix.substring(start)}$candidate';
  final prefixLen = prefix.length - start;
  for (var i = 0; i < combined.length; i++) {
    // Already checked via _acceptBounded(limit, candidate).
    if (i == prefixLen) {
      continue;
    }
    if (_acceptBounded(limit, combined.substring(i), cache, maxCallDepth)) {
      return true;
    }
  }
  return false;
}

Parser<dynamic> _unwrapTransparent(Parser<dynamic> parser) {
  var current = parser;
  while (current is LabeledParser ||
      current is SettableParser ||
      current is MapParser ||
      current is CastParser ||
      current is CastListParser ||
      current is FlattenParser ||
      current is TokenParser ||
      current is PickParser ||
      current is PermuteParser ||
      current is ConstantParser ||
      current is WhereParser) {
    final child = current.children.firstOrNull;
    if (child == null) break;
    current = child;
  }
  return current;
}

bool Function(int code)? _extractSingleCharPredicate(Parser<dynamic> parser) {
  final p = _unwrapTransparent(parser);
  if (p is CharacterParser) {
    return p.predicate.test;
  }
  if (p is StringIgnoreCaseParser && p.literal.length == 1) {
    final lower = p.literal.toLowerCase().codeUnitAt(0);
    final upper = p.literal.toUpperCase().codeUnitAt(0);
    return (code) => code == lower || code == upper;
  }
  if (p is StringParser && p.literal.length == 1) {
    final target = p.literal.codeUnitAt(0);
    return (code) => code == target;
  }
  if (p is NewlineParser) {
    return (code) => code == 0x0A || code == 0x0D;
  }
  if (p is ChoiceParser) {
    final subs = <bool Function(int)>[];
    for (final child in p.children) {
      final pred = _extractSingleCharPredicate(child);
      if (pred == null) return null;
      subs.add(pred);
    }
    if (subs.isEmpty) return null;
    return (code) => subs.any((fn) => fn(code));
  }
  return null;
}

String? _sampleForPredicateParser(PredicateParser parser, {math.Random? rng}) {
  final length = parser.length;
  if (length <= 0) return parser.predicate('') ? '' : null;
  if (length == 1) {
    final pool = _samplePoolForTest(
      (code) => parser.predicate(String.fromCharCode(code)),
    );
    if (pool.isEmpty) return null;
    final idx = rng == null ? 0 : rng.nextInt(pool.length);
    return String.fromCharCode(pool[idx]);
  }
  // Best-effort probe with simple ASCII strings of exact length.
  final candidates = <String>[
    'a' * length,
    '0' * length,
    ' ' * length,
    if (length == 2) ...['ab', '01', '\r\n', '//', '/*'],
  ];
  for (final candidate in candidates) {
    if (parser.predicate(candidate)) return candidate;
  }
  return null;
}

String? _sampleForPatternParser(PatternParser parser, {math.Random? rng}) {
  final pattern = parser.pattern;
  if (pattern is String) return pattern;
  const probes = <String>[
    'a',
    'abc',
    'A',
    'ABC',
    '0',
    '123',
    'a1',
    'foo_bar',
    ' ',
    '\n',
    '-',
    '_',
    '.',
    '/',
    ':',
    'true',
    'false',
    '',
  ];
  final matches = <String>[];
  for (final probe in probes) {
    final m = pattern.matchAsPrefix(probe);
    if (m != null) {
      final matched = probe.substring(m.start, m.end);
      if (!matches.contains(matched)) {
        matches.add(matched);
      }
    }
  }
  if (matches.isEmpty) {
    // Also probe single printable ASCII characters.
    for (var code = 0x20; code <= 0x7E && matches.length < 16; code++) {
      final s = String.fromCharCode(code);
      final m = pattern.matchAsPrefix(s);
      if (m != null) {
        final matched = s.substring(m.start, m.end);
        if (!matches.contains(matched)) {
          matches.add(matched);
        }
      }
    }
  }
  if (matches.isEmpty) return null;
  final idx = rng == null ? 0 : rng.nextInt(matches.length);
  return matches[idx];
}

List<int> _samplePoolForPredicate(
  CharacterPredicate predicate, {
  bool includeAstral = false,
}) => _samplePoolForTest(predicate.test, includeAstral: includeAstral);

List<int> _samplePoolForTest(
  bool Function(int code) test, {
  bool includeAstral = false,
}) {
  final friendly = <int>[];
  for (var code = 0x30; code <= 0x39; code++) {
    if (test(code)) friendly.add(code);
  }
  for (var code = 0x61; code <= 0x7A; code++) {
    if (test(code)) friendly.add(code);
  }
  for (var code = 0x41; code <= 0x5A; code++) {
    if (test(code)) friendly.add(code);
  }
  if (friendly.isNotEmpty) return friendly;

  final printable = <int>[];
  for (var code = 0x20; code <= 0x7E; code++) {
    if (test(code)) printable.add(code);
  }
  if (printable.isNotEmpty) return printable;

  final control = <int>[];
  for (final code in const [0x0A, 0x09, 0x0D]) {
    if (test(code)) control.add(code);
  }
  if (control.isNotEmpty) return control;

  for (var code = 0x00; code <= 0x1F; code++) {
    if (test(code)) control.add(code);
  }
  if (test(0x7F)) control.add(0x7F);
  if (control.isNotEmpty) return control;

  final latin1 = <int>[];
  for (var code = 0xA0; code <= 0xFF; code++) {
    if (test(code)) latin1.add(code);
  }
  if (latin1.isNotEmpty) return latin1;
  for (var code = 0x80; code <= 0x9F; code++) {
    if (test(code)) latin1.add(code);
  }
  if (latin1.isNotEmpty) return latin1;

  final unicode = <int>[];
  for (var code = 0x0100; code <= 0xFFFF && unicode.length < 32; code++) {
    if (test(code)) unicode.add(code);
  }
  if (unicode.isNotEmpty || !includeAstral) return unicode;

  // Probe common astral Unicode blocks (emoji & SMP) before falling back to a
  // bounded full-plane scan for astral-only UnicodeCharacterParser predicates.
  for (var code = 0x1F300; code <= 0x1F9FF && unicode.length < 16; code++) {
    if (test(code)) unicode.add(code);
  }
  if (unicode.isNotEmpty) return unicode;
  for (var code = 0x10000; code <= 0x10FFFF && unicode.length < 16; code++) {
    if (test(code)) unicode.add(code);
  }
  return unicode;
}
