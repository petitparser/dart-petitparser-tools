import 'dart:math' as math;

import 'package:petitparser/petitparser.dart';
import 'package:petitparser/reflection.dart';

import 'opaque_parser.dart';
import 'optimizer_diff.dart';
import 'parser_origin_map.dart';
import 'rule_analysis.dart';
import 'symbolic_evaluator.dart';

/// Configuration options for [StaticPlaygroundRunner].
final class StaticPlaygroundConfig {
  const StaticPlaygroundConfig({
    this.maxSteps = 100000,
    this.labeledOnly = true,
    this.optimized = false,
    this.maxTraceNodes = 4000,
    this.maxProgressPoints = 360,
    this.maxFailureCandidates = 32,
    this.maxValuePreviewChars = 240,
    this.maxDebugSteps = 20000,
    this.progressSvgIdPrefix = 'pp-prog',
  });

  /// Hard activation step cap preventing exponential backtracking freezes.
  final int maxSteps;

  /// When `true` (default), trace/profile/backtrack focus on evaluator-owned
  /// labeled production rules while still intercepting leaf parsers on failure
  /// for exact farthest-failure diagnosis.
  final bool labeledOnly;

  /// When `true`, runs against a label-preserving optimized clone produced via
  /// [OptimizerDiff].
  final bool optimized;

  /// Maximum trace nodes retained to bound memory on huge inputs.
  final int maxTraceNodes;

  /// Target maximum point count for the extrema-downsampled progress timeline.
  final int maxProgressPoints;

  /// Maximum deduplicated farthest-failure candidates returned in `diagnose`.
  final int maxFailureCandidates;

  /// Maximum characters retained in `valuePreview` strings.
  final int maxValuePreviewChars;

  /// Maximum chronological time-travel debugger step events retained (`0`
  /// disables step-event recording).
  final int maxDebugSteps;

  /// Namespace prefix for SVG element IDs in the progress chart.
  final String progressSvgIdPrefix;
}

/// A fatal static grammar error that blocks playground execution in Stage 1.
final class PlaygroundFatalError {
  const PlaygroundFatalError({
    required this.kind,
    required this.message,
    this.owningRule,
    this.span,
  });

  /// Fatal rule kind (`left_recursion` or `nullable_repeater`).
  final String kind;

  /// Human-readable description of the fatal issue.
  final String message;

  /// Owning production rule key, if inside a `GrammarDefinition`.
  final RuleKey? owningRule;

  /// Exact Dart source span of the offending parser, if available.
  final AstSpan? span;
}

/// A single node in the collapsible Playground execution trace tree.
final class PlaygroundTraceNode {
  const PlaygroundTraceNode({
    required this.id,
    required this.label,
    required this.isRule,
    required this.startPosition,
    required this.endPosition,
    required this.isSuccess,
    required this.durationMicros,
    this.ruleKey,
    this.failureMessage,
    this.valuePreview,
    this.originSpan,
    this.aborted = false,
    this.children = const [],
  });

  final int id;
  final String label;
  final RuleKey? ruleKey;
  final bool isRule;
  final int startPosition;
  final int endPosition;
  final bool isSuccess;
  final int durationMicros;
  final String? failureMessage;
  final String? valuePreview;
  final AstSpan? originSpan;
  final bool aborted;
  final List<PlaygroundTraceNode> children;
}

/// A farthest-failure diagnostic candidate with its active production stack.
final class PlaygroundFailureCandidate {
  const PlaygroundFailureCandidate({
    required this.position,
    required this.line,
    required this.column,
    required this.message,
    required this.parserLabel,
    required this.ruleStack,
    this.originSpan,
  });

  final int position;
  final int line;
  final int column;
  final String message;
  final String parserLabel;
  final List<String> ruleStack;
  final AstSpan? originSpan;
}

/// Inclusive profile entry computed without recursive double-counting
/// (`activeDepth == 0` outer-entry timing).
final class PlaygroundProfileEntry {
  const PlaygroundProfileEntry({
    required this.label,
    required this.invocations,
    required this.successes,
    required this.failures,
    required this.inclusiveMicros,
    this.ruleKey,
    this.originSpan,
  });

  final String label;
  final RuleKey? ruleKey;
  final int invocations;
  final int successes;
  final int failures;
  final int inclusiveMicros;
  final AstSpan? originSpan;
}

/// Per-parser backtracking hotspot measuring redundant re-parses at the same
/// input offset (`visitsAtOffset > 1`).
final class PlaygroundBacktrackHotspot {
  const PlaygroundBacktrackHotspot({
    required this.label,
    required this.redundantVisits,
    required this.maxVisitsAtSingleOffset,
    required this.worstOffset,
    required this.totalInvocations,
    this.ruleKey,
    this.originSpan,
  });

  final String label;
  final RuleKey? ruleKey;
  final int redundantVisits;
  final int maxVisitsAtSingleOffset;
  final int worstOffset;
  final int totalInvocations;
  final AstSpan? originSpan;
}

/// Coalesced contiguous input span with identical backtrack heatmap intensity.
final class PlaygroundHeatmapRun {
  const PlaygroundHeatmapRun({
    required this.start,
    required this.end,
    required this.intensity,
    required this.redundantVisits,
  });

  /// Inclusive UTF-16 start offset in the input string.
  final int start;

  /// Exclusive UTF-16 end offset in the input string.
  final int end;

  /// Discrete heat bucket (`1..4`, where `4` is the hottest backtrack zone).
  final int intensity;

  /// Maximum redundant re-parse visits observed within this run.
  final int redundantVisits;
}

/// A single point on the cursor progress timeline.
final class PlaygroundProgressPoint {
  const PlaygroundProgressPoint({
    required this.step,
    required this.position,
    required this.isSuccess,
    required this.ruleLabel,
  });

  final int step;
  final int position;
  final bool isSuccess;
  final String ruleLabel;
}

/// Phase of a chronological time-travel debugger step event.
enum PlaygroundDebugStepPhase { enter, exit }

/// Outcome of a chronological time-travel debugger step event.
enum PlaygroundDebugStepOutcome { pending, success, failure, aborted }

/// A single chronological activation event recorded for the Level 1 time-travel
/// parser debugger.
final class PlaygroundDebugStep {
  const PlaygroundDebugStep({
    required this.index,
    required this.step,
    required this.phase,
    required this.label,
    required this.isRule,
    required this.startPosition,
    required this.endPosition,
    required this.position,
    required this.outcome,
    required this.ruleStack,
    required this.visitCount,
    this.traceId,
    this.ruleKey,
    this.durationMicros,
    this.valuePreview,
    this.failureMessage,
    this.originSpan,
  });

