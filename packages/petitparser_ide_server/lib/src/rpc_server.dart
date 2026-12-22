import 'dart:async';
import 'dart:convert';

import 'package:json_rpc_2/json_rpc_2.dart' as rpc;
import 'package:stream_channel/stream_channel.dart';

import 'ide_service.dart';
import 'idle_monitor.dart';
import 'live_dart_runner.dart';
import 'worker_isolate.dart';

/// Standard LSP/JSON-RPC error code for a cancelled request (`RequestCancelled`).
const int kRpcRequestCancelledErrorCode = -32800;

/// JSON-RPC server error code for a worker job that exceeded its wall-clock
/// timeout.
const int kRpcRequestTimedOutErrorCode = -32001;

/// JSON-RPC server error code for a Live Dart runner compile or runtime error.
const int kRpcLiveDartErrorCode = -32002;

/// Standard JSON-RPC invalid params error code.
const int kRpcInvalidParamsErrorCode = -32602;

/// Companion IDE JSON-RPC server exposing `petitparser/*` analysis, discovery,
/// visualization, optimizer diff, and cancelable Static Mode Playground
/// endpoints over a [StreamChannel<String>].
final class PetitParserRpcServer {
  PetitParserRpcServer(
    StreamChannel<String> channel, {
    PetitParserIdeService? service,
    Duration? idleTimeout = const Duration(minutes: 10),
    this.ownsService = true,
  }) : service = service ?? PetitParserIdeService() {
    _idleMonitor = IdleMonitor(
      timeout: idleTimeout,
      onIdle: () {
        _shutdownByIdle = true;
        unawaited(close());
      },
    );

    final instrumentedChannel = _wrapChannelForCancellation(channel);
    _server = rpc.Server(instrumentedChannel);
    _registerMethods();
  }

  /// Shared analysis/graph/playground service backing this RPC server.
  final PetitParserIdeService service;

  /// Whether [close] should also dispose [service].
  final bool ownsService;

  late final IdleMonitor _idleMonitor;
  late final rpc.Server _server;
  final Map<Object, CancellationToken> _inFlightTokens = {};
  bool _closed = false;
  bool _shutdownByIdle = false;

  /// Idle monitor tracking active views, editors, and in-flight requests.
  IdleMonitor get idleMonitor => _idleMonitor;

  /// Whether the server was closed due to idle timeout.
  bool get shutdownByIdle => _shutdownByIdle;

  /// Whether the server has been closed.
  bool get isClosed => _closed;

  /// Starts listening for JSON-RPC messages and completes when closed.
  Future<void> listen() async {
    try {
      await _server.listen();
    } finally {
      await close();
    }
  }

