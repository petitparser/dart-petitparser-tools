import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'live_eligibility.dart';
import 'worker_isolate.dart';

/// Exception thrown when a Live harness fails to compile or start.
final class LiveRunnerException implements Exception {
  LiveRunnerException(this.message, {this.stderrOutput});

  final String message;
  final String? stderrOutput;

  @override
  String toString() => message;
}

/// Raw execution result returned by a warm resident Live runner process.
final class LiveRunOutput {
  const LiveRunOutput({
    required this.payload,
    required this.warmRunnerReused,
    required this.harnessPath,
  });

  /// Decoded JSON map produced by the warm runner.
  final Map<String, Object?> payload;

  /// Whether an already-warm resident process handled this run (no cold boot).
  final bool warmRunnerReused;

  /// Path to the ephemeral harness script in `.dart_tool/petitparser_ide/`.
  final String harnessPath;
}

/// Manages warm resident Live runner processes under
/// `<packageConfigRoot>/.dart_tool/petitparser_ide/`, keyed by target identity
/// and invalidated whenever any watched Dart file or `package_config.json`
/// changes on disk.
final class LiveRunnerPool {
  LiveRunnerPool({
    String? dartExecutable,
    this.maxRunners = 3,
    this.runnerIdleTimeout = const Duration(minutes: 5),
    this.defaultTimeout = const Duration(seconds: 15),
  }) : dartExecutable = dartExecutable ?? Platform.resolvedExecutable;

  /// Path to the Dart SDK executable used to spawn warm runners.
  final String dartExecutable;

  /// Maximum concurrent warm resident runner processes retained in LRU cache.
  final int maxRunners;

  /// Per-runner idle shutdown timeout.
  final Duration runnerIdleTimeout;

  /// Default wall-clock execution timeout per parse request.
  final Duration defaultTimeout;

  static const String _protocolPrefix = '__PP_LIVE__:';
  static const int _templateVersion = 6;

  final Map<String, _WarmRunnerEntry> _runners = {};
  final Map<String, Future<_WarmRunnerEntry>> _starting = {};
  int _harnessSeq = 0;
  bool _disposed = false;

  /// Number of currently live warm resident runner processes.
  int get activeRunnerCount => _runners.length;

  /// Executes [input] against [eligibility] using a warm resident Dart process.
  ///
  /// Reuses the warm process across input edits and rule switches as long as
  /// the saved dependency content hash matches. Immediately kills the process
  /// on wall-clock timeout or [cancelToken] cancellation.
  Future<LiveRunOutput> run({
    required LiveEligibilityResult eligibility,
    required String input,
    String? grammarName,
    String? ruleName,
    bool optimized = false,
    bool labeledOnly = false,
    int maxSteps = 100000,
    int maxTraceNodes = 4000,
    int maxProgressPoints = 360,
    int maxDebugSteps = 20000,
    Duration? timeout,
    CancellationToken? cancelToken,
  }) async {
    if (_disposed) {
      throw StateError('LiveRunnerPool has been disposed.');
    }
    if (!eligibility.eligible) {
      throw ArgumentError(
        eligibility.message ?? 'Target is not eligible for Live Mode.',
      );
    }
    final packageConfigRoot = eligibility.packageConfigRoot;
    final packageConfigPath = eligibility.packageConfigPath;
    final instantiationExpr = eligibility.instantiationExpression;
    final libraryPath = eligibility.libraryPath;
    if (packageConfigRoot == null ||
        packageConfigPath == null ||
        instantiationExpr == null ||
        libraryPath == null) {
      throw StateError('Incomplete Live build plan.');
    }

    if (cancelToken?.isCancelled ?? false) {
      throw WorkerCancelledException(cancelToken!.reason ?? 'Cancelled');
    }

    final effectiveTimeout = timeout ?? defaultTimeout;
    final targetKey = _computeTargetKey(
      packageConfigRoot: packageConfigRoot,
      libraryPath: libraryPath,
      factoryKey: eligibility.factoryKey,
      instantiationExpr: instantiationExpr,
      isGrammarTarget: eligibility.isGrammarTarget,
      isImplicitClassTarget: eligibility.isImplicitClassTarget,
      overridesBuild: eligibility.overridesBuild,
      extraImports: eligibility.extraImports,
    );
    final contentHash = _computeContentHash(
      watchedFiles: eligibility.watchedFiles,
      instantiationExpr: instantiationExpr,
      publicRuleNames: eligibility.publicRuleNames,
      publicFieldRuleNames: eligibility.publicFieldRuleNames,
      overridesBuild: eligibility.overridesBuild,
      isImplicitClassTarget: eligibility.isImplicitClassTarget,
      extraImports: eligibility.extraImports,
    );

    final startKey = '$targetKey|$contentHash';
    var reused = false;
    var entry = _runners[targetKey];
    if (entry != null && (!entry.isAlive || entry.contentHash != contentHash)) {
      _runners.remove(targetKey);
      unawaited(entry.dispose());
      entry = null;
    }

    if (entry != null) {
      // Refresh LRU order.
      _runners.remove(targetKey);
      _runners[targetKey] = entry;
      reused = true;
    } else {
      final inFlight = _starting[startKey];
      if (inFlight != null) {
        try {
          final joined = await inFlight;
          if (!_disposed &&
              joined.isAlive &&
              joined.contentHash == contentHash) {
            entry = joined;
            reused = true;
          }
        } catch (_) {
          // If the earlier cold-boot failed (e.g. its caller cancelled), fall
          // through and start a fresh runner unless our own token cancelled.
          if (cancelToken?.isCancelled ?? false) {
            throw WorkerCancelledException(cancelToken!.reason ?? 'Cancelled');
          }
        }
      }
    }

    if (entry == null) {
      if (_disposed) {
        throw StateError('LiveRunnerPool has been disposed.');
      }
      _evictIfNeeded();
      final harnessDir = p.join(
        packageConfigRoot,
        '.dart_tool',
        'petitparser_ide',
      );
      Directory(harnessDir).createSync(recursive: true);
      final gitignore = File(p.join(harnessDir, '.gitignore'));
      if (!gitignore.existsSync()) {
        gitignore.writeAsStringSync('*\n');
      }

      final fileHash = _fnv1a64Hex('$targetKey|$contentHash');
      final seq = ++_harnessSeq;
      final harnessPath = p.join(harnessDir, 'runner_${fileHash}_$seq.dart');
      final hasClassDispatch =
          eligibility.isGrammarTarget || eligibility.isImplicitClassTarget;
      final grammarClassName =
          hasClassDispatch &&
              grammarName != null &&
              !grammarName.startsWith('_')
          ? grammarName
          : (hasClassDispatch && eligibility.targetLabel.isNotEmpty
                ? eligibility.targetLabel.split('.').first
                : null);
      final source = _generateHarnessSource(
        importUri: eligibility.libraryImportUri,
        instantiationExpression: instantiationExpr,
        isGrammarTarget: eligibility.isGrammarTarget,
        isImplicitClassTarget: eligibility.isImplicitClassTarget,
        grammarClassName: grammarClassName,
        hasCustomFactory: eligibility.factoryExpression != null,
        overridesBuild: eligibility.overridesBuild,
        publicRuleNames: eligibility.publicRuleNames,
        publicFieldRuleNames: eligibility.publicFieldRuleNames,
        extraImports: eligibility.extraImports,
        targetBaseName: grammarClassName ?? eligibility.targetLabel,
        defaultRuleName: eligibility.isGrammarTarget
            ? (eligibility.publicRuleNames.contains('start')
                  ? 'start'
                  : eligibility.resolvedRuleName)
            : (eligibility.isImplicitClassTarget
                  ? eligibility.resolvedRuleName
                  : null),
      );
      File(harnessPath).writeAsStringSync(source);

      final startFuture = _WarmRunnerEntry.start(
        dartExecutable: dartExecutable,
        packageConfigPath: packageConfigPath,
        workingDirectory: packageConfigRoot,
        harnessPath: harnessPath,
        contentHash: contentHash,
        idleTimeout: runnerIdleTimeout,
        startupTimeout: effectiveTimeout,
        cancelToken: cancelToken,
        onIdleOrExit: (self) {
          if (identical(_runners[targetKey], self)) {
            _runners.remove(targetKey);
          }
        },
      );
      _starting[startKey] = startFuture;
      try {
        entry = await startFuture;
      } finally {
        if (identical(_starting[startKey], startFuture)) {
          unawaited(_starting.remove(startKey));
        }
      }

      if (_disposed) {
        await entry.dispose(forceKill: true);
        throw StateError('LiveRunnerPool has been disposed.');
      }

      final superseded = _runners[targetKey];
      if (superseded != null && !identical(superseded, entry)) {
        unawaited(superseded.dispose());
      }
      _runners[targetKey] = entry;
    }

    try {
      final response = await entry.sendRun(
        request: {
          'input': input,
          'ruleName': ?ruleName,
          'optimized': optimized,
          'labeledOnly': labeledOnly,
          'maxSteps': maxSteps,
          'maxTraceNodes': maxTraceNodes,
          'maxProgressPoints': maxProgressPoints,
          'maxDebugSteps': maxDebugSteps,
        },
        timeout: effectiveTimeout,
        cancelToken: cancelToken,
      );
      return LiveRunOutput(
        payload: response,
        warmRunnerReused: reused,
        harnessPath: entry.harnessPath,
      );
    } on WorkerCancelledException {
      if (identical(_runners[targetKey], entry)) {
        _runners.remove(targetKey);
      }
      unawaited(entry.dispose(forceKill: true));
      rethrow;
    } on WorkerTimeoutException {
      if (identical(_runners[targetKey], entry)) {
        _runners.remove(targetKey);
      }
      unawaited(entry.dispose(forceKill: true));
      rethrow;
    } catch (_) {
      if (!entry.isAlive && identical(_runners[targetKey], entry)) {
        _runners.remove(targetKey);
      }
      rethrow;
    }
  }