  /// Zero-based chronological index in [StaticPlaygroundResult.debugSteps].
  final int index;

  /// Parser activation step counter when this event occurred.
  final int step;

  /// Corresponding [PlaygroundTraceNode.id], if the activation was retained in
  /// the trace tree.
  final int? traceId;

  /// Whether this event marks parser entry or exit.
  final PlaygroundDebugStepPhase phase;

  /// Human-readable rule or combinator label.
  final String label;

  /// Evaluator-owned production [RuleKey], if [isRule] is `true`.
  final RuleKey? ruleKey;

  /// Whether this step corresponds to an evaluator-owned production rule.
  final bool isRule;

  /// Input offset where the activation began.
  final int startPosition;

  /// Input offset where the activation ended (for `enter`, equals
  /// [startPosition]; for `exit`, equals `result.position`).
  final int endPosition;

  /// Active input cursor position at this exact event.
  final int position;

  /// Event outcome (`pending` on `enter`, or `success`/`failure`/`aborted`).
  final PlaygroundDebugStepOutcome outcome;

  /// Snapshot of the active production call stack at this event.
  final List<String> ruleStack;

  /// Number of times this parser has been invoked at [startPosition] (`> 1`
  /// indicates a backtrack revisit).
  final int visitCount;

  /// Activation duration in microseconds (present on `exit` events).
  final int? durationMicros;

  /// Truncated matched value preview (present on successful `exit` events).
  final String? valuePreview;

  /// Failure diagnostic message (present on failing `exit` events).
  final String? failureMessage;

  /// Exact Dart source span from [ParserOriginMap], if available.
  final AstSpan? originSpan;
}

/// Full six-view result produced by a single fused pass of
/// [StaticPlaygroundRunner].
final class StaticPlaygroundResult {
  const StaticPlaygroundResult({
    required this.targetLabel,
    required this.inputLength,
    required this.isSuccess,
    required this.isFullMatch,
    required this.matchedPosition,
    required this.trailingLength,
    required this.abortedByStepBudget,
    required this.totalSteps,
    required this.optimized,
    required this.labeledOnly,
    required this.hasOpaque,
    required this.skippedActionKinds,
    required this.fatalErrors,
    required this.trace,
    required this.traceTruncated,
    required this.farthestFailurePosition,
    required this.diagnose,
    required this.profile,
    required this.backtrackHotspots,
    required this.heatmap,
    required this.progress,
    required this.progressSvg,
    this.debugSteps = const [],
    this.debugStepsTruncated = false,
    this.valuePreview,
    this.failureMessage,
    this.failurePosition,
    this.failureLine,
    this.failureColumn,
    this.durationMicros,
  });

  final String targetLabel;
  final int inputLength;
  final bool isSuccess;
  final bool isFullMatch;
  final int matchedPosition;
  final int trailingLength;
  final String? valuePreview;
  final String? failureMessage;
  final int? failurePosition;
  final int? failureLine;
  final int? failureColumn;
  final bool abortedByStepBudget;
  final int totalSteps;
  final bool optimized;
  final bool labeledOnly;
  final bool hasOpaque;
  final Set<String> skippedActionKinds;
  final List<PlaygroundFatalError> fatalErrors;
  final int? durationMicros;
  final List<PlaygroundTraceNode> trace;
  final bool traceTruncated;
  final int? farthestFailurePosition;
  final List<PlaygroundFailureCandidate> diagnose;
  final List<PlaygroundProfileEntry> profile;
  final List<PlaygroundBacktrackHotspot> backtrackHotspots;
  final List<PlaygroundHeatmapRun> heatmap;
  final List<PlaygroundProgressPoint> progress;
  final String progressSvg;
  final List<PlaygroundDebugStep> debugSteps;
  final bool debugStepsTruncated;
}

/// Reusable compiled wrapper over a parser graph that swaps per-run session
/// state into a single fused `callCC` instrumentation pass without re-cloning
/// the parser graph on every keystroke.
final class CompiledStaticPlayground {
  CompiledStaticPlayground._({
    required this.targetLabel,
    required this.cleanTarget,
    required this.instrumentedTarget,
    required this.origins,
    required this.labeledOnly,
    required this.optimized,
    required this.hasOpaque,
    required this.skippedActionKinds,
    required this.fatalErrors,
    required this._metaById,
    required this._sessionSlot,
  });

  final String targetLabel;
  final Parser<dynamic> cleanTarget;
  final Parser<dynamic> instrumentedTarget;
  final ParserOriginMap origins;
  final bool labeledOnly;
  final bool optimized;
  final bool hasOpaque;
  final Set<String> skippedActionKinds;
  final List<PlaygroundFatalError> fatalErrors;
  final List<_NodeMeta> _metaById;
  final _SessionSlot _sessionSlot;

