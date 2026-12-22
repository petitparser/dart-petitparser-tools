import 'dart:async';
import 'dart:isolate';

import 'package:petitparser/petitparser.dart';
import 'package:petitparser_static_analysis/petitparser_static_analysis.dart';

/// Cooperative/preemptive cancellation signal propagated from JSON-RPC
/// `$/cancelRequest` to [CancelableWorkerPool].
final class CancellationToken {
  final Completer<String> _completer = Completer<String>();

  /// Whether [cancel] has been invoked.
  bool get isCancelled => _completer.isCompleted;

  /// Reason passed to [cancel], or `null` if not cancelled.
  String? get reason => _reason;
  String? _reason;

  /// Completes as soon as [cancel] is called.
  Future<String> get onCancelled => _completer.future;

  /// Signals cancellation (idempotent).
  void cancel([String reason = 'Request cancelled']) {
    if (_completer.isCompleted) return;
    _reason = reason;
    _completer.complete(reason);
  }
}

/// Thrown when a worker job is cancelled via [CancellationToken].
final class WorkerCancelledException implements Exception {
  const WorkerCancelledException([this.message = 'Worker job cancelled']);

  final String message;

  @override
  String toString() => 'WorkerCancelledException: $message';
}

/// Thrown when a worker job exceeds its wall-clock timeout and its isolate is
/// killed.
final class WorkerTimeoutException implements Exception {
  const WorkerTimeoutException(this.timeout);

  final Duration timeout;

  @override
  String toString() =>
      'WorkerTimeoutException: Job timed out after ${timeout.inMilliseconds}ms';
}

/// Output returned from a worker-isolate Optimizer Diff job.
final class OptimizerDiffWorkerOutput {
  const OptimizerDiffWorkerOutput({
    required this.beforeNodeCount,
    required this.afterNodeCount,
    required this.nodesRemoved,
    required this.reductionPercent,
    required this.rewrites,
    required this.ruleSummaries,
    this.beforeSvg,
    this.afterSvg,
  });

  final int beforeNodeCount;
  final int afterNodeCount;
  final int nodesRemoved;
  final double reductionPercent;
  final List<OptimizerRewrite> rewrites;
  final List<OptimizerRuleSummary> ruleSummaries;
  final RailroadSvgResult? beforeSvg;
  final RailroadSvgResult? afterSvg;
}

/// Manages a reusable warm worker [Isolate] for CPU-intensive static tasks
/// (Static Mode Playground execution and Optimizer Diff) that can be
/// **immediately killed and respawned** on `$/cancelRequest` or wall-clock
/// timeout without blocking the main JSON-RPC / MCP isolate.
final class CancelableWorkerPool {
  CancelableWorkerPool({this.defaultTimeout = const Duration(seconds: 10)});

  final Duration defaultTimeout;

  Isolate? _isolate;
  SendPort? _workerSendPort;
  ReceivePort? _exitPort;
  Future<void> _queueTail = Future<void>.value();
  void Function(Object error)? _activeTerminationHandler;
  final Set<void Function(Object error)> _queuedTerminationHandlers = {};
  bool _disposed = false;
  int _spawnCount = 0;

  /// Number of worker isolates spawned over this pool's lifetime (useful for
  /// verifying warm reuse and kill-and-respawn behavior in tests).
  int get spawnCount => _spawnCount;

  /// Runs a Static Mode Playground pass on [grammar] inside the worker isolate.
  Future<StaticPlaygroundResult> runGrammarPlayground({
    required EvaluatedGrammar grammar,
    required String input,
    String? ruleName,
    StaticPlaygroundConfig config = const StaticPlaygroundConfig(),
    Duration? timeout,
    CancellationToken? cancelToken,
  }) => execute<StaticPlaygroundResult>(
    _buildGrammarPlaygroundJob(
      grammar,
      input,
      ruleName: ruleName,
      config: config,
    ),
    timeout: timeout,
    cancelToken: cancelToken,
  );

