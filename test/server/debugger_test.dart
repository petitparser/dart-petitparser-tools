import 'dart:async';
import 'dart:io';

import 'package:checks/checks.dart';
import 'package:json_rpc_2/json_rpc_2.dart' as rpc;
import 'package:path/path.dart' as p;
import 'package:petitparser_tools/petitparser_tools.dart';
import 'package:petitparser_tools/src/server/live_debug_harness.dart';
import 'package:stream_channel/stream_channel.dart';
import 'package:test/test.dart';

import '../static_analysis/test_helpers.dart';

Directory _createDebugPackage({String packageName = 'debug_sample_pkg'}) {
  final dir = Directory.systemTemp.createTempSync('pp_debug_test_');
  File(p.join(dir.path, 'pubspec.yaml')).writeAsStringSync('''
name: $packageName
environment:
  sdk: ^3.10.0
dependencies:
  petitparser: ^7.3.0
''');

  final workspaceConfigPath = _locateWorkspacePackageConfig();
  writeResolvedPackageConfig(
    File(p.join(dir.path, '.dart_tool', 'package_config.json')),
    sourceConfig: File(workspaceConfigPath),
    extraPackage: {
      'name': packageName,
      'rootUri': '..',
      'packageUri': 'lib/',
      'languageVersion': '3.10',
    },
  );

  File(p.join(dir.path, 'lib', 'sample_grammar.dart'))
    ..createSync(recursive: true)
    ..writeAsStringSync(r'''
import 'package:petitparser/petitparser.dart';

class AstResult {
  const AstResult(this.value);
  final String value;
  @override
  String toString() => 'AstResult($value)';
}

class DebugGrammar extends GrammarDefinition<AstResult> {
  @override
  Parser<AstResult> start() => ref0(expr).end();

  Parser<AstResult> expr() => [ref0(branchA), ref0(branchB)].toChoiceParser();

  Parser<AstResult> branchA() =>
      seq2(ref0(evenNumber), char('!')).map((v) => AstResult('A:${v.$1}'));

  Parser<AstResult> branchB() =>
      seq2(ref0(evenNumber), char('?')).map((v) => AstResult('B:${v.$1}'));

  Parser<int> evenNumber() => digit()
      .plus()
      .flatten(message: 'digits expected')
      .map(int.parse)
      .where((n) => n.isEven, message: 'even number required');
}

class ConfiguredGrammar extends GrammarDefinition<String> {
  ConfiguredGrammar(this.tag);
  final String tag;

  @override
  Parser<String> start() => (string(tag) & any().star()).flatten().end();
}

class _PrivateGrammar extends GrammarDefinition<String> {
  @override
  Parser<String> start() => char('x').end();
}

final Parser<String> standaloneQuoted =
    (char("'") & noneOf("'").star() & char("'")).flatten().end();

// Regression fixtures: top-level parsers whose names previously shadowed
// generated local variables (`parser`, `target`) in debug_<hash>.dart.
final Parser<String> parser = digit().plus().flatten().end();
final Parser<String> target = letter().plus().flatten().end();

class ThrowingGrammar extends GrammarDefinition<int> {
  @override
  Parser<int> start() => ref0(boom).end();

  Parser<int> boom() => digit()
      .plus()
      .flatten()
      .map((s) => throw FormatException('kaboom:$s'));
}
''');

  return dir;
}

String _locateWorkspacePackageConfig() {
  var current = Directory.current.absolute.path;
  while (true) {
    final candidate = p.join(current, '.dart_tool', 'package_config.json');
    if (File(candidate).existsSync()) return candidate;
    final parent = p.dirname(current);
    if (parent == current) {
      throw StateError('Could not locate workspace package_config.json');
    }
    current = parent;
  }
}