  /// Executes [input] through the 3-stage safe pipeline (fatal-lint gate,
  /// step-budgeted single-pass instrumentation, and clean uninstrumented timing
  /// pass).
  ///
  /// If a concurrent run is already using this compiled slot, transparently
  /// compiles an isolated wrapper so concurrent requests never corrupt state.
  StaticPlaygroundResult run(
    String input, {
    StaticPlaygroundConfig config = const StaticPlaygroundConfig(),
  }) {
    if (fatalErrors.isNotEmpty) {
      return _fatalResult(input, config);
    }

    if (_sessionSlot.active != null) {
      return StaticPlaygroundRunner.compileParser(
        cleanTarget,
        targetLabel: targetLabel,
        origins: origins,
        skippedActionKinds: skippedActionKinds,
        labeledOnly: labeledOnly,
        optimized: optimized,
      ).run(input, config: config);
    }

    final session = _PlaygroundSession(
      input: input,
      config: config,
      metaById: _metaById,
      labeledOnly: labeledOnly,
    );
    _sessionSlot.active = session;

    Result<dynamic>? instrumentedResult;
    var aborted = false;
    try {
      session.stopwatch.start();
      instrumentedResult = instrumentedTarget.parse(input);
    } on _StepBudgetExceeded {
      aborted = true;
    } finally {
      session.stopwatch.stop();
      session.unwindAborted();
      _sessionSlot.active = null;
    }

    // Stage 3: Clean uninstrumented timing pass ONLY after Stage 2 proves
    // termination within the step budget.
    int? cleanDurationMicros;
    Result<dynamic>? finalResult = instrumentedResult;
    if (!aborted) {
      final cleanWatch = Stopwatch()..start();
      finalResult = cleanTarget.parse(input);
      cleanWatch.stop();
      cleanDurationMicros = cleanWatch.elapsedMicroseconds;
    }

    final isSuccess = !aborted && finalResult is Success;
    final matchedPosition = isSuccess ? finalResult.position : 0;
    final trailingLength = isSuccess ? input.length - matchedPosition : 0;
    final isFullMatch = isSuccess && trailingLength == 0;

    String? valuePreview;
    String? failureMessage;
    int? failurePosition;
    int? failureLine;
    int? failureColumn;

    if (aborted) {
      failureMessage =
          'Execution aborted after reaching step budget (${config.maxSteps} steps).';
      failurePosition = session.farthestFailurePosition ?? session.lastPosition;
      final (line, col) = _lineAndColumn(input, failurePosition);
      failureLine = line;
      failureColumn = col;
    } else if (finalResult is Success) {
      valuePreview = _truncate(
        '${finalResult.value}',
        config.maxValuePreviewChars,
      );
    } else if (finalResult is Failure) {
      failureMessage = finalResult.message;
      failurePosition = finalResult.position;
      final (line, col) = _lineAndColumn(input, finalResult.position);
      failureLine = line;
      failureColumn = col;
    }

    final progressPoints = _downsampleProgress(
      session.rawProgress,
      config.maxProgressPoints,
    );
    final progressSvg = renderProgressSvg(
      progressPoints,
      inputLength: input.length,
      totalSteps: session.steps,
      idPrefix: config.progressSvgIdPrefix,
    );

    return StaticPlaygroundResult(
      targetLabel: targetLabel,
      inputLength: input.length,
      isSuccess: isSuccess,
      isFullMatch: isFullMatch,
      matchedPosition: matchedPosition,
      trailingLength: trailingLength,
      valuePreview: valuePreview,
      failureMessage: failureMessage,
      failurePosition: failurePosition,
      failureLine: failureLine,
      failureColumn: failureColumn,
      abortedByStepBudget: aborted,
      totalSteps: session.steps,
      optimized: optimized,
      labeledOnly: labeledOnly,
      hasOpaque: hasOpaque,
      skippedActionKinds: skippedActionKinds,
      fatalErrors: const [],
      durationMicros: cleanDurationMicros,
      trace: session.buildTrace(),
      traceTruncated: session.traceTruncated,
      farthestFailurePosition: session.farthestFailurePosition,
      diagnose: session.buildDiagnose(),
      profile: session.buildProfile(),
      backtrackHotspots: session.buildBacktrackHotspots(),
      heatmap: session.buildHeatmap(),
      progress: progressPoints,
      progressSvg: progressSvg,
      debugSteps: session.buildDebugSteps(),
      debugStepsTruncated: session.debugStepsTruncated,
    );
  }

  StaticPlaygroundResult _fatalResult(
    String input,
    StaticPlaygroundConfig config,
  ) => StaticPlaygroundResult(
    targetLabel: targetLabel,
    inputLength: input.length,
    isSuccess: false,
    isFullMatch: false,
    matchedPosition: 0,
    trailingLength: 0,
    failureMessage: fatalErrors.first.message,
    abortedByStepBudget: false,
    totalSteps: 0,
    optimized: optimized,
    labeledOnly: labeledOnly,
    hasOpaque: hasOpaque,
    skippedActionKinds: skippedActionKinds,
    fatalErrors: fatalErrors,
    trace: const [],
    traceTruncated: false,
    farthestFailurePosition: null,
    diagnose: const [],
    profile: const [],
    backtrackHotspots: const [],
    heatmap: const [],
    progress: const [],
    progressSvg: renderProgressSvg(
      const [],
      inputLength: input.length,
      totalSteps: 0,
      idPrefix: config.progressSvgIdPrefix,
    ),
  );
}

/// Fused single-pass Static Mode Playground runner operating directly on
/// symbolically evaluated `package:petitparser` [Parser] graphs.
abstract final class StaticPlaygroundRunner {
  /// Runs [input] against [grammar] starting at [ruleName] (defaults to
  /// `'start'`, or the sole rule if absent).
  ///
  /// Throws [ArgumentError] with an explicit structured message if [ruleName]
  /// is a parameterized macro (`ref1`..`ref9`) or does not exist—never silently
  /// falling back to `start()`.
  static StaticPlaygroundResult runGrammar(
    EvaluatedGrammar grammar,
    String input, {
    String? ruleName,
    StaticPlaygroundConfig config = const StaticPlaygroundConfig(),
  }) {
    final compiled = compileGrammar(
      grammar,
      ruleName: ruleName,
      labeledOnly: config.labeledOnly,
      optimized: config.optimized,
    );
    return compiled.run(input, config: config);
  }

  /// Compiles a reusable [CompiledStaticPlayground] for [grammar] and
  /// [ruleName].
  static CompiledStaticPlayground compileGrammar(
    EvaluatedGrammar grammar, {
    String? ruleName,
    bool labeledOnly = true,
    bool optimized = false,
  }) {
    final analysis = RuleAnalysis(grammar);
    final RuleKey resolvedKey;
    final LabeledParser<dynamic> targetWrapper;

    if (ruleName != null) {
      final lookup = analysis.lookupByName(ruleName);
      switch (lookup) {
        case RuleLookupFound(:final key, :final wrapper):
          resolvedKey = key;
          targetWrapper = wrapper;
        case RuleLookupParameterized(:final message):
          throw ArgumentError.value(ruleName, 'ruleName', message);
        case RuleLookupNotFound(:final message):
          throw ArgumentError.value(ruleName, 'ruleName', message);
      }
    } else if (grammar.startRuleKey != null && grammar.startParser != null) {
      resolvedKey = grammar.startRuleKey!;
      targetWrapper = grammar.startParser!;
    } else if (grammar.rules.isNotEmpty) {
      final first = grammar.rules.entries.first;
      resolvedKey = first.key;
      targetWrapper = first.value;
    } else {
      throw ArgumentError(
        "Grammar '${grammar.name}' has no non-parameterized rules to execute.",
      );
    }

    var target = targetWrapper as Parser<dynamic>;
    var origins = grammar.origins;
    var actualOptimized = false;
    if (optimized) {
      final diff = OptimizerDiff.computeGrammar(grammar);
      final optWrapper = diff.optimizedRules[resolvedKey];
      if (optWrapper != null) {
        target = optWrapper;
        origins = diff.optimizedOrigins;
        actualOptimized = true;
      }
    }

    return compileParser(
      target,
      targetLabel: '${grammar.name}.${resolvedKey.name}',
      origins: origins,
      skippedActionKinds: grammar.skippedActionKinds,
      labeledOnly: labeledOnly,
      optimized: actualOptimized,
    );
  }