  /// Stops and disposes all warm resident runners and deletes ephemeral harness
  /// scripts.
  Future<void> disposeAll() async {
    final entries = _runners.values.toList(growable: false);
    _runners.clear();
    for (final entry in entries) {
      await entry.dispose();
    }
  }

  /// Disposes the pool permanently.
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await disposeAll();
  }

  void _evictIfNeeded() {
    while (_runners.length >= maxRunners && _runners.isNotEmpty) {
      final oldestKey = _runners.keys.first;
      final oldest = _runners.remove(oldestKey);
      if (oldest != null) {
        unawaited(oldest.dispose());
      }
    }
  }

  static String _computeTargetKey({
    required String packageConfigRoot,
    required String libraryPath,
    required String factoryKey,
    required String instantiationExpr,
    required bool isGrammarTarget,
    required bool isImplicitClassTarget,
    required bool overridesBuild,
    required List<String> extraImports,
  }) =>
      '$packageConfigRoot|$libraryPath|$factoryKey|$instantiationExpr|'
      '$isGrammarTarget|$isImplicitClassTarget|$overridesBuild|'
      '${extraImports.join(';')}';

  static String _computeContentHash({
    required List<String> watchedFiles,
    required String instantiationExpr,
    required List<String> publicRuleNames,
    required List<String> publicFieldRuleNames,
    required bool overridesBuild,
    required bool isImplicitClassTarget,
    required List<String> extraImports,
  }) {
    final buf = StringBuffer()
      ..writeln('v$_templateVersion')
      ..writeln(instantiationExpr)
      ..writeln(overridesBuild)
      ..writeln(isImplicitClassTarget)
      ..writeln(extraImports.join('\n'))
      ..writeln(publicRuleNames.join(','))
      ..writeln(publicFieldRuleNames.join(','));
    for (final path in watchedFiles) {
      final file = File(path);
      buf.write(path);
      buf.write(':');
      if (file.existsSync()) {
        try {
          final bytes = file.readAsBytesSync();
          buf.writeln(_fnv1a64HexBytes(bytes));
        } catch (_) {
          buf.writeln('unreadable');
        }
      } else {
        buf.writeln('missing');
      }
    }
    return _fnv1a64Hex(buf.toString());
  }

  static String _fnv1a64Hex(String input) =>
      _fnv1a64HexBytes(utf8.encode(input));

  static String _fnv1a64HexBytes(List<int> bytes) {
    // Two independent 32-bit FNV-1a lanes for a compact 16-hex-char fingerprint
    // with zero external crypto dependencies and identical behavior on VM/JS.
    var h1 = 0x811c9dc5;
    var h2 = 0x9e3779b9;
    for (final b in bytes) {
      h1 ^= b;
      h1 = (h1 * 0x01000193) & 0xffffffff;
      h2 ^= (b + 0x5a) & 0xff;
      h2 = (h2 * 0x01000193) & 0xffffffff;
    }
    return '${h1.toRadixString(16).padLeft(8, '0')}'
        '${h2.toRadixString(16).padLeft(8, '0')}';
  }
}

/// A single warm resident `dart` child process executing requests sequentially
/// over line-delimited JSON.
final class _WarmRunnerEntry {
  _WarmRunnerEntry._({
    required this.process,
    required this.harnessPath,
    required this.contentHash,
    required this.idleTimeout,
    required this.onIdleOrExit,
  });

  final Process process;
  final String harnessPath;
  final String contentHash;
  final Duration idleTimeout;
  final void Function(_WarmRunnerEntry self) onIdleOrExit;

  static const int _maxStderrChars = 65536;
  final StringBuffer _stderrBuf = StringBuffer();
  final Map<int, Completer<Map<String, Object?>>> _pending = {};
  StreamSubscription<String>? _stdoutSub;
  StreamSubscription<String>? _stderrSub;
  Timer? _idleTimer;
  Future<void> _serialQueue = Future<void>.value();
  int _nextId = 1;
  bool _alive = true;
  bool _disposed = false;

  bool get isAlive => _alive && !_disposed;

  static Future<_WarmRunnerEntry> start({
    required String dartExecutable,
    required String packageConfigPath,
    required String workingDirectory,
    required String harnessPath,
    required String contentHash,
    required Duration idleTimeout,
    required Duration startupTimeout,
    required CancellationToken? cancelToken,
    required void Function(_WarmRunnerEntry self) onIdleOrExit,
  }) async {
    final process = await Process.start(dartExecutable, [
      '--packages=$packageConfigPath',
      harnessPath,
    ], workingDirectory: workingDirectory);

    final entry = _WarmRunnerEntry._(
      process: process,
      harnessPath: harnessPath,
      contentHash: contentHash,
      idleTimeout: idleTimeout,
      onIdleOrExit: onIdleOrExit,
    );

    final readyCompleter = Completer<void>();

    entry._stderrSub = process.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .listen((chunk) {
          if (entry._stderrBuf.length < _maxStderrChars) {
            final remaining = _maxStderrChars - entry._stderrBuf.length;
            entry._stderrBuf.write(
              chunk.length <= remaining ? chunk : chunk.substring(0, remaining),
            );
          }
        });

    entry._stdoutSub = process.stdout
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen((line) {
          if (!line.startsWith(LiveRunnerPool._protocolPrefix)) {
            return;
          }
          final jsonPart = line.substring(
            LiveRunnerPool._protocolPrefix.length,
          );
          try {
            final decoded = jsonDecode(jsonPart);
            if (decoded is! Map) return;
            final map = Map<String, Object?>.from(decoded);
            if (map['ready'] == true) {
              if (!readyCompleter.isCompleted) {
                readyCompleter.complete();
              }
              return;
            }
            final id = map['id'];
            if (id is int) {
              final completer = entry._pending.remove(id);
              if (completer != null && !completer.isCompleted) {
                completer.complete(map);
              }
            }
          } catch (_) {
            // Ignore malformed protocol lines.
          }
        });

    unawaited(
      process.exitCode.then((code) {
        entry._alive = false;
        final errText = entry._stderrBuf.toString().trim();
        final message = errText.isNotEmpty
            ? 'Live runner exited (code $code):\n$errText'
            : 'Live runner exited unexpectedly (code $code).';
        if (!readyCompleter.isCompleted) {
          readyCompleter.completeError(
            LiveRunnerException(message, stderrOutput: errText),
          );
        }
        for (final completer in entry._pending.values.toList(growable: false)) {
          if (!completer.isCompleted) {
            completer.completeError(
              LiveRunnerException(message, stderrOutput: errText),
            );
          }
        }
        entry._pending.clear();
        entry._idleTimer?.cancel();
        onIdleOrExit(entry);
      }),
    );

    if (cancelToken != null) {
      unawaited(
        cancelToken.onCancelled.then((reason) {
          if (!readyCompleter.isCompleted) {
            readyCompleter.completeError(WorkerCancelledException(reason));
          }
        }),
      );
    }
    final startTimer = Timer(startupTimeout, () {
      if (!readyCompleter.isCompleted) {
        readyCompleter.completeError(WorkerTimeoutException(startupTimeout));
      }
    });

    try {
      await readyCompleter.future;
      entry._resetIdleTimer();
      return entry;
    } catch (_) {
      await entry.dispose(forceKill: true);
      rethrow;
    } finally {
      startTimer.cancel();
    }
  }

