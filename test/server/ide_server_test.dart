import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:checks/checks.dart';
import 'package:dart_mcp/client.dart';
import 'package:json_rpc_2/json_rpc_2.dart' as rpc;
import 'package:path/path.dart' as p;
import 'package:petitparser_tools/petitparser_tools.dart';
import 'package:petitparser_tools/src/server/idle_monitor.dart';
import 'package:petitparser_tools/src/server/rpc_framing.dart';
import 'package:stream_channel/stream_channel.dart';
import 'package:test/test.dart';

import '../static_analysis/test_helpers.dart';

File _locateWorkspacePackageConfig() {
  final isolateConfig = Isolate.packageConfigSync;
  if (isolateConfig != null && isolateConfig.isScheme('file')) {
    final file = File.fromUri(isolateConfig);
    if (file.existsSync()) return file;
  }
  var current = Directory.current.absolute.path;
  while (true) {
    final candidate = File(
      p.join(current, '.dart_tool', 'package_config.json'),
    );
    if (candidate.existsSync()) return candidate;
    final parent = p.dirname(current);
    if (parent == current) {
      throw StateError(
        'Could not locate workspace .dart_tool/package_config.json',
      );
    }
    current = parent;
  }
}

String _locateIdeServerBin(String scriptName) {
  final localBin = File(p.join('bin', scriptName));
  if (localBin.existsSync()) return localBin.absolute.path;
  final packageRoot = _locateWorkspacePackageConfig().parent.parent.path;
  final pkgBin = File(p.join(packageRoot, 'bin', scriptName));
  if (pkgBin.existsSync()) return pkgBin.absolute.path;
  throw StateError('Could not locate bin/$scriptName');
}

/// Builds a realistic multi-file Dart package with cross-library mixins,
/// standalone parsers, and inline/loop/closure parsers.
Directory _createSamplePackage() {
  final dir = Directory.systemTemp.createTempSync('pp_ide_server_test_');
  final workspaceConfig = _locateWorkspacePackageConfig();
  writeResolvedPackageConfig(
    File(p.join(dir.path, '.dart_tool', 'package_config.json')),
    sourceConfig: workspaceConfig,
  );
  File(p.join(dir.path, 'pubspec.yaml')).writeAsStringSync('''
name: sample_grammar_pkg
environment:
  sdk: ^3.14.0
dependencies:
  petitparser: ^7.3.0
''');

  File(p.join(dir.path, 'lib', 'lexical.dart'))
    ..createSync(recursive: true)
    ..writeAsStringSync(r'''
import 'package:petitparser/petitparser.dart';

mixin LexicalTokens on GrammarDefinition {
  Parser number() => digit().plus().flatten(message: 'number expected');
  Parser ident() => letter().seq(word().star()).flatten(message: 'ident');
  Parser token(Parser p) => p.trim();
}
''');

  File(p.join(dir.path, 'lib', 'expr.dart'))
    ..createSync(recursive: true)
    ..writeAsStringSync(r'''
import 'package:petitparser/petitparser.dart';
import 'lexical.dart';

mixin ExprRules on GrammarDefinition, LexicalTokens {
  Parser expr() =>
      ref0(term).seq(ref1(token, char('+')).seq(ref0(expr))).or(ref0(term));
  Parser term() =>
      ref1(token, char('(')).seq(ref0(expr)).seq(ref1(token, char(')')))
          .or(ref1(token, ref0(number)))
          .or(ref1(token, ref0(ident)));
}
''');

  File(p.join(dir.path, 'lib', 'grammar.dart'))
    ..createSync(recursive: true)
    ..writeAsStringSync(r'''
import 'package:petitparser/petitparser.dart';
import 'lexical.dart';
import 'expr.dart';

class CalcGrammar extends GrammarDefinition with LexicalTokens, ExprRules {
  @override
  Parser start() => ref0(expr).end();
}
''');

  File(p.join(dir.path, 'lib', 'app.dart'))
    ..createSync(recursive: true)
    ..writeAsStringSync(r'''
import 'package:petitparser/petitparser.dart';
import 'grammar.dart';

final tagParser = char('#').seq(letter().plus()).flatten();

void runBatch(List<String> lines) {
  for (final line in lines) {
    final p = CalcGrammar().build();
    p.parse(line);
    final res = digit().plus().flatten().parse(line);
    if (res is Success) {
      print(res.value);
    }
  }
}
''');

  return dir;
}