  /// Runs [input] against a standalone evaluated parser.
  static StaticPlaygroundResult runStandalone(
    EvaluatedStandaloneParser standalone,
    String input, {
    required ParserOriginMap origins,
    StaticPlaygroundConfig config = const StaticPlaygroundConfig(),
  }) {
    final compiled = compileStandalone(
      standalone,
      origins: origins,
      labeledOnly: config.labeledOnly,
      optimized: config.optimized,
    );
    return compiled.run(input, config: config);
  }

  /// Compiles a reusable [CompiledStaticPlayground] for a standalone parser.
  static CompiledStaticPlayground compileStandalone(
    EvaluatedStandaloneParser standalone, {
    required ParserOriginMap origins,
    bool labeledOnly = false,
    bool optimized = false,
  }) {
    var target = standalone.parser;
    var activeOrigins = origins;
    var actualOptimized = false;
    if (optimized) {
      final diff = OptimizerDiff.computeParser(
        standalone.parser,
        origins: origins,
      );
      target = diff.optimizedRoot;
      activeOrigins = diff.optimizedOrigins;
      actualOptimized = true;
    }

    return compileParser(
      target,
      targetLabel: standalone.name,
      origins: activeOrigins,
      skippedActionKinds: standalone.skippedActionKinds,
      labeledOnly: labeledOnly,
      optimized: actualOptimized,
    );
  }

  /// Compiles a reusable [CompiledStaticPlayground] directly from any [Parser]
  /// root (performing Stage 1 static fatal-lint checks upfront).
  static CompiledStaticPlayground compileParser(
    Parser<dynamic> root, {
    String targetLabel = 'parser',
    ParserOriginMap? origins,
    Set<String> skippedActionKinds = const {},
    bool labeledOnly = true,
    bool optimized = false,
  }) {
    final effectiveOrigins = origins ?? ParserOriginMap();
    final analyzer = Analyzer(root);
    final fatalErrors = _detectFatalErrors(analyzer, effectiveOrigins);

    var hasOpaque = false;
    var hasAnyRuleWrapper = false;
    for (final node in analyzer.parsers) {
      if (node is OpaqueParser) hasOpaque = true;
      if (effectiveOrigins.isRuleWrapper(node)) hasAnyRuleWrapper = true;
    }
    // If no evaluator-owned rule wrappers exist (e.g., standalone plain parser),
    // automatically trace all nodes so Trace/Profile/Backtrack remain useful.
    final effectiveLabeledOnly = labeledOnly && hasAnyRuleWrapper;

    final metaById = <_NodeMeta>[];
    final sessionSlot = _SessionSlot();

    final Parser<dynamic> instrumented;
    if (fatalErrors.isNotEmpty) {
      instrumented = root;
    } else {
      // `transformParser` iterates `allParser(root)` in exact deterministic
      // order and invokes our generic callback with each node's copied clone
      // and reified type parameter `<R>`. Pairing each callback invocation
      // with `originals[index++]` preserves exact original-node identity for
      // `origins.ruleWrappers`, `origins.ruleKeyOf`, and `origins.spanFor`
      // while staying 100% on public `package:petitparser/reflection.dart`.
      final originals = allParser(root).toList(growable: false);
      var originalIndex = 0;
      instrumented = transformParser(root, <R>(Parser<R> copied) {
        final original = originals[originalIndex++];
        final isRule = effectiveOrigins.isRuleWrapper(original);
        final isLeaf = original.children.isEmpty;
        final isTracked = effectiveLabeledOnly ? isRule : true;
        final shouldWrap = isTracked || isLeaf;
        if (!shouldWrap) return copied;

        final id = metaById.length;
        final ruleKey = isRule ? effectiveOrigins.ruleKeyOf(original) : null;
        final label = isRule
            ? (ruleKey?.name ?? (original as LabeledParser<dynamic>).label)
            : _describeParser(original);
        final span = effectiveOrigins.spanFor(original);
        metaById.add(
          _NodeMeta(
            id: id,
            label: label,
            ruleKey: ruleKey,
            isRule: isRule,
            isLeaf: isLeaf,
            isTracked: isTracked,
            originSpan: span,
          ),
        );
        return _wrapWithSession<R>(copied, id, sessionSlot);
      });
    }

    return CompiledStaticPlayground._(
      targetLabel: targetLabel,
      cleanTarget: root,
      instrumentedTarget: instrumented,
      origins: effectiveOrigins,
      labeledOnly: effectiveLabeledOnly,
      optimized: optimized,
      hasOpaque: hasOpaque,
      skippedActionKinds: Set.unmodifiable(skippedActionKinds),
      fatalErrors: List.unmodifiable(fatalErrors),
      metaById: metaById,
      sessionSlot: sessionSlot,
    );
  }

  /// Stage 1 Static Fatal-Lint Gate: detects `left_recursion` and
  /// `nullable_repeater` before ever entering `parse()`.
  static List<PlaygroundFatalError> _detectFatalErrors(
    Analyzer analyzer,
    ParserOriginMap origins,
  ) {
    final errors = <PlaygroundFatalError>[];
    final reportedCycles = <String>{};
    final reportedRepeaters = Set<Parser<dynamic>>.identity();

    for (final node in analyzer.parsers) {
      // 1. Left recursion check.
      final cycle = analyzer.cycleSet(node);
      if (cycle.isNotEmpty) {
        final ruleNames = <String>[
          for (final p in cycle)
            if (p is LabeledParser && origins.ruleWrappers.contains(p))
              origins.ruleKeyOf(p)?.name ?? p.label,
        ];
        final signature = ruleNames.isEmpty
            ? 'anon:${identityHashCode(cycle.first)}'
            : (ruleNames.toSet().toList()..sort()).join('->');
        if (reportedCycles.add(signature)) {
          final chain = ruleNames.isEmpty
              ? 'direct/indirect left recursion'
              : '${ruleNames.join(' -> ')} -> ${ruleNames.first}';
          final owningRule = origins.ruleKeyOf(node);
          errors.add(
            PlaygroundFatalError(
              kind: 'left_recursion',
              message:
                  'Execution blocked: left recursion detected ($chain). '
                  'Parsing would overflow the call stack.',
              owningRule: owningRule,
              span: origins.findSpanOrDescendant(node),
            ),
          );
        }
      }

      // 2. Nullable repeater / trimmer check.
      if (node is RepeatingParser &&
          analyzer.isNullable(node.delegate) &&
          reportedRepeaters.add(node)) {
        errors.add(
          PlaygroundFatalError(
            kind: 'nullable_repeater',
            message:
                'Execution blocked: repeating parser wraps a nullable delegate '
                'and would loop infinitely.',
            span: origins.findSpanOrDescendant(node),
          ),
        );
      } else if (node is SeparatedRepeatingParser &&
          (analyzer.isNullable(node.delegate) ||
              analyzer.isNullable(node.separator)) &&
          reportedRepeaters.add(node)) {
        errors.add(
          PlaygroundFatalError(
            kind: 'nullable_repeater',
            message:
                'Execution blocked: separated repeating parser has a nullable '
                'delegate or separator and would loop infinitely.',
            span: origins.findSpanOrDescendant(node),
          ),
        );
      } else if (node is TrimmingParser &&
          (analyzer.isNullable(node.left) || analyzer.isNullable(node.right)) &&
          reportedRepeaters.add(node)) {
        errors.add(
          PlaygroundFatalError(
            kind: 'nullable_repeater',
            message:
                'Execution blocked: trim() uses a nullable trimmer and would '
                'loop infinitely.',
            span: origins.findSpanOrDescendant(node),
          ),
        );
      }
    }

    return errors;
  }
}