  Future<Map<String, Object?>> sendRun({
    required Map<String, Object?> request,
    required Duration timeout,
    required CancellationToken? cancelToken,
  }) {
    final completer = Completer<Map<String, Object?>>();
    _serialQueue = _serialQueue.then((_) async {
      if (cancelToken?.isCancelled ?? false) {
        if (!completer.isCompleted) {
          completer.completeError(
            WorkerCancelledException(cancelToken!.reason ?? 'Cancelled'),
          );
        }
        return;
      }
      if (!isAlive) {
        if (!completer.isCompleted) {
          completer.completeError(
            LiveRunnerException('Live runner is no longer running.'),
          );
        }
        return;
      }

      _idleTimer?.cancel();
      final id = _nextId++;
      final responseCompleter = Completer<Map<String, Object?>>();
      _pending[id] = responseCompleter;

      if (cancelToken != null) {
        unawaited(
          cancelToken.onCancelled.then((reason) {
            _pending.remove(id);
            if (!responseCompleter.isCompleted) {
              responseCompleter.completeError(WorkerCancelledException(reason));
            }
          }),
        );
      }
      final reqTimer = Timer(timeout, () {
        _pending.remove(id);
        if (!responseCompleter.isCompleted) {
          responseCompleter.completeError(WorkerTimeoutException(timeout));
        }
      });

      try {
        final wire = jsonEncode({'id': id, ...request});
        process.stdin.writeln(wire);
        await process.stdin.flush();
        final rawResp = await responseCompleter.future;
        if (rawResp['ok'] == true && rawResp['result'] is Map) {
          completer.complete(
            Map<String, Object?>.from(rawResp['result'] as Map),
          );
        } else {
          final errMsg =
              rawResp['error'] as String? ?? 'Live runner returned error.';
          completer.completeError(LiveRunnerException(errMsg));
        }
      } catch (err, st) {
        if (!completer.isCompleted) {
          completer.completeError(err, st);
        }
      } finally {
        reqTimer.cancel();
        _pending.remove(id);
        if (isAlive) {
          _resetIdleTimer();
        }
      }
    });
    return completer.future;
  }

  void _resetIdleTimer() {
    _idleTimer?.cancel();
    if (_disposed || !_alive) return;
    _idleTimer = Timer(idleTimeout, () {
      onIdleOrExit(this);
      unawaited(dispose());
    });
  }

  Future<void> dispose({bool forceKill = false}) async {
    if (_disposed) return;
    _disposed = true;
    _alive = false;
    _idleTimer?.cancel();

    for (final c in _pending.values.toList(growable: false)) {
      if (!c.isCompleted) {
        c.completeError(LiveRunnerException('Live runner was disposed.'));
      }
    }
    _pending.clear();

    if (forceKill) {
      process.kill(ProcessSignal.sigkill);
    } else {
      try {
        process.stdin.writeln('{"shutdown":true}');
        await process.stdin.flush();
        await process.stdin.close();
      } catch (_) {
        // Ignore broken pipe on already-exiting process.
      }
      try {
        await process.exitCode.timeout(const Duration(milliseconds: 400));
      } on TimeoutException {
        process.kill(ProcessSignal.sigkill);
      }
    }

    await _stdoutSub?.cancel();
    await _stderrSub?.cancel();

    try {
      final f = File(harnessPath);
      if (f.existsSync()) {
        f.deleteSync();
      }
    } catch (_) {
      // Best-effort cleanup of ephemeral harness script.
    }
  }
}