  /// Runs a Static Mode Playground pass on a standalone [Parser] inside the
  /// worker isolate.
  Future<StaticPlaygroundResult> runStandalonePlayground({
    required EvaluatedStandaloneParser standalone,
    required ParserOriginMap origins,
    required String input,
    StaticPlaygroundConfig config = const StaticPlaygroundConfig(),
    Duration? timeout,
    CancellationToken? cancelToken,
  }) => execute<StaticPlaygroundResult>(
    _buildStandalonePlaygroundJob(standalone, origins, input, config: config),
    timeout: timeout,
    cancelToken: cancelToken,
  );

  /// Runs label-preserving [OptimizerDiff] on [grammar] inside the worker
  /// isolate.
  Future<OptimizerDiffWorkerOutput> runGrammarOptimizerDiff({
    required EvaluatedGrammar grammar,
    bool includeBeforeAfterSvg = false,
    String? ruleName,
    Duration? timeout,
    CancellationToken? cancelToken,
  }) => execute<OptimizerDiffWorkerOutput>(
    _buildGrammarOptimizerDiffJob(
      grammar,
      includeBeforeAfterSvg: includeBeforeAfterSvg,
      ruleName: ruleName,
    ),
    timeout: timeout,
    cancelToken: cancelToken,
  );

  /// Runs [OptimizerDiff] on a standalone [Parser] inside the worker isolate.
  Future<OptimizerDiffWorkerOutput> runParserOptimizerDiff({
    required Parser<dynamic> parser,
    required ParserOriginMap origins,
    required String label,
    bool includeBeforeAfterSvg = false,
    Duration? timeout,
    CancellationToken? cancelToken,
  }) => execute<OptimizerDiffWorkerOutput>(
    _buildParserOptimizerDiffJob(
      parser,
      origins: origins,
      label: label,
      includeBeforeAfterSvg: includeBeforeAfterSvg,
    ),
    timeout: timeout,
    cancelToken: cancelToken,
  );

  /// Synthesizes verified samples for [grammar] (or [ruleName]) inside the
  /// worker isolate.
  Future<SampleGenerationResult> runGrammarSampleGeneration({
    required EvaluatedGrammar grammar,
    String? ruleName,
    SampleGenerationConfig config = const SampleGenerationConfig(),
    Duration? timeout,
    CancellationToken? cancelToken,
  }) => execute<SampleGenerationResult>(
    _buildGrammarSampleJob(grammar, ruleName: ruleName, config: config),
    timeout: timeout,
    cancelToken: cancelToken,
  );

  /// Synthesizes verified samples for a standalone [Parser] inside the worker
  /// isolate.
  Future<SampleGenerationResult> runStandaloneSampleGeneration({
    required EvaluatedStandaloneParser standalone,
    SampleGenerationConfig config = const SampleGenerationConfig(),
    Duration? timeout,
    CancellationToken? cancelToken,
  }) => execute<SampleGenerationResult>(
    _buildStandaloneSampleJob(standalone, config: config),
    timeout: timeout,
    cancelToken: cancelToken,
  );

  /// Executes an arbitrary isolate-sendable [job] inside the warm worker
  /// isolate, serializing access so jobs never race on shared state and killing
  /// + respawning the isolate immediately on cancellation or timeout.
  Future<T> execute<T>(
    T Function() job, {
    Duration? timeout,
    CancellationToken? cancelToken,
  }) {
    if (_disposed) {
      return Future<T>.error(
        StateError('CancelableWorkerPool has been disposed.'),
      );
    }
    if (cancelToken?.isCancelled ?? false) {
      return Future<T>.error(
        WorkerCancelledException(cancelToken!.reason ?? 'Cancelled'),
      );
    }

    final completer = Completer<T>();
    var started = false;

    void failQueued(Object error) {
      if (!started && !completer.isCompleted) {
        completer.completeError(error);
      }
    }

    _queuedTerminationHandlers.add(failQueued);

    // Reject queued (not-yet-running) jobs immediately upon cancellation
    // without waiting for earlier jobs in the queue or killing the active
    // worker running an unrelated request.
    if (cancelToken != null) {
      unawaited(
        cancelToken.onCancelled.then((reason) {
          if (!started && !completer.isCompleted) {
            _queuedTerminationHandlers.remove(failQueued);
            completer.completeError(WorkerCancelledException(reason));
          }
        }),
      );
    }

    final prev = _queueTail;
    final done = Completer<void>();
    _queueTail = done.future;

    prev.whenComplete(() async {
      _queuedTerminationHandlers.remove(failQueued);
      if (completer.isCompleted) {
        if (!done.isCompleted) done.complete();
        return;
      }
      started = true;
      try {
        final result = await _runInWorker<T>(
          job,
          timeout: timeout ?? defaultTimeout,
          cancelToken: cancelToken,
        );
        if (!completer.isCompleted) {
          completer.complete(result);
        }
      } catch (e, s) {
        if (!completer.isCompleted) {
          completer.completeError(e, s);
        }
      } finally {
        if (!done.isCompleted) {
          done.complete();
        }
      }
    });

    return completer.future;
  }