/// Renders a theme-aware Progress SVG chart (zero inline hex colors — every
/// color is driven by `--pp-*` CSS custom properties with light-mode
/// fallbacks).
String renderProgressSvg(
  List<PlaygroundProgressPoint> points, {
  required int inputLength,
  required int totalSteps,
  String idPrefix = 'pp-prog',
  double width = 560,
  double height = 180,
}) {
  const padLeft = 44.0;
  const padRight = 16.0;
  const padTop = 16.0;
  const padBottom = 28.0;
  final plotW = math.max(10.0, width - padLeft - padRight);
  final plotH = math.max(10.0, height - padTop - padBottom);
  final maxPos = math.max(1, inputLength);
  final maxStep = points.isEmpty ? 1 : math.max(1, points.last.step);

  final buf = StringBuffer()
    ..writeln(
      '<svg xmlns="http://www.w3.org/2000/svg" '
      'class="pp-prog-svg" '
      'viewBox="0 0 ${width.toStringAsFixed(1)} ${height.toStringAsFixed(1)}" '
      'width="${width.toStringAsFixed(1)}" '
      'height="${height.toStringAsFixed(1)}" '
      'data-vb-w="${width.toStringAsFixed(1)}" '
      'data-vb-h="${height.toStringAsFixed(1)}" '
      'data-pad-left="${padLeft.toStringAsFixed(1)}" '
      'data-pad-right="${padRight.toStringAsFixed(1)}" '
      'data-pad-top="${padTop.toStringAsFixed(1)}" '
      'data-pad-bottom="${padBottom.toStringAsFixed(1)}" '
      'data-max-step="$maxStep" '
      'data-max-pos="$maxPos" '
      'data-input-length="$inputLength" '
      'id="${_escapeAttr(idPrefix)}-svg">',
    )
    ..writeln('<style>')
    ..writeln(_progressSvgStyles)
    ..writeln('</style>')
    ..writeln(
      '<rect class="pp-prog-bg" x="0" y="0" '
      'width="${width.toStringAsFixed(1)}" '
      'height="${height.toStringAsFixed(1)}" rx="6"/>',
    );

  // Horizontal grid lines (0%, 50%, 100% of inputLength, avoiding duplicate
  // integer labels when inputLength <= 1).
  final gridFractions = inputLength == 0
      ? const [0.0]
      : inputLength == 1
      ? const [0.0, 1.0]
      : const [0.0, 0.5, 1.0];
  for (final frac in gridFractions) {
    final y = padTop + plotH * (1.0 - frac);
    final posLabel = inputLength == 0 ? 0 : (inputLength * frac).round();
    buf.writeln(
      '<line class="pp-prog-grid" '
      'x1="${padLeft.toStringAsFixed(1)}" y1="${y.toStringAsFixed(1)}" '
      'x2="${(padLeft + plotW).toStringAsFixed(1)}" y2="${y.toStringAsFixed(1)}"/>',
    );
    buf.writeln(
      '<text class="pp-prog-axis" '
      'x="${(padLeft - 6).toStringAsFixed(1)}" '
      'y="${(y + 3).toStringAsFixed(1)}" text-anchor="end">$posLabel</text>',
    );
  }

  // Bottom axis caption.
  buf.writeln(
    '<text class="pp-prog-axis" '
    'x="${(padLeft + plotW / 2).toStringAsFixed(1)}" '
    'y="${(height - 6).toStringAsFixed(1)}" text-anchor="middle">'
    'Steps ($totalSteps) vs. Input Offset ($inputLength chars)</text>',
  );

  if (points.isEmpty) {
    buf
      ..writeln(
        '<text class="pp-prog-empty" '
        'x="${(padLeft + plotW / 2).toStringAsFixed(1)}" '
        'y="${(padTop + plotH / 2).toStringAsFixed(1)}" text-anchor="middle">'
        'No progress steps recorded</text>',
      )
      ..writeln('</svg>');
    return buf.toString();
  }

  double xOf(int step) => padLeft + (step / maxStep) * plotW;
  double yOf(int pos) =>
      padTop + plotH * (1.0 - (pos.clamp(0, maxPos) / maxPos));

  final polyPoints = StringBuffer();
  for (var i = 0; i < points.length; i++) {
    final pt = points[i];
    if (i > 0) polyPoints.write(' ');
    polyPoints.write(
      '${xOf(pt.step).toStringAsFixed(1)},${yOf(pt.position).toStringAsFixed(1)}',
    );
  }
  buf.writeln('<polyline class="pp-prog-line" points="$polyPoints"/>');

  // Highlight backtracking cliff segments where cursor moved backward.
  for (var i = 1; i < points.length; i++) {
    final prev = points[i - 1];
    final curr = points[i];
    if (curr.position < prev.position) {
      buf.writeln(
        '<line class="pp-prog-backtrack" '
        'x1="${xOf(prev.step).toStringAsFixed(1)}" '
        'y1="${yOf(prev.position).toStringAsFixed(1)}" '
        'x2="${xOf(curr.step).toStringAsFixed(1)}" '
        'y2="${yOf(curr.position).toStringAsFixed(1)}"/>',
      );
    }
  }

  final last = points.last;
  final endClass = last.isSuccess ? 'pp-prog-end-ok' : 'pp-prog-end-fail';
  buf
    ..writeln(
      '<circle class="$endClass" '
      'cx="${xOf(last.step).toStringAsFixed(1)}" '
      'cy="${yOf(last.position).toStringAsFixed(1)}" r="3.5"/>',
    )
    ..writeln('</svg>');
  return buf.toString();
}