/// Generates a self-contained Dart 3.0+ warm resident harness script that
/// imports ONLY `dart:*`, `package:petitparser`, and the user's library.
String _generateHarnessSource({
  required String importUri,
  required String instantiationExpression,
  required bool isGrammarTarget,
  bool isImplicitClassTarget = false,
  required String? grammarClassName,
  required bool hasCustomFactory,
  required bool overridesBuild,
  required List<String> publicRuleNames,
  required List<String> publicFieldRuleNames,
  List<String> extraImports = const [],
  required String targetBaseName,
  required String? defaultRuleName,
}) {
  final parsedFactory = LiveEligibilityChecker.splitFactoryImports(
    instantiationExpression,
  );
  final effectiveExpr = parsedFactory.expression;
  final allExtraImports = <String>[...extraImports, ...parsedFactory.imports];
  final extraImportsBlock = allExtraImports.isEmpty
      ? ''
      : '\n${allExtraImports.join('\n')}\n';
  final escapedUri = _dartSingleQuoted(importUri);
  final escapedBaseName = _dartSingleQuoted(targetBaseName);
  final escapedDefaultRule = defaultRuleName != null
      ? _dartSingleQuoted(defaultRuleName)
      : 'null';
  final hasClassDispatch = isGrammarTarget || isImplicitClassTarget;
  final canDispatchRules =
      (isGrammarTarget ||
          (isImplicitClassTarget &&
              (publicRuleNames.isNotEmpty ||
                  publicFieldRuleNames.isNotEmpty))) &&
      grammarClassName != null &&
      grammarClassName.isNotEmpty &&
      !grammarClassName.startsWith('_');
  final useResolveWithLabels = isImplicitClassTarget || !overridesBuild;
  final defaultCallExpr =
      defaultRuleName != null && publicRuleNames.contains(defaultRuleName)
      ? '_resolveWithLabels(_pp.ref0(def.$defaultRuleName), refLabels)'
      : (defaultRuleName != null &&
                publicFieldRuleNames.contains(defaultRuleName)
            ? '_resolveWithLabels(def.$defaultRuleName, refLabels)'
            : (publicRuleNames.isNotEmpty
                  ? '_resolveWithLabels(_pp.ref0(def.${publicRuleNames.first}), refLabels)'
                  : (publicFieldRuleNames.isNotEmpty
                        ? '_resolveWithLabels(def.${publicFieldRuleNames.first}, refLabels)'
                        : 'def.build()')));

  final refLabelsEntries = StringBuffer();
  final ruleSwitchCases = StringBuffer();
  if (canDispatchRules) {
    for (final rule in publicRuleNames) {
      final escapedRule = _dartSingleQuoted(rule);
      refLabelsEntries.writeln(
        '    _registerRefLabel(refLabels, def.$rule, $escapedRule);',
      );
      if (useResolveWithLabels) {
        ruleSwitchCases.writeln(
          '      case $escapedRule: return _resolveWithLabels(_pp.ref0(def.$rule), refLabels);',
        );
      } else if (rule == 'start') {
        ruleSwitchCases.writeln('      case $escapedRule: return def.build();');
      } else {
        ruleSwitchCases.writeln(
          '      case $escapedRule: return def.buildFrom(_pp.ref0(def.$rule));',
        );
      }
    }
    for (final field in publicFieldRuleNames) {
      final escapedField = _dartSingleQuoted(field);
      if (useResolveWithLabels) {
        ruleSwitchCases.writeln(
          '      case $escapedField: return _resolveWithLabels(def.$field, refLabels);',
        );
      } else {
        ruleSwitchCases.writeln(
          '      case $escapedField: return def.buildFrom(def.$field);',
        );
      }
    }
  }

  final buildTargetCode = StringBuffer();
  if (canDispatchRules && !hasCustomFactory) {
    buildTargetCode.writeln('  final _target = ($effectiveExpr);');
    buildTargetCode.writeln(
      '  _pp.Parser<dynamic> buildParser(String? ruleName) {',
    );
    buildTargetCode.writeln('    final def = _target;');
    if (useResolveWithLabels) {
      buildTargetCode.writeln(
        '    final refLabels = <_pp.Parser<dynamic>, String>{};',
      );
      buildTargetCode.write(refLabelsEntries);
    }
    buildTargetCode.writeln('    if (ruleName == null || ruleName.isEmpty) {');
    if (isImplicitClassTarget) {
      buildTargetCode.writeln('      return $defaultCallExpr;');
    } else if (!overridesBuild && publicRuleNames.contains('start')) {
      buildTargetCode.writeln(
        '      return _resolveWithLabels(_pp.ref0(def.start), refLabels);',
      );
    } else {
      buildTargetCode.writeln('      return def.build();');
    }
    buildTargetCode.writeln('    }');
    buildTargetCode.writeln('    switch (ruleName) {');
    buildTargetCode.write(ruleSwitchCases);
    buildTargetCode.writeln('      default:');
    buildTargetCode.writeln(
      "        throw ArgumentError('Parser \"\$ruleName\" is not a public zero-arg parser on $grammarClassName.');",
    );
    buildTargetCode.writeln('    }');
    buildTargetCode.writeln('  }');
  } else {
    buildTargetCode.writeln('  final Object? _target = ($effectiveExpr);');
    buildTargetCode.writeln(
      '  _pp.Parser<dynamic> buildParser(String? ruleName) {',
    );
    buildTargetCode.writeln('    final t = _target;');
    buildTargetCode.writeln('    if (t is _pp.Parser<dynamic>) {');
    buildTargetCode.writeln('      try {');
    buildTargetCode.writeln('        return _pp.resolve(t);');
    buildTargetCode.writeln('      } on StateError {');
    buildTargetCode.writeln('        return t;');
    buildTargetCode.writeln('      }');
    buildTargetCode.writeln('    }');
    if (canDispatchRules) {
      buildTargetCode.writeln('    if (t is $grammarClassName) {');
      buildTargetCode.writeln('      final def = t;');
      if (useResolveWithLabels) {
        buildTargetCode.writeln(
          '      final refLabels = <_pp.Parser<dynamic>, String>{};',
        );
        buildTargetCode.write(refLabelsEntries);
      }
      buildTargetCode.writeln(
        '      if (ruleName == null || ruleName.isEmpty) {',
      );
      if (isImplicitClassTarget) {
        buildTargetCode.writeln('        return $defaultCallExpr;');
      } else if (!overridesBuild && publicRuleNames.contains('start')) {
        buildTargetCode.writeln(
          '        return _resolveWithLabels(_pp.ref0(def.start), refLabels);',
        );
      } else {
        buildTargetCode.writeln('        return def.build();');
      }
      buildTargetCode.writeln('      }');
      buildTargetCode.writeln('      switch (ruleName) {');
      buildTargetCode.write(ruleSwitchCases);
      buildTargetCode.writeln('        default:');
      buildTargetCode.writeln(
        "          throw ArgumentError('Parser \"\$ruleName\" is not a public zero-arg parser on $grammarClassName.');",
      );
      buildTargetCode.writeln('      }');
      buildTargetCode.writeln('    }');
    }
    buildTargetCode.writeln('    if (t is _pp.GrammarDefinition<dynamic>) {');
    buildTargetCode.writeln('      return t.build();');
    buildTargetCode.writeln('    }');
    buildTargetCode.writeln(
      "    throw StateError('Live target must evaluate to a GrammarDefinition or Parser, got \${t.runtimeType}.');",
    );
    buildTargetCode.writeln('  }');
  }

  return '''
// GENERATED EPHEMERAL LIVE RUNNER — DO NOT COMMIT
// Located under .dart_tool/petitparser_ide/ and managed by petitparser_ide_server.
// ignore_for_file: unused_import, avoid_print, unnecessary_cast, undefined_hidden_name

import 'dart:async' as _pp_async;
import 'dart:convert' as _pp_convert;
import 'dart:io' as _pp_io;
import 'dart:mirrors' as _pp_mirrors;
import 'dart:math' as _pp_math;

import 'package:petitparser/petitparser.dart' as _pp;
import 'package:petitparser/reflection.dart' as _pp_ref;

import $escapedUri hide main;$extraImportsBlock
const String _ppPrefix = '${LiveRunnerPool._protocolPrefix}';
const String _ppTargetBaseName = $escapedBaseName;
const String? _ppDefaultRuleName = $escapedDefaultRule;
const bool _ppIsGrammarTarget = $hasClassDispatch;

Future<void> main() async {
$buildTargetCode

  final compiledCache = <String, _CompiledLiveTarget>{};

  _ppEmit(<String, Object?>{'ready': true});

  await for (final line
      in _pp_io.stdin
          .transform(_pp_convert.utf8.decoder)
          .transform(const _pp_convert.LineSplitter())) {
    if (line.trim().isEmpty) continue;
    Map<String, Object?> req;
    try {
      final decoded = _pp_convert.jsonDecode(line);
      if (decoded is! Map) continue;
      req = Map<String, Object?>.from(decoded);
    } catch (_) {
      continue;
    }

    if (req['shutdown'] == true) {
      break;
    }

    final id = req['id'];
    if (id is! int) continue;

    final printedLines = <String>[];
    try {
      final result = _pp_async.runZoned(
        () {
          final input = req['input'] as String? ?? '';
          final ruleName = req['ruleName'] as String?;
          final optimized = req['optimized'] as bool? ?? false;
          final labeledOnly = req['labeledOnly'] as bool? ?? false;
          final maxSteps = req['maxSteps'] as int? ?? 100000;
          final maxTraceNodes = req['maxTraceNodes'] as int? ?? 4000;
          final maxProgressPoints = req['maxProgressPoints'] as int? ?? 360;
          final maxDebugSteps = req['maxDebugSteps'] as int? ?? 20000;

          final effectiveRule =
              (ruleName != null && ruleName.isNotEmpty)
                  ? ruleName
                  : _ppDefaultRuleName;
          final cacheKey = '\${effectiveRule ?? ''}|\$optimized|\$labeledOnly';
          final compiled = compiledCache.putIfAbsent(cacheKey, () {
            final built = buildParser(effectiveRule);
            final label = _ppIsGrammarTarget &&
                    effectiveRule != null &&
                    effectiveRule.isNotEmpty
                ? '\$_ppTargetBaseName.\$effectiveRule'
                : _ppTargetBaseName;
            return _compileLiveTarget(
              built,
              targetLabel: label,
              optimized: optimized,
              labeledOnly: labeledOnly,
            );
          });

          return compiled.run(
            input,
            maxSteps: maxSteps,
            maxTraceNodes: maxTraceNodes,
            maxProgressPoints: maxProgressPoints,
            maxDebugSteps: maxDebugSteps,
            printedLines: printedLines,
          );
        },
        zoneSpecification: _pp_async.ZoneSpecification(
          print: (self, parent, zone, msg) {
            if (printedLines.length < 200) {
              printedLines.add(msg);
            }
          },
        ),
      );
      _ppEmit(<String, Object?>{'id': id, 'ok': true, 'result': result});
    } catch (err, st) {
      _ppEmit(<String, Object?>{
        'id': id,
        'ok': false,
        'error': '\$err\\n\${st.toString().split('\\n').take(6).join('\\n')}',
      });
    }
  }
}

void _ppEmit(Map<String, Object?> payload) {
  _pp_io.stdout.writeln('\$_ppPrefix\${_pp_convert.jsonEncode(payload)}');
}

// ---------------------------------------------------------------------------
// Label-preserving ResolvableParser resolver (100% public PetitParser API)
// ---------------------------------------------------------------------------

void _registerRefLabel<R>(
  Map<_pp.Parser<dynamic>, String> map,
  _pp.Parser<R> Function() fn,
  String label,
) {
  map[_pp.ref0<R>(fn)] = label;
  map[_pp.ref0<dynamic>(fn)] = label;
  map[_pp.ref0<Object?>(fn)] = label;
}

_pp.Parser<R> _resolveWithLabels<R>(
  _pp.Parser<R> root,
  Map<_pp.Parser<dynamic>, String> refLabels,
) {
  final mapping = <_pp.ResolvableParser<dynamic>, _pp.Parser<dynamic>>{};
  final resolvedRoot = _dereferenceWithLabels<R>(root, mapping, refLabels);
  final todo = <_pp.Parser<dynamic>>[resolvedRoot];
  final seen = Set<_pp.Parser<dynamic>>.identity()..add(resolvedRoot);
  final replacements = <(_pp.Parser<dynamic>, _pp.Parser<dynamic>, _pp.Parser<dynamic>)>[];

  while (todo.isNotEmpty) {
    final parent = todo.removeLast();
    for (var child in parent.children) {
      if (child is _pp.ResolvableParser<dynamic>) {
        final referenced = child.captureResultGeneric(
          <T>(_pp.Parser<T> p) => _dereferenceWithLabels<T>(p, mapping, refLabels),
        );
        replacements.add((parent, child, referenced));
        child = referenced;
      }
      if (seen.add(child)) {
        todo.add(child);
      }
    }
  }
  for (final item in replacements) {
    item.\$1.replace(item.\$2, item.\$3);
  }
  return resolvedRoot;
}

_pp.Parser<R> _dereferenceWithLabels<R>(
  _pp.Parser<R> parser,
  Map<_pp.ResolvableParser<dynamic>, _pp.Parser<dynamic>> mapping,
  Map<_pp.Parser<dynamic>, String> refLabels,
) {
  if (parser is! _pp.ResolvableParser<R>) return parser;
  final cached = mapping[parser];
  if (cached != null) return cached as _pp.Parser<R>;

  final references = <_pp.ResolvableParser<R>>[];
  final seenRefs = <_pp.ResolvableParser<R>>{};
  var current = parser as _pp.Parser<R>;
  while (current is _pp.ResolvableParser<R>) {
    final resolved = mapping[current];
    if (resolved != null) {
      current = resolved as _pp.Parser<R>;
      break;
    }
    if (!seenRefs.add(current)) {
      throw StateError('Recursive references detected: \$seenRefs');
    }
    references.add(current);
    current = current.resolve();
  }

  var resolved = current;
  for (var i = references.length - 1; i >= 0; i--) {
    final ref = references[i];
    final refLabel = refLabels[ref];
    if (refLabel != null) {
      final Object existing = resolved;
      final alreadyLabeled =
          existing is _pp.LabeledParser<dynamic> && existing.label == refLabel;
      if (!alreadyLabeled) {
        resolved =
            resolved.captureResultGeneric(
                  <T>(_pp.Parser<T> p) => p.labeled(refLabel),
                )
                as _pp.Parser<R>;
      }
    }
    mapping[ref] = resolved;
  }
  return resolved;
}

// ---------------------------------------------------------------------------
// Label-preserving optimizer wrapper
// ---------------------------------------------------------------------------

final class _KeepLabelOptimizeRule extends _pp_ref.OptimizeRule {
  const _KeepLabelOptimizeRule(this.inner);

  final _pp_ref.OptimizeRule inner;

  @override
  void run<R>(
    _pp_ref.Analyzer analyzer,
    _pp.Parser<R> parser,
    _pp_ref.ReplaceParser<R> replace,
  ) {
    inner.run<R>(analyzer, parser, (source, target) {
      if (source is _pp.LabeledParser) return;
      replace(source, target);
    });
  }
}

// ---------------------------------------------------------------------------
// Live compilation, Analyzer(liveParser) reflection, and fused instrumentation
// ---------------------------------------------------------------------------

final class _StepBudgetExceeded implements Exception {
  const _StepBudgetExceeded();
}

final class _NodeMeta {
  const _NodeMeta({
    required this.id,
    required this.label,
    required this.ruleName,
    required this.isRule,
    required this.isLeaf,
    required this.isTracked,
  });

  final int id;
  final String label;
  final String? ruleName;
  final bool isRule;
  final bool isLeaf;
  final bool isTracked;
}

final class _SessionSlot {
  _LiveSession? active;
}

final class _CompiledLiveTarget {
  _CompiledLiveTarget({
    required this.targetLabel,
    required this.cleanTarget,
    required this.instrumentedTarget,
    required this.optimized,
    required this.labeledOnly,
    required this.hasLabeledParsers,
    required this.fatalErrors,
    required this.liveReflection,
    required this.metaById,
    required this.sessionSlot,
  });

  final String targetLabel;
  final _pp.Parser<dynamic> cleanTarget;
  final _pp.Parser<dynamic> instrumentedTarget;
  final bool optimized;
  final bool labeledOnly;
  final bool hasLabeledParsers;
  final List<Map<String, Object?>> fatalErrors;
  final Map<String, Object?> liveReflection;
  final List<_NodeMeta> metaById;
  final _SessionSlot sessionSlot;

  Map<String, Object?> run(
    String input, {
    required int maxSteps,
    required int maxTraceNodes,
    required int maxProgressPoints,
    required int maxDebugSteps,
    required List<String> printedLines,
  }) {
    if (fatalErrors.isNotEmpty) {
      return <String, Object?>{
        'targetLabel': targetLabel,
        'inputLength': input.length,
        'isSuccess': false,
        'isFullMatch': false,
        'matchedPosition': 0,
        'trailingLength': 0,
        'failureMessage': fatalErrors.first['message'],
        'abortedByStepBudget': false,
        'totalSteps': 0,
        'optimized': optimized,
        'labeledOnly': labeledOnly,
        'hasLabeledParsers': hasLabeledParsers,
        'hasOpaque': false,
        'skippedActionKinds': const <String>[],
        'fatalErrors': fatalErrors,
        'trace': const <Object?>[],
        'traceTruncated': false,
        'diagnose': const <Object?>[],
        'profile': const <Object?>[],
        'backtrackHotspots': const <Object?>[],
        'heatmap': const <Object?>[],
        'progress': const <Object?>[],
        'debugSteps': const <Object?>[],
        'debugStepsTruncated': false,
        'printedLines': printedLines,
        'liveReflection': liveReflection,
      };
    }

    final session = _LiveSession(
      input: input,
      maxSteps: maxSteps,
      maxTraceNodes: maxTraceNodes,
      maxDebugSteps: maxDebugSteps,
      metaById: metaById,
      labeledOnly: labeledOnly,
    );
    sessionSlot.active = session;

    _pp.Result<dynamic>? instrumentedResult;
    var aborted = false;
    String? runtimeError;
    try {
      session.stopwatch.start();
      instrumentedResult = instrumentedTarget.parse(input);
    } on _StepBudgetExceeded {
      aborted = true;
    } catch (err) {
      runtimeError = '\$err';
    } finally {
      session.stopwatch.stop();
      session.unwindAborted();
      sessionSlot.active = null;
    }

    int? cleanDurationMicros;
    _pp.Result<dynamic>? finalResult = instrumentedResult;
    if (!aborted && runtimeError == null) {
      try {
        final cleanWatch = Stopwatch()..start();
        finalResult = _pp_async.runZoned(
          () => cleanTarget.parse(input),
          zoneSpecification: _pp_async.ZoneSpecification(
            print: (self, parent, zone, msg) {},
          ),
        );
        cleanWatch.stop();
        cleanDurationMicros = cleanWatch.elapsedMicroseconds;
      } catch (err) {
        runtimeError = '\$err';
      }
    }

    final isSuccess = !aborted && runtimeError == null && finalResult is _pp.Success;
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

    if (runtimeError != null) {
      failureMessage = 'Runtime exception: \$runtimeError';
      failurePosition = session.farthestFailurePosition ?? session.lastPosition;
      final loc = _lineAndColumn(input, failurePosition);
      failureLine = loc.\$1;
      failureColumn = loc.\$2;
    } else if (aborted) {
      failureMessage =
          'Execution aborted after reaching step budget (\$maxSteps steps).';
      failurePosition = session.farthestFailurePosition ?? session.lastPosition;
      final loc = _lineAndColumn(input, failurePosition);
      failureLine = loc.\$1;
      failureColumn = loc.\$2;
    } else if (finalResult is _pp.Success) {
      final val = finalResult.value;
      valueType = val.runtimeType.toString();
      valuePreview = _truncate(_safeToString(val), 20000);
      valueTree = _buildValueTree(val);
    } else if (finalResult is _pp.Failure) {
      failureMessage = finalResult.message;
      failurePosition = finalResult.position;
      final loc = _lineAndColumn(input, finalResult.position);
      failureLine = loc.\$1;
      failureColumn = loc.\$2;
    }

    final progress = _downsampleProgress(session.rawProgress, maxProgressPoints);

    return <String, Object?>{
      'targetLabel': targetLabel,
      'inputLength': input.length,
      'isSuccess': isSuccess,
      'isFullMatch': isFullMatch,
      'matchedPosition': matchedPosition,
      'trailingLength': trailingLength,
      if (valuePreview != null) 'valuePreview': valuePreview,
      if (valueType != null) 'valueType': valueType,
      if (valueTree != null) 'valueTree': valueTree,
      if (runtimeError != null) 'runtimeError': runtimeError,
      if (failureMessage != null) 'failureMessage': failureMessage,
      if (failurePosition != null) 'failurePosition': failurePosition,
      if (failureLine != null) 'failureLine': failureLine,
      if (failureColumn != null) 'failureColumn': failureColumn,
      'abortedByStepBudget': aborted,
      'totalSteps': session.steps,
      'optimized': optimized,
      'labeledOnly': labeledOnly,
      'hasLabeledParsers': hasLabeledParsers,
      'hasOpaque': false,
      'skippedActionKinds': const <String>[],
      if (cleanDurationMicros != null) 'durationMicros': cleanDurationMicros,
      'fatalErrors': const <Object?>[],
      'trace': session.buildTrace(),
      'traceTruncated': session.traceTruncated,
      if (session.farthestFailurePosition != null)
        'farthestFailurePosition': session.farthestFailurePosition,
      'diagnose': session.buildDiagnose(),
      'profile': session.buildProfile(),
      'backtrackHotspots': session.buildBacktrackHotspots(),
      'heatmap': session.buildHeatmap(),
      'progress': progress,
      'debugSteps': session.debugSteps,
      'debugStepsTruncated': session.debugStepsTruncated,
      'printedLines': printedLines,
      'liveReflection': liveReflection,
    };
  }
}

_CompiledLiveTarget _compileLiveTarget(
  _pp.Parser<dynamic> root, {
  required String targetLabel,
  required bool optimized,
  required bool labeledOnly,
}) {
  var cleanRoot = root;
  if (optimized) {
    final cloned = _pp_ref.transformParser(
      root,
      <R>(_pp.Parser<R> p) => p,
    );
    final rules = <_pp_ref.OptimizeRule>[
      for (final r in _pp_ref.allOptimizerRules) _KeepLabelOptimizeRule(r),
    ];
    cleanRoot = _pp_ref.optimize(cloned, rules: rules);
  }

  final analyzer = _pp_ref.Analyzer(cleanRoot);
  final fatalErrors = _detectFatalErrors(analyzer);
  final liveReflection = _computeLiveReflection(analyzer, cleanRoot);

  var hasAnyLabel = false;
  for (final node in analyzer.parsers) {
    if (node is _pp.LabeledParser) {
      hasAnyLabel = true;
      break;
    }
  }
  final effectiveLabeledOnly = labeledOnly && hasAnyLabel;

  final metaById = <_NodeMeta>[];
  final sessionSlot = _SessionSlot();
  final _pp.Parser<dynamic> instrumented;

  if (fatalErrors.isNotEmpty) {
    instrumented = cleanRoot;
  } else {
    final originals = _pp_ref.allParser(cleanRoot).toList(growable: false);
    var idx = 0;
    instrumented = _pp_ref.transformParser(cleanRoot, <R>(_pp.Parser<R> copied) {
      final original = originals[idx++];
      final isRule = original is _pp.LabeledParser;
      final isLeaf = original.children.isEmpty;
      final isTracked = effectiveLabeledOnly ? isRule : true;
      if (!isTracked && !isLeaf) return copied;

      final id = metaById.length;
      final ruleName = isRule ? original.label : null;
      final label = isRule ? original.label : _describeParser(original);
      metaById.add(
        _NodeMeta(
          id: id,
          label: label,
          ruleName: ruleName,
          isRule: isRule,
          isLeaf: isLeaf,
          isTracked: isTracked,
        ),
      );
      return _wrapWithSession<R>(copied, id, sessionSlot);
    });
  }

  return _CompiledLiveTarget(
    targetLabel: targetLabel,
    cleanTarget: cleanRoot,
    instrumentedTarget: instrumented,
    optimized: optimized,
    labeledOnly: effectiveLabeledOnly,
    hasLabeledParsers: hasAnyLabel,
    fatalErrors: fatalErrors,
    liveReflection: liveReflection,
    metaById: metaById,
    sessionSlot: sessionSlot,
  );
}

_pp.Parser<R> _wrapWithSession<R>(
  _pp.Parser<R> parser,
  int id,
  _SessionSlot slot,
) => parser.callCC<R>((continuation, context) {
  final session = slot.active;
  if (session == null) return continuation(context);
  return session.invoke<R>(id, context, continuation);
});

List<Map<String, Object?>> _detectFatalErrors(_pp_ref.Analyzer analyzer) {
  final errors = <Map<String, Object?>>[];
  final reportedCycles = <String>{};
  final reportedRepeaters = Set<_pp.Parser<dynamic>>.identity();

  for (final node in analyzer.parsers) {
    final cycle = analyzer.cycleSet(node);
    if (cycle.isNotEmpty) {
      final ruleNames = <String>[
        for (final p in cycle)
          if (p is _pp.LabeledParser) p.label,
      ];
      final sig = ruleNames.isEmpty
          ? 'anon:\${identityHashCode(cycle.first)}'
          : (ruleNames.toSet().toList()..sort()).join('->');
      if (reportedCycles.add(sig)) {
        final chain = ruleNames.isEmpty
            ? 'direct/indirect left recursion'
            : '\${ruleNames.join(' -> ')} -> \${ruleNames.first}';
        errors.add(<String, Object?>{
          'kind': 'left_recursion',
          'message':
              'Execution blocked: left recursion detected (\$chain). '
              'Parsing would overflow the call stack.',
          if (ruleNames.isNotEmpty) 'owningRule': ruleNames.first,
        });
      }
    }

    if (node is _pp.SeparatedRepeatingParser) {
      if (node.max == _pp.unbounded &&
          analyzer.isNullable(node.delegate) &&
          analyzer.isNullable(node.separator) &&
          reportedRepeaters.add(node)) {
        errors.add(<String, Object?>{
          'kind': 'nullable_repeater',
          'message':
              'Execution blocked: separated repeating parser has both a '
              'nullable delegate and a nullable separator and would loop '
              'infinitely.',
        });
      }
    } else if (node is _pp.RepeatingParser &&
        node.max == _pp.unbounded &&
        analyzer.isNullable(node.delegate) &&
        reportedRepeaters.add(node)) {
      errors.add(<String, Object?>{
        'kind': 'nullable_repeater',
        'message':
            'Execution blocked: repeating parser wraps a nullable delegate '
            'and would loop infinitely.',
      });
    } else if (node is _pp.TrimmingParser &&
        (analyzer.isNullable(node.left) || analyzer.isNullable(node.right)) &&
        reportedRepeaters.add(node)) {
      errors.add(<String, Object?>{
        'kind': 'nullable_repeater',
        'message':
            'Execution blocked: trim() uses a nullable trimmer and would '
            'loop infinitely.',
      });
    }
  }
  return errors;
}

Map<String, Object?> _computeLiveReflection(
  _pp_ref.Analyzer analyzer,
  _pp.Parser<dynamic> root,
) {
  final firstSet = <String>{};
  for (final p in analyzer.firstSet(root)) {
    firstSet.add(p is _pp.EpsilonParser ? 'ε' : _describeParser(p));
  }
  final followSet = <String>{};
  for (final p in analyzer.followSet(root)) {
    followSet.add(p is _pp.EpsilonParser ? 'ε' : _describeParser(p));
  }

  var cyclicNodes = 0;
  for (final p in analyzer.parsers) {
    if (analyzer.cycleSet(p).isNotEmpty) cyclicNodes++;
  }

  final issues = _pp_ref.linter(root, excludedTypes: const {});
  issues.sort((a, b) => b.type.index.compareTo(a.type.index));

  return <String, Object?>{
    'nodeCount': analyzer.parsers.length,
    'isRootNullable': analyzer.isNullable(root),
    'cycleCount': cyclicNodes,
    'firstSet': (firstSet.toList()..sort()).take(40).toList(),
    'followSet': (followSet.toList()..sort()).take(40).toList(),
    'linterIssues': [
      for (final issue in issues.take(50))
        <String, Object?>{
          'type': issue.type.name,
          'title': issue.title,
          'description': issue.description,
        },
    ],
  };
}

// ---------------------------------------------------------------------------
// Fused single-pass session (Trace, Diagnose, Profile, Backtrack, Progress)
// ---------------------------------------------------------------------------

final class _MutableTrace {
  _MutableTrace({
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
  final List<_MutableTrace> children = [];

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'label': meta.label,
    if (meta.ruleName != null) 'ruleName': meta.ruleName,
    'isRule': meta.isRule,
    'startPosition': startPosition,
    'endPosition': endPosition,
    'isSuccess': isSuccess,
    'durationMicros': durationMicros,
    if (failureMessage != null) 'failureMessage': failureMessage,
    if (valuePreview != null) 'valuePreview': valuePreview,
    if (aborted) 'aborted': true,
    if (children.isNotEmpty)
      'children': [for (final c in children) c.toJson()],
  };
}

final class _ProfileAcc {
  _ProfileAcc(this.meta);

  final _NodeMeta meta;
  int invocations = 0;
  int successes = 0;
  int failures = 0;
  int inclusiveMicros = 0;
  int activeDepth = 0;
  int outerStartMicros = 0;
  final Map<int, int> visitsByOffset = {};
}

final class _LiveSession {
  _LiveSession({
    required this.input,
    required this.maxSteps,
    required this.maxTraceNodes,
    required this.maxDebugSteps,
    required this.metaById,
    required this.labeledOnly,
  }) : _profiles = List<_ProfileAcc?>.filled(metaById.length, null),
       _offsetRedundant = List<int>.filled(input.length + 1, 0);

  final String input;
  final int maxSteps;
  final int maxTraceNodes;
  final int maxDebugSteps;
  final List<_NodeMeta> metaById;
  final bool labeledOnly;

  final Stopwatch stopwatch = Stopwatch();
  final List<_ProfileAcc?> _profiles;
  final List<int> _offsetRedundant;
  final List<_MutableTrace> _rootTraces = [];
  final List<_MutableTrace> _traceStack = [];
  final List<String> _ruleStack = [];
  final List<Map<String, Object?>> rawProgress = [];
  final List<Map<String, Object?>> debugSteps = [];

  int steps = 0;
  int lastPosition = 0;
  int _traceCount = 0;
  bool traceTruncated = false;
  bool debugStepsTruncated = false;

  int? farthestFailurePosition;
  final List<Map<String, Object?>> _farthestFailures = [];
  final Set<String> _farthestDedup = {};

  void _recordDebugStep({
    required _NodeMeta meta,
    required int? traceId,
    required String phase,
    required int startPosition,
    required int endPosition,
    required int position,
    required String outcome,
    required int visitCount,
    int? durationMicros,
    String? valuePreview,
    String? failureMessage,
  }) {
    if (maxDebugSteps <= 0) return;
    if (debugSteps.length >= maxDebugSteps) {
      debugStepsTruncated = true;
      return;
    }
    debugSteps.add(<String, Object?>{
      'index': debugSteps.length,
      'step': steps,
      if (traceId != null) 'traceId': traceId,
      'phase': phase,
      'label': meta.label,
      if (meta.ruleName != null) 'ruleName': meta.ruleName,
      'isRule': meta.isRule,
      'startPosition': startPosition,
      'endPosition': endPosition,
      'position': position,
      'outcome': outcome,
      'ruleStack': List<String>.of(_ruleStack),
      'visitCount': visitCount,
      if (durationMicros != null) 'durationMicros': durationMicros,
      if (valuePreview != null) 'valuePreview': valuePreview,
      if (failureMessage != null) 'failureMessage': failureMessage,
    });
  }

  _pp.Result<R> invoke<R>(
    int id,
    _pp.Context context,
    _pp.ContinuationFunction<R> continuation,
  ) {
    steps++;
    lastPosition = context.position;
    if (steps > maxSteps) {
      throw const _StepBudgetExceeded();
    }

    final meta = metaById[id];
    final startPos = context.position;
    final startMicros = stopwatch.elapsedMicroseconds;

    _ProfileAcc? acc;
    var visitCount = 1;
    if (meta.isTracked) {
      acc = _profiles[id] ??= _ProfileAcc(meta);
      acc.invocations++;
      if (acc.activeDepth == 0) {
        acc.outerStartMicros = startMicros;
      }
      acc.activeDepth++;
      visitCount = (acc.visitsByOffset[startPos] ?? 0) + 1;
      acc.visitsByOffset[startPos] = visitCount;
      if (visitCount > 1 && startPos < _offsetRedundant.length) {
        _offsetRedundant[startPos]++;
      }
    }

    if (meta.isRule) {
      _ruleStack.add(meta.label);
    }

    _MutableTrace? traceNode;
    if (meta.isTracked) {
      if (_traceCount < maxTraceNodes) {
        traceNode = _MutableTrace(
          id: ++_traceCount,
          meta: meta,
          startPosition: startPos,
          startMicros: startMicros,
        );
        if (_traceStack.isEmpty) {
          _rootTraces.add(traceNode);
        } else {
          _traceStack.last.children.add(traceNode);
        }
        _traceStack.add(traceNode);
      } else {
        traceTruncated = true;
      }
      _recordDebugStep(
        meta: meta,
        traceId: traceNode?.id,
        phase: 'enter',
        startPosition: startPos,
        endPosition: startPos,
        position: startPos,
        outcome: 'pending',
        visitCount: visitCount,
      );
    }

    try {
      final result = continuation(context);
      final endMicros = stopwatch.elapsedMicroseconds;
      final durationUs = endMicros - startMicros;
      final endPos = result.position;
      lastPosition = endPos;

      if (acc != null) {
        if (result is _pp.Success) {
          acc.successes++;
        } else {
          acc.failures++;
        }
        acc.activeDepth--;
        if (acc.activeDepth == 0) {
          acc.inclusiveMicros += endMicros - acc.outerStartMicros;
        }
      }

      String? preview;
      String? failMsg;
      if (result is _pp.Success) {
        preview = _truncate(_safeToString(result.value), 120);
      } else if (result is _pp.Failure) {
        failMsg = result.message;
      }

      if (traceNode != null) {
        traceNode.endPosition = endPos;
        traceNode.durationMicros = durationUs;
        traceNode.isSuccess = result is _pp.Success;
        traceNode.valuePreview = preview;
        traceNode.failureMessage = failMsg;
        _traceStack.removeLast();
      }

      if (meta.isTracked) {
        _recordDebugStep(
          meta: meta,
          traceId: traceNode?.id,
          phase: 'exit',
          startPosition: startPos,
          endPosition: endPos,
          position: endPos,
          outcome: result is _pp.Success ? 'success' : 'failure',
          visitCount: visitCount,
          durationMicros: durationUs,
          valuePreview: preview,
          failureMessage: failMsg,
        );
        rawProgress.add(<String, Object?>{
          'step': steps,
          'position': endPos,
          'isSuccess': result is _pp.Success,
          'ruleLabel': meta.label,
        });
      }

      if (result is _pp.Failure && meta.isLeaf) {
        _recordLeafFailure(result, meta);
      }

      if (meta.isRule) {
        _ruleStack.removeLast();
      }

      return result;
    } catch (e) {
      final endMicros = stopwatch.elapsedMicroseconds;
      if (meta.isTracked) {
        _recordDebugStep(
          meta: meta,
          traceId: traceNode?.id,
          phase: 'exit',
          startPosition: startPos,
          endPosition: lastPosition,
          position: lastPosition,
          outcome: 'aborted',
          visitCount: visitCount,
          durationMicros: endMicros - startMicros,
          failureMessage: e is _StepBudgetExceeded
              ? null
              : _truncate(_safeToString(e), 120),
        );
      }
      if (acc != null && acc.activeDepth > 0) {
        acc.activeDepth--;
        if (acc.activeDepth == 0) {
          acc.inclusiveMicros += endMicros - acc.outerStartMicros;
        }
      }
      if (meta.isRule && _ruleStack.isNotEmpty) {
        _ruleStack.removeLast();
      }
      rethrow;
    }
  }

  void unwindAborted() {
    final now = stopwatch.elapsedMicroseconds;
    while (_traceStack.isNotEmpty) {
      final open = _traceStack.removeLast();
      open.aborted = true;
      open.endPosition = lastPosition;
      open.durationMicros = now - open.startMicros;
    }
  }

  void _recordLeafFailure(_pp.Failure failure, _NodeMeta meta) {
    final pos = failure.position;
    final best = farthestFailurePosition;
    if (best != null && pos < best) return;
    if (best == null || pos > best) {
      farthestFailurePosition = pos;
      _farthestFailures.clear();
      _farthestDedup.clear();
    }
    if (_farthestFailures.length >= 32) return;
    final stackCopy = List<String>.of(_ruleStack);
    final key = '\$pos|\${failure.message}|\${meta.label}|\${stackCopy.join('>')}';
    if (!_farthestDedup.add(key)) return;
    final loc = _lineAndColumn(input, pos);
    _farthestFailures.add(<String, Object?>{
      'position': pos,
      'line': loc.\$1,
      'column': loc.\$2,
      'message': failure.message,
      'parserLabel': meta.label,
      'ruleStack': stackCopy,
    });
  }

  List<Map<String, Object?>> buildTrace() => [
    for (final node in _rootTraces) node.toJson(),
  ];

  List<Map<String, Object?>> buildDiagnose() => _farthestFailures;

  List<Map<String, Object?>> buildProfile() {
    final entries = <_ProfileAcc>[
      for (final acc in _profiles)
        if (acc != null) acc,
    ]..sort((a, b) => b.inclusiveMicros.compareTo(a.inclusiveMicros));
    return [
      for (final a in entries)
        <String, Object?>{
          'label': a.meta.label,
          if (a.meta.ruleName != null) 'ruleName': a.meta.ruleName,
          'invocations': a.invocations,
          'successes': a.successes,
          'failures': a.failures,
          'inclusiveMicros': a.inclusiveMicros,
        },
    ];
  }

  List<Map<String, Object?>> buildBacktrackHotspots() {
    final hotspots = <Map<String, Object?>>[];
    for (final acc in _profiles) {
      if (acc == null) continue;
      var redundant = 0;
      var maxVisits = 0;
      var worstOffset = 0;
      for (final entry in acc.visitsByOffset.entries) {
        if (entry.value > 1) {
          redundant += entry.value - 1;
          if (entry.value > maxVisits) {
            maxVisits = entry.value;
            worstOffset = entry.key;
          }
        }
      }
      if (redundant > 0) {
        hotspots.add(<String, Object?>{
          'label': acc.meta.label,
          if (acc.meta.ruleName != null) 'ruleName': acc.meta.ruleName,
          'redundantVisits': redundant,
          'maxVisitsAtSingleOffset': maxVisits,
          'worstOffset': worstOffset,
          'totalInvocations': acc.invocations,
        });
      }
    }
    hotspots.sort(
      (a, b) => (b['redundantVisits'] as int).compareTo(
        a['redundantVisits'] as int,
      ),
    );
    return hotspots;
  }

  List<Map<String, Object?>> buildHeatmap() {
    if (input.isEmpty) return const [];
    var maxCount = 0;
    for (var i = 0; i < input.length; i++) {
      if (_offsetRedundant[i] > maxCount) {
        maxCount = _offsetRedundant[i];
      }
    }
    if (maxCount == 0) return const [];

    int bucket(int count) {
      if (count <= 0) return 0;
      final ratio = count / maxCount;
      if (ratio <= 0.25) return 1;
      if (ratio <= 0.50) return 2;
      if (ratio <= 0.75) return 3;
      return 4;
    }

    final runs = <Map<String, Object?>>[];
    var i = 0;
    while (i < input.length) {
      final level = bucket(_offsetRedundant[i]);
      if (level == 0) {
        i++;
        continue;
      }
      final start = i;
      var peak = _offsetRedundant[i];
      i++;
      while (i < input.length && bucket(_offsetRedundant[i]) == level) {
        if (_offsetRedundant[i] > peak) peak = _offsetRedundant[i];
        i++;
      }
      runs.add(<String, Object?>{
        'start': start,
        'end': i,
        'intensity': level,
        'redundantVisits': peak,
      });
    }
    return runs;
  }
}

List<Map<String, Object?>> _downsampleProgress(
  List<Map<String, Object?>> points,
  int maxPoints,
) {
  if (points.length <= maxPoints || maxPoints < 4) return points;
  final result = <Map<String, Object?>>[points.first];
  final bucketCount = (maxPoints - 2) ~/ 2;
  final span = points.length - 2;
  for (var b = 0; b < bucketCount; b++) {
    final start = 1 + (b * span) ~/ bucketCount;
    final end = 1 + ((b + 1) * span) ~/ bucketCount;
    if (start >= end) continue;
    var minIdx = start;
    var maxIdx = start;
    for (var i = start + 1; i < end; i++) {
      final pos = points[i]['position'] as int;
      if (pos < (points[minIdx]['position'] as int)) minIdx = i;
      if (pos > (points[maxIdx]['position'] as int)) maxIdx = i;
    }
    if (minIdx == maxIdx) {
      result.add(points[minIdx]);
    } else if (minIdx < maxIdx) {
      result.add(points[minIdx]);
      result.add(points[maxIdx]);
    } else {
      result.add(points[maxIdx]);
      result.add(points[minIdx]);
    }
  }
  result.add(points.last);
  return result;
}

// ---------------------------------------------------------------------------
// Structured Real AST Preview Tree Builder
// ---------------------------------------------------------------------------

Map<String, Object?> _buildValueTree(Object? value) {
  final seen = Set<Object>.identity();
  var budget = 400;

  Map<String, Object?>? inspectObjectFields(
    Object val,
    int depth,
    Map<String, Object?> Function(Object? val, int depth, {String? key})
    visitChild,
  ) {
    final publicEntries = <({String name, Symbol symbol})>[];
    final privateEntries = <({String name, Symbol symbol})>[];
    final seenNames = <String>{};
    _pp_mirrors.InstanceMirror im;
    try {
      im = _pp_mirrors.reflect(val);
      _pp_mirrors.ClassMirror? cm = im.type;
      while (cm != null && cm.reflectedType != Object) {
        final mixin = cm.mixin;
        for (final entry in mixin.declarations.entries) {
          final decl = entry.value;
          if (decl is _pp_mirrors.VariableMirror && !decl.isStatic) {
            final name = _pp_mirrors.MirrorSystem.getName(decl.simpleName);
            if (!seenNames.add(name)) continue;
            if (decl.isPrivate) {
              privateEntries.add((name: name, symbol: decl.simpleName));
            } else {
              publicEntries.add((name: name, symbol: decl.simpleName));
            }
          }
        }
        cm = cm.superclass;
      }
    } catch (_) {
      return null;
    }

    final ordered = [...publicEntries, ...privateEntries];
    if (ordered.isEmpty) return null;

    const maxFields = 40;
    final truncated = ordered.length > maxFields;
    final shown = truncated ? ordered.take(maxFields) : ordered;
    final children = <Map<String, Object?>>[];
    for (final field in shown) {
      if (budget <= 0) break;
      budget--;
      try {
        final fieldValue = im.getField(field.symbol).reflectee;
        children.add(visitChild(fieldValue, depth + 1, key: field.name));
      } catch (e) {
        final errorType = _cleanTypeName(e.runtimeType.toString());
        final isLate = e is Error && errorType == 'LateError';
        children.add(<String, Object?>{
          'key': field.name,
          'type': errorType,
          'summary': isLate ? '<uninitialized>' : '<error>',
        });
      }
    }
    if (truncated) {
      children.add(<String, Object?>{
        'type': '...',
        'summary': '(more fields truncated)',
      });
    }

    final rawSummary = _safeToString(val);
    final defaultSummary = "Instance of '\${val.runtimeType}'";
    final summary = rawSummary == defaultSummary
        ? '(\${children.length} \${children.length == 1 ? 'field' : 'fields'})'
        : _truncate(rawSummary, 160);
    return <String, Object?>{
      'type': _cleanTypeName(val.runtimeType.toString()),
      'summary': summary,
      'children': children,
    };
  }

  Map<String, Object?> visit(Object? val, int depth, {String? key}) {
    if (val == null) {
      return <String, Object?>{
        if (key != null) 'key': key,
        'type': 'Null',
        'summary': 'null',
      };
    }
    if (val is bool || val is num) {
      return <String, Object?>{
        if (key != null) 'key': key,
        'type': _cleanTypeName(val.runtimeType.toString()),
        'summary': '\$val',
      };
    }
    if (val is String) {
      return <String, Object?>{
        if (key != null) 'key': key,
        'type': 'String',
        'summary': _pp_convert.jsonEncode(_truncate(val, 160)),
      };
    }
    if (val is Enum) {
      return <String, Object?>{
        if (key != null) 'key': key,
        'type': _cleanTypeName(val.runtimeType.toString()),
        'summary': val.name,
      };
    }
    if (val is DateTime ||
        val is Duration ||
        val is Uri ||
        val is RegExp ||
        val is BigInt ||
        val is Symbol ||
        val is Type ||
        val is Function) {
      return <String, Object?>{
        if (key != null) 'key': key,
        'type': _cleanTypeName(val.runtimeType.toString()),
        'summary': _truncate(_safeToString(val), 160),
      };
    }
    if (depth >= 8 || budget <= 0) {
      return <String, Object?>{
        if (key != null) 'key': key,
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
        children.add(visit(recordFields[i], depth + 1, key: '\\\$\${i + 1}'));
      }
      return <String, Object?>{
        if (key != null) 'key': key,
        'type': 'Record(\${recordFields.length})',
        'summary': '(\${recordFields.length} fields)',
        'children': children,
      };
    }
    if (!seen.add(val)) {
      return <String, Object?>{
        if (key != null) 'key': key,
        'type': _cleanTypeName(val.runtimeType.toString()),
        'summary': '(cyclic reference)',
      };
    }

    try {
      if (val is _pp.Token<dynamic>) {
        budget--;
        return <String, Object?>{
          if (key != null) 'key': key,
          'type': _cleanTypeName(val.runtimeType.toString()),
          'summary': 'Token[\${val.start}..\${val.stop}] \${_pp_convert.jsonEncode(_truncate(val.input, 60))}',
          'children': [
            visit(val.value, depth + 1, key: 'value'),
          ],
        };
      }
      if (val is _pp.SeparatedList<dynamic, dynamic>) {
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
          if (key != null) 'key': key,
          'type': _cleanTypeName(val.runtimeType.toString()),
          'summary': '(\${val.elements.length} elements, \${val.separators.length} separators)',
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
          children.add(visit(item, depth + 1, key: '[\${i++}]'));
        }
        if (truncated) {
          children.add(<String, Object?>{
            'type': '...',
            'summary': '(more items truncated)',
          });
        }
        return <String, Object?>{
          if (key != null) 'key': key,
          'type': _cleanTypeName(val.runtimeType.toString()),
          'summary': val is List
              ? '[\${val.length} items]'
              : '(\${truncated ? '40+' : '\${items.length}'} items)',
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
            'summary': '(\${val.length - 40} more entries truncated)',
          });
        }
        return <String, Object?>{
          if (key != null) 'key': key,
          'type': _cleanTypeName(val.runtimeType.toString()),
          'summary': '{\${val.length} entries}',
          'children': children,
        };
      }
      final inspected = inspectObjectFields(val, depth, visit);
      if (inspected != null) {
        return <String, Object?>{
          if (key != null) 'key': key,
          ...inspected,
        };
      }
      return <String, Object?>{
        if (key != null) 'key': key,
        'type': _cleanTypeName(val.runtimeType.toString()),
        'summary': _truncate(_safeToString(val), 240),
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

String _cleanTypeName(String raw) {
  var name = raw;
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
  final dynamicArgs = RegExp(r'<dynamic(?:\\s*,\\s*dynamic)*>');
  while (dynamicArgs.hasMatch(name)) {
    name = name.replaceAll(dynamicArgs, '');
  }
  return name;
}

String _safeToString(Object? value) {
  try {
    return '\$value';
  } catch (err) {
    return '<toString() threw: \$err>';
  }
}

String _describeParser(_pp.Parser<dynamic> parser) {
  final raw = _safeToString(parser);
  return _truncate(raw, 80);
}

(int, int) _lineAndColumn(String input, int position) {
  final clamped = _pp_math.max(0, _pp_math.min(position, input.length));
  var line = 1;
  var col = 1;
  for (var i = 0; i < clamped; i++) {
    if (input.codeUnitAt(i) == 10) {
      line++;
      col = 1;
    } else {
      col++;
    }
  }
  return (line, col);
}

String _truncate(String s, int maxChars) {
  if (s.length <= maxChars) return s;
  return '\${s.substring(0, maxChars)}…';
}
''';
}

String _dartSingleQuoted(String value) {
  final escaped = value
      .replaceAll(r'\', r'\\')
      .replaceAll("'", r"\'")
      .replaceAll(r'$', r'\$')
      .replaceAll('\n', r'\n')
      .replaceAll('\r', r'\r');
  return "'$escaped'";
}