  /// Closes the RPC server, cancels all in-flight worker jobs, stops the idle
  /// timer, and optionally disposes [service].
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _idleMonitor.dispose();
    for (final token in _inFlightTokens.values.toList(growable: false)) {
      token.cancel('Server shutting down');
    }
    _inFlightTokens.clear();
    await _server.close();
    if (ownsService) {
      await service.dispose();
    }
  }

  /// Wraps [channel] to intercept standard LSP `$/cancelRequest` IDs and attach
  /// a [CancellationToken] to every incoming JSON-RPC request ID.
  StreamChannel<String> _wrapChannelForCancellation(
    StreamChannel<String> channel,
  ) {
    final controller = StreamController<String>();
    final sub = channel.stream.listen(
      (raw) {
        _idleMonitor.touch();
        controller.add(_injectRequestIdIfNeeded(raw));
      },
      onError: controller.addError,
      onDone: controller.close,
    );
    controller.onCancel = sub.cancel;
    return StreamChannel<String>(controller.stream, channel.sink);
  }

  static const Set<String> _cancelableMethods = {
    'petitparser/runPlayground',
    'petitparser/optimizerDiff',
    'petitparser/generateSamples',
  };

  String _injectRequestIdIfNeeded(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, Object?>) return raw;
      final id = decoded['id'];
      final method = decoded['method'];
      if (id == null ||
          method is! String ||
          !_cancelableMethods.contains(method)) {
        return raw;
      }
      final params = decoded['params'];
      if (params is Map<String, Object?>) {
        _inFlightTokens[id] = CancellationToken();
        params['_rpcRequestId'] = id;
      } else if (params == null) {
        _inFlightTokens[id] = CancellationToken();
        decoded['params'] = <String, Object?>{'_rpcRequestId': id};
      } else {
        // Non-object params will be rejected by `_asMap`; do not allocate an
        // untracked cancellation token that could leak.
        return raw;
      }
      return jsonEncode(decoded);
    } catch (_) {
      return raw;
    }
  }

  void _registerMethods() {
    _server.registerMethod(
      'petitparser/ping',
      (rpc.Parameters _) => {
        'ok': true,
        'protocolVersion': PetitParserIdeService.protocolVersion,
        'capabilities': PetitParserIdeService.capabilities,
      },
    );

    _server.registerMethod('petitparser/setActiveClientState', (
      rpc.Parameters params,
    ) {
      final map = _asMap(params);
      _idleMonitor.setClientState(
        activeViews: _optInt(map, 'activeViews'),
        hasActiveEditor: _optBool(map, 'hasActiveEditor'),
      );
      return {
        'ok': true,
        'activeViews': _idleMonitor.activeViews,
        'hasActiveEditor': _idleMonitor.hasActiveEditor,
      };
    });

    _server.registerMethod(r'$/cancelRequest', (rpc.Parameters params) {
      final map = _asMap(params);
      final id = map['id'];
      if (id != null) {
        _inFlightTokens[id]?.cancel('Cancelled by \$/cancelRequest');
      }
    });

    _server.registerMethod('shutdown', (rpc.Parameters _) {
      // Schedule close on the next event-loop turn so json_rpc_2 flushes the
      // shutdown response to the client before the channel closes.
      Timer.run(() => unawaited(close()));
      return null;
    });

    _registerTracked('petitparser/setOverlay', (map, _) {
      return service.setOverlay(
        filePath: _reqString(map, 'filePath'),
        content: _reqString(map, 'content'),
      );
    });

    _registerTracked('petitparser/removeOverlay', (map, _) {
      return service.removeOverlay(filePath: _reqString(map, 'filePath'));
    });

    _registerTracked('petitparser/discoverParsers', (map, _) {
      return service.discoverParsers(
        filePath: _optString(map, 'filePath'),
        directoryPath: _optString(map, 'directoryPath'),
        includeDependencies: _optBool(map, 'includeDependencies') ?? true,
        includeOptimizerRecommendations:
            _optBool(map, 'includeOptimizerRecommendations') ?? true,
        includeSharedSubparserRecommendations:
            _optBool(map, 'includeSharedSubparserRecommendations') ?? true,
      );
    });

    _registerTracked('petitparser/inspectGrammar', (map, _) {
      return service.inspectGrammar(
        filePath: _reqString(map, 'filePath'),
        grammarName: _optString(map, 'grammarName'),
      );
    });

    _registerTracked('petitparser/ruleSets', (map, _) {
      return service.ruleSets(
        filePath: _reqString(map, 'filePath'),
        ruleName: _reqString(map, 'ruleName'),
        grammarName: _optString(map, 'grammarName'),
      );
    });

    _registerTracked('petitparser/railroadSvg', (map, _) {
      return service.railroadSvg(
        filePath: _reqString(map, 'filePath'),
        grammarName: _optString(map, 'grammarName'),
        ruleName: _optString(map, 'ruleName'),
        parserName: _optString(map, 'parserName'),
        allRules: _optBool(map, 'allRules') ?? false,
        optimized: _optBool(map, 'optimized') ?? false,
        includeStyles: _optBool(map, 'includeStyles') ?? true,
        idPrefix: _optString(map, 'idPrefix') ?? 'pp-rr',
      );
    });

    _registerTracked('petitparser/dependencyGraph', (map, _) {
      return service.dependencyGraph(
        filePath: _reqString(map, 'filePath'),
        grammarName: _optString(map, 'grammarName'),
        layout: _optString(map, 'layout') ?? 'layered',
        focusRule: _optString(map, 'focusRule'),
        maxHops: _optInt(map, 'maxHops'),
        format: _optString(map, 'format') ?? 'svg',
        includeStyles: _optBool(map, 'includeStyles') ?? true,
        idPrefix: _optString(map, 'idPrefix') ?? 'pp-dg',
      );
    });

    _registerTracked('petitparser/optimizerDiff', (map, cancelToken) {
      final timeoutMs = _optInt(map, 'timeoutMs');
      return service.optimizerDiff(
        filePath: _reqString(map, 'filePath'),
        grammarName: _optString(map, 'grammarName'),
        parserName: _optString(map, 'parserName'),
        ruleName: _optString(map, 'ruleName'),
        includeBeforeAfterSvg: _optBool(map, 'includeBeforeAfterSvg') ?? false,
        timeout: timeoutMs == null ? null : Duration(milliseconds: timeoutMs),
        cancelToken: cancelToken,
      );
    });

    _registerTracked('petitparser/checkLiveDartEligibility', (map, _) {
      return service.checkLiveDartEligibility(
        filePath: _reqString(map, 'filePath'),
        grammarName: _optString(map, 'grammarName'),
        ruleName: _optString(map, 'ruleName'),
        parserName: _optString(map, 'parserName'),
        factoryExpression: _optString(map, 'factoryExpression'),
        factories: _optStringMap(map, 'factories'),
      );
    });

    _registerTracked('petitparser/disposeLiveDartRunners', (map, _) {
      return service.disposeLiveDartRunners();
    });

    _registerTracked('petitparser/prepareDebugHarness', (map, _) {
      return service.prepareDebugHarness(
        filePath: _reqString(map, 'filePath'),
        input: _optString(map, 'input') ?? '',
        grammarName: _optString(map, 'grammarName'),
        ruleName: _optString(map, 'ruleName'),
        parserName: _optString(map, 'parserName'),
        allowLiveDart: _optBool(map, 'allowLiveDart') ?? false,
        factoryExpression: _optString(map, 'factoryExpression'),
        factories: _optStringMap(map, 'factories'),
        optimized: _optBool(map, 'optimized') ?? false,
      );
    });

    _registerTracked('petitparser/cleanupDebugHarness', (map, _) {
      return service.cleanupDebugHarness(
        scriptPath: _optString(map, 'scriptPath'),
      );
    });

    _registerTracked('petitparser/runPlayground', (map, cancelToken) {
      final timeoutMs = _optInt(map, 'timeoutMs');
      return service.runPlayground(
        filePath: _reqString(map, 'filePath'),
        input: _reqString(map, 'input'),
        grammarName: _optString(map, 'grammarName'),
        ruleName: _optString(map, 'ruleName'),
        parserName: _optString(map, 'parserName'),
        mode: _optString(map, 'mode') ?? 'static',
        allowLiveDart: _optBool(map, 'allowLiveDart') ?? false,
        factoryExpression: _optString(map, 'factoryExpression'),
        factories: _optStringMap(map, 'factories'),
        optimized: _optBool(map, 'optimized') ?? false,
        labeledOnly: _optBool(map, 'labeledOnly') ?? true,
        maxSteps: _optInt(map, 'maxSteps') ?? 100000,
        maxTraceNodes: _optInt(map, 'maxTraceNodes') ?? 4000,
        maxProgressPoints: _optInt(map, 'maxProgressPoints') ?? 360,
        maxDebugSteps: _optInt(map, 'maxDebugSteps') ?? 20000,
        timeout: timeoutMs == null ? null : Duration(milliseconds: timeoutMs),
        cancelToken: cancelToken,
      );
    });

    _registerTracked('petitparser/generateSamples', (map, cancelToken) {
      final timeoutMs = _optInt(map, 'timeoutMs');
      return service.generateSamples(
        filePath: _reqString(map, 'filePath'),
        grammarName: _optString(map, 'grammarName'),
        ruleName: _optString(map, 'ruleName'),
        parserName: _optString(map, 'parserName'),
        count: _optInt(map, 'count') ?? 5,
        seed: _optInt(map, 'seed') ?? 42,
        maxDepth: _optInt(map, 'maxDepth') ?? 6,
        maxRepeat: _optInt(map, 'maxRepeat') ?? 4,
        maxLookaheadRetries: _optInt(map, 'maxLookaheadRetries') ?? 16,
        maxVerificationSteps: _optInt(map, 'maxVerificationSteps') ?? 50000,
        timeout: timeoutMs == null ? null : Duration(milliseconds: timeoutMs),
        cancelToken: cancelToken,
      );
    });

    _registerTracked('petitparser/emitSampleTest', (map, _) {
      return service.emitSampleTest(
        filePath: _reqString(map, 'filePath'),
        input: _reqString(map, 'input'),
        expectedSuccess: _reqBool(map, 'expectedSuccess'),
        grammarName: _optString(map, 'grammarName'),
        ruleName: _optString(map, 'ruleName'),
        parserName: _optString(map, 'parserName'),
        isFullMatch: _optBool(map, 'isFullMatch') ?? true,
        matchedPosition: _optInt(map, 'matchedPosition'),
        failurePosition: _optInt(map, 'failurePosition'),
        failureMessage: _optString(map, 'failureMessage'),
        testName: _optString(map, 'testName'),
        assertionStyle: _optString(map, 'assertionStyle') ?? 'auto',
        targetTestFilePath: _optString(map, 'targetTestFilePath'),
        existingTestFileContent: _optString(map, 'existingTestFileContent'),
      );
    });

    _registerTracked('petitparser/codeLens', (map, _) {
      return service.codeLens(filePath: _reqString(map, 'filePath'));
    });

    _registerTracked('petitparser/diagnostics', (map, _) {
      return service.diagnostics(
        filePath: _reqString(map, 'filePath'),
        includePerformanceLints:
            _optBool(map, 'includePerformanceLints') ?? true,
        includeExpensiveLints: _optBool(map, 'includeExpensiveLints') ?? false,
      );
    });
  }

  void _registerTracked(
    String method,
    Future<Map<String, Object?>> Function(
      Map<String, Object?> params,
      CancellationToken? cancelToken,
    )
    handler,
  ) {
    _server.registerMethod(method, (rpc.Parameters params) async {
      final map = _asMap(params);
      final reqId = map.remove('_rpcRequestId');
      final cancelToken = reqId == null ? null : _inFlightTokens[reqId];
      _idleMonitor.beginRequest();
      try {
        return await handler(map, cancelToken);
      } on WorkerCancelledException catch (e) {
        throw rpc.RpcException(kRpcRequestCancelledErrorCode, e.message);
      } on WorkerTimeoutException catch (e) {
        throw rpc.RpcException(kRpcRequestTimedOutErrorCode, '$e');
      } on LiveDartRunnerException catch (e) {
        throw rpc.RpcException(kRpcLiveDartErrorCode, e.message);
      } on ArgumentError catch (e) {
        throw rpc.RpcException(kRpcInvalidParamsErrorCode, '$e');
      } finally {
        if (reqId != null) {
          _inFlightTokens.remove(reqId);
        }
        _idleMonitor.endRequest();
      }
    });
  }

  static Map<String, Object?> _asMap(rpc.Parameters params) {
    final value = params.value;
    if (value == null) return <String, Object?>{};
    if (value is Map) {
      return Map<String, Object?>.from(value);
    }
    throw rpc.RpcException.invalidParams('Expected a JSON object for params.');
  }

  static String _reqString(Map<String, Object?> map, String key) {
    final v = map[key];
    if (v is String) return v;
    throw rpc.RpcException.invalidParams('Missing required string "$key".');
  }

  static String? _optString(Map<String, Object?> map, String key) {
    final v = map[key];
    if (v == null) return null;
    if (v is String) return v;
    throw rpc.RpcException.invalidParams('Expected string for "$key".');
  }

  static bool _reqBool(Map<String, Object?> map, String key) {
    final v = map[key];
    if (v is bool) return v;
    throw rpc.RpcException.invalidParams('Missing required boolean "$key".');
  }

  static bool? _optBool(Map<String, Object?> map, String key) {
    final v = map[key];
    if (v == null) return null;
    if (v is bool) return v;
    throw rpc.RpcException.invalidParams('Expected boolean for "$key".');
  }

  static int? _optInt(Map<String, Object?> map, String key) {
    final v = map[key];
    if (v == null) return null;
    if (v is int) return v;
    throw rpc.RpcException.invalidParams('Expected integer for "$key".');
  }

  static Map<String, String>? _optStringMap(
    Map<String, Object?> map,
    String key,
  ) {
    final v = map[key];
    if (v == null) return null;
    if (v is! Map) {
      throw rpc.RpcException.invalidParams('Expected object for "$key".');
    }
    final result = <String, String>{};
    for (final entry in v.entries) {
      final k = entry.key;
      final val = entry.value;
      if (k is! String || val is! String) {
        throw rpc.RpcException.invalidParams(
          'Expected string-to-string map for "$key".',
        );
      }
      result[k] = val;
    }
    return result;
  }
}