const String _progressSvgStyles = '''
.pp-prog-svg {
  font-family: var(--pp-font-mono, ui-monospace, SFMono-Regular, Menlo, Monaco, Consolas, monospace);
  font-size: 10px;
  user-select: none;
}
.pp-prog-bg {
  fill: var(--pp-surface-bg, #ffffff);
  stroke: var(--pp-border, #e2e8f0);
  stroke-width: 1;
}
.pp-prog-grid {
  stroke: var(--pp-grid, #e2e8f0);
  stroke-width: 1;
  stroke-dasharray: 3 3;
}
.pp-prog-axis {
  fill: var(--pp-muted-fg, #64748b);
}
.pp-prog-empty {
  fill: var(--pp-muted-fg, #64748b);
  font-style: italic;
}
.pp-prog-line {
  fill: none;
  stroke: var(--pp-accent, #0284c7);
  stroke-width: 1.75;
  stroke-linejoin: round;
  stroke-linecap: round;
}
.pp-prog-backtrack {
  stroke: var(--pp-danger, #dc2626);
  stroke-width: 2;
  stroke-linecap: round;
}
.pp-prog-end-ok {
  fill: var(--pp-success, #16a34a);
}
.pp-prog-end-fail {
  fill: var(--pp-danger, #dc2626);
}
.pp-prog-cursor-line {
  stroke: var(--pp-accent, #0284c7);
  stroke-width: 1.5;
  stroke-dasharray: 4 2;
  pointer-events: none;
}
.pp-prog-cursor-dot {
  fill: var(--pp-accent, #0284c7);
  stroke: var(--pp-surface-bg, #ffffff);
  stroke-width: 1.5;
  pointer-events: none;
}
.pp-prog-cursor-dot-fail {
  fill: var(--pp-danger, #dc2626);
}
.pp-prog-cursor-dot-ok {
  fill: var(--pp-success, #16a34a);
}''';

/// Extrema-preserving downsampling: keeps first & last points, and within each
/// intermediate bucket picks the point with the largest cursor movement delta
/// `|pos - prevPos|` so every backtracking peak and trough survives.
List<PlaygroundProgressPoint> _downsampleProgress(
  List<PlaygroundProgressPoint> raw,
  int maxPoints,
) {
  if (raw.length <= maxPoints || maxPoints < 3) {
    return List.unmodifiable(raw);
  }
  final out = <PlaygroundProgressPoint>[raw.first];
  final innerCount = maxPoints - 2;
  final innerLen = raw.length - 2;
  final bucketSize = innerLen / innerCount;

  for (var b = 0; b < innerCount; b++) {
    final start = 1 + (b * bucketSize).floor();
    final end = math.min(raw.length - 1, 1 + ((b + 1) * bucketSize).floor());
    if (start >= end) continue;

    var bestIdx = start;
    var bestDelta = -1;
    var bestExcursion = -1;
    final anchorPos = out.last.position;

    for (var i = start; i < end; i++) {
      final delta = (raw[i].position - raw[i - 1].position).abs();
      final excursion = (raw[i].position - anchorPos).abs();
      if (delta > bestDelta ||
          (delta == bestDelta && excursion > bestExcursion)) {
        bestDelta = delta;
        bestExcursion = excursion;
        bestIdx = i;
      }
    }
    out.add(raw[bestIdx]);
  }

  out.add(raw.last);
  return List.unmodifiable(out);
}

final class _StepBudgetExceeded implements Exception {
  const _StepBudgetExceeded();
}

final class _SessionSlot {
  _PlaygroundSession? active;
}

Parser<R> _wrapWithSession<R>(
  Parser<R> copy,
  int id,
  _SessionSlot sessionSlot,
) => copy.callCC<R>((continuation, context) {
  final session = sessionSlot.active;
  if (session == null) {
    return continuation(context);
  }
  return session.invoke<R>(id, continuation, context);
});

final class _NodeMeta {
  const _NodeMeta({
    required this.id,
    required this.label,
    required this.isRule,
    required this.isLeaf,
    required this.isTracked,
    this.ruleKey,
    this.originSpan,
  });

  final int id;
  final String label;
  final RuleKey? ruleKey;
  final bool isRule;
  final bool isLeaf;
  final bool isTracked;
  final AstSpan? originSpan;
}

final class _MutableTraceFrame {
  _MutableTraceFrame({
    required this.id,
    required this.meta,
    required this.startPosition,
    required this.startMicros,
  });

  final int id;
  final _NodeMeta meta;
  final int startPosition;
  final int startMicros;
  int endPosition = 0;
  int durationMicros = 0;
  bool isSuccess = false;
  bool aborted = false;
  String? failureMessage;
  String? valuePreview;
  final List<_MutableTraceFrame> children = [];

  PlaygroundTraceNode freeze() => PlaygroundTraceNode(
    id: id,
    label: meta.label,
    ruleKey: meta.ruleKey,
    isRule: meta.isRule,
    startPosition: startPosition,
    endPosition: endPosition,
    isSuccess: isSuccess,
    durationMicros: durationMicros,
    failureMessage: failureMessage,
    valuePreview: valuePreview,
    originSpan: meta.originSpan,
    aborted: aborted,
    children: List.unmodifiable([for (final c in children) c.freeze()]),
  );
}

final class _ProfileAccumulator {
  int invocations = 0;
  int successes = 0;
  int failures = 0;
  int activeDepth = 0;
  int outerStartUs = 0;
  int inclusiveMicros = 0;
}

final class _BacktrackAccumulator {
  int totalInvocations = 0;
  int redundantVisits = 0;
  int maxVisitsAtSingleOffset = 0;
  int worstOffset = 0;
  final Map<int, int> seenAtPos = {};
}

final class _PlaygroundSession {
  _PlaygroundSession({
    required this.input,
    required this.config,
    required this.metaById,
    required this.labeledOnly,
  }) : redundantAtOffset = List<int>.filled(input.length, 0),
       profiles = List<_ProfileAccumulator?>.filled(metaById.length, null),
       backtracks = List<_BacktrackAccumulator?>.filled(metaById.length, null);

  final String input;
  final StaticPlaygroundConfig config;
  final List<_NodeMeta> metaById;
  final bool labeledOnly;
  final Stopwatch stopwatch = Stopwatch();

  int steps = 0;
  int lastPosition = 0;
  int _nextTraceId = 1;
  int _traceNodeCount = 0;
  bool traceTruncated = false;
  bool debugStepsTruncated = false;

  final List<_MutableTraceFrame> _rootFrames = [];
  final List<_MutableTraceFrame> _frameStack = [];
  final List<String> _ruleStack = [];
  final List<_ProfileAccumulator?> profiles;
  final List<_BacktrackAccumulator?> backtracks;
  final List<int> redundantAtOffset;
  final List<PlaygroundProgressPoint> rawProgress = [];
  final List<PlaygroundDebugStep> _debugSteps = [];

  int? farthestFailurePosition;
  final List<PlaygroundFailureCandidate> _failureCandidates = [];
  final Set<String> _failureDedupKeys = {};

