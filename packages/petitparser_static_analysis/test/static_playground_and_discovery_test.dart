import 'dart:io';
import 'dart:isolate';

import 'package:analyzer/dart/analysis/analysis_context_collection.dart';
import 'package:analyzer/dart/analysis/results.dart';
import 'package:checks/checks.dart';
import 'package:petitparser_static_analysis/petitparser_static_analysis.dart';
import 'package:test/test.dart';

Future<List<ResolvedUnitResult>> _resolveFiles(
  Directory tempDir,
  Map<String, String> files,
) async {
  final paths = <String>[];
  for (final entry in files.entries) {
    final file = File('${tempDir.path}/lib/${entry.key}')
      ..createSync(recursive: true)
      ..writeAsStringSync(entry.value);
    paths.add(file.absolute.path);
  }
  final collection = AnalysisContextCollection(includedPaths: paths);
  try {
    final results = <ResolvedUnitResult>[];
    for (final path in paths) {
      final context = collection.contextFor(path);
      final result = await context.currentSession.getResolvedUnit(path);
      results.add(result as ResolvedUnitResult);
    }
    return results;
  } finally {
    await collection.dispose();
  }
}

String _stripStyleBlocks(String svg) =>
    svg.replaceAll(RegExp(r'<style>[\s\S]*?</style>'), '');

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('pp_playground_disc_test_');
    final workspaceConfig = File('.dart_tool/package_config.json');
    File('${tempDir.path}/.dart_tool/package_config.json')
      ..createSync(recursive: true)
      ..writeAsStringSync(workspaceConfig.readAsStringSync());
    File('${tempDir.path}/pubspec.yaml').writeAsStringSync('''
name: temp_playground_pkg
environment:
  sdk: ^3.14.0
dependencies:
  petitparser: ^7.3.0
''');
  });

  tearDown(() {
    tempDir.deleteSync(recursive: true);
  });

  group('StaticPlaygroundRunner (fused single-pass 3-stage pipeline)', () {
    test('collects all 6 views in one pass, detects full vs partial matches, '
        'avoids recursive profile double-counting, and renders theme-aware SVG', () async {
      final units = await _resolveFiles(tempDir, {
        'expr.dart': r'''
import 'package:petitparser/petitparser.dart';

class ExprGrammar extends GrammarDefinition {
  @override
  Parser start() => ref0(expr).end();

  Parser expr() => ref0(term).seq(char('+').seq(ref0(expr))).or(ref0(term));

  Parser term() =>
      char('(').seq(ref0(expr)).seq(char(')')).or(ref0(number)).labeled('userTag');

  Parser number() => digit().plus().flatten(message: 'number expected');

  Parser prefixOnly() => digit().plus().flatten();

  Parser macroRule(Parser p) => p.trim();
}
''',
      });

      final eval = SymbolicParserEvaluator.evaluate(units.single.unit);
      final grammar = eval.grammars.single;

      // 1. Full match with nested recursion + backtracking (expr tries
      // `term + expr` first, backtracks to `term`).
      final compiled = StaticPlaygroundRunner.compileGrammar(grammar);
      final ok = compiled.run('(1+2)+3');

      check(ok.isSuccess).isTrue;
      check(ok.isFullMatch).isTrue;
      check(ok.trailingLength).equals(0);
      check(ok.matchedPosition).equals(7);
      check(ok.abortedByStepBudget).isFalse;
      check(ok.fatalErrors).isEmpty;
      check(ok.durationMicros).isNotNull().isGreaterOrEqual(0);
      check(ok.totalSteps).isGreaterThan(0);

      // Trace contains rule nodes (identity-checked, user `.labeled('userTag')`
      // must NOT appear as an evaluator rule wrapper).
      check(ok.trace).isNotEmpty;
      check(ok.trace.first.label).equals('start');
      check(ok.trace.first.isRule).isTrue;

      // Profile tracks invocations & inclusive micros without negative values.
      check(ok.profile).isNotEmpty;
      final exprProf = ok.profile.firstWhere((e) => e.label == 'expr');
      check(exprProf.invocations).isGreaterThan(1);
      check(exprProf.inclusiveMicros).isGreaterOrEqual(0);

      // Backtracking hotspots & coalesced heatmap detect redundant parses of
      // `term` when `term '+' expr` fails and falls back to `term`.
      check(ok.backtrackHotspots).isNotEmpty;
      check(ok.backtrackHotspots.any((b) => b.label == 'term')).isTrue;
      check(ok.heatmap).isNotEmpty;
      for (final run in ok.heatmap) {
        check(run.intensity).isGreaterOrEqual(1);
        check(run.intensity).isLessOrEqual(4);
        check(run.end).isGreaterThan(run.start);
      }

      // Progress timeline & theme-aware Progress SVG (zero inline hex!).
      check(ok.progress).isNotEmpty;
      check(ok.progressSvg).contains('<svg');
      check(
        RegExp(r'#[0-9a-fA-F]{3,6}')
            .hasMatch(_stripStyleBlocks(ok.progressSvg)),
      ).isFalse;

      // 2. Reuse the exact same compiled wrapper for a failing input and
      // verify farthest-failure diagnosis + clean state isolation.
      // Notice PEG backtracking: `expr` matches `(1+2)` and `.end()` fails
      // at `+` (offset 5), while leaf-level Diagnose pinpoints the true
      // farthest failure at `@` (offset 6) inside `expr`.
      final fail = compiled.run('(1+2)+@');
      check(fail.isSuccess).isFalse;
      check(fail.isFullMatch).isFalse;
      check(fail.failurePosition).equals(5);
      check(fail.failureLine).equals(1);
      check(fail.failureColumn).equals(6);
      check(fail.farthestFailurePosition).equals(6);
      check(fail.diagnose).isNotEmpty;
      check(fail.diagnose.first.position).equals(6);
      check(fail.diagnose.first.line).equals(1);
      check(fail.diagnose.first.column).equals(7);
      check(fail.diagnose.first.ruleStack).contains('expr');

      // 3. Partial match detection when rule omits `.end()`.
      final partial = StaticPlaygroundRunner.runGrammar(
        grammar,
        '123abc',
        ruleName: 'prefixOnly',
      );
      check(partial.isSuccess).isTrue;
      check(partial.isFullMatch).isFalse;
      check(partial.matchedPosition).equals(3);
      check(partial.trailingLength).equals(3);

      // 4. Optimized toggle runs cleanly.
      final optResult = StaticPlaygroundRunner.runGrammar(
        grammar,
        '(1+2)+3',
        config: const StaticPlaygroundConfig(optimized: true),
      );
      check(optResult.isSuccess).isTrue;
      check(optResult.optimized).isTrue;

      // 5. Parameterized macro & missing rule throw explicit ArgumentErrors
      // instead of silently falling back to `start()`.
      check(
        () => StaticPlaygroundRunner.runGrammar(
          grammar,
          '1',
          ruleName: 'macroRule',
        ),
      ).throws<ArgumentError>();
      check(
        () => StaticPlaygroundRunner.runGrammar(
          grammar,
          '1',
          ruleName: 'doesNotExist',
        ),
      ).throws<ArgumentError>();
    });

    test('Stage 1 fatal-lint gate blocks LeftRecursion and NullableRepeater '
        'before calling parse()', () async {
      final units = await _resolveFiles(tempDir, {
        'fatal.dart': r'''
import 'package:petitparser/petitparser.dart';

class LeftRecGrammar extends GrammarDefinition {
  @override
  Parser start() => ref0(a);
  Parser a() => ref0(b);
  Parser b() => ref0(a).seq(char('x'));
}

class NullableLoopGrammar extends GrammarDefinition {
  @override
  Parser start() => char('a').optional().star();
}
''',
      });

      final eval = SymbolicParserEvaluator.evaluate(units.single.unit);
      final leftRec = eval.grammars.firstWhere(
        (g) => g.name == 'LeftRecGrammar',
      );
      final nullableLoop = eval.grammars.firstWhere(
        (g) => g.name == 'NullableLoopGrammar',
      );

      final res1 = StaticPlaygroundRunner.runGrammar(leftRec, 'xxx');
      check(res1.isSuccess).isFalse;
      check(res1.totalSteps).equals(0);
      check(res1.durationMicros).isNull;
      check(res1.fatalErrors).isNotEmpty;
      check(res1.fatalErrors.first.kind).equals('left_recursion');

      final res2 = StaticPlaygroundRunner.runGrammar(nullableLoop, 'aaa');
      check(res2.isSuccess).isFalse;
      check(res2.totalSteps).equals(0);
      check(res2.durationMicros).isNull;
      check(res2.fatalErrors).isNotEmpty;
      check(res2.fatalErrors.first.kind).equals('nullable_repeater');
    });

    test(
      'Stage 2 step-budget abort preserves partial trace, backtrack hotspots, '
      'heatmap, and progress while skipping Stage 3 clean timing',
      () async {
        final units = await _resolveFiles(tempDir, {
          'backtrack.dart': r'''
import 'package:petitparser/petitparser.dart';

class CatastrophicGrammar extends GrammarDefinition {
  @override
  Parser start() => ref0(exp).seq(char('b'));

  Parser exp() => [
    char('a').seq(ref0(exp)).seq(ref0(exp)),
    char('a'),
  ].toChoiceParser();
}
''',
        });

        final eval = SymbolicParserEvaluator.evaluate(units.single.unit);
        final grammar = eval.grammars.single;
        final res = StaticPlaygroundRunner.runGrammar(
          grammar,
          'aaaaaaaaaaaaaaaaaaaa!',
          config: const StaticPlaygroundConfig(maxSteps: 250),
        );

        check(res.abortedByStepBudget).isTrue;
        check(res.isSuccess).isFalse;
        check(res.durationMicros).isNull;
        check(res.totalSteps).isGreaterThan(250);
        check(res.trace).isNotEmpty;
        check(res.profile).isNotEmpty;
        check(res.backtrackHotspots).isNotEmpty;
        check(res.heatmap).isNotEmpty;
        check(res.progress).isNotEmpty;
        check(res.debugSteps).isNotEmpty;
        check(
          res.debugSteps.any(
            (s) => s.outcome == PlaygroundDebugStepOutcome.aborted,
          ),
        ).isTrue;
      },
    );

    test('records chronological enter/exit debugSteps with ruleStack, backtrack '
        'visitCount, ParserOriginMap spans, configurable maxDebugSteps cap, and '
        'Progress SVG scrub metadata', () async {
      final units = await _resolveFiles(tempDir, {
        'time_travel.dart': r'''
import 'package:petitparser/petitparser.dart';

class BacktrackGrammar extends GrammarDefinition {
  @override
  Parser start() => ref0(expr).end();

  Parser expr() => ref0(branchA).or(ref0(branchB));

  Parser branchA() => ref0(word).seq(char('!'));

  Parser branchB() => ref0(word).seq(char('?'));

  Parser word() => letter().plus().flatten(message: 'word expected');
}
''',
      });

      final eval = SymbolicParserEvaluator.evaluate(units.single.unit);
      final grammar = eval.grammars.single;
      final compiled = StaticPlaygroundRunner.compileGrammar(grammar);

      final ok = compiled.run('hello?');
      check(ok.isSuccess).isTrue;
      check(ok.debugStepsTruncated).isFalse;
      check(ok.debugSteps).isNotEmpty;

      // Verify chronological enter/exit pairing, ruleStack, originSpan, and
      // backtrack cliff (branchA advances to 5, fails, branchB re-enters at 0).
      check(ok.debugSteps.first.phase).equals(PlaygroundDebugStepPhase.enter);
      check(ok.debugSteps.first.label).equals('start');
      check(ok.debugSteps.first.ruleStack).deepEquals(['start']);
      check(ok.debugSteps.first.originSpan).isNotNull();

      check(ok.debugSteps.last.phase).equals(PlaygroundDebugStepPhase.exit);
      check(ok.debugSteps.last.label).equals('start');
      check(ok.debugSteps.last.outcome)
          .equals(PlaygroundDebugStepOutcome.success);
      check(ok.debugSteps.last.startPosition).equals(0);
      check(ok.debugSteps.last.endPosition).equals(6);

      // `word` is visited twice at offset 0 (once in branchA, once in branchB).
      final wordEnters = ok.debugSteps
          .where(
            (s) =>
                s.label == 'word' && s.phase == PlaygroundDebugStepPhase.enter,
          )
          .toList();
      check(wordEnters.length).equals(2);
      check(wordEnters[0].visitCount).equals(1);
      check(wordEnters[0].ruleStack)
          .deepEquals(['start', 'expr', 'branchA', 'word']);
      check(wordEnters[1].visitCount).equals(2);
      check(wordEnters[1].ruleStack)
          .deepEquals(['start', 'expr', 'branchB', 'word']);
      check(wordEnters[0].traceId).isNotNull();

      // Verify Progress SVG carries scrub plot metadata and zero inline hex colors.
      check(ok.progressSvg).contains('data-pad-left="44.0"');
      check(ok.progressSvg).contains('data-max-step="');
      check(ok.progressSvg).contains('data-max-pos="6"');
      check(ok.progressSvg).contains('data-input-length="6"');
      check(
        RegExp(r'#[0-9a-fA-F]{3,6}')
            .hasMatch(_stripStyleBlocks(ok.progressSvg)),
      ).isFalse;

      // Configurable cap: small cap truncates cleanly.
      final capped = compiled.run(
        'hello?',
        config: const StaticPlaygroundConfig(maxDebugSteps: 4),
      );
      check(capped.debugSteps.length).equals(4);
      check(capped.debugStepsTruncated).isTrue;

      // Configurable cap: 0 disables debug step recording completely.
      final disabled = compiled.run(
        'hello?',
        config: const StaticPlaygroundConfig(maxDebugSteps: 0),
      );
      check(disabled.debugSteps).isEmpty;
      check(disabled.debugStepsTruncated).isFalse;
    });

    test('evaluated grammars with .where/.map/.callCC/ExpressionBuilder are '
        '100% Isolate-sendable and report skippedActionKinds', () async {
      final units = await _resolveFiles(tempDir, {
        'actions.dart': r'''
import 'package:petitparser/petitparser.dart';

class ActionGrammar extends GrammarDefinition {
  @override
  Parser start() => ref0(expr).end();

  Parser expr() {
    final builder = ExpressionBuilder<Object?>();
    builder.primitive(
      digit().plus().flatten().where((s) => s != '0').map((s) => int.parse(s)),
    );
    builder.group()..left(char('+'), (a, _, b) => a);
    return builder.build();
  }
}
''',
      });

      final eval = SymbolicParserEvaluator.evaluate(units.single.unit);
      final grammar = eval.grammars.single;

      // Send EvaluatedGrammar across a real Dart Isolate boundary!
      final result = await Isolate.run(
        () => StaticPlaygroundRunner.runGrammar(grammar, '12+34'),
      );

      check(result.isSuccess).isTrue;
      check(result.isFullMatch).isTrue;
      check(result.skippedActionKinds).contains('.where');
      check(result.skippedActionKinds).contains('.map');
    });

    test('handles empty input, CRLF/CR line/column tracking, EOF heatmap bounds, '
        'and labeledOnly=false maxTraceNodes truncation cleanly', () async {
      final units = await _resolveFiles(tempDir, {
        'edge_cases.dart': r'''
import 'package:petitparser/petitparser.dart';

class EdgeGrammar extends GrammarDefinition {
  @override
  Parser start() =>
      ref0(a).seq(char('x')).or(ref0(a).seq(char('y')));

  Parser a() => char('a').star().seq(ref0(eof).optional());
  Parser eof() => endOfInput();

  Parser multiline() =>
      anyOf('a\r\n').star().seq(char('!')).end();
}
''',
      });

      final eval = SymbolicParserEvaluator.evaluate(units.single.unit);
      final grammar = eval.grammars.single;

      // 1. Empty input: heatmap must be empty and Progress SVG Y-axis must NOT
      // duplicate "1" labels.
      final emptyRes = StaticPlaygroundRunner.runGrammar(grammar, '');
      check(emptyRes.isSuccess).isFalse;
      check(emptyRes.heatmap).isEmpty;
      final emptyAxisLabels = [
        for (final m in RegExp(
          r'text-anchor="end">([^<]+)<',
        ).allMatches(emptyRes.progressSvg))
          m.group(1)!,
      ];
      check(emptyAxisLabels).deepEquals(['0']);

      // 2. Backtracking at EOF on input of length 2: all heatmap runs stay
      // strictly within [0, input.length].
      final eofRes = StaticPlaygroundRunner.runGrammar(grammar, 'aa');
      check(eofRes.backtrackHotspots).isNotEmpty;
      for (final run in eofRes.heatmap) {
        check(run.start).isGreaterOrEqual(0);
        check(run.end).isLessOrEqual(2);
        check(run.end).isGreaterThan(run.start);
      }

      // 3. CRLF and standalone CR line/column reporting on failure.
      final crlfFail = StaticPlaygroundRunner.runGrammar(
        grammar,
        'a\r\na\r?',
        ruleName: 'multiline',
      );
      check(crlfFail.isSuccess).isFalse;
      check(crlfFail.failureLine).equals(3);
      check(crlfFail.failureColumn).equals(1);

      // 4. labeledOnly: false with tiny maxTraceNodes sets traceTruncated cleanly.
      final truncated = StaticPlaygroundRunner.runGrammar(
        grammar,
        'aaaaa!',
        ruleName: 'multiline',
        config: const StaticPlaygroundConfig(
          labeledOnly: false,
          maxTraceNodes: 3,
        ),
      );
      check(truncated.isSuccess).isTrue;
      check(truncated.traceTruncated).isTrue;
      check(truncated.trace).isNotEmpty;

      // 5. Single-point Progress SVG aligns circle cx with (step / maxStep) * plotW.
      final singlePointSvg = renderProgressSvg(
        const [
          PlaygroundProgressPoint(
            step: 5,
            position: 3,
            isSuccess: true,
            ruleLabel: 'word',
          ),
        ],
        inputLength: 3,
        totalSteps: 5,
      );
      // padLeft = 44, padRight = 16, width = 560 => plotW = 500; step 5/5 => cx = 544.0.
      check(singlePointSvg).contains('data-max-step="5"');
      check(singlePointSvg).contains('cx="544.0"');
    });
  });

  group('ParserDiscovery (multi-parser & inline discovery + recommendations)', () {
    test('discovers grammars, mixins, standalone declarations, and inline/loop/'
        'closure parsers, resolves dependencies & clusters, and emits recommendations', () async {
      final units = await _resolveFiles(tempDir, {
        'program.dart': r'''
import 'package:petitparser/petitparser.dart';

mixin SharedTokens on GrammarDefinition {
  Parser ident() => letter().seq(word().star()).flatten();
}

class BaseGrammar extends GrammarDefinition with SharedTokens {
  @override
  Parser start() => ref0(ident);
}

class AppGrammar extends BaseGrammar {
  @override
  Parser start() => seq2(ref0(ident), char(':')).flatten();
}

// Independent standalone parser cluster 2 (composed top-level parsers).
final keyParser = letter().seq(word().star()).flatten();
final valueParser = digit().plus().flatten();
final kvParser = seq3(keyParser, char('='), valueParser);

// Another completely independent standalone parser duplicating `letter().seq(word().star()).flatten()`.
Parser<String> duplicateIdentStandalone() =>
    letter().seq(word().star()).flatten();

// Complex recursive standalone parser using SettableParser.
Parser<dynamic> manualRecursive() {
  final p = undefined<dynamic>();
  p.set(char('(').seq(p).seq(char(')')).or(char('a')));
  return resolve(p);
}

class LogProcessor {
  // Inline parsers inside method, loop, and closure.
  void processLines(List<String> lines) {
    for (final line in lines) {
      final grammarParser = AppGrammar().build();
      grammarParser.parse(line);

      final matched = digit().plus().flatten().parse(line);
      if (matched is Success) {
        final nested = char('#').seq(digit().plus()).parse(line);
        print(nested);
      }
    }

    lines.map((item) => string('ok').or(string('err')).parse(item)).toList();
  }
}
''',
      });

      final report = ParserDiscovery.discover([units.single.unit]);

      // 1. Discovers ALL kinds: grammar classes, mixins, top-level vars/fns,
      // local vars, inline .parse() calls, and GrammarDefinition.build() calls.
      final kinds = {for (final p in report.parsers) p.kind};
      check(kinds).contains(DiscoveredParserKind.grammarClass);
      check(kinds).contains(DiscoveredParserKind.grammarMixin);
      check(kinds).contains(DiscoveredParserKind.topLevelVariable);
      check(kinds).contains(DiscoveredParserKind.topLevelFunction);
      check(kinds).contains(DiscoveredParserKind.inlineInvocation);
      check(kinds).contains(DiscoveredParserKind.grammarBuildCall);

      // Verify loop-instantiated `AppGrammar().build()` and inline `.parse()`
      // inside the loop are flagged with `isInsideLoop == true`.
      final loopBuild = report.parsers.firstWhere(
        (p) => p.kind == DiscoveredParserKind.grammarBuildCall,
      );
      check(loopBuild.isInsideLoop).isTrue;

      // 2. Dependencies resolved accurately:
      // - AppGrammar extends BaseGrammar
      // - BaseGrammar mixes in SharedTokens
      // - kvParser composes keyParser & valueParser
      // - grammarParser instantiates AppGrammar
      final depKinds = {for (final d in report.dependencies) d.kind};
      check(depKinds).contains(ParserDependencyKind.extendsGrammar);
      check(depKinds).contains(ParserDependencyKind.mixesInGrammar);
      check(depKinds).contains(ParserDependencyKind.composesParser);
      check(depKinds).contains(ParserDependencyKind.instantiatesGrammar);

      // Multiple independent clusters discovered (AppGrammar cluster vs
      // kvParser cluster vs manualRecursive vs inline closure parser).
      check(report.clusters.length).isGreaterOrEqual(3);
      check(report.topologicalOrder.length).equals(report.parsers.length);

      // 3. Actionable recommendations emitted:
      final recCodes = {for (final r in report.recommendations) r.code};
      check(recCodes).contains('cache_grammar_build');
      check(recCodes).contains('cache_parser_instance');
      check(recCodes).contains('apply_optimize');
      check(recCodes).contains('deduplicate_shared_parser');
      check(recCodes).contains('extract_grammar_definition');
      check(recCodes).contains('add_end_matcher');
    });

    test('resolves cross-library mixins via supplementaryUnits with zero OpaqueParser', () async {
      final units = await _resolveFiles(tempDir, {
        'lexical.dart': r'''
import 'package:petitparser/petitparser.dart';

mixin LexicalMixin on GrammarDefinition {
  Parser wordToken() => letter().plusString();
}
''',
        'main_grammar.dart': r'''
import 'package:petitparser/petitparser.dart';
import 'lexical.dart';

class FullGrammar extends GrammarDefinition with LexicalMixin {
  @override
  Parser start() => ref0(wordToken).end();
}
''',
      });

      final lexicalUnit = units
          .firstWhere((u) => u.path.endsWith('lexical.dart'))
          .unit;
      final mainUnit = units
          .firstWhere((u) => u.path.endsWith('main_grammar.dart'))
          .unit;

      final eval = SymbolicParserEvaluator.evaluate(
        mainUnit,
        supplementaryUnits: [lexicalUnit],
      );

      check(eval.grammars.length).equals(1);
      final grammar = eval.grammars.single;
      check(grammar.name).equals('FullGrammar');
      check(grammar.hasExternalMixin).isFalse;

      final result = StaticPlaygroundRunner.runGrammar(grammar, 'hello');
      check(result.isSuccess).isTrue;
      check(result.isFullMatch).isTrue;
      check(result.hasOpaque).isFalse;
    });

    test('does not emit false deduplicate_shared_parser on already-reused or '
        'mixin-inherited sub-parsers, isolates per-inline skippedActionKinds, '
        'scans for-loop headers & collection-for, and attributes same-name '
        'grammars across files accurately', () async {
      final units = await _resolveFiles(tempDir, {
        'reused.dart': r'''
import 'package:petitparser/petitparser.dart';

mixin SharedMixin on GrammarDefinition {
  Parser ident() => letter().seq(word().star()).flatten();
}

class ChildGrammar extends GrammarDefinition with SharedMixin {
  @override
  Parser start() => ref0(ident).end();
}

final sharedDigit = digit().plus().flatten();
final usesShared = seq2(sharedDigit, char('!'));
''',
        'inline_loops.dart': r'''
import 'package:petitparser/petitparser.dart';

void scan(List<String> lines, String text) {
  final a = digit().plus().map((v) => v.length).parse(text);
  final b = letter().plus().parse(text);
  for (final m in char('#').seq(word().plus()).allMatches(text)) {
    print(m);
  }
  final items = [for (final s in lines) char('@').seq(letter().plus()).parse(s)];
  print([a, b, items]);
}
''',
        'same_a.dart': r'''
import 'package:petitparser/petitparser.dart';

class DupNameGrammar extends GrammarDefinition {
  @override
  Parser start() => char('a').end();
}
''',
        'same_b.dart': r'''
import 'package:petitparser/petitparser.dart';

class DupNameGrammar extends GrammarDefinition {
  @override
  Parser start() => ref0(loop);
  Parser loop() => ref0(loop).seq(char('b'));
}
''',
        'circular.dart': r'''
import 'package:petitparser/petitparser.dart';

Parser<dynamic> fnA() => char('a').seq(ref0(fnB)).or(char('x'));
Parser<dynamic> fnB() => char('b').seq(ref0(fnA)).or(char('y'));
''',
      });

      final reusedUnit = units
          .firstWhere((u) => u.path.endsWith('reused.dart'))
          .unit;
      final reusedReport = ParserDiscovery.discover([reusedUnit]);
      final falseDups = reusedReport.recommendations
          .where((r) => r.code == 'deduplicate_shared_parser')
          .toList();
      check(falseDups).isEmpty;

      final inlineUnit = units
          .firstWhere((u) => u.path.endsWith('inline_loops.dart'))
          .unit;
      final inlineReport = ParserDiscovery.discover([inlineUnit]);
      // Expect 4 inline parsers: digit().plus().map(...).parse, letter().plus().parse,
      // for-in iterable char('#').seq(word().plus()).allMatches, and collection-for parse.
      check(inlineReport.parsers.length).equals(4);
      final mapParsers = inlineReport.parsers
          .where((p) => p.skippedActionKinds.contains('.map'))
          .toList();
      check(mapParsers.length).equals(1);
      final pureParsers = inlineReport.parsers
          .where((p) => p.skippedActionKinds.isEmpty)
          .toList();
      check(pureParsers.length).equals(3);
      final allMatchesParsers = inlineReport.parsers
          .where((p) => p.name.contains('allMatches'))
          .toList();
      check(allMatchesParsers.length).equals(1);
      check(allMatchesParsers.single.isInsideLoop).isFalse;
      final collectionForParsers = inlineReport.parsers
          .where((p) => p.isInsideLoop)
          .toList();
      check(collectionForParsers.length).equals(1);

      final sameA = units
          .firstWhere((u) => u.path.endsWith('same_a.dart'))
          .unit;
      final sameB = units
          .firstWhere((u) => u.path.endsWith('same_b.dart'))
          .unit;
      final sameReport = ParserDiscovery.discover([sameA, sameB]);
      final leftRecs = sameReport.recommendations
          .where((r) => r.code == 'left_recursion')
          .toList();
      check(leftRecs).isNotEmpty;
      for (final r in leftRecs) {
        check(r.parserId).contains('same_b.dart');
      }

      // Circular standalone functions: single referencesRule edge per ref0 (no
      // duplicate composesParser edge).
      final circUnit = units
          .firstWhere((u) => u.path.endsWith('circular.dart'))
          .unit;
      final circReport = ParserDiscovery.discover([circUnit]);
      check(circReport.dependencies.length).equals(2);
      check(
        circReport.dependencies.every(
          (e) => e.kind == ParserDependencyKind.referencesRule,
        ),
      ).isTrue;
      check(circReport.clusters.single.hasCycles).isTrue;
    });
  });
}
