import 'dart:convert' as convert;
import 'dart:math' as math;

import 'package:meta/meta.dart';
import 'package:petitparser/petitparser.dart';
import 'package:petitparser/reflection.dart';

import 'opaque_parser.dart';
import 'parser_origin_map.dart';
import 'rule_analysis.dart';
import 'symbolic_evaluator.dart';

/// Configuration options for [StaticRunner].
final class StaticRunConfig {
  /// Creates a [StaticRunConfig].
  const StaticRunConfig({
    this.maxSteps = 100000,
    this.labeledOnly = true,
    this.optimized = false,
    this.maxTraceNodes = 4000,
    this.maxProgressPoints = 360,
    this.maxFailureCandidates = 32,
    this.maxValuePreviewChars = 240,
    this.maxResultValuePreviewChars = 20000,
    this.maxDebugSteps = 100000,
    this.progressSvgIdPrefix = 'pp-prog',
  });

  /// Hard activation step cap preventing exponential backtracking freezes.
  final int maxSteps;

  /// When `true` (default), trace/profile/backtrack focus on evaluator-owned
  /// labeled parser rules while still intercepting leaf parsers on failure
  /// for exact farthest-failure diagnosis.
  final bool labeledOnly;

  /// When `true`, runs against a label-preserving optimized clone of the
  /// parser graph.
  final bool optimized;

  /// Maximum trace nodes retained to bound memory on huge inputs.
  final int maxTraceNodes;

  /// Target maximum point count for the extrema-downsampled progress timeline.
  final int maxProgressPoints;

  /// Maximum deduplicated farthest-failure candidates returned in `diagnose`.
  final int maxFailureCandidates;

  /// Maximum characters retained in trace/step `valuePreview` strings.
  final int maxValuePreviewChars;

  /// Maximum characters retained in the top-level result `valuePreview`.
  final int maxResultValuePreviewChars;

  /// Maximum chronological time-travel debugger step events retained (`0`
  /// disables step-event recording).
  final int maxDebugSteps;

  /// Namespace prefix for SVG element IDs in the progress chart.
  final String progressSvgIdPrefix;
}

/// A fatal static grammar error that blocks execution in Stage 1.
final class RunFatalError {
  /// Creates a [RunFatalError].
  const RunFatalError({
    required this.kind,
    required this.message,
    this.owningRule,
    this.span,
  });

  /// Fatal rule kind (`left_recursion` or `nullable_repeater`).
  final String kind;

  /// Human-readable description of the fatal issue.
  final String message;

  /// Owning parser rule key, if inside a `GrammarDefinition`.
  final RuleKey? owningRule;

  /// Exact Dart source span of the offending parser, if available.
  final AstSpan? span;
}