  void _recordDebugStep({
    required _NodeMeta meta,
    required int? traceId,
    required PlaygroundDebugStepPhase phase,
    required int startPosition,
    required int endPosition,
    required int position,
    required PlaygroundDebugStepOutcome outcome,
    required int visitCount,
    int? durationMicros,
    String? valuePreview,
    String? failureMessage,
  }) {
    final cap = config.maxDebugSteps;
    if (cap <= 0) return;
    if (_debugSteps.length >= cap) {
      debugStepsTruncated = true;
      return;
    }
    _debugSteps.add(
      PlaygroundDebugStep(
        index: _debugSteps.length,
        step: steps,
        traceId: traceId,
        phase: phase,
        label: meta.label,
        ruleKey: meta.ruleKey,
        isRule: meta.isRule,
        startPosition: startPosition,
        endPosition: endPosition,
        position: position,
        outcome: outcome,
        ruleStack: List<String>.unmodifiable(_ruleStack),
        visitCount: visitCount,
        durationMicros: durationMicros,
        valuePreview: valuePreview,
        failureMessage: failureMessage,
        originSpan: meta.originSpan,
      ),
    );
  }

  Result<R> invoke<R>(
    int id,
    Result<R> Function(Context) continuation,
    Context context,
  ) {
    final meta = metaById[id];
    steps++;
    if (steps > config.maxSteps) {
      throw const _StepBudgetExceeded();
    }
    final startPos = context.position;
    final startUs = stopwatch.elapsedMicroseconds;
    lastPosition = startPos;

    if (meta.isRule) {
      _ruleStack.add(meta.label);
    }

    _ProfileAccumulator? prof;
    var visitCount = 1;
    if (meta.isTracked) {
      prof = profiles[id] ??= _ProfileAccumulator();
      prof.invocations++;
      if (prof.activeDepth == 0) {
        prof.outerStartUs = startUs;
      }
      prof.activeDepth++;

      final bt = backtracks[id] ??= _BacktrackAccumulator();
      bt.totalInvocations++;
      visitCount = (bt.seenAtPos[startPos] ?? 0) + 1;
      bt.seenAtPos[startPos] = visitCount;
      if (visitCount > 1) {
        bt.redundantVisits++;
        if (visitCount > bt.maxVisitsAtSingleOffset) {
          bt.maxVisitsAtSingleOffset = visitCount;
          bt.worstOffset = startPos;
        }
        if (startPos >= 0 && startPos < redundantAtOffset.length) {
          redundantAtOffset[startPos]++;
        }
      }
    }

    _MutableTraceFrame? frame;
    if (meta.isTracked) {
      if (_traceNodeCount < config.maxTraceNodes) {
        _traceNodeCount++;
        frame = _MutableTraceFrame(
          id: _nextTraceId++,
          meta: meta,
          startPosition: startPos,
          startMicros: startUs,
        );
        if (_frameStack.isEmpty) {
          _rootFrames.add(frame);
        } else {
          _frameStack.last.children.add(frame);
        }
        _frameStack.add(frame);
      } else {
        traceTruncated = true;
      }
      _recordDebugStep(
        meta: meta,
        traceId: frame?.id,
        phase: PlaygroundDebugStepPhase.enter,
        startPosition: startPos,
        endPosition: startPos,
        position: startPos,
        outcome: PlaygroundDebugStepOutcome.pending,
        visitCount: visitCount,
      );
    }

    Result<R>? result;
    try {
      result = continuation(context);
      return result;
    } finally {
      final nowUs = stopwatch.elapsedMicroseconds;
      final durationUs = nowUs - startUs;
      if (prof != null) {
        if (result is Success) {
          prof.successes++;
        } else if (result is Failure) {
          prof.failures++;
        }
        prof.activeDepth--;
        if (prof.activeDepth == 0) {
          prof.inclusiveMicros += nowUs - prof.outerStartUs;
        }
      }

      String? preview;
      String? failMsg;
      if (result is Success<R>) {
        preview = _truncate('${result.value}', config.maxValuePreviewChars);
      } else if (result is Failure) {
        failMsg = result.message;
      }

      if (frame != null &&
          _frameStack.isNotEmpty &&
          identical(_frameStack.last, frame)) {
        _frameStack.removeLast();
        frame.durationMicros = durationUs;
        if (result is Success<R>) {
          frame.isSuccess = true;
          frame.endPosition = result.position;
          frame.valuePreview = preview;
        } else if (result is Failure) {
          frame.isSuccess = false;
          frame.endPosition = result.position;
          frame.failureMessage = failMsg;
        } else {
          frame.aborted = true;
          frame.endPosition = lastPosition;
        }
      }

      if (meta.isTracked) {
        if (result is Success<R>) {
          _recordDebugStep(
            meta: meta,
            traceId: frame?.id,
            phase: PlaygroundDebugStepPhase.exit,
            startPosition: startPos,
            endPosition: result.position,
            position: result.position,
            outcome: PlaygroundDebugStepOutcome.success,
            visitCount: visitCount,
            durationMicros: durationUs,
            valuePreview: preview,
          );
        } else if (result is Failure) {
          _recordDebugStep(
            meta: meta,
            traceId: frame?.id,
            phase: PlaygroundDebugStepPhase.exit,
            startPosition: startPos,
            endPosition: result.position,
            position: result.position,
            outcome: PlaygroundDebugStepOutcome.failure,
            visitCount: visitCount,
            durationMicros: durationUs,
            failureMessage: failMsg,
          );
        } else {
          _recordDebugStep(
            meta: meta,
            traceId: frame?.id,
            phase: PlaygroundDebugStepPhase.exit,
            startPosition: startPos,
            endPosition: lastPosition,
            position: lastPosition,
            outcome: PlaygroundDebugStepOutcome.aborted,
            visitCount: visitCount,
            durationMicros: durationUs,
          );
        }
      }

      if (result != null) {
        lastPosition = result.position;
        if (meta.isTracked) {
          rawProgress.add(
            PlaygroundProgressPoint(
              step: steps,
              position: result.position,
              isSuccess: result is Success,
              ruleLabel: meta.label,
            ),
          );
        }
        if (result is Failure && meta.isLeaf) {
          _recordFailure(result, meta);
        }
      }

      if (meta.isRule && _ruleStack.isNotEmpty) {
        _ruleStack.removeLast();
      }
    }
  }

