/// @docImport 'package:petitparser/petitparser.dart';
library;

import 'dart:async';
import 'dart:isolate';

import 'package:meta/meta.dart';

import '../static_analysis/static_analysis.dart';

/// Cooperative/preemptive cancellation signal propagated from JSON-RPC
/// `$/cancelRequest` to [CancelableWorkerPool].
final class CancellationToken {
  /// Creates an active, uncancelled [CancellationToken].
  CancellationToken();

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
  /// Creates a [WorkerCancelledException] with an optional [message].
  const WorkerCancelledException([this.message = 'Worker job cancelled']);

  /// Reason the worker job was cancelled.
  final String message;

  @override
  String toString() => 'WorkerCancelledException: $message';
}

/// Thrown when a worker job exceeds its wall-clock timeout and its isolate is
/// killed.
final class WorkerTimeoutException implements Exception {
  /// Creates a [WorkerTimeoutException] for [timeout].
  const WorkerTimeoutException(this.timeout);

  /// Elapsed wall-clock timeout that triggered worker termination.
  final Duration timeout;

  @override
  String toString() =>
      'WorkerTimeoutException: Job timed out after ${timeout.inMilliseconds}ms';
}

/// Manages a reusable warm worker [Isolate] for CPU-intensive static tasks
/// (Static Mode execution) that can be
/// **immediately killed and respawned** on `$/cancelRequest` or wall-clock
/// timeout without blocking the main JSON-RPC / MCP isolate.
final class CancelableWorkerPool {
  /// Creates a [CancelableWorkerPool] with an optional [defaultTimeout].
  CancelableWorkerPool({this.defaultTimeout = const Duration(seconds: 10)});

  /// Default wall-clock execution timeout applied when a job does not specify
  /// one explicitly.
  final Duration defaultTimeout;

  Isolate? _isolate;
  SendPort? _workerSendPort;
  ReceivePort? _exitPort;
  Completer<SendPort>? _pendingHandshakeCompleter;
  Future<void> _queueTail = Future<void>.value();
  void Function(Object error)? _activeTerminationHandler;
  final Set<void Function(Object error)> _queuedTerminationHandlers = {};
  bool _disposed = false;
  int _spawnCount = 0;

  /// Number of worker isolates spawned over this pool's lifetime (useful for
  /// verifying warm reuse and kill-and-respawn behavior in tests).
  @visibleForTesting
  int get spawnCount => _spawnCount;

  /// Runs a Static Mode pass on [grammar] inside the worker isolate.
  Future<StaticRunResult> runGrammar({
    required EvaluatedGrammar grammar,
    required String input,
    String? ruleName,
    StaticRunConfig config = const StaticRunConfig(),
    Duration? timeout,
    CancellationToken? cancelToken,
  }) => execute<StaticRunResult>(
    _buildGrammarRunJob(grammar, input, ruleName: ruleName, config: config),
    timeout: timeout,
    cancelToken: cancelToken,
  );

  /// Runs a Static Mode pass on a standalone [Parser] inside the worker
  /// isolate.
  Future<StaticRunResult> runStandalone({
    required EvaluatedStandaloneParser standalone,
    required ParserOriginMap origins,
    required String input,
    StaticRunConfig config = const StaticRunConfig(),
    Duration? timeout,
    CancellationToken? cancelToken,
  }) => execute<StaticRunResult>(
    _buildStandaloneRunJob(standalone, origins, input, config: config),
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
    var finished = false;

    void failActive(Object error) {
      if (!finished && !resultCompleter.isCompleted) {
        resultCompleter.completeError(error);
      }
    }

    _activeTerminationHandler = failActive;

    late final StreamSubscription<dynamic> sub;
    sub = replyPort.listen((message) {
      if (finished || resultCompleter.isCompleted) return;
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
        if (finished || resultCompleter.isCompleted) return;
        _killWorker();
        resultCompleter.completeError(WorkerTimeoutException(timeout));
      });
    }

    if (cancelToken != null) {
      unawaited(
        cancelToken.onCancelled.then((reason) {
          if (finished || resultCompleter.isCompleted) return;
          _killWorker();
          resultCompleter.completeError(WorkerCancelledException(reason));
        }),
      );
    }

    try {
      sendPort.send(_WorkerRequest(job, replyPort.sendPort));
    } catch (e, s) {
      finished = true;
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
      finished = true;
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
    final handshakeCompleter = Completer<SendPort>();
    _spawnCount++;

    final Isolate isolate;
    try {
      isolate = await Isolate.spawn<SendPort>(
        _workerEntryPoint,
        handshakePort.sendPort,
        onExit: exitPort.sendPort,
        debugName: 'petitparser_ide_worker_$_spawnCount',
      );
    } catch (_) {
      handshakePort.close();
      exitPort.close();
      rethrow;
    }

    if (_disposed) {
      handshakePort.close();
      exitPort.close();
      isolate.kill(priority: Isolate.immediate);
      throw StateError('CancelableWorkerPool was disposed during spawn.');
    }

    _isolate = isolate;
    _exitPort = exitPort;
    _pendingHandshakeCompleter = handshakeCompleter;

    handshakePort.listen((message) {
      if (!handshakeCompleter.isCompleted && message is SendPort) {
        handshakeCompleter.complete(message);
      }
    });

    exitPort.listen((_) {
      if (!handshakeCompleter.isCompleted) {
        handshakeCompleter.completeError(
          StateError('Worker isolate exited before completing handshake.'),
        );
      }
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

    final SendPort port;
    try {
      port = await handshakeCompleter.future;
    } finally {
      if (identical(_pendingHandshakeCompleter, handshakeCompleter)) {
        _pendingHandshakeCompleter = null;
      }
      handshakePort.close();
    }
    if (_disposed || !identical(_isolate, isolate)) {
      if (identical(_isolate, isolate)) {
        _isolate = null;
        _exitPort?.close();
        _exitPort = null;
      }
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
    final handshake = _pendingHandshakeCompleter;
    _pendingHandshakeCompleter = null;
    final handler = _activeTerminationHandler;
    _activeTerminationHandler = null;
    isolate?.kill(priority: Isolate.immediate);
    if (handshake != null && !handshake.isCompleted) {
      handshake.completeError(
        terminationError ??
            StateError('Worker isolate was terminated before handshake.'),
      );
    }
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

StaticRunResult Function() _buildGrammarRunJob(
  EvaluatedGrammar grammar,
  String input, {
  String? ruleName,
  required StaticRunConfig config,
}) => () {
  grammar.origins.rehashAfterIsolateTransfer();
  return StaticRunner.runGrammar(
    grammar,
    input,
    ruleName: ruleName,
    config: config,
  );
};

StaticRunResult Function() _buildStandaloneRunJob(
  EvaluatedStandaloneParser standalone,
  ParserOriginMap origins,
  String input, {
  required StaticRunConfig config,
}) => () {
  origins.rehashAfterIsolateTransfer();
  return StaticRunner.runStandalone(
    standalone,
    input,
    origins: origins,
    config: config,
  );
};