/// A single node in the collapsible execution trace tree.
final class RunTraceNode {
  /// Creates a [RunTraceNode].
  const RunTraceNode({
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

  /// Unique sequential trace node identifier.
  final int id;

  /// Human-readable rule or combinator label.
  final String label;

  /// Evaluator-owned parser [RuleKey], if [isRule] is `true`.
  final RuleKey? ruleKey;

  /// Whether this node represents an evaluator-owned parser rule.
  final bool isRule;

  /// Inclusive UTF-16 start offset in the input string.
  final int startPosition;

  /// Resulting UTF-16 offset after the activation completed.
  final int endPosition;

  /// Whether the activation succeeded.
  final bool isSuccess;

  /// Inclusive activation duration in microseconds.
  final int durationMicros;

  /// Failure diagnostic message when [isSuccess] is `false`.
  final String? failureMessage;

  /// Truncated matched value preview when [isSuccess] is `true`.
  final String? valuePreview;

  /// Source span of the parser expression, if recorded.
  final AstSpan? originSpan;

  /// Whether this activation was aborted by the step budget.
  final bool aborted;

  /// Nested child activations recorded under this node.
  final List<RunTraceNode> children;
}

/// A farthest-failure diagnostic candidate with its active parser stack.
final class RunFailureCandidate {
  /// Creates a [RunFailureCandidate].
  const RunFailureCandidate({
    required this.position,
    required this.line,
    required this.column,
    required this.message,
    required this.parserLabel,
    required this.ruleStack,
    this.originSpan,
  });

  /// UTF-16 input offset where the failure occurred.
  final int position;

  /// 1-based input line number at [position].
  final int line;

  /// 1-based input column number at [position].
  final int column;

  /// Failure diagnostic message emitted by the parser.
  final String message;

  /// Label of the failing leaf or rule parser.
  final String parserLabel;

  /// Active parser rule stack from root to leaf at the failure site.
  final List<String> ruleStack;

  /// Source span of the failing parser expression, if recorded.
  final AstSpan? originSpan;
}

/// Inclusive profile entry computed without recursive double-counting
/// (`activeDepth == 0` outer-entry timing).
final class RunProfileEntry {
  /// Creates a [RunProfileEntry].
  const RunProfileEntry({
    required this.label,
    required this.invocations,
    required this.successes,
    required this.failures,
    required this.inclusiveMicros,
    this.ruleKey,
    this.originSpan,
  });

  /// Human-readable parser label.
  final String label;

  /// Evaluator-owned [RuleKey], if this entry represents a grammar rule.
  final RuleKey? ruleKey;

  /// Total number of times the parser was entered.
  final int invocations;

  /// Number of invocations that succeeded.
  final int successes;

  /// Number of invocations that failed.
  final int failures;

  /// Total outer-entry inclusive time in microseconds.
  final int inclusiveMicros;

  /// Source span of the profiled parser, if recorded.
  final AstSpan? originSpan;
}

/// Per-parser backtracking hotspot measuring redundant re-parses at the same
/// input offset (`visitsAtOffset > 1`).
final class RunBacktrackHotspot {
  /// Creates a [RunBacktrackHotspot].
  const RunBacktrackHotspot({
    required this.label,
    required this.redundantVisits,
    required this.maxVisitsAtSingleOffset,
    required this.worstOffset,
    required this.totalInvocations,
    this.ruleKey,
    this.originSpan,
  });

  /// Human-readable parser label.
  final String label;

  /// Evaluator-owned [RuleKey], if this hotspot represents a grammar rule.
  final RuleKey? ruleKey;

  /// Sum of excess re-visits across all input offsets (`visits - 1`).
  final int redundantVisits;

  /// Peak visit count observed at a single input offset.
  final int maxVisitsAtSingleOffset;

  /// Input offset at which [maxVisitsAtSingleOffset] occurred.
  final int worstOffset;

  /// Total invocations of this parser across the entire run.
  final int totalInvocations;

  /// Source span of the hotspot parser, if recorded.
  final AstSpan? originSpan;
}

/// Coalesced contiguous input span with identical backtrack heatmap intensity.
final class RunHeatmapRun {
  /// Creates a [RunHeatmapRun].
  const RunHeatmapRun({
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
final class RunProgressPoint {
  /// Creates a [RunProgressPoint].
  const RunProgressPoint({
    required this.step,
    required this.position,
    required this.isSuccess,
    required this.ruleLabel,
    this.depth = 0,
  });

  /// Zero-based tracked event step index.
  final int step;

  /// Input cursor position at [step].
  final int position;

  /// Whether the event at [step] succeeded.
  final bool isSuccess;

  /// Label of the active rule or parser at [step].
  final String ruleLabel;

  /// Call-stack nesting depth at [step].
  final int depth;
}

/// Phase of a chronological time-travel debugger step event.
enum RunDebugStepPhase {
  /// Parser activation entry event.
  enter,

  /// Parser activation exit event.
  exit,
}

/// Outcome of a chronological time-travel debugger step event.
enum RunDebugStepOutcome {
  /// Activation entered and not yet exited.
  pending,

  /// Activation completed with a match.
  success,

  /// Activation failed to match.
  failure,

  /// Activation was aborted by the step budget.
  aborted,
}

/// A single chronological activation event recorded for the Level 1 time-travel
/// parser debugger.
final class RunDebugStep {
  /// Creates a [RunDebugStep].
  const RunDebugStep({
    required this.index,
    required this.step,
    required this.phase,
    required this.label,
    required this.isRule,
    required this.startPosition,
    required this.endPosition,
    required this.position,
    required this.outcome,
    required this.visitCount,
    this.parentIndex,
    this.traceId,
    this.ruleKey,
    this.durationMicros,
    this.valuePreview,
    this.failureMessage,
    this.originSpan,
  });

  /// Zero-based chronological index in [StaticRunResult.debugSteps].
  final int index;

  /// Zero-based chronological tracked event index on the progress timeline.
  final int step;

  /// Corresponding [RunTraceNode.id], if the activation was retained in
  /// the trace tree.
  final int? traceId;

  /// Whether this event marks parser entry or exit.
  final RunDebugStepPhase phase;

  /// Human-readable rule or combinator label.
  final String label;

  /// Evaluator-owned parser [RuleKey], if [isRule] is `true`.
  final RuleKey? ruleKey;

  /// Whether this step corresponds to an evaluator-owned parser rule.
  final bool isRule;

  /// Input offset where the activation began.
  final int startPosition;

  /// Input offset where the activation ended (for `enter`, equals
  /// [startPosition]; for `exit`, equals `result.position`).
  final int endPosition;

  /// Active input cursor position at this exact event.
  final int position;

  /// Event outcome (`pending` on `enter`, or `success`/`failure`/`aborted`).
  final RunDebugStepOutcome outcome;

  /// Index of the enclosing active tracked step's `enter` event in
  /// [StaticRunResult.debugSteps], or `null` at the root.
  ///
  /// Both `enter` and `exit` point to the outer enclosing tracked step's
  /// `enter` index. Always strictly less than [index] when non-null, so links
  /// never dangle when step history is truncated.
  final int? parentIndex;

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

/// A language-affecting or non-executable construct encountered in Static mode.
final class RunStaticLimitation {
  /// Creates a [RunStaticLimitation].
  const RunStaticLimitation({
    required this.kind,
    required this.label,
    this.count = 1,
    this.span,
  });

  /// Construct category: `'custom'`, `'.where'`, or `'.callCC'`.
  final String kind;

  /// Short description of the representative construct (e.g. `indent.during(...)`).
  final String label;

  /// Total distinct occurrences of [kind] reachable from the target parser.
  final int count;

  /// Source span of the first occurrence in Dart code, if known.
  final AstSpan? span;
}

/// Full six-view result produced by a single fused pass of
/// [StaticRunner].
final class StaticRunResult {
  /// Creates a [StaticRunResult].
  const StaticRunResult({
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
    this.hasLabeledParsers = false,
    required this.hasOpaque,
    required this.skippedActionKinds,
    this.staticLimitations = const [],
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
    this.valueType,
    this.valueTree,
    this.failureMessage,
    this.failurePosition,
    this.failureLine,
    this.failureColumn,
    this.durationMicros,
  });

  /// Human-readable name of the executed grammar rule or standalone parser.
  final String targetLabel;

  /// Length of the parsed input string in UTF-16 code units.
  final int inputLength;

  /// Whether parsing succeeded.
  final bool isSuccess;

  /// Whether parsing succeeded and consumed the entire input string.
  final bool isFullMatch;

  /// Final input offset reached by a successful parse (`0` on failure).
  final int matchedPosition;

  /// Unconsumed trailing characters after [matchedPosition].
  final int trailingLength;

  /// Truncated string representation of the matched value, if [isSuccess].
  final String? valuePreview;

  /// Runtime type name of the matched value, if [isSuccess].
  final String? valueType;

  /// Structured tree representation of the matched value, if [isSuccess].
  final Map<String, Object?>? valueTree;

  /// Failure diagnostic message when [isSuccess] is `false`.
  final String? failureMessage;

  /// UTF-16 offset where parsing failed when [isSuccess] is `false`.
  final int? failurePosition;

  /// 1-based line number of [failurePosition].
  final int? failureLine;

  /// 1-based column number of [failurePosition].
  final int? failureColumn;

  /// Whether execution stopped early because [StaticRunConfig.maxSteps] was hit.
  final bool abortedByStepBudget;

  /// Total parser activations counted during the instrumented pass.
  final int totalSteps;

  /// Whether the run executed against an optimized clone of the parser graph.
  final bool optimized;

  /// Whether trace/profile/backtrack focused on evaluator-owned labeled rules.
  final bool labeledOnly;

  /// Whether the target parser contained any labeled rules.
  final bool hasLabeledParsers;

  /// Whether any reachable node was an [OpaqueParser].
  final bool hasOpaque;

  /// Runtime action kinds skipped during static evaluation (`.map`, `.where`,
  /// `.callCC`, `.optionalWith`, `opaque`).
  final Set<String> skippedActionKinds;

  /// Reachable language-affecting or custom constructs limiting Static mode.
  final List<RunStaticLimitation> staticLimitations;

  /// Fatal static errors (such as left recursion or nullable repeaters) that
  /// blocked execution.
  final List<RunFatalError> fatalErrors;

  /// Clean uninstrumented parse duration in microseconds, if measured.
  final int? durationMicros;

  /// Root nodes of the collapsible execution trace tree.
  final List<RunTraceNode> trace;

  /// Whether [trace] was capped at [StaticRunConfig.maxTraceNodes].
  final bool traceTruncated;

  /// Deepest input offset reached by any leaf failure during the parse.
  final int? farthestFailurePosition;

  /// Deduplicated failure candidates recorded at [farthestFailurePosition].
  final List<RunFailureCandidate> diagnose;

  /// Inclusive parser timing and invocation counts.
  final List<RunProfileEntry> profile;

  /// Parsers exhibiting redundant re-parses at the same input offsets.
  final List<RunBacktrackHotspot> backtrackHotspots;

  /// Coalesced input heatmap runs highlighting backtracking density.
  final List<RunHeatmapRun> heatmap;

  /// Extrema-preserving cursor progress points over the execution timeline.
  final List<RunProgressPoint> progress;

  /// Rendered SVG timeline chart of [progress].
  final String progressSvg;

  /// Chronological activation events for the Level 1 time-travel debugger.
  final List<RunDebugStep> debugSteps;

  /// Whether [debugSteps] was capped at [StaticRunConfig.maxDebugSteps].
  final bool debugStepsTruncated;

  /// Reconstructs the active parser rule stack at [stepIndex] by walking
  /// [RunDebugStep.parentIndex] links from root to leaf and keeping only
  /// rule frames ([RunDebugStep.isRule] is `true`).
  List<String> debugRuleStackAt(int stepIndex) {
    RangeError.checkValidIndex(stepIndex, debugSteps, 'stepIndex');
    final step = debugSteps[stepIndex];
    final stack = <String>[];
    var cur = step.parentIndex;
    while (cur != null && cur >= 0 && cur < debugSteps.length) {
      final parent = debugSteps[cur];
      if (parent.isRule) {
        stack.add(parent.label);
      }
      final next = parent.parentIndex;
      if (next == null || next >= cur) break;
      cur = next;
    }
    final ordered = stack.reversed.toList();
    if (step.isRule) {
      ordered.add(step.label);
    }
    return ordered;
  }

  /// Reconstructs the full tracked call stack at [stepIndex] by walking
  /// [RunDebugStep.parentIndex] links from root to leaf (including non-rule
  /// combinators when `labeledOnly` is `false`).
  List<String> debugCallStackAt(int stepIndex) {
    RangeError.checkValidIndex(stepIndex, debugSteps, 'stepIndex');
    final step = debugSteps[stepIndex];
    final stack = <String>[];
    var cur = step.parentIndex;
    while (cur != null && cur >= 0 && cur < debugSteps.length) {
      final parent = debugSteps[cur];
      stack.add(parent.label);
      final next = parent.parentIndex;
      if (next == null || next >= cur) break;
      cur = next;
    }
    final ordered = stack.reversed.toList()..add(step.label);
    return ordered;
  }
}

/// Reusable compiled wrapper over a parser graph that swaps per-run session
/// state into a single fused `callCC` instrumentation pass without re-cloning
/// the parser graph on every keystroke.
final class CompiledStaticRun {
  CompiledStaticRun._({
    required this.targetLabel,
    required this.cleanTarget,
    required this.instrumentedTarget,
    required this.origins,
    required this.labeledOnly,
    required this.hasLabeledParsers,
    required this.optimized,
    required this.hasOpaque,
    required this.skippedActionKinds,
    required this.staticLimitations,
    required this.fatalErrors,
    required this._metaById,
    required this._sessionSlot,
  });

  /// Human-readable label for the compiled parser or rule target.
  final String targetLabel;

  /// Uninstrumented target parser used for clean Stage 3 timing measurements.
  final Parser<Object?> cleanTarget;

  /// Single-pass `callCC`-instrumented parser used for Stage 2 trace/debug runs.
  final Parser<Object?> instrumentedTarget;

  /// Origin map attributing parser nodes back to Dart source spans.
  final ParserOriginMap origins;

  /// Whether trace/profile/backtrack focus on evaluator-owned labeled rules.
  final bool labeledOnly;

  /// Whether the compiled target contains any labeled rules.
  final bool hasLabeledParsers;

  /// Whether [cleanTarget] was compiled from an optimized clone of the graph.
  final bool optimized;

  /// Whether any reachable node is an [OpaqueParser].
  final bool hasOpaque;

  /// Runtime action kinds skipped during static evaluation.
  final Set<String> skippedActionKinds;

  /// Reachable language-affecting or custom constructs limiting Static mode.
  final List<RunStaticLimitation> staticLimitations;

  /// Fatal static errors blocking execution in Stage 1.
  final List<RunFatalError> fatalErrors;
  final List<_NodeMeta> _metaById;
  final _SessionSlot _sessionSlot;

  /// Executes [input] through the 3-stage safe pipeline (fatal-lint gate,
  /// step-budgeted single-pass instrumentation, and clean uninstrumented timing
  /// pass).
  ///
  /// If a concurrent run is already using this compiled slot, transparently
  /// compiles an isolated wrapper so concurrent requests never corrupt state.
  StaticRunResult run(
    String input, {
    StaticRunConfig config = const StaticRunConfig(),
  }) {
    if (fatalErrors.isNotEmpty) {
      return _fatalResult(input, config);
    }

    if (_sessionSlot.active != null) {
      return StaticRunner.compileParser(
        cleanTarget,
        targetLabel: targetLabel,
        origins: origins,
        skippedActionKinds: skippedActionKinds,
        labeledOnly: labeledOnly,
        optimized: optimized,
      ).run(input, config: config);
    }

    final session = _RunSession(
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
    String? valueType;
    Map<String, Object?>? valueTree;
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
      final Object? val = finalResult.value;
      valueType = val.runtimeType.toString();
      valuePreview = _truncate(
        _safeToString(val),
        config.maxResultValuePreviewChars,
      );
      valueTree = buildRunValueTree(val);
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

    return StaticRunResult(
      targetLabel: targetLabel,
      inputLength: input.length,
      isSuccess: isSuccess,
      isFullMatch: isFullMatch,
      matchedPosition: matchedPosition,
      trailingLength: trailingLength,
      valuePreview: valuePreview,
      valueType: valueType,
      valueTree: valueTree,
      failureMessage: failureMessage,
      failurePosition: failurePosition,
      failureLine: failureLine,
      failureColumn: failureColumn,
      abortedByStepBudget: aborted,
      totalSteps: session.steps,
      optimized: optimized,
      labeledOnly: labeledOnly,
      hasLabeledParsers: hasLabeledParsers,
      hasOpaque: hasOpaque,
      skippedActionKinds: skippedActionKinds,
      staticLimitations: staticLimitations,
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

  StaticRunResult _fatalResult(String input, StaticRunConfig config) =>
      StaticRunResult(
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
        hasLabeledParsers: hasLabeledParsers,
        hasOpaque: hasOpaque,
        skippedActionKinds: skippedActionKinds,
        staticLimitations: staticLimitations,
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

/// Fused single-pass Static Mode runner operating directly on
/// symbolically evaluated `package:petitparser` [Parser] graphs.
abstract final class StaticRunner {
  /// Runs [input] against [grammar] starting at [ruleName] (defaults to
  /// `'start'`, or the sole rule if absent).
  ///
  /// Throws [ArgumentError] with an explicit structured message if [ruleName]
  /// is a parametrized parser (`ref1`..`ref9`) or does not exist—never
  /// silently falling back to `start()`.
  static StaticRunResult runGrammar(
    EvaluatedGrammar grammar,
    String input, {
    String? ruleName,
    StaticRunConfig config = const StaticRunConfig(),
  }) {
    final compiled = compileGrammar(
      grammar,
      ruleName: ruleName,
      labeledOnly: config.labeledOnly,
      optimized: config.optimized,
    );
    return compiled.run(input, config: config);
  }

  /// Compiles a reusable [CompiledStaticRun] for [grammar] and
  /// [ruleName].
  static CompiledStaticRun compileGrammar(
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
        case RuleLookupParametrized(:final message):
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
        "Grammar '${grammar.name}' has no non-parametrized parsers to execute.",
      );
    }

    var target = targetWrapper as Parser<dynamic>;
    var origins = grammar.origins;
    var actualOptimized = false;
    if (optimized) {
      final (:optimizedRoot, :optimizedOrigins) = _optimizePreservingLabels(
        target,
        origins: origins,
      );
      target = optimizedRoot;
      origins = optimizedOrigins;
      actualOptimized = true;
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
  static StaticRunResult runStandalone(
    EvaluatedStandaloneParser standalone,
    String input, {
    required ParserOriginMap origins,
    StaticRunConfig config = const StaticRunConfig(),
  }) {
    final compiled = compileStandalone(
      standalone,
      origins: origins,
      labeledOnly: config.labeledOnly,
      optimized: config.optimized,
    );
    return compiled.run(input, config: config);
  }

  /// Compiles a reusable [CompiledStaticRun] for a standalone parser.
  static CompiledStaticRun compileStandalone(
    EvaluatedStandaloneParser standalone, {
    required ParserOriginMap origins,
    bool labeledOnly = false,
    bool optimized = false,
  }) {
    var target = standalone.parser;
    var activeOrigins = origins;
    var actualOptimized = false;
    if (optimized) {
      final (:optimizedRoot, :optimizedOrigins) = _optimizePreservingLabels(
        standalone.parser,
        origins: origins,
      );
      target = optimizedRoot;
      activeOrigins = optimizedOrigins;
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

  /// Compiles a reusable [CompiledStaticRun] directly from any [Parser]
  /// root (performing Stage 1 static fatal-lint checks upfront).
  static CompiledStaticRun compileParser(
    Parser<Object?> root, {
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
    final limitationOrder = ['custom', '.where', '.callCC'];
    final limitationSeen = <String>{};
    final limitationCounts = <String, int>{};
    final limitationFirstLabel = <String, String>{};
    final limitationFirstSpan = <String, AstSpan?>{};

    void recordLimitation(String kind, String label, AstSpan? span) {
      final key = span != null
          ? '$kind|${span.filePath}|${span.offset}'
          : '$kind|$label';
      if (!limitationSeen.add(key)) return;
      limitationCounts[kind] = (limitationCounts[kind] ?? 0) + 1;
      limitationFirstLabel.putIfAbsent(kind, () => label);
      final existingSpan = limitationFirstSpan[kind];
      if (existingSpan == null && span != null) {
        limitationFirstSpan[kind] = span;
      }
    }

    for (final node in analyzer.parsers) {
      if (node is OpaqueParser) {
        hasOpaque = true;
        recordLimitation(
          'custom',
          node.description,
          effectiveOrigins.spanFor(node),
        );
      } else if (node is WhereParser) {
        recordLimitation('.where', '.where()', effectiveOrigins.spanFor(node));
      } else if (node is ContinuationParser) {
        recordLimitation(
          '.callCC',
          '.callCC()',
          effectiveOrigins.spanFor(node),
        );
      }
      if (effectiveOrigins.isRuleWrapper(node)) hasAnyRuleWrapper = true;
    }

    final staticLimitations = List<RunStaticLimitation>.unmodifiable([
      for (final kind in limitationOrder)
        if ((limitationCounts[kind] ?? 0) > 0)
          RunStaticLimitation(
            kind: kind,
            label: limitationFirstLabel[kind]!,
            count: limitationCounts[kind]!,
            span: limitationFirstSpan[kind],
          ),
    ]);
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

    return CompiledStaticRun._(
      targetLabel: targetLabel,
      cleanTarget: root,
      instrumentedTarget: instrumented,
      origins: effectiveOrigins,
      labeledOnly: effectiveLabeledOnly,
      hasLabeledParsers: hasAnyRuleWrapper,
      optimized: optimized,
      hasOpaque: hasOpaque,
      skippedActionKinds: Set.unmodifiable(skippedActionKinds),
      staticLimitations: staticLimitations,
      fatalErrors: List.unmodifiable(fatalErrors),
      metaById: metaById,
      sessionSlot: sessionSlot,
    );
  }

  /// Stage 1 Static Fatal-Lint Gate: detects `left_recursion` and
  /// `nullable_repeater` before ever entering `parse()`, matching
  /// `GraphCorrectnessLinter`'s exact soundness rules (skipping bounded
  /// repeaters, `OpaqueParser` approximations, and `SeparatedRepeatingParser`
  /// when at least one of delegate/separator is non-nullable).
  static List<RunFatalError> _detectFatalErrors(
    Analyzer analyzer,
    ParserOriginMap origins,
  ) {
    final errors = <RunFatalError>[];
    final reportedCycles = <String>{};
    final reportedRepeaters = Set<Parser<dynamic>>.identity();
    final opaqueCache = Map<Parser<dynamic>, bool>.identity();

    bool containsOpaque(Parser<dynamic> root) {
      final cached = opaqueCache[root];
      if (cached != null) return cached;
      final visited = Set<Parser<dynamic>>.identity()..add(root);
      final stack = <Parser<dynamic>>[root];
      var found = false;
      while (stack.isNotEmpty) {
        final current = stack.removeLast();
        if (current is OpaqueParser) {
          found = true;
          break;
        }
        for (final child in current.children) {
          if (visited.add(child)) stack.add(child);
        }
      }
      opaqueCache[root] = found;
      return found;
    }

    for (final node in analyzer.parsers) {
      // 1. Left recursion check.
      final cycle = analyzer.cycleSet(node);
      if (cycle.isNotEmpty) {
        if (cycle.any((p) => p is OpaqueParser)) continue;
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
            RunFatalError(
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

      // 2. Unbounded nullable repeater / trimmer check.
      if (node is SeparatedRepeatingParser) {
        if (node.max == unbounded &&
            analyzer.isNullable(node.delegate) &&
            analyzer.isNullable(node.separator) &&
            !containsOpaque(node.delegate) &&
            !containsOpaque(node.separator) &&
            reportedRepeaters.add(node)) {
          errors.add(
            RunFatalError(
              kind: 'nullable_repeater',
              message:
                  'Execution blocked: separated repeating parser has both a '
                  'nullable delegate and a nullable separator and would loop '
                  'infinitely.',
              span: origins.findSpanOrDescendant(node),
            ),
          );
        }
      } else if (node is RepeatingParser &&
          node.max == unbounded &&
          analyzer.isNullable(node.delegate) &&
          !containsOpaque(node.delegate) &&
          reportedRepeaters.add(node)) {
        errors.add(
          RunFatalError(
            kind: 'nullable_repeater',
            message:
                'Execution blocked: repeating parser wraps a nullable delegate '
                'and would loop infinitely.',
            span: origins.findSpanOrDescendant(node),
          ),
        );
      } else if (node is TrimmingParser &&
          ((analyzer.isNullable(node.left) && !containsOpaque(node.left)) ||
              (analyzer.isNullable(node.right) &&
                  !containsOpaque(node.right))) &&
          reportedRepeaters.add(node)) {
        errors.add(
          RunFatalError(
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

  /// Optimizes a cloned copy of [root] using upstream [optimize] rules while
  /// preserving evaluator-owned parser [LabelParser] wrappers and their source
  /// spans.
  static ({Parser<dynamic> optimizedRoot, ParserOriginMap optimizedOrigins})
  _optimizePreservingLabels(
    Parser<dynamic> root, {
    required ParserOriginMap origins,
  }) {
    final optimizedOrigins = ParserOriginMap();
    final origToClone = Map<Parser<dynamic>, Parser<dynamic>>.identity();
    final originals = allParser(root).toList(growable: false);
    var idx = 0;
    final clonedRoot = transformParser(root, <R>(Parser<R> copied) {
      final original = originals[idx++];
      origToClone[original] = copied;
      final span = origins.spanFor(original);
      if (span != null) {
        optimizedOrigins.recordNode(copied, span);
      }
      if (original is LabeledParser &&
          copied is LabeledParser &&
          origins.isRuleWrapper(original)) {
        final key = origins.ruleKeyOf(original);
        if (key != null) {
          final defSpan =
              origins.ruleDefinitions[key] ??
              span ??
              AstSpan(filePath: key.filePath ?? '', offset: 0, length: 0);
          optimizedOrigins.registerRuleWrapper(
            key,
            copied as LabeledParser<dynamic>,
            defSpan,
          );
        }
      }
      return copied;
    });

    final optimizedRoot = optimize(clonedRoot, preserveLabels: true);
    return (optimizedRoot: optimizedRoot, optimizedOrigins: optimizedOrigins);
  }
}

/// Renders a theme-aware Progress SVG chart (zero inline hex colors — every
/// color is driven by `--pp-*` CSS custom properties with light-mode
/// fallbacks).
@internal
String renderProgressSvg(
  List<RunProgressPoint> points, {
  required int inputLength,
  required int totalSteps,
  String idPrefix = 'pp-prog',
  double width = 560,
  double height = 200,
}) {
  const padLeft = 8.0;
  const padRight = 8.0;
  const padTop = 10.0;
  const padBottom = 10.0;
  final plotW = math.max(10.0, width - padLeft - padRight);
  final plotH = math.max(10.0, height - padTop - padBottom);
  final maxPos = math.max(1, inputLength);
  final maxStep = points.isEmpty ? 1 : math.max(1, points.last.step);
  final maxDepth = points.fold<int>(0, (acc, p) => math.max(acc, p.depth));
  final aspect = points.isEmpty ? 'xMidYMid meet' : 'none';

  final buf = StringBuffer()
    ..writeln(
      '<svg xmlns="http://www.w3.org/2000/svg" '
      'class="pp-prog-svg" '
      'preserveAspectRatio="$aspect" '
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
      'data-max-depth="$maxDepth" '
      'data-total-steps="$totalSteps" '
      'data-input-length="$inputLength" '
      'id="${_escapeAttr(idPrefix)}-svg">',
    )
    ..writeln('<style>')
    ..writeln(_progressSvgStyles)
    ..writeln('</style>')
    ..writeln(
      '<rect class="pp-prog-bg" x="0" y="0" '
      'width="${width.toStringAsFixed(1)}" '
      'height="${height.toStringAsFixed(1)}"/>',
    );

  double yOf(int pos) =>
      padTop + plotH * (1.0 - (pos.clamp(0, maxPos) / maxPos));

  // Horizontal grid lines at exact integer input positions, full-bleed across width.
  final gridTicks = inputLength == 0
      ? const [0]
      : inputLength <= 3
      ? [for (var i = 0; i <= inputLength; i++) i]
      : [0, inputLength ~/ 2, inputLength];
  for (final pos in gridTicks) {
    final y = yOf(pos);
    buf.writeln(
      '<line class="pp-prog-grid" '
      'x1="0.0" y1="${y.toStringAsFixed(1)}" '
      'x2="${width.toStringAsFixed(1)}" y2="${y.toStringAsFixed(1)}"/>',
    );
  }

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

  // Dimmed stack-depth area chart in background (scaled to 85% of plot height).
  if (maxDepth > 0 && points.length >= 2) {
    final baselineY = padTop + plotH;
    double yOfDepth(int d) =>
        padTop + plotH * (1.0 - (d.clamp(0, maxDepth) / maxDepth) * 0.85);
    final depthLine = StringBuffer();
    final firstPt = points.first;
    var prevX = xOf(firstPt.step).toStringAsFixed(1);
    var prevY = yOfDepth(firstPt.depth).toStringAsFixed(1);
    depthLine.write('$prevX,$prevY');
    for (var i = 1; i < points.length; i++) {
      final prev = points[i - 1];
      final pt = points[i];
      final currX = xOf(pt.step).toStringAsFixed(1);
      final currY = yOfDepth(pt.depth).toStringAsFixed(1);
      if (pt.depth > prev.depth) {
        depthLine.write(' $currX,$prevY $currX,$currY');
      } else if (pt.depth < prev.depth) {
        depthLine.write(' $prevX,$currY $currX,$currY');
      } else {
        depthLine.write(' $currX,$currY');
      }
      prevX = currX;
      prevY = currY;
    }
    final firstX = xOf(points.first.step).toStringAsFixed(1);
    final lastX = xOf(points.last.step).toStringAsFixed(1);
    final baseY = baselineY.toStringAsFixed(1);
    buf
      ..writeln(
        '<polygon class="pp-prog-depth-area" '
        'points="$firstX,$baseY $depthLine $lastX,$baseY"/>',
      )
      ..writeln('<polyline class="pp-prog-depth-line" points="$depthLine"/>');
  }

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
      '<ellipse class="$endClass" '
      'cx="${xOf(last.step).toStringAsFixed(1)}" '
      'cy="${yOf(last.position).toStringAsFixed(1)}" rx="3.5" ry="3.5"/>',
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
  stroke: none;
}
.pp-prog-grid {
  stroke: var(--pp-grid, #e2e8f0);
  stroke-width: 1;
  stroke-dasharray: 3 3;
  vector-effect: non-scaling-stroke;
}
.pp-prog-empty {
  fill: var(--pp-muted-fg, #64748b);
  font-style: italic;
}
.pp-prog-depth-area {
  fill: color-mix(in srgb, var(--pp-muted-fg, #64748b) 14%, transparent);
  stroke: none;
}
.pp-prog-depth-line {
  fill: none;
  stroke: color-mix(in srgb, var(--pp-muted-fg, #64748b) 28%, transparent);
  stroke-width: 1;
  stroke-linejoin: round;
  vector-effect: non-scaling-stroke;
}
.pp-prog-line {
  fill: none;
  stroke: var(--pp-accent, #0284c7);
  stroke-width: 1.75;
  stroke-linejoin: round;
  stroke-linecap: round;
  vector-effect: non-scaling-stroke;
}
.pp-prog-backtrack {
  stroke: var(--pp-danger, #dc2626);
  stroke-width: 2;
  stroke-linecap: round;
  vector-effect: non-scaling-stroke;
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
  vector-effect: non-scaling-stroke;
}
.pp-prog-cursor-dot {
  fill: var(--pp-accent, #0284c7);
  stroke: var(--pp-surface-bg, #ffffff);
  stroke-width: 1.5;
  pointer-events: none;
  vector-effect: non-scaling-stroke;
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
List<RunProgressPoint> _downsampleProgress(
  List<RunProgressPoint> raw,
  int maxPoints,
) {
  if (raw.length <= maxPoints || maxPoints < 3) {
    return List.unmodifiable(raw);
  }
  final out = <RunProgressPoint>[raw.first];
  final innerCount = maxPoints - 2;
  final innerLen = raw.length - 2;
  final bucketSize = innerLen / innerCount;

  for (var b = 0; b < innerCount; b++) {
    final start = 1 + (b * bucketSize).floor();
    final end = math.min(raw.length - 1, 1 + ((b + 1) * bucketSize).floor());
    if (start >= end) continue;

    var bestIdx = start;
    var bestDelta = -1;
    var bestDepthDelta = -1;
    var bestExcursion = -1;
    final anchorPos = out.last.position;

    for (var i = start; i < end; i++) {
      final delta = (raw[i].position - raw[i - 1].position).abs();
      final depthDelta = (raw[i].depth - raw[i - 1].depth).abs();
      final excursion = (raw[i].position - anchorPos).abs();
      if (delta > bestDelta ||
          (delta == bestDelta && depthDelta > bestDepthDelta) ||
          (delta == bestDelta &&
              depthDelta == bestDepthDelta &&
              excursion > bestExcursion)) {
        bestDelta = delta;
        bestDepthDelta = depthDelta;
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
  _RunSession? active;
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

  RunTraceNode freeze() => RunTraceNode(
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

final class _RunSession {
  _RunSession({
    required this.input,
    required this.config,
    required this.metaById,
    required this.labeledOnly,
  }) : redundantAtOffset = List<int>.filled(input.length, 0),
       profiles = List<_ProfileAccumulator?>.filled(metaById.length, null),
       backtracks = List<_BacktrackAccumulator?>.filled(metaById.length, null);

  final String input;
  final StaticRunConfig config;
  final List<_NodeMeta> metaById;
  final bool labeledOnly;
  final Stopwatch stopwatch = Stopwatch();

  int steps = 0;
  int _trackedEventCount = 0;
  int lastPosition = 0;
  int _nextTraceId = 1;
  int _traceNodeCount = 0;
  bool traceTruncated = false;
  bool debugStepsTruncated = false;

  final List<_MutableTraceFrame> _rootFrames = [];
  final List<_MutableTraceFrame> _frameStack = [];
  final List<String> _ruleStack = [];
  final List<int?> _stepIndexStack = [];
  final List<_ProfileAccumulator?> profiles;
  final List<_BacktrackAccumulator?> backtracks;
  final List<int> redundantAtOffset;
  final List<RunProgressPoint> rawProgress = [];
  final List<RunDebugStep> _debugSteps = [];

  int? farthestFailurePosition;
  final List<RunFailureCandidate> _failureCandidates = [];
  final Set<String> _failureDedupKeys = {};

  int? _recordDebugStep({
    required _NodeMeta meta,
    required int step,
    required int? traceId,
    required RunDebugStepPhase phase,
    required int startPosition,
    required int endPosition,
    required int position,
    required RunDebugStepOutcome outcome,
    required int? parentIndex,
    required int visitCount,
    int? durationMicros,
    String? valuePreview,
    String? failureMessage,
  }) {
    final cap = config.maxDebugSteps;
    if (cap <= 0) return null;
    if (_debugSteps.length >= cap) {
      debugStepsTruncated = true;
      return null;
    }
    final index = _debugSteps.length;
    _debugSteps.add(
      RunDebugStep(
        index: index,
        step: step,
        traceId: traceId,
        phase: phase,
        label: meta.label,
        ruleKey: meta.ruleKey,
        isRule: meta.isRule,
        startPosition: startPosition,
        endPosition: endPosition,
        position: position,
        outcome: outcome,
        parentIndex: parentIndex,
        visitCount: visitCount,
        durationMicros: durationMicros,
        valuePreview: valuePreview,
        failureMessage: failureMessage,
        originSpan: meta.originSpan,
      ),
    );
    return index;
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

    final parentStepIndex = _stepIndexStack.isEmpty
        ? null
        : _stepIndexStack.last;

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
      final enterStep = _trackedEventCount++;
      final enterIndex = _recordDebugStep(
        meta: meta,
        step: enterStep,
        traceId: frame?.id,
        phase: RunDebugStepPhase.enter,
        startPosition: startPos,
        endPosition: startPos,
        position: startPos,
        outcome: RunDebugStepOutcome.pending,
        parentIndex: parentStepIndex,
        visitCount: visitCount,
      );
      _stepIndexStack.add(enterIndex);
      rawProgress.add(
        RunProgressPoint(
          step: enterStep,
          position: startPos,
          isSuccess: true,
          ruleLabel: meta.label,
          depth: _stepIndexStack.length,
        ),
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

      if (result != null) {
        lastPosition = result.position;
      }

      if (meta.isTracked) {
        final exitStep = _trackedEventCount++;
        if (result is Success<R>) {
          _recordDebugStep(
            meta: meta,
            step: exitStep,
            traceId: frame?.id,
            phase: RunDebugStepPhase.exit,
            startPosition: startPos,
            endPosition: result.position,
            position: result.position,
            outcome: RunDebugStepOutcome.success,
            parentIndex: parentStepIndex,
            visitCount: visitCount,
            durationMicros: durationUs,
            valuePreview: preview,
          );
        } else if (result is Failure) {
          _recordDebugStep(
            meta: meta,
            step: exitStep,
            traceId: frame?.id,
            phase: RunDebugStepPhase.exit,
            startPosition: startPos,
            endPosition: result.position,
            position: result.position,
            outcome: RunDebugStepOutcome.failure,
            parentIndex: parentStepIndex,
            visitCount: visitCount,
            durationMicros: durationUs,
            failureMessage: failMsg,
          );
        } else {
          _recordDebugStep(
            meta: meta,
            step: exitStep,
            traceId: frame?.id,
            phase: RunDebugStepPhase.exit,
            startPosition: startPos,
            endPosition: lastPosition,
            position: lastPosition,
            outcome: RunDebugStepOutcome.aborted,
            parentIndex: parentStepIndex,
            visitCount: visitCount,
            durationMicros: durationUs,
          );
        }
        rawProgress.add(
          RunProgressPoint(
            step: exitStep,
            position: result != null ? result.position : lastPosition,
            isSuccess: result is Success,
            ruleLabel: meta.label,
            depth: _stepIndexStack.length,
          ),
        );
        if (_stepIndexStack.isNotEmpty) {
          _stepIndexStack.removeLast();
        }
      }

      if (result is Failure && meta.isLeaf) {
        _recordFailure(result, meta);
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
      RunFailureCandidate(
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

  List<RunTraceNode> buildTrace() =>
      List.unmodifiable([for (final f in _rootFrames) f.freeze()]);

  List<RunDebugStep> buildDebugSteps() => List.unmodifiable(_debugSteps);

  List<RunFailureCandidate> buildDiagnose() =>
      List.unmodifiable(_failureCandidates);

  List<RunProfileEntry> buildProfile() {
    final entries = <RunProfileEntry>[];
    for (var i = 0; i < profiles.length; i++) {
      final prof = profiles[i];
      if (prof == null || prof.invocations == 0) continue;
      final meta = metaById[i];
      entries.add(
        RunProfileEntry(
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

  List<RunBacktrackHotspot> buildBacktrackHotspots() {
    final hotspots = <RunBacktrackHotspot>[];
    for (var i = 0; i < backtracks.length; i++) {
      final bt = backtracks[i];
      if (bt == null || bt.redundantVisits == 0) continue;
      final meta = metaById[i];
      hotspots.add(
        RunBacktrackHotspot(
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

  List<RunHeatmapRun> buildHeatmap() {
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

    final runs = <RunHeatmapRun>[];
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
        RunHeatmapRun(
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

String _safeToString(Object? value) {
  try {
    return '$value';
  } catch (err) {
    return '<toString threw: $err>';
  }
}

String _cleanTypeName(String raw) {
  var name = raw;
  // Normalize private Dart core collection implementations.
  if (name.startsWith('_GrowableList') ||
      name.startsWith('_FixedLengthList') ||
      name.startsWith('_UnmodifiableList') ||
      name.startsWith('_List')) {
    name = name.replaceFirst(RegExp(r'^_[A-Za-z]*List'), 'List');
  } else if (name.startsWith('_Map') ||
      name.startsWith('_InternalLinkedHashMap') ||
      name.startsWith('_CompactLinkedHashMap') ||
      name.startsWith('_ConstMap') ||
      name.startsWith('_UnmodifiableMap')) {
    name = name.replaceFirst(RegExp(r'^_[A-Za-z]*Map'), 'Map');
  } else if (name.startsWith('_Set') ||
      name.startsWith('_CompactLinkedHashSet') ||
      name.startsWith('_ConstSet') ||
      name.startsWith('_UnmodifiableSet')) {
    name = name.replaceFirst(RegExp(r'^_[A-Za-z]*Set'), 'Set');
  }
  // Strip noisy `<dynamic>` and `<dynamic, dynamic>` generic type arguments
  // (repeat to unwrap nested `<dynamic>` if present).
  final dynamicArgs = RegExp(r'<dynamic(?:\s*,\s*dynamic)*>');
  while (dynamicArgs.hasMatch(name)) {
    name = name.replaceAll(dynamicArgs, '');
  }
  return name;
}

/// Builds a bounded, JSON-serializable structured preview tree for any parsed
/// Dart value (primitives, [Token], [Iterable], [Map], positional [Record]s
/// from `seq2`..`seq9`, or arbitrary objects).
@internal
Map<String, Object?> buildRunValueTree(Object? value) {
  final seen = Set<Object>.identity();
  var budget = 200;

  Map<String, Object?> visit(Object? val, int depth, {String? key}) {
    if (val == null) {
      return <String, Object?>{'key': ?key, 'type': 'Null', 'summary': 'null'};
    }
    if (val is bool || val is num) {
      return <String, Object?>{
        'key': ?key,
        'type': _cleanTypeName(val.runtimeType.toString()),
        'summary': '$val',
      };
    }
    if (val is String) {
      return <String, Object?>{
        'key': ?key,
        'type': 'String',
        'summary': convert.jsonEncode(_truncate(val, 160)),
      };
    }
    if (depth >= 6 || budget <= 0) {
      return <String, Object?>{
        'key': ?key,
        'type': _cleanTypeName(val.runtimeType.toString()),
        'summary': _truncate(_safeToString(val), 160),
      };
    }

    final recordFields = _extractPositionalRecordFields(val);
    if (recordFields != null) {
      final children = <Map<String, Object?>>[];
      for (var i = 0; i < recordFields.length; i++) {
        if (budget <= 0) break;
        budget--;
        children.add(visit(recordFields[i], depth + 1, key: '\$${i + 1}'));
      }
      return <String, Object?>{
        'key': ?key,
        'type': 'Record(${recordFields.length})',
        'summary': '(${recordFields.length} fields)',
        'children': children,
      };
    }

    if (!seen.add(val)) {
      return <String, Object?>{
        'key': ?key,
        'type': _cleanTypeName(val.runtimeType.toString()),
        'summary': '(cyclic reference)',
      };
    }

    try {
      if (val is Token<dynamic>) {
        budget--;
        return <String, Object?>{
          'key': ?key,
          'type': _cleanTypeName(val.runtimeType.toString()),
          'summary':
              'Token[${val.start}..${val.stop}] '
              '${convert.jsonEncode(_truncate(val.input, 60))}',
          'children': [visit(val.value, depth + 1, key: 'value')],
        };
      }
      if (val is SeparatedList<dynamic, dynamic>) {
        final children = <Map<String, Object?>>[];
        if (budget > 0) {
          budget--;
          children.add(visit(val.elements, depth + 1, key: 'elements'));
        }
        if (budget > 0) {
          budget--;
          children.add(visit(val.separators, depth + 1, key: 'separators'));
        }
        return <String, Object?>{
          'key': ?key,
          'type': _cleanTypeName(val.runtimeType.toString()),
          'summary':
              '(${val.elements.length} elements, '
              '${val.separators.length} separators)',
          'children': children,
        };
      }
      if (val is Iterable<dynamic>) {
        final items = val.take(41).toList(growable: false);
        final truncated = items.length > 40;
        final shown = truncated ? items.take(40) : items;
        final children = <Map<String, Object?>>[];
        var i = 0;
        for (final item in shown) {
          if (budget <= 0) break;
          budget--;
          children.add(visit(item, depth + 1, key: '[${i++}]'));
        }
        if (truncated) {
          children.add(<String, Object?>{
            'type': '...',
            'summary': '(more items truncated)',
          });
        }
        return <String, Object?>{
          'key': ?key,
          'type': _cleanTypeName(val.runtimeType.toString()),
          'summary': val is List
              ? '[${val.length} items]'
              : '(${truncated ? '40+' : '${items.length}'} items)',
          'children': children,
        };
      }
      if (val is Map<dynamic, dynamic>) {
        final entries = val.entries.take(41).toList(growable: false);
        final truncated = entries.length > 40;
        final shown = truncated ? entries.take(40) : entries;
        final children = <Map<String, Object?>>[];
        for (final entry in shown) {
          if (budget <= 0) break;
          budget--;
          children.add(
            visit(
              entry.value,
              depth + 1,
              key: _truncate(_safeToString(entry.key), 60),
            ),
          );
        }
        if (truncated) {
          children.add(<String, Object?>{
            'type': '...',
            'summary': '(${val.length - 40} more entries truncated)',
          });
        }
        return <String, Object?>{
          'key': ?key,
          'type': _cleanTypeName(val.runtimeType.toString()),
          'summary': '{${val.length} entries}',
          'children': children,
        };
      }
      return <String, Object?>{
        'key': ?key,
        'type': _cleanTypeName(val.runtimeType.toString()),
        'summary': _truncate(_safeToString(val), 160),
      };
    } finally {
      seen.remove(val);
    }
  }

  return visit(value, 0);
}

List<Object?>? _extractPositionalRecordFields(Object value) => switch (value) {
  (final a, final b) => [a, b],
  (final a, final b, final c) => [a, b, c],
  (final a, final b, final c, final d) => [a, b, c, d],
  (final a, final b, final c, final d, final e) => [a, b, c, d, e],
  (final a, final b, final c, final d, final e, final f) => [a, b, c, d, e, f],
  (final a, final b, final c, final d, final e, final f, final g) => [
    a,
    b,
    c,
    d,
    e,
    f,
    g,
  ],
  (final a, final b, final c, final d, final e, final f, final g, final h) => [
    a,
    b,
    c,
    d,
    e,
    f,
    g,
    h,
  ],
  (
    final a,
    final b,
    final c,
    final d,
    final e,
    final f,
    final g,
    final h,
    final i,
  ) =>
    [a, b, c, d, e, f, g, h, i],
  _ => null,
};
