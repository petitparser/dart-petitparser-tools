import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:checks/checks.dart';
import 'package:dart_mcp/client.dart';
import 'package:json_rpc_2/json_rpc_2.dart' as rpc;
import 'package:path/path.dart' as p;
import 'package:petitparser_ide_server/petitparser_ide_server.dart';
import 'package:stream_channel/stream_channel.dart';
import 'package:test/test.dart';

/// Builds a realistic multi-file Dart package with cross-library mixins,
/// standalone parsers, and inline/loop/closure parsers.
Directory _createSamplePackage() {
  final dir = Directory.systemTemp.createTempSync('pp_ide_server_test_');
  final workspaceConfig = File('.dart_tool/package_config.json');
  File(p.join(dir.path, '.dart_tool', 'package_config.json'))
    ..createSync(recursive: true)
    ..writeAsStringSync(workspaceConfig.readAsStringSync());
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

      // Static Mode Playground runs across all 3 files with zero OpaqueParser!
      final play1 = await service.runPlayground(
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

      final playHex = await service.runPlayground(
        filePath: grammarPath,
        input: '0xFF + foo',
      );
      check(playHex['isSuccess']).equals(true);
      check(playHex['isFullMatch']).equals(true);

      final playDecimalAfterOverlay = await service.runPlayground(
        filePath: grammarPath,
        input: '123',
      );
      check(playDecimalAfterOverlay['isSuccess']).equals(false);

      // Removing the overlay reverts immediately to disk contents.
      await service.removeOverlay(filePath: lexicalPath);
      final playDecimalRestored = await service.runPlayground(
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
        check(summary['recommendationCount'] as int).isGreaterOrEqual(2);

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
        check(recCodes).contains('cache_grammar_build');
        check(recCodes).contains('cache_parser_instance');
      },
    );

    test('ruleSets, railroadSvg, dependencyGraph, optimizerDiff, codeLens, and '
        'diagnostics work coherently on multi-file grammar', () async {
      final grammarPath = p.normalize(
        p.absolute(p.join(pkgDir.path, 'lib', 'grammar.dart')),
      );

      // Rule sets: valid rule, parameterized macro, missing rule.
      final exprSets = await service.ruleSets(
        filePath: grammarPath,
        ruleName: 'expr',
      );
      check(exprSets['ok']).equals(true);
      check((exprSets['firstSet'] as List).isNotEmpty).isTrue;
      check((exprSets['callees'] as List).contains('term')).isTrue;

      final macroSets = await service.ruleSets(
        filePath: grammarPath,
        ruleName: 'token',
      );
      check(macroSets['ok']).equals(false);
      check(macroSets['errorKind']).equals('parameterized_macro');
      check(macroSets['parameterCount']).equals(1);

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

      // Optimizer diff (executed in worker isolate).
      final opt = await service.optimizerDiff(
        filePath: grammarPath,
        includeBeforeAfterSvg: true,
      );
      check(opt['beforeNodeCount'] as int).isGreaterThan(0);
      check(opt['beforeSvg'] as String).contains('<svg');
      check(opt['afterSvg'] as String).contains('<svg');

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
        (l) => l['kind'] == 'production' && l['ruleName'] == 'start',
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
        (l) => l['kind'] == 'production' && l['ruleName'] == 'expr',
      );
      check(exprLens['incomingCount']).isA<int>();
      check(exprLens['outgoingCount']).isA<int>().isGreaterOrEqual(1);
      check(exprLens['callSiteCount']).isA<int>();

      final diags = await service.diagnostics(filePath: grammarPath);
      check(diags['diagnostics']).isA<List<Object?>>();

      // Min-depth DP sample generation via worker isolate.
      final gen = await service.generateSamples(
        filePath: grammarPath,
        count: 4,
        seed: 7,
      );
      check(gen['targetKind']).equals('grammar');
      check(gen['uninhabited']).equals(false);
      final genSamples = (gen['samples'] as List).cast<Map<String, Object?>>();
      check(genSamples.length).isGreaterOrEqual(3);
      check(genSamples.every((s) => s['verified'] == true)).isTrue;

      // Sample generation on parameterized macro rejects explicitly.
      await check(
        service.generateSamples(filePath: grammarPath, ruleName: 'token'),
      ).throws<ArgumentError>();

      // Emit sample unit test (auto-detects package:test, then package:checks
      // when pubspec declares checks, and computes surgical append edits).
      final emittedTest = await service.emitSampleTest(
        filePath: grammarPath,
        input: genSamples.first['text'] as String,
        expectedSuccess: true,
      );
      check(emittedTest['assertionStyle']).equals('test');
      check(emittedTest['targetFileExists']).equals(false);
      check(emittedTest['importUri'])
          .equals('package:sample_grammar_pkg/grammar.dart');
      check(emittedTest['fullFileContent'] as String)
          .contains('CalcGrammar().build()');

      // Add checks to pubspec.yaml and create an existing test file to verify
      // checks auto-detection + surgical appendEdits.
      final pubspecFile = File(p.join(pkgDir.path, 'pubspec.yaml'));
      pubspecFile.writeAsStringSync(
        '${pubspecFile.readAsStringSync()}\ndev_dependencies:\n  checks: ^0.4.0\n  test: ^1.30.0\n',
      );
      final suggestedPath = emittedTest['suggestedTestFilePath'] as String;
      File(suggestedPath)
        ..createSync(recursive: true)
        ..writeAsStringSync('''
import 'package:test/test.dart';

void main() {
  group('CalcGrammar', () {
    test('existing', () {
      expect(1, 1);
    });
  });
}
''');

      final emittedChecks = await service.emitSampleTest(
        filePath: grammarPath,
        ruleName: 'expr',
        input: '1 + 2',
        expectedSuccess: true,
        matchedPosition: 5,
      );
      check(emittedChecks['assertionStyle']).equals('checks');
      check(emittedChecks['targetFileExists']).equals(true);
      check(emittedChecks['testCode'] as String)
          .contains('definition.buildFrom(ref0(definition.expr))');
      check(emittedChecks['testCode'] as String).contains('check(result)');
      check((emittedChecks['appendEdits'] as List).length).equals(2);
    });

    test(
      'emitSampleTest handles getters, rejects private/local/non-instantiable '
      'targets, respects dirty buffers, and emitted tests pass dart test',
      () async {
        final gettersPath = p.normalize(
          p.absolute(p.join(pkgDir.path, 'lib', 'getters.dart')),
        );
        File(gettersPath).writeAsStringSync(r'''
import 'package:petitparser/petitparser.dart';

class ExprGrammar extends GrammarDefinition<Object?> {
  @override
  Parser start() => ref0(term).end();

  Parser term() => digit().plus().flatten();

  Parser _privateRule() => char('x');
}

class _PrivateGrammar extends GrammarDefinition<Object?> {
  @override
  Parser start() => digit().end();
}

Parser<String> get topLevelGetter => letter().plus().flatten();

Parser<String> buildTopLevelFn() => digit().plus().flatten();

Parser<String> get _privateParser => char('a');

class Holder {
  static Parser<String> get staticGetter => letter().plus().flatten();
  static Parser<String> staticMethod() => digit().plus().flatten();
  Parser<String> get instanceGetter => word().plus().flatten();
}

mixin NonInstantiableMixin {
  Parser<String> get instMember => digit().plus().flatten();
}

void helperWithLocal() {
  final localP = char('z').plus();
  localP.parse('zzz');
}
''');

        // 1. Top-level getter must NOT emit parentheses.
        final topGetterEmit = await service.emitSampleTest(
          filePath: gettersPath,
          parserName: 'topLevelGetter',
          input: 'hello',
          expectedSuccess: true,
          matchedPosition: 5,
          assertionStyle: 'checks',
        );
        check(topGetterEmit['testCode'] as String)
            .contains('final parser = topLevelGetter;');
        check(
          (topGetterEmit['testCode'] as String).contains('topLevelGetter()'),
        ).isFalse;

        // 2. Class static getter must NOT emit parentheses.
        final classGetterEmit = await service.emitSampleTest(
          filePath: gettersPath,
          parserName: 'Holder.staticGetter',
          input: 'abc',
          expectedSuccess: true,
          matchedPosition: 3,
          assertionStyle: 'test',
        );
        check(classGetterEmit['testCode'] as String)
            .contains('final parser = Holder.staticGetter;');
        check(
          (classGetterEmit['testCode'] as String).contains('staticGetter()'),
        ).isFalse;

        // 3. Class instance getter emits Holder().instanceGetter (no trailing ()).
        final instGetterEmit = await service.emitSampleTest(
          filePath: gettersPath,
          parserName: 'Holder.instanceGetter',
          input: 'a1',
          expectedSuccess: true,
          matchedPosition: 2,
          assertionStyle: 'test',
        );
        check(instGetterEmit['testCode'] as String)
            .contains('final parser = Holder().instanceGetter;');

        // 4. Rejects private grammar, private rule, private parser, and
        //    non-instantiable mixin instance member.
        await check(
          service.emitSampleTest(
            filePath: gettersPath,
            grammarName: '_PrivateGrammar',
            input: '1',
            expectedSuccess: true,
          ),
        ).throws<ArgumentError>();
        await check(
          service.emitSampleTest(
            filePath: gettersPath,
            grammarName: 'ExprGrammar',
            ruleName: '_privateRule',
            input: 'x',
            expectedSuccess: true,
          ),
        ).throws<ArgumentError>();
        await check(
          service.emitSampleTest(
            filePath: gettersPath,
            parserName: '_privateParser',
            input: 'a',
            expectedSuccess: true,
          ),
        ).throws<ArgumentError>();
        await check(
          service.emitSampleTest(
            filePath: gettersPath,
            parserName: 'NonInstantiableMixin.instMember',
            input: '1',
            expectedSuccess: true,
          ),
        ).throws<ArgumentError>();

        // 5. Dirty unsaved buffer passed via existingTestFileContent computes
        //    exact offsets without reading stale disk contents.
        final testPath = p.normalize(
          p.absolute(p.join(pkgDir.path, 'test', 'getters_test.dart')),
        );
        File(testPath)
          ..createSync(recursive: true)
          ..writeAsStringSync('void main() {}\n');
        const dirtyBuffer = '''
import 'package:checks/checks.dart';
import 'package:petitparser/petitparser.dart';
import 'package:test/test.dart';
import 'package:sample_grammar_pkg/getters.dart';

void main() {
  // Unsaved in-memory comment!
  group('ExprGrammar', () {
    test('seed', () {
      final parser = ExprGrammar().build();
      check(parser.parse('9')).isA<Success<dynamic>>();
    });
  });
}
''';
        final dirtyEmit = await service.emitSampleTest(
          filePath: gettersPath,
          grammarName: 'ExprGrammar',
          ruleName: 'term',
          input: '123',
          expectedSuccess: true,
          matchedPosition: 3,
          assertionStyle: 'checks',
          targetTestFilePath: testPath,
          existingTestFileContent: dirtyBuffer,
        );
        final edits = (dirtyEmit['appendEdits'] as List)
            .cast<Map<String, Object?>>();
        var updated = dirtyBuffer;
        for (final e in edits.reversed) {
          final offset = e['offset'] as int;
          final length = e['length'] as int;
          final newText = e['newText'] as String;
          updated = updated.replaceRange(offset, offset + length, newText);
        }
        check(updated).contains('// Unsaved in-memory comment!');
        check(updated).contains('definition.buildFrom(ref0(definition.term))');

        // 6. Write generated tests (checks + test + getters + surgical append)
        //    and actually execute `dart test` inside pkgDir to prove they
        //    compile cleanly and pass!
        File(testPath).writeAsStringSync(updated);
        final getterTestPath = p.normalize(
          p.absolute(
            p.join(pkgDir.path, 'test', 'getters_standalone_test.dart'),
          ),
        );
        File(getterTestPath)
            .writeAsStringSync(topGetterEmit['fullFileContent'] as String);
        final classGetterTestPath = p.normalize(
          p.absolute(p.join(pkgDir.path, 'test', 'getters_class_test.dart')),
        );
        File(classGetterTestPath)
            .writeAsStringSync(classGetterEmit['fullFileContent'] as String);

        final instGetterTestPath = p.normalize(
          p.absolute(p.join(pkgDir.path, 'test', 'getters_instance_test.dart')),
        );
        File(instGetterTestPath)
            .writeAsStringSync(instGetterEmit['fullFileContent'] as String);

        // Ensure pubspec declares test/checks dev_dependencies and
        // sample_grammar_pkg itself is resolvable in the temp package_config.
        File(p.join(pkgDir.path, 'pubspec.yaml')).writeAsStringSync('''
name: sample_grammar_pkg
environment:
  sdk: ^3.10.0
dependencies:
  petitparser: ^7.3.0
dev_dependencies:
  checks: ^0.4.0
  test: ^1.30.0
''');
        final pkgConfigFile = File(
          p.join(pkgDir.path, '.dart_tool', 'package_config.json'),
        );
        final pkgConfigJson = jsonDecode(
          pkgConfigFile.readAsStringSync(),
        ) as Map<String, Object?>;
        final pkgs = (pkgConfigJson['packages'] as List)
            .cast<Map<String, Object?>>();
        pkgs.add({
          'name': 'sample_grammar_pkg',
          'rootUri': Uri.directory(pkgDir.path).toString(),
          'packageUri': 'lib/',
          'languageVersion': '3.10',
        });
        pkgConfigFile.writeAsStringSync(jsonEncode(pkgConfigJson));

        final runTests = await Process.run(Platform.resolvedExecutable, [
          'test',
          testPath,
          getterTestPath,
          classGetterTestPath,
          instGetterTestPath,
        ], workingDirectory: pkgDir.path);
        check(
          runTests.exitCode,
          because: 'stdout:\n${runTests.stdout}\nstderr:\n${runTests.stderr}',
        ).equals(0);
      },
    );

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

      final res1 = await service.runPlayground(filePath: partPath, input: '42');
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
      final res2 = await service.runPlayground(
        filePath: partPath,
        input: 'abc',
      );
      final res3 = await service.runPlayground(filePath: partPath, input: '42');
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

    test('handles ping, inspectGrammar, discoverParsers, runPlayground, '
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

      final play = await client.sendRequest('petitparser/runPlayground', {
        'filePath': grammarPath,
        'input': '1 + 2',
      }) as Map<String, Object?>;
      check(play['isSuccess']).equals(true);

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
            'method': 'petitparser/runPlayground',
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
        check(err!['code']).equals(kRpcRequestCancelledErrorCode);

        await cancelPipe.local.sink.close();
        await cancelServerDone;
        await client.sendRequest('shutdown');
        await client.close();
        await serverDone;
      },
    );
  });

  group('PetitParserMcpServer & CLI executables', () {
    late Directory pkgDir;

    setUp(() {
      pkgDir = _createSamplePackage();
    });

    tearDown(() {
      pkgDir.deleteSync(recursive: true);
    });

    test('exposes all 7 MCP tools over dart_mcp and executes them end-to-end', () async {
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
      check(toolNames).contains('petitparser_optimizer_diff');
      check(toolNames).contains('petitparser_run_sample');
      check(toolNames).contains('petitparser_generate_samples');
      final runSampleTool = toolsResult.tools.firstWhere(
        (t) => t.name == 'petitparser_run_sample',
      );
      final runSampleProps = runSampleTool.inputSchema.properties;
      check(runSampleProps).isNotNull();
      check(runSampleProps!.containsKey('maxDebugSteps')).isTrue;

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
      check((discJson['summary'] as Map<String, Object?>)['parserCount'] as int)
          .isGreaterOrEqual(5);

      // Call petitparser_run_sample.
      final runCall = await conn.callTool(
        CallToolRequest(
          name: 'petitparser_run_sample',
          arguments: {'filePath': grammarPath, 'input': '10 + 20'},
        ),
      );
      check(runCall.isError ?? false).isFalse;
      final runJson = jsonDecode(
        (runCall.content.first as TextContent).text,
      ) as Map<String, Object?>;
      check(runJson['isSuccess']).equals(true);
      check(runJson['isFullMatch']).equals(true);
      check(runJson['debugSteps'] as List).isEmpty;

      // Opting into maxDebugSteps on MCP petitparser_run_sample returns steps.
      final runDebugCall = await conn.callTool(
        CallToolRequest(
          name: 'petitparser_run_sample',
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

      // Call petitparser_rule_sets on parameterized macro returns structured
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
      check(setsJson['errorKind']).equals('parameterized_macro');

      // Call petitparser_generate_samples via MCP.
      final genCall = await conn.callTool(
        CallToolRequest(
          name: 'petitparser_generate_samples',
          arguments: {'filePath': grammarPath, 'count': 3, 'seed': 11},
        ),
      );
      check(genCall.isError ?? false).isFalse;
      final genJson = jsonDecode(
        (genCall.content.first as TextContent).text,
      ) as Map<String, Object?>;
      final mcpSamples = (genJson['samples'] as List)
          .cast<Map<String, Object?>>();
      check(mcpSamples.length).isGreaterOrEqual(2);
      check(mcpSamples.every((s) => s['verified'] == true)).isTrue;

      await conn.shutdown();
      await mcpServer.shutdown();
    });

    test('thin executables bin/petitparser_ide_server.dart and '
        'bin/petitparser_mcp_server.dart run over stdio', () async {
      // 1. IDE JSON-RPC mode (--framing=line).
      final ideProc = await Process.start(Platform.resolvedExecutable, [
        'run',
        'packages/petitparser_ide_server/bin/petitparser_ide_server.dart',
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
      final mcpProc = await Process.start(Platform.resolvedExecutable, [
        'run',
        'packages/petitparser_ide_server/bin/petitparser_mcp_server.dart',
      ]);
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
      final ideMcpProc = await Process.start(Platform.resolvedExecutable, [
        'run',
        'packages/petitparser_ide_server/bin/petitparser_ide_server.dart',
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

      final lspProc = await Process.start(Platform.resolvedExecutable, [
        'run',
        'packages/petitparser_ide_server/bin/petitparser_ide_server.dart',
        '--idle-timeout=0',
      ]);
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
      check(await lspProc.exitCode.timeout(const Duration(seconds: 15)))
          .equals(0);
      await lspSub.cancel();
      final lspOut = utf8.decode(lspBytes);
      check(lspOut).contains('Content-Length:');
      check(lspOut).contains('"ok":true');

      // 5. Automatic idle shutdown exits process with stdin still open.
      final idleProc = await Process.start(Platform.resolvedExecutable, [
        'run',
        'packages/petitparser_ide_server/bin/petitparser_ide_server.dart',
        '--idle-timeout=1',
      ]);
      check(await idleProc.exitCode.timeout(const Duration(seconds: 15)))
          .equals(0);

      // 6. Dedicated MCP executable also exits cleanly on --idle-timeout=1
      // while stdin remains open.
      final mcpIdleProc = await Process.start(Platform.resolvedExecutable, [
        'run',
        'packages/petitparser_ide_server/bin/petitparser_mcp_server.dart',
        '--idle-timeout=1',
      ]);
      check(await mcpIdleProc.exitCode.timeout(const Duration(seconds: 15)))
          .equals(0);
    });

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
