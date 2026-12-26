import 'dart:async';
import 'dart:convert';

import 'package:json_rpc_2/json_rpc_2.dart' as rpc;
import 'package:meta/meta.dart';
import 'package:stream_channel/stream_channel.dart';

import 'ide_service.dart';
import 'idle_monitor.dart';
import 'live_runner.dart';
import 'worker_isolate.dart';

/// Standard LSP/JSON-RPC error code for a cancelled request (`RequestCancelled`).
const int rpcRequestCancelledErrorCode = -32800;

/// JSON-RPC server error code for a worker job that exceeded its wall-clock
/// timeout.
const int rpcRequestTimedOutErrorCode = -32001;

/// JSON-RPC server error code for a Live runner compile or runtime error.
const int rpcLiveErrorCode = -32002;

/// Standard JSON-RPC invalid params error code.
const int rpcInvalidParamsErrorCode = -32602;

/// Companion IDE JSON-RPC server exposing `petitparser/*` analysis, discovery,
/// visualization and cancelable Static / Live runner
/// endpoints over a [StreamChannel<String>].
final class PetitParserRpcServer {
  /// Creates a [PetitParserRpcServer] bound to [channel].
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

  /// Shared analysis/graph/run service backing this RPC server.
  final PetitParserIdeService service;

  /// Whether [close] should also dispose [service].
  final bool ownsService;

  late final IdleMonitor _idleMonitor;
  late final rpc.Server _server;
  StreamSubscription<String>? _inputSub;
  int _nextTokenKey = 0;
  final Map<int, ({Object rpcId, CancellationToken token})> _inFlightByKey = {};
  final Map<Object, Set<CancellationToken>> _inFlightByRpcId = {};
  bool _closed = false;
  bool _shutdownByIdle = false;

  /// Whether the server was closed due to idle timeout.
  @visibleForTesting
  bool get shutdownByIdle => _shutdownByIdle;