void main() {
  group('WorkspaceAnalysisManager & PetitParserIdeService', () {
    late Directory pkgDir;
    late PetitParserIdeService service;

    setUp(() {
      pkgDir = _createSamplePackage();
      service = PetitParserIdeService();
    });

    tearDown(() async {
      await service.dispose();
      pkgDir.deleteSync(recursive: true);
    });

    test('resolves cross-library mixins asynchronously with zero OpaqueParser '
        'and updates live on OverlayResourceProvider edits', () async {
      final grammarPath = p.normalize(
        p.absolute(p.join(pkgDir.path, 'lib', 'grammar.dart')),
      );

      final inspected = await service.inspectGrammar(filePath: grammarPath);
      final resolvedDeps = (inspected['resolvedDependencies'] as List)
          .cast<String>();
      check(resolvedDeps.length).equals(2);
      check(resolvedDeps.any((path) => path.endsWith('lexical.dart'))).isTrue;
      check(resolvedDeps.any((path) => path.endsWith('expr.dart'))).isTrue;

      // Narrowly scoped context root is pkgDir, not the workspace root.
      check(service.workspace.scopedRoots)
          .contains(p.normalize(p.absolute(pkgDir.path)));

      final grammars = (inspected['grammars'] as List)
          .cast<Map<String, Object?>>();
      check(grammars.length).equals(1);
      final calc = grammars.single;
      check(calc['name']).equals('CalcGrammar');
      check(calc['hasExternalMixin']).equals(false);

      final rules = (calc['rules'] as List).cast<Map<String, Object?>>();
      final ruleNames = {for (final r in rules) r['name'] as String};
      check(ruleNames).contains('start');
      check(ruleNames).contains('expr');
      check(ruleNames).contains('term');
      check(ruleNames).contains('number');
      check(ruleNames).contains('ident');
      for (final rule in rules) {
        check(rule['hasOpaque']).equals(false);
      }

      // Static Mode Run runs across all 3 files with zero OpaqueParser!
      final play1 = await service.runParser(
        filePath: grammarPath,
        input: '(1 + 2) + foo',
      );
      check(play1['isSuccess']).equals(true);
      check(play1['isFullMatch']).equals(true);
      check(play1['hasOpaque']).equals(false);
      check((play1['trace'] as List).isNotEmpty).isTrue;

      // Live unsaved overlay edit on `lexical.dart` (changing `number` to
      // accept hex `0x...` prefix) updates `grammar.dart` immediately without
      // writing to disk!
      final lexicalPath = p.normalize(
        p.absolute(p.join(pkgDir.path, 'lib', 'lexical.dart')),
      );
      await service.setOverlay(
        filePath: lexicalPath,
        content: r'''
import 'package:petitparser/petitparser.dart';

mixin LexicalTokens on GrammarDefinition {
  Parser number() =>
      string('0x').seq(pattern('0-9a-fA-F').plus()).flatten(message: 'hex');
  Parser ident() => letter().seq(word().star()).flatten(message: 'ident');
  Parser token(Parser p) => p.trim();
}
''',
      );

      final playHex = await service.runParser(
        filePath: grammarPath,
        input: '0xFF + foo',
      );
      check(playHex['isSuccess']).equals(true);
      check(playHex['isFullMatch']).equals(true);

      final playDecimalAfterOverlay = await service.runParser(
        filePath: grammarPath,
        input: '123',
      );
      check(playDecimalAfterOverlay['isSuccess']).equals(false);

      // Removing the overlay reverts immediately to disk contents.
      await service.removeOverlay(filePath: lexicalPath);
      final playDecimalRestored = await service.runParser(
        filePath: grammarPath,
        input: '123',
      );
      check(playDecimalRestored['isSuccess']).equals(true);
    });

    test(
      'discoverParsers scans multi-file package, finds grammars, mixins, '
      'standalone & inline loop parsers, resolves cross-file deps & recs',
      () async {
        final result = await service.discoverParsers(
          directoryPath: pkgDir.path,
        );

        final summary = result['summary'] as Map<String, Object?>;
        check(summary['parserCount'] as int).isGreaterOrEqual(5);
        check(summary['clusterCount'] as int).isGreaterOrEqual(2);
        check(summary['dependencyCount'] as int).isGreaterOrEqual(3);
        check(summary['recommendationCount'] as int).isGreaterOrEqual(0);

        final parsers = (result['parsers'] as List)
            .cast<Map<String, Object?>>();
        final names = {for (final p in parsers) p['name'] as String};
        check(names).contains('CalcGrammar');
        check(names).contains('LexicalTokens');
        check(names).contains('ExprRules');
        check(names).contains('tagParser');

        final loopParsers = parsers
            .where((p) => p['isInsideLoop'] == true)
            .toList();
        check(loopParsers.length).isGreaterOrEqual(2);

        final recs = (result['recommendations'] as List)
            .cast<Map<String, Object?>>();
        final recCodes = {for (final r in recs) r['code'] as String};
        check(recCodes.contains('cache_grammar_build')).isFalse;
        check(recCodes.contains('cache_parser_instance')).isFalse;
      },
    );

    test('ruleSets, railroadSvg, dependencyGraph, codeLens, and '
        'diagnostics work coherently on multi-file grammar', () async {
      final grammarPath = p.normalize(
        p.absolute(p.join(pkgDir.path, 'lib', 'grammar.dart')),
      );

      // Rule sets: valid rule, parametrized parser, missing rule.
      final exprSets = await service.ruleSets(
        filePath: grammarPath,
        ruleName: 'expr',
      );
      check(exprSets['ok']).equals(true);
      check((exprSets['firstSet'] as List).isNotEmpty).isTrue;
      check((exprSets['callees'] as List).contains('term')).isTrue;

      final parametrizedSets = await service.ruleSets(
        filePath: grammarPath,
        ruleName: 'token',
      );
      check(parametrizedSets['ok']).equals(false);
      check(parametrizedSets['errorKind']).equals('parametrized_parser');
      check(parametrizedSets['parameterCount']).equals(1);

      final missingSets = await service.ruleSets(
        filePath: grammarPath,
        ruleName: 'missingRule',
      );
      check(missingSets['ok']).equals(false);
      check(missingSets['errorKind']).equals('rule_not_found');

      // Railroad SVG (single rule + all rules + optimized).
      final rrRule = await service.railroadSvg(
        filePath: grammarPath,
        ruleName: 'expr',
      );
      check(rrRule['svg'] as String).contains('<svg');

      final rrAll = await service.railroadSvg(
        filePath: grammarPath,
        allRules: true,
      );
      check(rrAll['svg'] as String).contains('<svg');

      // File-wide Railroad SVG renders all grammars and standalone parsers.
      final multiFile = File(p.join(pkgDir.path, 'lib', 'multi_rr.dart'))
        ..writeAsStringSync(r'''
import 'package:petitparser/petitparser.dart';

class FirstGrammar extends GrammarDefinition {
  @override
  Parser start() => char('a');
}

class SecondGrammar extends GrammarDefinition {
  @override
  Parser start() => char('b');
}

final Parser extraParser = digit();
''');
      final rrFile = await service.railroadSvg(
        filePath: multiFile.path,
        allRules: true,
      );
      check(rrFile['targetKind']).equals('file');
      check(rrFile['allRules']).equals(true);
      final rrFileSvg = rrFile['svg'] as String;
      check(rrFileSvg).contains('FirstGrammar.start');
      check(rrFileSvg).contains('SecondGrammar.start');
      check(rrFileSvg).contains('extraParser');

      // Dependency graph (all formats + neighborhood focus).
      final dg = await service.dependencyGraph(
        filePath: grammarPath,
        focusRule: 'expr',
        maxHops: 1,
        format: 'all',
      );
      check(dg['svg'] as String).contains('<svg');
      check(dg['dot'] as String).contains('digraph');
      check(dg['mermaid'] as String).contains('flowchart TD');

      // CodeLens & diagnostics (also verify unnormalized paths work!).
      final unnormalizedPath = p.join(
        pkgDir.path,
        'lib',
        '..',
        'lib',
        'grammar.dart',
      );
      final lenses = await service.codeLens(filePath: unnormalizedPath);
      final lensList = (lenses['lenses'] as List).cast<Map<String, Object?>>();
      check(lensList.isNotEmpty).isTrue;
      final startLens = lensList.firstWhere(
        (l) => l['kind'] == 'parser' && l['ruleName'] == 'start',
      );
      check(startLens['incomingCount']).equals(0);
      check(startLens['outgoingCount']).equals(1);
      check(startLens['callSiteCount']).equals(0);

      final exprLenses = await service.codeLens(
        filePath: p.join(pkgDir.path, 'lib', 'expr.dart'),
      );
      final exprLensList = (exprLenses['lenses'] as List)
          .cast<Map<String, Object?>>();
      final exprLens = exprLensList.firstWhere(
        (l) => l['kind'] == 'parser' && l['ruleName'] == 'expr',
      );
      check(exprLens['incomingCount']).isA<int>();
      check(exprLens['outgoingCount']).isA<int>().isGreaterOrEqual(1);
      check(exprLens['callSiteCount']).isA<int>();

      final diags = await service.diagnostics(filePath: grammarPath);
      check(diags['diagnostics']).isA<List<Object?>>();
    });

    test('resolves part / part of files with unsaved overlay edits on the part '
        'file and discovers files using .build() without .parse()', () async {
      final mainPath = p.normalize(
        p.absolute(p.join(pkgDir.path, 'lib', 'part_host.dart')),
      );
      final partPath = p.normalize(
        p.absolute(p.join(pkgDir.path, 'lib', 'part_rules.dart')),
      );
      final builderOnlyPath = p.normalize(
        p.absolute(p.join(pkgDir.path, 'lib', 'builder_only.dart')),
      );

      File(mainPath).writeAsStringSync(r'''
import 'package:petitparser/petitparser.dart';
part 'part_rules.dart';

class PartGrammar extends GrammarDefinition with PartMixin {
  @override
  Parser start() => ref0(item).end();
}
''');
      File(partPath).writeAsStringSync(r'''
part of 'part_host.dart';

mixin PartMixin on GrammarDefinition {
  Parser item() => digit().plus();
}
''');
      File(builderOnlyPath).writeAsStringSync(r'''
import 'part_host.dart';

Object makeParser() {
  return PartGrammar().build();
}
''');

      final res1 = await service.runParser(filePath: partPath, input: '42');
      check(res1['isSuccess']).equals(true);

      await service.setOverlay(
        filePath: partPath,
        content: r'''
part of 'part_host.dart';

mixin PartMixin on GrammarDefinition {
  Parser item() => letter().plus();
}
''',
      );
      final res2 = await service.runParser(filePath: partPath, input: 'abc');
      final res3 = await service.runParser(filePath: partPath, input: '42');
      check(res2['isSuccess']).equals(true);
      check(res3['isSuccess']).equals(false);

      // Directory discovery includes builder_only.dart even though it only
      // calls `.build()` without mentioning `petitparser` or `.parse(`.
      final discovered = await service.discoverParsers(
        directoryPath: pkgDir.path,
      );
      final parsers = (discovered['parsers'] as List)
          .cast<Map<String, Object?>>();
      check(parsers.any((item) => item['filePath'] == builderOnlyPath)).isTrue;
    });
  });

  group('CancelableWorkerPool', () {
    test('reuses warm isolate across jobs and immediately kills & respawns on '
        'CancellationToken and wall-clock timeout', () async {
      final pool = CancelableWorkerPool();
      addTearDown(pool.dispose);

      // 1. Warm reuse across sequential fast jobs.
      final a = await pool.execute(() => 21 * 2);
      final b = await pool.execute(() => 'ok');
      check(a).equals(42);
      check(b).equals('ok');
      check(pool.spawnCount).equals(1);

      // 2. Hard cancellation during an infinite CPU loop kills worker and
      // respawns cleanly for subsequent jobs.
      final token = CancellationToken();
      final runawayFuture = pool.execute<int>(() {
        while (true) {}
      }, cancelToken: token);

      await Future<void>.delayed(const Duration(milliseconds: 40));
      token.cancel('user aborted');

      await check(runawayFuture).throws<WorkerCancelledException>();

      final afterCancel = await pool.execute(() => 99);
      check(afterCancel).equals(99);
      check(pool.spawnCount).equals(2);

      // 3. Wall-clock timeout kills worker and respawns cleanly.
      final timeoutFuture = pool.execute<int>(() {
        while (true) {}
      }, timeout: const Duration(milliseconds: 60));
      await check(timeoutFuture).throws<WorkerTimeoutException>();

      final afterTimeout = await pool.execute(() => 123);
      check(afterTimeout).equals(123);
      check(pool.spawnCount).equals(3);
    });

    test('cancels queued jobs immediately without waiting for active job, '
        'fails active jobs on dispose() or unexpected worker exit, and '
        'sanitizes non-sendable ArgumentError values', () async {
      final pool = CancelableWorkerPool(
        defaultTimeout: const Duration(seconds: 5),
      );
      addTearDown(pool.dispose);

      // 1. Cancelling a queued job fails immediately while job 1 keeps running.
      final token1 = CancellationToken();
      final token2 = CancellationToken();
      final job1 = pool.execute<int>(() {
        while (true) {}
      }, cancelToken: token1);
      final job2 = pool.execute<int>(() => 42, cancelToken: token2);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      token2.cancel('queued cancel');
      await check(job2.timeout(const Duration(milliseconds: 250)))
          .throws<WorkerCancelledException>();
      token1.cancel('cleanup');
      await check(job1).throws<WorkerCancelledException>();

      // 2. Non-sendable ArgumentError.invalidValue does not crash worker.
      await check(
        pool.execute<int>(() {
          final rp = ReceivePort();
          try {
            throw ArgumentError.value(rp, 'port', 'bad port');
          } finally {
            rp.close();
          }
        }),
      ).throws<ArgumentError>();

      // 2b. Unsendable job closure fails cleanly, and cancelling its token
      // afterwards does not kill a subsequent healthy worker job.
      final badPort = ReceivePort();
      addTearDown(badPort.close);
      final staleToken = CancellationToken();
      await check(
        pool.execute<int>(() => badPort.hashCode, cancelToken: staleToken),
      ).throws<Object>();
      staleToken.cancel('late cancel');
      await Future<void>.delayed(Duration.zero);
      check(await pool.execute<int>(() => 99)).equals(99);

      // 3. Unexpected worker exit fails active job immediately (not timeout).
      await check(
        pool
            .execute<int>(() {
              Isolate.current.kill(priority: Isolate.immediate);
              return 0;
            }, timeout: const Duration(seconds: 5))
            .timeout(const Duration(milliseconds: 500)),
      ).throws<StateError>();

      // 4. dispose() fails active job with timeout: Duration.zero promptly.
      final blocking = pool.execute<int>(() {
        while (true) {}
      }, timeout: Duration.zero);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      await pool.dispose();
      await check(blocking.timeout(const Duration(milliseconds: 500)))
          .throws<StateError>();

      // 5. dispose() during cold spawn / handshake rejects cleanly without
      // hanging or leaking ReceivePorts.
      for (final delayMs in [0, 2, 10]) {
        final coldPool = CancelableWorkerPool();
        final pending = coldPool.execute<int>(() {
          final sw = Stopwatch()..start();
          while (sw.elapsedMilliseconds < 500) {}
          return 7;
        });
        final expectError = check(pending.timeout(const Duration(seconds: 2)))
            .throws<StateError>();
        if (delayMs > 0) {
          await Future<void>.delayed(Duration(milliseconds: delayMs));
        }
        await coldPool.dispose();
        await expectError;
      }
    });
  });

  group('IdleMonitor & RPC framing', () {
    test('IdleMonitor pauses while views/editors/requests are active and fires '
        'once quiet', () async {
      var fired = 0;
      final monitor = IdleMonitor(
        timeout: const Duration(milliseconds: 60),
        onIdle: () => fired++,
      );
      addTearDown(monitor.dispose);

      monitor.setClientState(activeViews: 1, hasActiveEditor: false);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      check(fired).equals(0);

      monitor.setClientState(activeViews: 0, hasActiveEditor: true);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      check(fired).equals(0);

      monitor.setClientState(activeViews: 0, hasActiveEditor: false);
      await Future<void>.delayed(const Duration(milliseconds: 120));
      check(fired).equals(1);
    });

    test('lspFramedChannel round-trips UTF-8 multi-byte payloads across chunk '
        'boundaries', () async {
      final inController = StreamController<List<int>>();
      final outChunks = <List<int>>[];
      final outController = StreamController<List<int>>();
      outController.stream.listen(outChunks.add);

      final channel = lspFramedChannel(
        input: inController.stream,
        output: outController.sink,
      );

      final receivedFuture = channel.stream.take(2).toList();
      const msg1 = '{"id":1,"text":"Grüezi 🚀"}';
      const msg2 = '{"id":2,"ok":true}';
      final b1 = utf8.encode(msg1);
      final b2 = utf8.encode(msg2);
      final wire = <int>[
        ...ascii.encode('Content-Length: ${b1.length}\r\n\r\n'),
        ...b1,
        ...ascii.encode('Content-Length: ${b2.length}\r\n\r\n'),
        ...b2,
      ];

      // Feed 3 bytes at a time to stress header/body fragmentation.
      for (var i = 0; i < wire.length; i += 3) {
        inController.add(wire.sublist(i, (i + 3).clamp(0, wire.length)));
      }
      await inController.close();

      final received = await receivedFuture;
      check(received).deepEquals([msg1, msg2]);

      channel.sink.add(msg1);
      await channel.sink.close();
      final sentStr = utf8.decode(outChunks.expand((c) => c).toList());
      check(sentStr).startsWith('Content-Length: ${b1.length}\r\n\r\n');
      check(sentStr).endsWith(msg1);
    });
  });

  group('PetitParserRpcServer (IDE JSON-RPC)', () {
    late Directory pkgDir;

    setUp(() {
      pkgDir = _createSamplePackage();
    });

    tearDown(() {
      pkgDir.deleteSync(recursive: true);
    });

    test('handles ping, inspectGrammar, discoverParsers, runPlay, '
        'idle shutdown, and shutdown', () async {
      final pipe = StreamChannelController<String>();
      final server = PetitParserRpcServer(
        pipe.foreign,
        idleTimeout: const Duration(milliseconds: 120),
      );
      final serverDone = server.listen();

      final client = rpc.Client(pipe.local);
      unawaited(client.listen());

      final grammarPath = p.normalize(
        p.absolute(p.join(pkgDir.path, 'lib', 'grammar.dart')),
      );

      // Keep server alive while activeViews == 1.
      await client.sendRequest('petitparser/setActiveClientState', {
        'activeViews': 1,
        'hasActiveEditor': true,
      });
      await Future<void>.delayed(const Duration(milliseconds: 160));
      check(server.isClosed).isFalse;

      final ping =
          await client.sendRequest('petitparser/ping') as Map<String, Object?>;
      check(ping['ok']).equals(true);

      final run = await client.sendRequest('petitparser/run', {
        'filePath': grammarPath,
        'input': '1 + 2',
      }) as Map<String, Object?>;
      check(run['isSuccess']).equals(true);

      // Run a standalone top-level parser via workerPool.runStandalone.
      final standalonePath = p.normalize(
        p.absolute(p.join(pkgDir.path, 'lib', 'standalone_only.dart')),
      );
      File(standalonePath).writeAsStringSync('''
import 'package:petitparser/petitparser.dart';

final wordPair = seq2(letter().plusString(), char('-'), ).flatten();
final greeting = (string('hi') & char(' ') & letter().plusString()).flatten();
''');
      final standaloneRun = await client.sendRequest('petitparser/run', {
        'filePath': standalonePath,
        'parserName': 'greeting',
        'input': 'hi world',
      }) as Map<String, Object?>;
      check(standaloneRun['isSuccess']).equals(true);
      check(standaloneRun['isFullMatch']).equals(true);
      check(standaloneRun['targetLabel']).equals('greeting');

      // Default standalone selection when file has no GrammarDefinition.
      final standaloneDefault = await client.sendRequest('petitparser/run', {
        'filePath': standalonePath,
        'input': 'abc-',
      }) as Map<String, Object?>;
      check(standaloneDefault['isSuccess']).equals(true);

      // petitparser/importGrammar via inline sources + modelJson + staticAnalysis.
      final imported = await client.sendRequest('petitparser/importGrammar', {
        'format': 'abnf',
        'sources': [
          {'name': 'pair.abnf', 'content': 'pair = 1*ALPHA "=" 1*DIGIT\r\n'},
        ],
        'className': 'PairGrammar',
        'includeDartCode': true,
        'includeModelJson': true,
        'runStaticAnalysis': true,
      }) as Map<String, Object?>;
      check(imported['ok']).equals(true);
      check(imported['className']).equals('PairGrammar');
      check(imported['dartCode'] as String).contains('class PairGrammar');
      check(imported['modelJson']).isA<Map<String, Object?>>();
      check(imported['staticAnalysis']).isA<List<Object?>>();

      // petitparser/importGrammar via filePaths + searchPaths.
      final gramDir = Directory(p.join(pkgDir.path, 'grammars'))..createSync();
      final g4File = File(p.join(gramDir.path, 'Tiny.g4'))
        ..writeAsStringSync('''
grammar Tiny;
start: ID EOF;
ID: [a-z]+;
''');
      final importedFile = await client.sendRequest(
        'petitparser/importGrammar',
        {
          'filePaths': [g4File.path],
          'searchPaths': [gramDir.path],
        },
      ) as Map<String, Object?>;
      check(importedFile['ok']).equals(true);
      check(importedFile['format']).equals('antlr');

      // Validate invalid param rejection for _optStringMap / _optStringList / _optSourceList.
      await check(
        client.sendRequest('petitparser/checkLiveEligibility', {
          'filePath': grammarPath,
          'factories': 'not-a-map',
        }),
      ).throws<rpc.RpcException>();
      await check(
        client.sendRequest('petitparser/checkLiveEligibility', {
          'filePath': grammarPath,
          'factories': {'k': 123},
        }),
      ).throws<rpc.RpcException>();
      await check(
        client.sendRequest('petitparser/importGrammar', {
          'filePaths': 'not-a-list',
        }),
      ).throws<rpc.RpcException>();
      await check(
        client.sendRequest('petitparser/importGrammar', {
          'filePaths': [42],
        }),
      ).throws<rpc.RpcException>();
      await check(
        client.sendRequest('petitparser/importGrammar', {
          'sources': 'not-a-list',
        }),
      ).throws<rpc.RpcException>();
      await check(
        client.sendRequest('petitparser/importGrammar', {
          'sources': ['not-an-object'],
        }),
      ).throws<rpc.RpcException>();
      await check(
        client.sendRequest('petitparser/importGrammar', {
          'sources': [
            {'name': 'missing_content.abnf'},
          ],
        }),
      ).throws<rpc.RpcException>();

      final discovered = await client.sendRequest(
        'petitparser/discoverParsers',
        {'directoryPath': pkgDir.path},
      ) as Map<String, Object?>;
      final summary = discovered['summary'] as Map<String, Object?>;
      check(summary['parserCount'] as int).isGreaterOrEqual(5);

      await client.sendRequest('shutdown');
      await client.close();
      await serverDone;
      check(server.isClosed).isTrue;
      check(server.shutdownByIdle).isFalse;
    });

    test('automatically shuts down when idle timeout expires', () async {
      final pipe = StreamChannelController<String>();
      final server = PetitParserRpcServer(
        pipe.foreign,
        idleTimeout: const Duration(milliseconds: 80),
      );
      final serverDone = server.listen();

      await Future<void>.delayed(const Duration(milliseconds: 160));
      await serverDone;
      check(server.isClosed).isTrue;
      check(server.shutdownByIdle).isTrue;
      await pipe.local.sink.close();
    });

    test(
      r'cancels an in-flight worker job via $/cancelRequest with error -32800',
      () async {
        final pipe = StreamChannelController<String>();
        final service = PetitParserIdeService();
        final server = PetitParserRpcServer(
          pipe.foreign,
          service: service,
          idleTimeout: null,
        );
        final serverDone = server.listen();

        final client = rpc.Client(pipe.local);
        unawaited(client.listen());

        // Write a catastrophic backtracking grammar that takes long enough
        // to cancel cleanly via $/cancelRequest.
        final slowPath = p.normalize(
          p.absolute(p.join(pkgDir.path, 'lib', 'slow.dart')),
        );
        File(slowPath).writeAsStringSync(r'''
import 'package:petitparser/petitparser.dart';

class SlowGrammar extends GrammarDefinition {
  @override
  Parser start() => ref0(exp).seq(char('b'));
  Parser exp() => [
    char('a').seq(ref0(exp)).seq(ref0(exp)),
    char('a'),
  ].toChoiceParser();
}
''');
        // Pre-warm analyzer resolution so the RPC request goes straight into
        // the worker isolate.
        await client.sendRequest('petitparser/inspectGrammar', {
          'filePath': slowPath,
        });

        // Send a raw JSON-RPC request with explicit ID so we can cancel it by
        // that exact ID using `$/cancelRequest`.
        final cancelPipe = StreamChannelController<String>();
        final cancelServer = PetitParserRpcServer(
          cancelPipe.foreign,
          service: service,
          ownsService: false,
          idleTimeout: null,
        );
        final cancelServerDone = cancelServer.listen();
        final responses = <Map<String, Object?>>[];
        final respCompleter = Completer<Map<String, Object?>>();
        cancelPipe.local.stream.listen((raw) {
          final decoded = jsonDecode(raw) as Map<String, Object?>;
          responses.add(decoded);
          if (decoded['id'] == 77 && !respCompleter.isCompleted) {
            respCompleter.complete(decoded);
          }
        });

        cancelPipe.local.sink.add(
          jsonEncode({
            'jsonrpc': '2.0',
            'id': 77,
            'method': 'petitparser/run',
            'params': {
              'filePath': slowPath,
              'input': 'aaaaaaaaaaaaaaaaaaaaaaaaaaa!',
              'maxSteps': 50000000,
            },
          }),
        );
        await Future<void>.delayed(const Duration(milliseconds: 30));
        cancelPipe.local.sink.add(
          jsonEncode({
            'jsonrpc': '2.0',
            'method': r'$/cancelRequest',
            'params': {'id': 77},
          }),
        );

        final resp = await respCompleter.future.timeout(
          const Duration(seconds: 5),
        );
        final err = resp['error'] as Map<String, Object?>?;
        check(err).isNotNull();
        check(err!['code']).equals(rpcRequestCancelledErrorCode);

        await cancelPipe.local.sink.close();
        await cancelServerDone;
        await client.sendRequest('shutdown');
        await client.close();
        await serverDone;
      },
    );

    test('does not leak cancellation tokens for malformed or non-2.0 cancelable '
        'requests', () async {
      final pipe = StreamChannelController<String>();
      final server = PetitParserRpcServer(pipe.foreign, idleTimeout: null);
      final serverDone = server.listen();
      final responses = StreamIterator<String>(pipe.local.stream);

      Future<Map<String, Object?>> sendRaw(Map<String, Object?> payload) async {
        pipe.local.sink.add(jsonEncode(payload));
        check(await responses.moveNext()).isTrue;
        return jsonDecode(responses.current) as Map<String, Object?>;
      }

      try {
        // 1. Missing "jsonrpc" field.
        final missingVersion = await sendRaw({
          'id': 1,
          'method': 'petitparser/run',
          'params': <String, Object?>{},
        });
        check((missingVersion['error'] as Map<String, Object?>)['code'])
            .equals(-32600);
        check(server.inFlightTokenCount).equals(0);

        // 2. Non-2.0 "jsonrpc" version.
        final wrongVersion = await sendRaw({
          'jsonrpc': '1.0',
          'id': 2,
          'method': 'petitparser/importGrammar',
          'params': <String, Object?>{},
        });
        check((wrongVersion['error'] as Map<String, Object?>)['code'])
            .equals(-32600);
        check(server.inFlightTokenCount).equals(0);

        // 3. Non-string/non-num request ID.
        final invalidId = await sendRaw({
          'jsonrpc': '2.0',
          'id': true,
          'method': 'petitparser/run',
          'params': <String, Object?>{},
        });
        check((invalidId['error'] as Map<String, Object?>)['code'])
            .equals(-32600);
        check(server.inFlightTokenCount).equals(0);

        // 4. Explicit null params and array params.
        final nullParams = await sendRaw({
          'jsonrpc': '2.0',
          'id': 4,
          'method': 'petitparser/run',
          'params': null,
        });
        check((nullParams['error'] as Map<String, Object?>)['code'])
            .equals(-32600);
        check(server.inFlightTokenCount).equals(0);

        final listParams = await sendRaw({
          'jsonrpc': '2.0',
          'id': 5,
          'method': 'petitparser/run',
          'params': [1, 2],
        });
        check((listParams['error'] as Map<String, Object?>)['code'])
            .equals(rpcInvalidParamsErrorCode);
        check(server.inFlightTokenCount).equals(0);

        // 5. Valid JSON-RPC 2.0 request with omitted params runs and cleans up.
        final omittedParams = await sendRaw({
          'jsonrpc': '2.0',
          'id': 6,
          'method': 'petitparser/run',
        });
        check((omittedParams['error'] as Map<String, Object?>)['code'])
            .equals(rpcInvalidParamsErrorCode);
        check(server.inFlightTokenCount).equals(0);

        // 6. Malformed entries inside a JSON-RPC 2.0 batch do not leak tokens.
        pipe.local.sink.add(
          jsonEncode([
            {
              'id': 7,
              'method': 'petitparser/run',
              'params': <String, Object?>{},
            },
            {
              'jsonrpc': '2.0',
              'id': 8,
              'method': 'petitparser/run',
              'params': null,
            },
          ]),
        );
        check(await responses.moveNext()).isTrue;
        final batchResp = jsonDecode(responses.current) as List<Object?>;
        check(batchResp).length.equals(2);
        for (final item in batchResp) {
          final err =
              (item as Map<String, Object?>)['error'] as Map<String, Object?>;
          check(err['code']).equals(-32600);
        }
        check(server.inFlightTokenCount).equals(0);

        // 7. Messages arriving after close() do not allocate tokens.
        await server.close();
        pipe.local.sink.add(
          jsonEncode({
            'jsonrpc': '2.0',
            'id': 9,
            'method': 'petitparser/run',
            'params': <String, Object?>{},
          }),
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));
        check(server.inFlightTokenCount).equals(0);
      } finally {
        await responses.cancel();
        await pipe.local.sink.close();
        await serverDone;
      }
    });

    test(
      'isolates cancellation tokens across forged keys, concurrent duplicate '
      'IDs, and JSON-RPC 2.0 batches',
      () async {
        final slowPath = p.normalize(
          p.absolute(p.join(pkgDir.path, 'lib', 'slow_cancel.dart')),
        );
        File(slowPath).writeAsStringSync(r'''
import 'package:petitparser/petitparser.dart';

class SlowCancelGrammar extends GrammarDefinition {
  @override
  Parser start() => ref0(exp).seq(char('b'));
  Parser exp() => [
    char('a').seq(ref0(exp)).seq(ref0(exp)),
    char('a'),
  ].toChoiceParser();
}
''');

        final service = PetitParserIdeService();
        final pipe = StreamChannelController<String>();
        final server = PetitParserRpcServer(
          pipe.foreign,
          service: service,
          idleTimeout: null,
        );
        final serverDone = server.listen();
        final responses = StreamController<Object?>.broadcast();
        final sub = pipe.local.stream.listen((raw) {
          responses.add(jsonDecode(raw));
        });

        try {
          // Pre-warm analyzer resolution for slowPath.
          final warmRespFuture = responses.stream.firstWhere(
            (m) => m is Map<String, Object?> && m['id'] == 1,
          );
          pipe.local.sink.add(
            jsonEncode({
              'jsonrpc': '2.0',
              'id': 1,
              'method': 'petitparser/inspectGrammar',
              'params': {'filePath': slowPath},
            }),
          );
          await warmRespFuture.timeout(const Duration(seconds: 10));
          check(server.inFlightTokenCount).equals(0);

          // 1. Start a slow cancelable request with id 77.
          final slowRespFuture = responses.stream.firstWhere(
            (m) =>
                m is Map<String, Object?> &&
                m['id'] == 77 &&
                (m['error'] as Map<String, Object?>?)?['code'] ==
                    rpcRequestCancelledErrorCode,
          );
          pipe.local.sink.add(
            jsonEncode({
              'jsonrpc': '2.0',
              'id': 77,
              'method': 'petitparser/run',
              'params': {
                'filePath': slowPath,
                'input': 'aaaaaaaaaaaaaaaaaaaaaaaaaaa!',
                'maxSteps': 50000000,
              },
            }),
          );
          await Future<void>.delayed(const Duration(milliseconds: 30));
          check(server.inFlightTokenCount).equals(1);

          // 2. Forged internal token key on a non-cancelable request must not
          // evict request 77's cancellation token.
          final forgedOverlayResp = responses.stream.firstWhere(
            (m) => m is Map<String, Object?> && m['id'] == 78,
          );
          pipe.local.sink.add(
            jsonEncode({
              'jsonrpc': '2.0',
              'id': 78,
              'method': 'petitparser/setOverlay',
              'params': {
                '_rpcTokenKey': 0,
                'filePath': slowPath,
                'content': File(slowPath).readAsStringSync(),
              },
            }),
          );
          await forgedOverlayResp.timeout(const Duration(seconds: 5));
          check(server.inFlightTokenCount).equals(1);

          // 3. Notification with forged internal token key must not evict
          // request 77's token either.
          pipe.local.sink.add(
            jsonEncode({
              'jsonrpc': '2.0',
              'method': 'petitparser/run',
              'params': {'_rpcTokenKey': 0},
            }),
          );
          await Future<void>.delayed(const Duration(milliseconds: 20));
          check(server.inFlightTokenCount).equals(1);

          // 4. Concurrent duplicate request with the SAME id (77) that fails
          // fast must not evict the slow request 77's token.
          final dupFastResp = responses.stream.firstWhere(
            (m) =>
                m is Map<String, Object?> &&
                m['id'] == 77 &&
                (m['error'] as Map<String, Object?>?)?['code'] ==
                    rpcInvalidParamsErrorCode,
          );
          pipe.local.sink.add(
            jsonEncode({
              'jsonrpc': '2.0',
              'id': 77,
              'method': 'petitparser/run',
              'params': <String, Object?>{},
            }),
          );
          await dupFastResp.timeout(const Duration(seconds: 5));
          check(server.inFlightTokenCount).equals(1);

          // 5. $/cancelRequest for id 77 still cancels the original slow run.
          pipe.local.sink.add(
            jsonEncode({
              'jsonrpc': '2.0',
              'method': r'$/cancelRequest',
              'params': {'id': 77},
            }),
          );
          final slowResp = await slowRespFuture.timeout(
            const Duration(seconds: 5),
          ) as Map<String, Object?>;
          check((slowResp['error'] as Map<String, Object?>)['code'])
              .equals(rpcRequestCancelledErrorCode);
          check(server.inFlightTokenCount).equals(0);

          // 6. Batched cancelable request is tracked and can be cancelled.
          final batchRespFuture = responses.stream.firstWhere(
            (m) => m is List<Object?>,
          );
          pipe.local.sink.add(
            jsonEncode([
              {'id': 87, 'method': 'petitparser/run'},
              {
                'jsonrpc': '2.0',
                'id': 88,
                'method': 'petitparser/run',
                'params': {
                  'filePath': slowPath,
                  'input': 'aaaaaaaaaaaaaaaaaaaaaaaaaaa!',
                  'maxSteps': 50000000,
                },
              },
            ]),
          );
          await Future<void>.delayed(const Duration(milliseconds: 30));
          check(server.inFlightTokenCount).equals(1);

          pipe.local.sink.add(
            jsonEncode({
              'jsonrpc': '2.0',
              'method': r'$/cancelRequest',
              'params': {'id': 88},
            }),
          );
          final batchResp = await batchRespFuture.timeout(
            const Duration(seconds: 5),
          ) as List<Object?>;
          check(batchResp).length.equals(2);
          final byId = {
            for (final item in batchResp)
              (item as Map<String, Object?>)['id']: item,
          };
          final invalidBatchErr =
              (byId[87]?['error'] as Map<String, Object?>?)?['code'];
          final cancelledBatchErr =
              (byId[88]?['error'] as Map<String, Object?>?)?['code'];
          check(invalidBatchErr).equals(-32600);
          check(cancelledBatchErr).equals(rpcRequestCancelledErrorCode);
          check(server.inFlightTokenCount).equals(0);
        } finally {
          await sub.cancel();
          await responses.close();
          await pipe.local.sink.close();
          await serverDone;
        }
      },
    );

    test('dispatches overlay, ruleSets, railroadSvg, dependencyGraph, codeLens, diagnostics, and RPC error codes', () async {
      final pipe = StreamChannelController<String>();
      final server = PetitParserRpcServer(
        pipe.foreign,
        idleTimeout: null,
        service: PetitParserIdeService(
          workerPool: CancelableWorkerPool(
            defaultTimeout: const Duration(milliseconds: 50),
          ),
        ),
      );
      final serverDone = server.listen();
      final client = rpc.Client(pipe.local);
      final listenFuture = client.listen();

      try {
        final filePath = p.join(pkgDir.path, 'lib', 'grammar.dart');
        final setRes = await client.sendRequest('petitparser/setOverlay', {
          'filePath': filePath,
          'content': File(filePath).readAsStringSync(),
        }) as Map<String, Object?>;
        check(setRes['ok']).equals(true);

        final ruleSets = await client.sendRequest('petitparser/ruleSets', {
          'filePath': filePath,
          'grammarName': 'CalcGrammar',
          'ruleName': 'start',
        }) as Map<String, Object?>;
        check(ruleSets['firstSet']).isA<List<Object?>>();

        final railroad = await client.sendRequest('petitparser/railroadSvg', {
          'filePath': filePath,
          'grammarName': 'CalcGrammar',
          'allRules': true,
        }) as Map<String, Object?>;
        check(railroad['svg'] as String).contains('<svg');

        final depGraph = await client.sendRequest(
          'petitparser/dependencyGraph',
          {
            'filePath': filePath,
            'grammarName': 'CalcGrammar',
            'format': 'json',
          },
        ) as Map<String, Object?>;
        check(depGraph['nodes']).isA<List<Object?>>();

        final codeLens = await client.sendRequest('petitparser/codeLens', {
          'filePath': filePath,
        }) as Map<String, Object?>;
        check(codeLens['lenses']).isA<List<Object?>>();

        final diagnostics = await client.sendRequest(
          'petitparser/diagnostics',
          {'filePath': filePath, 'includePerformanceLints': true},
        ) as Map<String, Object?>;
        check(diagnostics['diagnostics']).isA<List<Object?>>();

        final removeRes = await client.sendRequest(
          'petitparser/removeOverlay',
          {'filePath': filePath},
        ) as Map<String, Object?>;
        check(removeRes['ok']).equals(true);

        // Missing required parameter -> rpcInvalidParamsErrorCode (-32602).
        try {
          await client.sendRequest('petitparser/inspectGrammar', {});
          fail('Expected RpcException for missing filePath');
        } on rpc.RpcException catch (e) {
          check(e.code).equals(rpcInvalidParamsErrorCode);
        }

        // Worker timeout -> rpcRequestTimedOutErrorCode (-32001).
        final slowPath = p.join(pkgDir.path, 'lib', 'slow_timeout.dart');
        File(slowPath).writeAsStringSync(r'''
import 'package:petitparser/petitparser.dart';

class SlowTimeoutGrammar extends GrammarDefinition {
  @override
  Parser start() => ref0(exp).seq(char('b'));
  Parser exp() => [
    char('a').seq(ref0(exp)).seq(ref0(exp)),
    char('a'),
  ].toChoiceParser();
}
''');
        await client.sendRequest('petitparser/inspectGrammar', {
          'filePath': slowPath,
        });
        try {
          await client.sendRequest('petitparser/run', {
            'filePath': slowPath,
            'input': 'aaaaaaaaaaaaaaaaaaaaaaaaaaa!',
            'maxSteps': 50000000,
            'timeoutMs': 10,
          });
          fail('Expected RpcException for worker timeout');
        } on rpc.RpcException catch (e) {
          check(e.code).equals(rpcRequestTimedOutErrorCode);
        }
      } finally {
        await client.sendRequest('shutdown');
        await client.close();
        await listenFuture;
        await serverDone;
      }
    });
  });

  group('PetitParserMcpServer & CLI executables', () {
    late Directory pkgDir;

    setUp(() {
      pkgDir = _createSamplePackage();
    });

    tearDown(() {
      pkgDir.deleteSync(recursive: true);
    });

    test(
      'exposes all 5 MCP tools over dart_mcp and executes them end-to-end',
      () async {
        final pipe = StreamChannelController<String>();
        final mcpServer = PetitParserMcpServer.fromStreamChannel(pipe.foreign);
        final mcpClient = MCPClient(
          Implementation(name: 'test-client', version: '0.1.0'),
        );
        final conn = mcpClient.connectServer(pipe.local);

        final initResult = await conn.initialize(
          InitializeRequest(
            protocolVersion: ProtocolVersion.latestSupported,
            capabilities: ClientCapabilities(),
            clientInfo: mcpClient.implementation,
          ),
        );
        check(initResult.serverInfo.name).equals('petitparser-tools');
        conn.notifyInitialized();

        final toolsResult = await conn.listTools();
        final toolNames = {for (final t in toolsResult.tools) t.name};
        check(toolNames).contains('petitparser_discover_parsers');
        check(toolNames).contains('petitparser_inspect_grammar');
        check(toolNames).contains('petitparser_rule_sets');
        check(toolNames).contains('petitparser_dependency_graph');
        check(toolNames.contains('petitparser_optimizer_diff')).isFalse;
        check(toolNames.contains('petitparser_generate_samples')).isFalse;
        check(toolNames).contains('petitparser_run');
        final runTool = toolsResult.tools.firstWhere(
          (t) => t.name == 'petitparser_run',
        );
        final runProps = runTool.inputSchema.properties;
        check(runProps).isNotNull();
        check(runProps!.containsKey('maxDebugSteps')).isTrue;

        final grammarPath = p.normalize(
          p.absolute(p.join(pkgDir.path, 'lib', 'grammar.dart')),
        );

        // Call petitparser_discover_parsers.
        final discCall = await conn.callTool(
          CallToolRequest(
            name: 'petitparser_discover_parsers',
            arguments: {'directoryPath': pkgDir.path},
          ),
        );
        check(discCall.isError ?? false).isFalse;
        final discJson = jsonDecode(
          (discCall.content.first as TextContent).text,
        ) as Map<String, Object?>;
        check(
          (discJson['summary'] as Map<String, Object?>)['parserCount'] as int,
        ).isGreaterOrEqual(5);

        // Call petitparser_run.
        final runCall = await conn.callTool(
          CallToolRequest(
            name: 'petitparser_run',
            arguments: {'filePath': grammarPath, 'input': '10 + 20'},
          ),
        );
        check(runCall.isError ?? false).isFalse;
        final runJson = jsonDecode(
          (runCall.content.first as TextContent).text,
        ) as Map<String, Object?>;
        check(runJson['isSuccess']).equals(true);
        check(runJson['isFullMatch']).equals(true);
        check(runJson['valueTree']).isNotNull();
        check(runJson['debugSteps'] as List).isEmpty;

        // Opting into maxDebugSteps on MCP petitparser_run returns steps.
        final runDebugCall = await conn.callTool(
          CallToolRequest(
            name: 'petitparser_run',
            arguments: {
              'filePath': grammarPath,
              'input': '10 + 20',
              'maxDebugSteps': 10,
            },
          ),
        );
        check(runDebugCall.isError ?? false).isFalse;
        final runDebugJson = jsonDecode(
          (runDebugCall.content.first as TextContent).text,
        ) as Map<String, Object?>;
        check(runDebugJson['debugSteps'] as List).isNotEmpty;

        // Call petitparser_rule_sets on parametrized parser returns structured
        // non-crashing response.
        final setsCall = await conn.callTool(
          CallToolRequest(
            name: 'petitparser_rule_sets',
            arguments: {'filePath': grammarPath, 'ruleName': 'token'},
          ),
        );
        final setsJson = jsonDecode(
          (setsCall.content.first as TextContent).text,
        ) as Map<String, Object?>;
        check(setsJson['errorKind']).equals('parametrized_parser');

        await conn.shutdown();
        await mcpServer.shutdown();
      },
    );

    test('thin executables bin/petitparser_ide_server.dart and '
        'bin/petitparser_mcp_server.dart run over stdio', () async {
      final ideServerBin = _locateIdeServerBin('petitparser_ide_server.dart');
      final mcpServerBin = _locateIdeServerBin('petitparser_mcp_server.dart');
      final tmpDir = Directory.systemTemp.createTempSync('pp_stdio_bins_');
      final spawned = <Process>[];
      try {
        // Precompile both entrypoints once so the 6 stdio checks avoid
        // redundant cold `dart run` CFE compilations on slow CI runners.
        final ideDill = p.join(tmpDir.path, 'ide_server.dill');
        final mcpDill = p.join(tmpDir.path, 'mcp_server.dill');
        final compileIde = await Process.run(Platform.resolvedExecutable, [
          'compile',
          'kernel',
          ideServerBin,
          '-o',
          ideDill,
        ]);
        check(
          because: 'compile ide_server failed: ${compileIde.stderr}',
          compileIde.exitCode,
        ).equals(0);
        final compileMcp = await Process.run(Platform.resolvedExecutable, [
          'compile',
          'kernel',
          mcpServerBin,
          '-o',
          mcpDill,
        ]);
        check(
          because: 'compile mcp_server failed: ${compileMcp.stderr}',
          compileMcp.exitCode,
        ).equals(0);

        Future<Process> startBin(String dill, List<String> args) async {
          final proc = await Process.start(Platform.resolvedExecutable, [
            dill,
            ...args,
          ]);
          spawned.add(proc);
          return proc;
        }

        // 1. IDE JSON-RPC mode (--framing=line).
        final ideProc = await startBin(ideDill, [
          '--framing=line',
          '--idle-timeout=0',
        ]);
        final ideLines = ideProc.stdout
            .transform(utf8.decoder)
            .transform(const LineSplitter());
        final ideQueue = StreamIterator<String>(ideLines);

        ideProc.stdin.writeln(
          jsonEncode({'jsonrpc': '2.0', 'id': 1, 'method': 'petitparser/ping'}),
        );
        check(await ideQueue.moveNext()).isTrue;
        final pingResp = jsonDecode(ideQueue.current) as Map<String, Object?>;
        check((pingResp['result'] as Map<String, Object?>)['ok']).equals(true);

        ideProc.stdin.writeln(
          jsonEncode({'jsonrpc': '2.0', 'id': 2, 'method': 'shutdown'}),
        );
        check(await ideQueue.moveNext()).isTrue;
        final shutResp = jsonDecode(ideQueue.current) as Map<String, Object?>;
        check(shutResp['id']).equals(2);
        check(shutResp['result']).isNull;
        await ideQueue.cancel();
        await ideProc.stdin.close();
        check(await ideProc.exitCode).equals(0);

        // 2. Dedicated MCP executable bin/petitparser_mcp_server.dart.
        final mcpProc = await startBin(mcpDill, const []);
        final mcpLines = mcpProc.stdout
            .transform(utf8.decoder)
            .transform(const LineSplitter());
        final mcpQueue = StreamIterator<String>(mcpLines);

        mcpProc.stdin.writeln(
          jsonEncode({
            'jsonrpc': '2.0',
            'id': 1,
            'method': 'initialize',
            'params': {
              'protocolVersion': ProtocolVersion.latestSupported.versionString,
              'capabilities': <String, Object?>{},
              'clientInfo': {'name': 'stdio-test', 'version': '0.1.0'},
            },
          }),
        );
        check(await mcpQueue.moveNext()).isTrue;
        final initResp = jsonDecode(mcpQueue.current) as Map<String, Object?>;
        final serverInfo =
            (initResp['result'] as Map<String, Object?>)['serverInfo']
                as Map<String, Object?>;
        check(serverInfo['name']).equals('petitparser-tools');

        await mcpQueue.cancel();
        await mcpProc.stdin.close();
        check(await mcpProc.exitCode).equals(0);

        // 3. IDE server running in --mcp mode.
        final ideMcpProc = await startBin(ideDill, [
          '--mcp',
          '--idle-timeout=0',
        ]);
        final ideMcpLines = ideMcpProc.stdout
            .transform(utf8.decoder)
            .transform(const LineSplitter());
        final ideMcpQueue = StreamIterator<String>(ideMcpLines);

        ideMcpProc.stdin.writeln(
          jsonEncode({
            'jsonrpc': '2.0',
            'id': 1,
            'method': 'initialize',
            'params': {
              'protocolVersion': ProtocolVersion.latestSupported.versionString,
              'capabilities': <String, Object?>{},
              'clientInfo': {'name': 'ide-mcp-test', 'version': '0.1.0'},
            },
          }),
        );
        check(await ideMcpQueue.moveNext()).isTrue;
        final ideMcpResp =
            jsonDecode(ideMcpQueue.current) as Map<String, Object?>;
        final ideMcpInfo =
            (ideMcpResp['result'] as Map<String, Object?>)['serverInfo']
                as Map<String, Object?>;
        check(ideMcpInfo['name']).equals('petitparser-tools');

        await ideMcpQueue.cancel();
        await ideMcpProc.stdin.close();
        check(await ideMcpProc.exitCode).equals(0);

        // 4. Default --framing=lsp exits promptly on `shutdown` AND on
        // `--idle-timeout=1` EVEN WHILE stdin remains open!
        List<int> lspFrame(Map<String, Object?> msg) {
          final body = utf8.encode(jsonEncode(msg));
          final hdr = ascii.encode('Content-Length: ${body.length}\r\n\r\n');
          return [...hdr, ...body];
        }

        final lspProc = await startBin(ideDill, ['--idle-timeout=0']);
        final lspBytes = <int>[];
        final lspSub = lspProc.stdout.listen(lspBytes.addAll);
        lspProc.stdin.add(
          lspFrame({'jsonrpc': '2.0', 'id': 1, 'method': 'petitparser/ping'}),
        );
        lspProc.stdin.add(
          lspFrame({'jsonrpc': '2.0', 'id': 2, 'method': 'shutdown'}),
        );
        await lspProc.stdin.flush();
        // Deliberately do NOT close lspProc.stdin before checking exitCode!
        check(await lspProc.exitCode.timeout(const Duration(seconds: 45)))
            .equals(0);
        await lspSub.cancel();
        final lspOut = utf8.decode(lspBytes);
        check(lspOut).contains('Content-Length:');
        check(lspOut).contains('"ok":true');

        // 5. Automatic idle shutdown exits process with stdin still open.
        final idleProc = await startBin(ideDill, ['--idle-timeout=1']);
        check(await idleProc.exitCode.timeout(const Duration(seconds: 45)))
            .equals(0);

        // 6. Dedicated MCP executable also exits cleanly on --idle-timeout=1
        // while stdin remains open.
        final mcpIdleProc = await startBin(mcpDill, ['--idle-timeout=1']);
        check(await mcpIdleProc.exitCode.timeout(const Duration(seconds: 45)))
            .equals(0);
      } finally {
        for (final proc in spawned) {
          proc.kill();
        }
        tmpDir.deleteSync(recursive: true);
      }
    }, timeout: const Timeout.factor(2));

    test('WorkspaceAnalysisManager scopes Pub Workspace members to workspace '
        'root and sibling standalone packages to their own root', () async {
      final wsDir = Directory.systemTemp.createTempSync('pp_ws_scope_test_');
      try {
        File(p.join(wsDir.path, 'pubspec.yaml')).writeAsStringSync('''
name: _root_ws
environment:
  sdk: ^3.14.0
workspace:
  - packages/member_a
''');
        final memberFile = File(
          p.join(wsDir.path, 'packages', 'member_a', 'lib', 'a.dart'),
        )..createSync(recursive: true);
        File(p.join(wsDir.path, 'packages', 'member_a', 'pubspec.yaml'))
            .writeAsStringSync('''
name: member_a
resolution: workspace
environment:
  sdk: ^3.14.0
''');
        final standaloneFile = File(
          p.join(wsDir.path, 'standalone_pkg', 'lib', 'b.dart'),
        )..createSync(recursive: true);
        File(p.join(wsDir.path, 'standalone_pkg', 'pubspec.yaml'))
            .writeAsStringSync('''
name: standalone_pkg
environment:
  sdk: ^3.14.0
''');

        final manager = WorkspaceAnalysisManager();
        addTearDown(manager.dispose);

        check(manager.resolveContextRoot(memberFile.path))
            .equals(p.normalize(p.absolute(wsDir.path)));
        check(
          manager.resolveContextRoot(standaloneFile.path),
        ).equals(p.normalize(p.absolute(p.join(wsDir.path, 'standalone_pkg'))));
      } finally {
        wsDir.deleteSync(recursive: true);
      }
    });
  });
}