  /// Immediately terminates the worker isolate, fails any active or queued
  /// jobs, and prevents further jobs.
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    final disposedError = StateError('CancelableWorkerPool has been disposed.');
    for (final handler in _queuedTerminationHandlers.toList(growable: false)) {
      handler(disposedError);
    }
    _queuedTerminationHandlers.clear();
    _killWorker(terminationError: disposedError);
  }

  Future<T> _runInWorker<T>(
    T Function() job, {
    required Duration timeout,
    CancellationToken? cancelToken,
  }) async {
    if (_disposed) {
      throw StateError('CancelableWorkerPool has been disposed.');
    }
    if (cancelToken?.isCancelled ?? false) {
      throw WorkerCancelledException(cancelToken!.reason ?? 'Cancelled');
    }

    final sendPort = await _ensureWorker();
    if (_disposed) {
      throw StateError('CancelableWorkerPool has been disposed.');
    }
    if (cancelToken?.isCancelled ?? false) {
      throw WorkerCancelledException(cancelToken!.reason ?? 'Cancelled');
    }

    final replyPort = ReceivePort();
    final resultCompleter = Completer<T>();

    void failActive(Object error) {
      if (!resultCompleter.isCompleted) {
        resultCompleter.completeError(error);
      }
    }

    _activeTerminationHandler = failActive;

    late final StreamSubscription<dynamic> sub;
    sub = replyPort.listen((message) {
      if (resultCompleter.isCompleted) return;
      if (message is _WorkerSuccess) {
        resultCompleter.complete(message.value as T);
      } else if (message is _WorkerFailure) {
        resultCompleter.completeError(
          message.error,
          message.stackTrace == null
              ? null
              : StackTrace.fromString(message.stackTrace!),
        );
      } else {
        resultCompleter.completeError(
          StateError('Unexpected worker reply: $message'),
        );
      }
    });

    Timer? timer;
    if (timeout > Duration.zero) {
      timer = Timer(timeout, () {
        if (resultCompleter.isCompleted) return;
        _killWorker();
        resultCompleter.completeError(WorkerTimeoutException(timeout));
      });
    }

    if (cancelToken != null) {
      unawaited(
        cancelToken.onCancelled.then((reason) {
          if (resultCompleter.isCompleted) return;
          _killWorker();
          resultCompleter.completeError(WorkerCancelledException(reason));
        }),
      );
    }

    try {
      sendPort.send(_WorkerRequest(job, replyPort.sendPort));
    } catch (e, s) {
      if (identical(_activeTerminationHandler, failActive)) {
        _activeTerminationHandler = null;
      }
      timer?.cancel();
      await sub.cancel();
      replyPort.close();
      Error.throwWithStackTrace(e, s);
    }

    try {
      return await resultCompleter.future;
    } finally {
      if (identical(_activeTerminationHandler, failActive)) {
        _activeTerminationHandler = null;
      }
      timer?.cancel();
      await sub.cancel();
      replyPort.close();
    }
  }

  Future<SendPort> _ensureWorker() async {
    final existing = _workerSendPort;
    if (existing != null && _isolate != null) {
      return existing;
    }

    final handshakePort = ReceivePort();
    final exitPort = ReceivePort();
    _exitPort = exitPort;
    _spawnCount++;

    final isolate = await Isolate.spawn<SendPort>(
      _workerEntryPoint,
      handshakePort.sendPort,
      onExit: exitPort.sendPort,
      debugName: 'petitparser_ide_worker_$_spawnCount',
    );
    _isolate = isolate;

    exitPort.listen((_) {
      if (identical(_isolate, isolate)) {
        _isolate = null;
        _workerSendPort = null;
        _exitPort?.close();
        _exitPort = null;
        final handler = _activeTerminationHandler;
        _activeTerminationHandler = null;
        handler?.call(StateError('Worker isolate exited unexpectedly.'));
      }
    });

    final port = await handshakePort.first as SendPort;
    handshakePort.close();
    if (_disposed || !identical(_isolate, isolate)) {
      isolate.kill(priority: Isolate.immediate);
      throw StateError('CancelableWorkerPool was disposed during spawn.');
    }
    _workerSendPort = port;
    return port;
  }

  void _killWorker({Object? terminationError}) {
    final isolate = _isolate;
    _isolate = null;
    _workerSendPort = null;
    _exitPort?.close();
    _exitPort = null;
    final handler = _activeTerminationHandler;
    _activeTerminationHandler = null;
    isolate?.kill(priority: Isolate.immediate);
    if (terminationError != null) {
      handler?.call(terminationError);
    }
  }
}