void main() {
  group('Level 1 Time-Travel Debugger & Level 2 Debug in Dart harness', () {
    late Directory tempPkg;
    late String grammarFile;
    late PetitParserIdeService service;

    setUp(() {
      tempPkg = _createDebugPackage();
      grammarFile = p.join(tempPkg.path, 'lib', 'sample_grammar.dart');
      service = PetitParserIdeService(
        debugHarnessManager: LiveDebugHarnessManager(
          staleScriptMaxAge: const Duration(milliseconds: 50),
        ),
      );
    });

    tearDown(() async {
      await service.dispose();
      if (tempPkg.existsSync()) {
        tempPkg.deleteSync(recursive: true);
      }
    });

    test(
      'Level 1 emits deduplicated debugSpans + debugSteps in Static Mode and '
      'Live Mode with configurable maxDebugSteps',
      () async {
        // 1. Static Mode
        final staticRes = await service.runParser(
          filePath: grammarFile,
          grammarName: 'DebugGrammar',
          input: '42?',
          mode: 'static',
          maxDebugSteps: 20000,
        );
        final staticSteps = (staticRes['debugSteps'] as List)
            .cast<Map<String, Object?>>();
        final staticLabels = (staticRes['debugLabels'] as List).cast<String>();
        final staticSpans = (staticRes['debugSpans'] as List)
            .cast<Map<String, Object?>>();
        check(staticRes['debugStepsTruncated']).equals(false);
        check(staticSteps).isNotEmpty;
        check(staticLabels).isNotEmpty;
        check(staticLabels.length).isLessThan(staticSteps.length);
        check(staticSpans).isNotEmpty;
        check(staticSpans.length).isLessThan(staticSteps.length);
        for (final step in staticSteps) {
          check(step.containsKey('label')).isFalse;
          check(step.containsKey('ruleName')).isFalse;
          check(step.containsKey('ruleStack')).isFalse;
          final labelId = step['labelId'] as int;
          check(labelId).isGreaterOrEqual(0);
          check(labelId).isLessThan(staticLabels.length);
          final ruleNameId = step['ruleNameId'] as int?;
          if (ruleNameId != null) {
            check(ruleNameId).isGreaterOrEqual(0);
            check(ruleNameId).isLessThan(staticLabels.length);
          }
          final parentIndex = step['parentIndex'] as int?;
          if (parentIndex != null) {
            check(parentIndex).isGreaterOrEqual(0);
            check(parentIndex).isLessThan(step['index'] as int);
          }
          final spanId = step['spanId'] as int?;
          if (spanId != null) {
            check(spanId).isGreaterOrEqual(0);
            check(spanId).isLessThan(staticSpans.length);
            check(staticSpans[spanId]['filePath']).equals(grammarFile);
          }
        }
        // Backtracking revisit of evenNumber at offset 0.
        check(
          staticSteps.any(
            (s) =>
                staticLabels[s['labelId'] as int] == 'evenNumber' &&
                s['phase'] == 'enter' &&
                (s['visitCount'] as int) >= 2,
          ),
        ).isTrue;

        // 2. Live Mode (real .map() AstResult + real .where() predicate)
        final liveRes = await service.runParser(
          filePath: grammarFile,
          grammarName: 'DebugGrammar',
          input: '42?',
          mode: 'live',
          allowLive: true,
          maxDebugSteps: 20000,
        );
        check(liveRes['isSuccess']).equals(true);
        check(liveRes['valuePreview']).equals('AstResult(B:42)');
        final liveSteps = (liveRes['debugSteps'] as List)
            .cast<Map<String, Object?>>();
        final liveLabels = (liveRes['debugLabels'] as List).cast<String>();
        final liveSpans = (liveRes['debugSpans'] as List)
            .cast<Map<String, Object?>>();
        check(liveRes['debugStepsTruncated']).equals(false);
        check(liveSteps).isNotEmpty;
        check(liveLabels).isNotEmpty;
        final liveProgress = (liveRes['progress'] as List)
            .cast<Map<String, Object?>>();
        check(liveProgress).isNotEmpty;
        check(liveProgress.first['step']).equals(0);
        check(liveProgress.last['step']).equals(liveSteps.length - 1);
        for (var i = 0; i < liveSteps.length; i++) {
          check(liveSteps[i]['step']).equals(i);
        }
        final livePolyMatch = RegExp(
          r'<polyline class="pp-prog-line" points="([^"]+)"',
        ).firstMatch(liveRes['progressSvg'] as String);
        check(livePolyMatch).isNotNull();
        final livePolyPts = livePolyMatch!.group(1)!.split(' ');
        check(livePolyPts.first).startsWith('8.0,');
        check(livePolyPts.last).startsWith('552.0,');
        check(liveProgress.any((p) => ((p['depth'] as int?) ?? 0) > 0)).isTrue;
        check(liveRes['progressSvg'] as String).contains('pp-prog-depth-area');
        check(liveLabels.length).isLessThan(liveSteps.length);
        check(liveSpans).isNotEmpty;
        for (final step in liveSteps) {
          check(step.containsKey('label')).isFalse;
          check(step.containsKey('ruleName')).isFalse;
          check(step.containsKey('ruleStack')).isFalse;
          final parentIndex = step['parentIndex'] as int?;
          if (parentIndex != null) {
            check(parentIndex).isGreaterOrEqual(0);
            check(parentIndex).isLessThan(step['index'] as int);
          }
        }
        check(
          liveSteps.any(
            (s) =>
                liveLabels[s['labelId'] as int] == 'branchB' &&
                s['phase'] == 'exit' &&
                s['outcome'] == 'success' &&
                s['valuePreview'] == 'AstResult(B:42)' &&
                s['spanId'] != null,
          ),
        ).isTrue;

        // Live Mode with labeledOnly: false chains parentIndex through non-rule combinators too.
        final liveDetailed = await service.runParser(
          filePath: grammarFile,
          grammarName: 'DebugGrammar',
          input: '42?',
          mode: 'live',
          allowLive: true,
          labeledOnly: false,
          maxDebugSteps: 20000,
        );
        final detailedSteps = (liveDetailed['debugSteps'] as List)
            .cast<Map<String, Object?>>();
        check(
          detailedSteps.any((s) {
            final pIdx = s['parentIndex'] as int?;
            return s['isRule'] == false &&
                pIdx != null &&
                detailedSteps[pIdx]['isRule'] == false;
          }),
        ).isTrue;

        // Live Mode respects maxDebugSteps cap!
        final liveCapped = await service.runParser(
          filePath: grammarFile,
          grammarName: 'DebugGrammar',
          input: '42?',
          mode: 'live',
          allowLive: true,
          maxDebugSteps: 3,
        );
        check((liveCapped['debugSteps'] as List).length).equals(3);
        check(liveCapped['debugStepsTruncated']).equals(true);

        // Live Mode captures runtime exception detail on aborted exit steps.
        final liveBoom = await service.runParser(
          filePath: grammarFile,
          grammarName: 'ThrowingGrammar',
          input: '99',
          mode: 'live',
          allowLive: true,
          maxDebugSteps: 100,
        );
        check(liveBoom['runtimeError']).isNotNull();
        final boomSteps = (liveBoom['debugSteps'] as List)
            .cast<Map<String, Object?>>();
        final boomLabels = (liveBoom['debugLabels'] as List).cast<String>();
        check(
          boomSteps.any(
            (s) =>
                boomLabels[s['labelId'] as int] == 'boom' &&
                s['phase'] == 'exit' &&
                s['outcome'] == 'aborted' &&
                (s['failureMessage'] as String? ?? '').contains('kaboom:99'),
          ),
        ).isTrue;
      },
    );

    test('Level 2 prepareDebugHarness enforces allowLive gate, writes '
        'executable .dart_tool/petitparser_ide/debug_<hash>.dart scripts for '
        'grammars, rules, factories, standalones & tricky inputs, and auto-prunes', () async {
      // Security gate: allowLive: false MUST throw ArgumentError.
      await check(
        service.prepareDebugHarness(
          filePath: grammarFile,
          grammarName: 'DebugGrammar',
          input: '42?',
          allowLive: false,
        ),
      ).throws<ArgumentError>();

      // Ineligible private grammar returns eligible: false and writes no script.
      final priv = await service.prepareDebugHarness(
        filePath: grammarFile,
        grammarName: '_PrivateGrammar',
        input: 'x',
        allowLive: true,
      );
      check(priv['eligible']).equals(false);
      check(priv['scriptPath']).isNull;
      final privElig = priv['eligibility'] as Map<String, Object?>;
      check(privElig['reasonKind']).equals('private_class');

      // Seed a stale debug script in .dart_tool/petitparser_ide/ and wait past
      // staleScriptMaxAge (50ms) to verify automatic pruning on launch.
      final harnessDir = p.join(tempPkg.path, '.dart_tool', 'petitparser_ide');
      Directory(harnessDir).createSync(recursive: true);
      final staleScript = File(p.join(harnessDir, 'debug_stale0000.dart'))
        ..writeAsStringSync('// stale');
      await Future<void>.delayed(const Duration(milliseconds: 80));

      // 1. Concrete GrammarDefinition (start) — execute directly with `dart`
      //    WITHOUT passing `--packages=` to confirm Dart-Code native resolution.
      final gramPrepared = await service.prepareDebugHarness(
        filePath: grammarFile,
        grammarName: 'DebugGrammar',
        input: '42?',
        allowLive: true,
      );
      check(gramPrepared['eligible']).equals(true);
      final gramScript = gramPrepared['scriptPath'] as String;
      check(p.basename(gramScript)).startsWith('debug_');
      check(File(gramScript).existsSync()).isTrue;
      check(
        staleScript.existsSync(),
        because: 'Stale debug script must be auto-pruned on launch',
      ).isFalse;
      check(File(p.join(harnessDir, '.gitignore')).existsSync()).isTrue;

      final gramExec = await Process.run(Platform.resolvedExecutable, [
        gramScript,
      ], workingDirectory: gramPrepared['workingDirectory'] as String);
      check(gramExec.exitCode).equals(0);
      check(gramExec.stdout as String).contains('FULL MATCH');
      check(gramExec.stdout as String).contains('AstResult(B:42)');

      // 2. Specific parser rule (`evenNumber`) with optimized: true.
      final rulePrepared = await service.prepareDebugHarness(
        filePath: grammarFile,
        grammarName: 'DebugGrammar',
        ruleName: 'evenNumber',
        input: '88',
        optimized: true,
        allowLive: true,
      );
      check(rulePrepared['eligible']).equals(true);
      final ruleScript = rulePrepared['scriptPath'] as String;
      final ruleExec = await Process.run(Platform.resolvedExecutable, [
        ruleScript,
      ], workingDirectory: rulePrepared['workingDirectory'] as String);
      check(ruleExec.exitCode).equals(0);
      check(ruleExec.stdout as String).contains('Value (int): 88');

      // 3. Custom factory + tricky string input (quotes, $, backslash, newline, unicode).
      const trickyInput = "TAG:it's \$100 \\ line2\n\tcafé 🚀";
      final factoryPrepared = await service.prepareDebugHarness(
        filePath: grammarFile,
        grammarName: 'ConfiguredGrammar',
        input: trickyInput,
        factories: {'ConfiguredGrammar': "ConfiguredGrammar('TAG:')"},
        allowLive: true,
      );
      check(factoryPrepared['eligible']).equals(true);
      final factoryScript = factoryPrepared['scriptPath'] as String;
      final factoryExec = await Process.run(Platform.resolvedExecutable, [
        factoryScript,
      ], workingDirectory: factoryPrepared['workingDirectory'] as String);
      check(factoryExec.exitCode).equals(0);
      check(factoryExec.stdout as String).contains('FULL MATCH');
      check(factoryExec.stdout as String).contains("it's \$100 \\ line2");
      check(factoryExec.stdout as String).contains('café 🚀');

      // 4. Standalone parser with empty string input (failure output).
      final standalonePrepared = await service.prepareDebugHarness(
        filePath: grammarFile,
        parserName: 'standaloneQuoted',
        input: '',
        allowLive: true,
      );
      check(standalonePrepared['eligible']).equals(true);
      final standaloneScript = standalonePrepared['scriptPath'] as String;
      final standaloneExec = await Process.run(Platform.resolvedExecutable, [
        standaloneScript,
      ], workingDirectory: standalonePrepared['workingDirectory'] as String);
      check(standaloneExec.exitCode).equals(0);
      check(standaloneExec.stdout as String).contains('FAILURE at offset 0');

      // 5. Regression: standalone top-level parsers named `parser` and
      //    `target` must NEVER collide with generated local variables!
      final shadowParserPrepared = await service.prepareDebugHarness(
        filePath: grammarFile,
        parserName: 'parser',
        input: '1234',
        allowLive: true,
      );
      check(shadowParserPrepared['eligible']).equals(true);
      final shadowParserScript = shadowParserPrepared['scriptPath'] as String;
      final shadowParserExec = await Process.run(Platform.resolvedExecutable, [
        shadowParserScript,
      ], workingDirectory: shadowParserPrepared['workingDirectory'] as String);
      check(
        shadowParserExec.exitCode,
        because: 'stderr: ${shadowParserExec.stderr}',
      ).equals(0);
      check(shadowParserExec.stdout as String).contains('FULL MATCH');
      check(shadowParserExec.stdout as String).contains('1234');

      final shadowTargetPrepared = await service.prepareDebugHarness(
        filePath: grammarFile,
        parserName: 'target',
        input: 'hello',
        allowLive: true,
      );
      check(shadowTargetPrepared['eligible']).equals(true);
      final shadowTargetScript = shadowTargetPrepared['scriptPath'] as String;
      final shadowTargetExec = await Process.run(Platform.resolvedExecutable, [
        shadowTargetScript,
      ], workingDirectory: shadowTargetPrepared['workingDirectory'] as String);
      check(
        shadowTargetExec.exitCode,
        because: 'stderr: ${shadowTargetExec.stderr}',
      ).equals(0);
      check(shadowTargetExec.stdout as String).contains('FULL MATCH');
      check(shadowTargetExec.stdout as String).contains('hello');

      // Cleanup specific script removes ONLY that file and rejects unsafe paths.
      final unsafeClean = await service.cleanupDebugHarness(
        scriptPath: grammarFile,
      );
      check(unsafeClean['removed']).equals(0);
      check(File(grammarFile).existsSync()).isTrue;

      final oneClean = await service.cleanupDebugHarness(
        scriptPath: gramScript,
      );
      check(oneClean['removed']).equals(1);
      check(File(gramScript).existsSync()).isFalse;
      check(File(ruleScript).existsSync()).isTrue;

      // Disposing the service cleans up ALL remaining tracked debug scripts!
      await service.dispose();
      check(File(ruleScript).existsSync()).isFalse;
      check(File(factoryScript).existsSync()).isFalse;
      check(File(standaloneScript).existsSync()).isFalse;
      check(File(shadowParserScript).existsSync()).isFalse;
      check(File(shadowTargetScript).existsSync()).isFalse;
    });

    test('JSON-RPC exposes prepareDebugHarness, cleanupDebugHarness, and '
        'maxDebugSteps, while ping advertises debugger capabilities', () async {
      final clientToServer = StreamController<String>();
      final serverToClient = StreamController<String>();
      final serverChannel = StreamChannel<String>(
        clientToServer.stream,
        serverToClient.sink,
      );
      final clientChannel = StreamChannel<String>(
        serverToClient.stream,
        clientToServer.sink,
      );

      final rpcServer = PetitParserRpcServer(
        serverChannel,
        service: service,
        ownsService: false,
        idleTimeout: null,
      );
      final rpcClient = rpc.Client(clientChannel);
      unawaited(rpcServer.listen());
      unawaited(rpcClient.listen());

      try {
        final ping = await rpcClient.sendRequest(
          'petitparser/ping',
        ) as Map<String, Object?>;
        final caps = (ping['capabilities'] as List).cast<String>();
        check(caps).contains('timeTravelDebugger');
        check(caps).contains('prepareDebugHarness');

        final pg = await rpcClient.sendRequest('petitparser/run', {
          'filePath': grammarFile,
          'grammarName': 'DebugGrammar',
          'input': '42?',
          'maxDebugSteps': 5,
        }) as Map<String, Object?>;
        check((pg['debugSteps'] as List).length).equals(5);
        check(pg['debugStepsTruncated']).equals(true);

        final prepared = await rpcClient.sendRequest(
          'petitparser/prepareDebugHarness',
          {
            'filePath': grammarFile,
            'grammarName': 'DebugGrammar',
            'input': '42?',
            'allowLive': true,
          },
        ) as Map<String, Object?>;
        check(prepared['eligible']).equals(true);
        final scriptPath = prepared['scriptPath'] as String;
        check(File(scriptPath).existsSync()).isTrue;

        final cleaned = await rpcClient.sendRequest(
          'petitparser/cleanupDebugHarness',
          {'scriptPath': scriptPath},
        ) as Map<String, Object?>;
        check(cleaned['ok']).equals(true);
        check(cleaned['removed']).equals(1);
        check(File(scriptPath).existsSync()).isFalse;
      } finally {
        await rpcClient.close();
        await rpcServer.close();
      }
    });
  });
}