  void _recordFailure(Failure failure, _NodeMeta meta) {
    final pos = failure.position;
    final currentMax = farthestFailurePosition;
    if (currentMax != null && pos < currentMax) return;
    if (currentMax == null || pos > currentMax) {
      farthestFailurePosition = pos;
      _failureCandidates.clear();
      _failureDedupKeys.clear();
    }
    if (_failureCandidates.length >= config.maxFailureCandidates) return;

    final stackSnapshot = List<String>.unmodifiable(_ruleStack);
    final dedupKey = '$pos|${failure.message}|${stackSnapshot.join('/')}';
    if (!_failureDedupKeys.add(dedupKey)) return;

    final (line, col) = _lineAndColumn(input, pos);
    _failureCandidates.add(
      PlaygroundFailureCandidate(
        position: pos,
        line: line,
        column: col,
        message: failure.message,
        parserLabel: meta.label,
        ruleStack: stackSnapshot,
        originSpan: meta.originSpan,
      ),
    );
  }

  void unwindAborted() {
    final nowUs = stopwatch.elapsedMicroseconds;
    while (_frameStack.isNotEmpty) {
      final frame = _frameStack.removeLast();
      frame.aborted = true;
      frame.durationMicros = nowUs - frame.startMicros;
      frame.endPosition = lastPosition;
    }
    for (final prof in profiles) {
      if (prof != null && prof.activeDepth > 0) {
        prof.inclusiveMicros += nowUs - prof.outerStartUs;
        prof.activeDepth = 0;
      }
    }
  }

  List<PlaygroundTraceNode> buildTrace() =>
      List.unmodifiable([for (final f in _rootFrames) f.freeze()]);

  List<PlaygroundDebugStep> buildDebugSteps() => List.unmodifiable(_debugSteps);

  List<PlaygroundFailureCandidate> buildDiagnose() =>
      List.unmodifiable(_failureCandidates);

  List<PlaygroundProfileEntry> buildProfile() {
    final entries = <PlaygroundProfileEntry>[];
    for (var i = 0; i < profiles.length; i++) {
      final prof = profiles[i];
      if (prof == null || prof.invocations == 0) continue;
      final meta = metaById[i];
      entries.add(
        PlaygroundProfileEntry(
          label: meta.label,
          ruleKey: meta.ruleKey,
          invocations: prof.invocations,
          successes: prof.successes,
          failures: prof.failures,
          inclusiveMicros: prof.inclusiveMicros,
          originSpan: meta.originSpan,
        ),
      );
    }
    entries.sort((a, b) {
      final byTime = b.inclusiveMicros.compareTo(a.inclusiveMicros);
      if (byTime != 0) return byTime;
      return b.invocations.compareTo(a.invocations);
    });
    return List.unmodifiable(entries);
  }

  List<PlaygroundBacktrackHotspot> buildBacktrackHotspots() {
    final hotspots = <PlaygroundBacktrackHotspot>[];
    for (var i = 0; i < backtracks.length; i++) {
      final bt = backtracks[i];
      if (bt == null || bt.redundantVisits == 0) continue;
      final meta = metaById[i];
      hotspots.add(
        PlaygroundBacktrackHotspot(
          label: meta.label,
          ruleKey: meta.ruleKey,
          redundantVisits: bt.redundantVisits,
          maxVisitsAtSingleOffset: bt.maxVisitsAtSingleOffset,
          worstOffset: bt.worstOffset,
          totalInvocations: bt.totalInvocations,
          originSpan: meta.originSpan,
        ),
      );
    }
    hotspots.sort((a, b) {
      final byRedundant = b.redundantVisits.compareTo(a.redundantVisits);
      if (byRedundant != 0) return byRedundant;
      return b.maxVisitsAtSingleOffset.compareTo(a.maxVisitsAtSingleOffset);
    });
    return List.unmodifiable(hotspots);
  }

  List<PlaygroundHeatmapRun> buildHeatmap() {
    var maxRedundant = 0;
    for (final count in redundantAtOffset) {
      if (count > maxRedundant) maxRedundant = count;
    }
    if (maxRedundant == 0) return const [];

    int bucketOf(int count) {
      if (count <= 0) return 0;
      final scaled = ((count * 4) / maxRedundant).ceil();
      return scaled.clamp(1, 4);
    }

    final runs = <PlaygroundHeatmapRun>[];
    final len = redundantAtOffset.length;
    var i = 0;
    while (i < len) {
      final bucket = bucketOf(redundantAtOffset[i]);
      if (bucket == 0) {
        i++;
        continue;
      }
      final start = i;
      var peak = redundantAtOffset[i];
      i++;
      while (i < len && bucketOf(redundantAtOffset[i]) == bucket) {
        if (redundantAtOffset[i] > peak) peak = redundantAtOffset[i];
        i++;
      }
      runs.add(
        PlaygroundHeatmapRun(
          start: start,
          end: i,
          intensity: bucket,
          redundantVisits: peak,
        ),
      );
    }
    return List.unmodifiable(runs);
  }
}

String _describeParser(Parser<dynamic> parser) => switch (parser) {
  LabeledParser(:final label) => label,
  StringParser(:final message) => message,
  SingleCharacterParser(:final message) => message,
  OpaqueParser(:final description) => 'opaque($description)',
  EpsilonParser() => 'ε',
  EndOfInputParser() => 'end()',
  SequenceParser() => 'seq(${parser.children.length})',
  ChoiceParser() => 'choice(${parser.children.length})',
  RepeatingParser(:final min, :final max) =>
    max == unbounded ? 'repeat($min..*)' : 'repeat($min..$max)',
  OptionalParser() => 'optional',
  FlattenParser() => 'flatten',
  TrimmingParser() => 'trim',
  SkipParser() => 'skip',
  AndParser() => 'and',
  NotParser() => 'not',
  MapParser() => 'map',
  WhereParser() => 'where',
  TokenParser() => 'token',
  _ => parser.toString(),
};

(int, int) _lineAndColumn(String input, int offset) {
  final clamped = offset.clamp(0, input.length);
  var line = 1;
  var col = 1;
  for (var i = 0; i < clamped; i++) {
    final cu = input.codeUnitAt(i);
    if (cu == 0x0A) {
      line++;
      col = 1;
    } else if (cu == 0x0D) {
      // Treat standalone CR (`\r` not followed by `\n`) as a line break, while
      // letting `\r\n` advance line once on the `\n`.
      if (i + 1 >= input.length || input.codeUnitAt(i + 1) != 0x0A) {
        line++;
        col = 1;
      } else {
        col++;
      }
    } else {
      col++;
    }
  }
  return (line, col);
}

String _truncate(String value, int maxChars) {
  if (value.length <= maxChars) return value;
  return '${value.substring(0, math.max(0, maxChars - 1))}…';
}

String _escapeAttr(String value) => value
    .replaceAll('&', '&amp;')
    .replaceAll('"', '&quot;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;');