final class _WorkerRequest {
  const _WorkerRequest(this.job, this.replyPort);
  final Object? Function() job;
  final SendPort replyPort;
}

final class _WorkerSuccess {
  const _WorkerSuccess(this.value);
  final Object? value;
}

final class _WorkerFailure {
  const _WorkerFailure(this.error, this.stackTrace);
  final Object error;
  final String? stackTrace;
}

void _workerEntryPoint(SendPort handshakePort) {
  final receivePort = ReceivePort();
  handshakePort.send(receivePort.sendPort);

  receivePort.listen((message) {
    if (message is! _WorkerRequest) return;
    try {
      final result = message.job();
      message.replyPort.send(_WorkerSuccess(result));
    } catch (error, stackTrace) {
      // Ensure errors sent back across isolate boundaries are always sendable.
      final Object sendableError;
      if (error is ArgumentError) {
        final rawInvalid = error.invalidValue;
        final safeInvalid =
            rawInvalid == null ||
                rawInvalid is String ||
                rawInvalid is num ||
                rawInvalid is bool
            ? rawInvalid
            : '$rawInvalid';
        sendableError = ArgumentError.value(
          safeInvalid,
          error.name,
          error.message is String ? error.message : '${error.message}',
        );
      } else if (error is StateError) {
        sendableError = StateError(error.message);
      } else {
        sendableError = StateError('$error');
      }
      try {
        message.replyPort.send(_WorkerFailure(sendableError, '$stackTrace'));
      } catch (_) {
        message.replyPort.send(
          _WorkerFailure(StateError('$error'), '$stackTrace'),
        );
      }
    }
  });
}

StaticPlaygroundResult Function() _buildGrammarPlaygroundJob(
  EvaluatedGrammar grammar,
  String input, {
  String? ruleName,
  required StaticPlaygroundConfig config,
}) => () {
  grammar.origins.rehashAfterIsolateTransfer();
  return StaticPlaygroundRunner.runGrammar(
    grammar,
    input,
    ruleName: ruleName,
    config: config,
  );
};

StaticPlaygroundResult Function() _buildStandalonePlaygroundJob(
  EvaluatedStandaloneParser standalone,
  ParserOriginMap origins,
  String input, {
  required StaticPlaygroundConfig config,
}) => () {
  origins.rehashAfterIsolateTransfer();
  return StaticPlaygroundRunner.runStandalone(
    standalone,
    input,
    origins: origins,
    config: config,
  );
};

OptimizerDiffWorkerOutput Function() _buildGrammarOptimizerDiffJob(
  EvaluatedGrammar grammar, {
  required bool includeBeforeAfterSvg,
  String? ruleName,
}) => () {
  grammar.origins.rehashAfterIsolateTransfer();
  return _computeGrammarOptimizerDiff(
    grammar,
    includeBeforeAfterSvg: includeBeforeAfterSvg,
    ruleName: ruleName,
  );
};