  /// Number of currently tracked in-flight cancellation tokens.
  @visibleForTesting
  int get inFlightTokenCount => _inFlightByKey.length;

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
    unawaited(_inputSub?.cancel());
    _inputSub = null;
    for (final entry in _inFlightByKey.values.toList(growable: false)) {
      entry.token.cancel('Server shutting down');
    }
    _inFlightByKey.clear();
    _inFlightByRpcId.clear();
    await _server.close();
    if (ownsService) {
      await service.dispose();
    }
  }

  /// Wraps [channel] to intercept standard LSP `$/cancelRequest` IDs and attach
  /// a [CancellationToken] to every incoming cancelable JSON-RPC request.
  StreamChannel<String> _wrapChannelForCancellation(
    StreamChannel<String> channel,
  ) {
    final controller = StreamController<String>();
    final sub = channel.stream.listen(
      (raw) {
        if (_closed) return;
        _idleMonitor.touch();
        controller.add(_injectRequestIdIfNeeded(raw));
      },
      onError: (Object error, StackTrace stackTrace) {
        if (!_closed) controller.addError(error, stackTrace);
      },
      onDone: () {
        if (!controller.isClosed) unawaited(controller.close());
      },
    );
    _inputSub = sub;
    controller.onCancel = sub.cancel;
    return StreamChannel<String>(controller.stream, channel.sink);
  }

  static const String _internalTokenKey = '_rpcTokenKey';

  static const Set<String> _cancelableMethods = {
    'petitparser/run',
    'petitparser/importGrammar',
  };

  int _registerInFlightToken(Object rpcId) {
    final key = _nextTokenKey++;
    final token = CancellationToken();
    _inFlightByKey[key] = (rpcId: rpcId, token: token);
    (_inFlightByRpcId[rpcId] ??= <CancellationToken>{}).add(token);
    return key;
  }

  void _releaseInFlightToken(int key) {
    final entry = _inFlightByKey.remove(key);
    if (entry == null) return;
    final tokens = _inFlightByRpcId[entry.rpcId];
    if (tokens != null) {
      tokens.remove(entry.token);
      if (tokens.isEmpty) {
        _inFlightByRpcId.remove(entry.rpcId);
      }
    }
  }

  String _injectRequestIdIfNeeded(String raw) {
    if (_closed) return raw;
    final allocatedKeys = <int>[];
    try {
      final decoded = jsonDecode(raw);
      var modified = false;
      if (decoded is Map<String, Object?>) {
        modified = _prepareRequestObject(decoded, allocatedKeys);
      } else if (decoded is List<Object?>) {
        for (final item in decoded) {
          if (item is Map<String, Object?> &&
              _prepareRequestObject(item, allocatedKeys)) {
            modified = true;
          }
        }
      }
      return modified ? jsonEncode(decoded) : raw;
    } catch (_) {
      for (final key in allocatedKeys) {
        _releaseInFlightToken(key);
      }
      return raw;
    }
  }

  bool _prepareRequestObject(
    Map<String, Object?> request,
    List<int> allocatedKeys,
  ) {
    var modified = false;
    final params = request['params'];
    if (params is Map<String, Object?> &&
        params.containsKey(_internalTokenKey)) {
      params.remove(_internalTokenKey);
      modified = true;
    }
    if (request['jsonrpc'] != '2.0') return modified;
    final id = request['id'];
    final method = request['method'];
    if (id == null ||
        (id is! String && id is! num) ||
        method is! String ||
        !_cancelableMethods.contains(method)) {
      return modified;
    }
    if (!request.containsKey('params')) {
      final key = _registerInFlightToken(id);
      allocatedKeys.add(key);
      request['params'] = <String, Object?>{_internalTokenKey: key};
      return true;
    }
    if (params is Map<String, Object?>) {
      final key = _registerInFlightToken(id);
      allocatedKeys.add(key);
      params[_internalTokenKey] = key;
      return true;
    }
    // Non-object params (including explicit null or arrays) will be rejected
    // by json_rpc_2 or `_asMap`; do not allocate an untracked cancellation
    // token that could leak.
    return modified;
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
        final tokens = _inFlightByRpcId[id];
        if (tokens != null) {
          for (final token in tokens.toList(growable: false)) {
            token.cancel(r'Cancelled by $/cancelRequest');
          }
        }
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

    _registerTracked('petitparser/checkLiveEligibility', (map, _) {
      return service.checkLiveEligibility(
        filePath: _reqString(map, 'filePath'),
        grammarName: _optString(map, 'grammarName'),
        ruleName: _optString(map, 'ruleName'),
        parserName: _optString(map, 'parserName'),
        factoryExpression: _optString(map, 'factoryExpression'),
        factories: _optStringMap(map, 'factories'),
      );
    });

    _registerTracked('petitparser/disposeLiveRunners', (map, _) {
      return service.disposeLiveRunners();
    });

    _registerTracked('petitparser/prepareDebugHarness', (map, _) {
      return service.prepareDebugHarness(
        filePath: _reqString(map, 'filePath'),
        input: _optString(map, 'input') ?? '',
        grammarName: _optString(map, 'grammarName'),
        ruleName: _optString(map, 'ruleName'),
        parserName: _optString(map, 'parserName'),
        allowLive: _optBool(map, 'allowLive') ?? false,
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

    _registerTracked('petitparser/run', (map, cancelToken) {
      final timeoutMs = _optInt(map, 'timeoutMs');
      return service.runParser(
        filePath: _reqString(map, 'filePath'),
        input: _reqString(map, 'input'),
        grammarName: _optString(map, 'grammarName'),
        ruleName: _optString(map, 'ruleName'),
        parserName: _optString(map, 'parserName'),
        mode: _optString(map, 'mode') ?? 'static',
        allowLive: _optBool(map, 'allowLive') ?? false,
        factoryExpression: _optString(map, 'factoryExpression'),
        factories: _optStringMap(map, 'factories'),
        optimized: _optBool(map, 'optimized') ?? false,
        labeledOnly: _optBool(map, 'labeledOnly'),
        maxSteps: _optInt(map, 'maxSteps') ?? 100000,
        maxTraceNodes: _optInt(map, 'maxTraceNodes') ?? 4000,
        maxProgressPoints: _optInt(map, 'maxProgressPoints') ?? 360,
        maxDebugSteps: _optInt(map, 'maxDebugSteps') ?? 100000,
        timeout: timeoutMs == null ? null : Duration(milliseconds: timeoutMs),
        cancelToken: cancelToken,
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

    _registerTracked('petitparser/importGrammar', (map, cancelToken) {
      final timeoutMs = _optInt(map, 'timeoutMs');
      return service.importGrammar(
        format: _optString(map, 'format'),
        filePaths: _optStringList(map, 'filePaths') ?? const [],
        sources: _optSourceList(map, 'sources') ?? const [],
        searchPaths: _optStringList(map, 'searchPaths') ?? const [],
        className: _optString(map, 'className'),
        startRule: _optString(map, 'startRule'),
        triviaStrategy: _optString(map, 'triviaStrategy') ?? 'trim',
        namingConvention: _optString(map, 'namingConvention') ?? 'camel',
        eliminateLeftRecursion: _optBool(map, 'eliminateLeftRecursion') ?? true,
        includeDartCode: _optBool(map, 'includeDartCode') ?? true,
        includeModelJson: _optBool(map, 'includeModelJson') ?? false,
        emitEndOnStart: _optBool(map, 'emitEndOnStart') ?? true,
        runStaticAnalysis: _optBool(map, 'runStaticAnalysis') ?? false,
        timeout: timeoutMs == null ? null : Duration(milliseconds: timeoutMs),
        cancelToken: cancelToken,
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
    final isCancelable = _cancelableMethods.contains(method);
    _server.registerMethod(method, (rpc.Parameters params) async {
      final map = _asMap(params);
      final rawTokenKey = map.remove(_internalTokenKey);
      final tokenKey = isCancelable && rawTokenKey is int ? rawTokenKey : null;
      final cancelToken = tokenKey == null
          ? null
          : _inFlightByKey[tokenKey]?.token;
      _idleMonitor.beginRequest();
      try {
        return await handler(map, cancelToken);
      } on WorkerCancelledException catch (e) {
        throw rpc.RpcException(rpcRequestCancelledErrorCode, e.message);
      } on WorkerTimeoutException catch (e) {
        throw rpc.RpcException(rpcRequestTimedOutErrorCode, '$e');
      } on LiveRunnerException catch (e) {
        throw rpc.RpcException(rpcLiveErrorCode, e.message);
      } on ArgumentError catch (e) {
        throw rpc.RpcException(rpcInvalidParamsErrorCode, '$e');
      } finally {
        if (tokenKey != null) {
          _releaseInFlightToken(tokenKey);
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

  static List<String>? _optStringList(Map<String, Object?> map, String key) {
    final v = map[key];
    if (v == null) return null;
    if (v is! List) {
      throw rpc.RpcException.invalidParams('Expected array for "$key".');
    }
    final result = <String>[];
    for (final item in v) {
      if (item is! String) {
        throw rpc.RpcException.invalidParams(
          'Expected array of strings for "$key".',
        );
      }
      result.add(item);
    }
    return result;
  }

  static List<Map<String, String>>? _optSourceList(
    Map<String, Object?> map,
    String key,
  ) {
    final v = map[key];
    if (v == null) return null;
    if (v is! List) {
      throw rpc.RpcException.invalidParams('Expected array for "$key".');
    }
    final result = <Map<String, String>>[];
    for (final item in v) {
      if (item is! Map) {
        throw rpc.RpcException.invalidParams(
          'Expected array of objects for "$key".',
        );
      }
      final entry = <String, String>{};
      for (final e in item.entries) {
        final ek = e.key;
        final ev = e.value;
        if (ek is String && ev is String) {
          entry[ek] = ev;
        }
      }
      if (!entry.containsKey('content')) {
        throw rpc.RpcException.invalidParams(
          'Each source in "$key" must include a string "content".',
        );
      }
      result.add(entry);
    }
    return result;
  }
}