OptimizerDiffWorkerOutput Function() _buildParserOptimizerDiffJob(
  Parser<dynamic> parser, {
  required ParserOriginMap origins,
  required String label,
  required bool includeBeforeAfterSvg,
}) => () {
  origins.rehashAfterIsolateTransfer();
  return _computeParserOptimizerDiff(
    parser,
    origins: origins,
    label: label,
    includeBeforeAfterSvg: includeBeforeAfterSvg,
  );
};

SampleGenerationResult Function() _buildGrammarSampleJob(
  EvaluatedGrammar grammar, {
  String? ruleName,
  required SampleGenerationConfig config,
}) =>
    () => SampleGenerator.generateForGrammar(
      grammar,
      ruleName: ruleName,
      config: config,
    );

SampleGenerationResult Function() _buildStandaloneSampleJob(
  EvaluatedStandaloneParser standalone, {
  required SampleGenerationConfig config,
}) =>
    () => SampleGenerator.generateForStandalone(standalone, config: config);

OptimizerDiffWorkerOutput _computeGrammarOptimizerDiff(
  EvaluatedGrammar grammar, {
  required bool includeBeforeAfterSvg,
  String? ruleName,
}) {
  final diff = OptimizerDiff.computeGrammar(grammar);
  RailroadSvgResult? beforeSvg;
  RailroadSvgResult? afterSvg;

  if (includeBeforeAfterSvg) {
    final targetKey = _selectRuleKey(grammar, ruleName);
    if (targetKey != null) {
      final beforeWrapper = grammar.rules[targetKey];
      final afterWrapper = diff.optimizedRules[targetKey];
      if (beforeWrapper != null) {
        beforeSvg = RailroadSvgRenderer.renderRule(
          grammar,
          targetKey,
          idPrefix: 'pp-opt-before',
        );
      }
      if (afterWrapper != null) {
        final Parser<dynamic> afterBody = afterWrapper is LabelParser<dynamic>
            ? afterWrapper.delegate
            : afterWrapper;
        afterSvg = RailroadSvgRenderer.renderParser(
          afterBody,
          origins: diff.optimizedOrigins,
          rootRuleKey: targetKey,
          idPrefix: 'pp-opt-after',
        );
      }
    }
  }

  return OptimizerDiffWorkerOutput(
    beforeNodeCount: diff.beforeNodeCount,
    afterNodeCount: diff.afterNodeCount,
    nodesRemoved: diff.nodesRemoved,
    reductionPercent: diff.reductionPercent,
    rewrites: diff.rewrites,
    ruleSummaries: List.unmodifiable(diff.ruleSummaries.values),
    beforeSvg: beforeSvg,
    afterSvg: afterSvg,
  );
}

OptimizerDiffWorkerOutput _computeParserOptimizerDiff(
  Parser<dynamic> parser, {
  required ParserOriginMap origins,
  required String label,
  required bool includeBeforeAfterSvg,
}) {
  final diff = OptimizerDiff.computeParser(parser, origins: origins);
  RailroadSvgResult? beforeSvg;
  RailroadSvgResult? afterSvg;
  if (includeBeforeAfterSvg) {
    beforeSvg = RailroadSvgRenderer.renderParser(
      parser,
      origins: origins,
      idPrefix: 'pp-opt-before',
    );
    afterSvg = RailroadSvgRenderer.renderParser(
      diff.optimizedRoot,
      origins: diff.optimizedOrigins,
      idPrefix: 'pp-opt-after',
    );
  }
  return OptimizerDiffWorkerOutput(
    beforeNodeCount: diff.beforeNodeCount,
    afterNodeCount: diff.afterNodeCount,
    nodesRemoved: diff.nodesRemoved,
    reductionPercent: diff.reductionPercent,
    rewrites: diff.rewrites,
    ruleSummaries: const [],
    beforeSvg: beforeSvg,
    afterSvg: afterSvg,
  );
}

RuleKey? _selectRuleKey(EvaluatedGrammar grammar, String? ruleName) {
  if (ruleName != null) {
    final lookup = RuleAnalysis(grammar).lookupByName(ruleName);
    if (lookup is RuleLookupFound) return lookup.key;
    return null;
  }
  if (grammar.startRuleKey != null) return grammar.startRuleKey;
  if (grammar.rules.isNotEmpty) return grammar.rules.keys.first;
  return null;
}
