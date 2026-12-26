import 'dart:io';
import 'dart:isolate';

import 'package:analyzer/dart/analysis/analysis_context_collection.dart';
import 'package:analyzer/dart/analysis/results.dart';
import 'package:checks/checks.dart';
import 'package:petitparser/petitparser.dart';
import 'package:petitparser_tools/petitparser_tools.dart';
import 'package:petitparser_tools/src/static_analysis/static_run.dart';
import 'package:test/test.dart';

import 'test_helpers.dart';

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
    tempDir = Directory.systemTemp.createTempSync('pp_play_disc_test_');
    writeResolvedPackageConfig(
      File('${tempDir.path}/.dart_tool/package_config.json'),
    );
    File('${tempDir.path}/pubspec.yaml').writeAsStringSync('''
name: temp_play_pkg
environment:
  sdk: ^3.14.0
dependencies:
  petitparser: ^7.3.0
''');
  });

  tearDown(() {
    tempDir.deleteSync(recursive: true);
  });

  group('StaticRunner (fused single-pass 3-stage pipeline)', () {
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

  Parser parametrizedParser(Parser p) => p.trim();
}

final plainDigits = digit().plus();
''',
      });

      final eval = SymbolicParserEvaluator.evaluate(units.single.unit);
      final grammar = eval.grammars.single;

      // 1. Full match with nested recursion + backtracking (expr tries
      // `term + expr` first, backtracks to `term`).
      final compiled = StaticRunner.compileGrammar(grammar);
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
      check(ok.hasLabeledParsers).isTrue;
      check(ok.progress).isNotEmpty;
      check(ok.progressSvg).contains('<svg');
      check(
        RegExp(r'#[0-9a-fA-F]{3,6}')
            .hasMatch(_stripStyleBlocks(ok.progressSvg)),
      ).isFalse;
      final plainStandalone = StaticRunner.runStandalone(
        eval.standaloneParsers.single,
        '123',
        origins: eval.origins,
      );
      check(plainStandalone.hasLabeledParsers).isFalse;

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
      final partial = StaticRunner.runGrammar(
        grammar,
        '123abc',
        ruleName: 'prefixOnly',
      );
      check(partial.isSuccess).isTrue;
      check(partial.isFullMatch).isFalse;
      check(partial.matchedPosition).equals(3);
      check(partial.trailingLength).equals(3);

      // 4. Optimized toggle runs cleanly.
      final optResult = StaticRunner.runGrammar(
        grammar,
        '(1+2)+3',
        config: const StaticRunConfig(optimized: true),
      );
      check(optResult.isSuccess).isTrue;
      check(optResult.optimized).isTrue;

      // 5. Parametrized parser & missing rule throw explicit ArgumentErrors
      // instead of silently falling back to `start()`.
      check(
        () => StaticRunner.runGrammar(
          grammar,
          '1',
          ruleName: 'parametrizedParser',
        ),
      ).throws<ArgumentError>();
      check(
        () => StaticRunner.runGrammar(grammar, '1', ruleName: 'doesNotExist'),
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

      final res1 = StaticRunner.runGrammar(leftRec, 'xxx');
      check(res1.isSuccess).isFalse;
      check(res1.totalSteps).equals(0);
      check(res1.durationMicros).isNull;
      check(res1.fatalErrors).isNotEmpty;
      check(res1.fatalErrors.first.kind).equals('left_recursion');

      final res2 = StaticRunner.runGrammar(nullableLoop, 'aaa');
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
        final res = StaticRunner.runGrammar(
          grammar,
          'aaaaaaaaaaaaaaaaaaaa!',
          config: const StaticRunConfig(maxSteps: 250),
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
          res.debugSteps.any((s) => s.outcome == RunDebugStepOutcome.aborted),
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
      final compiled = StaticRunner.compileGrammar(grammar);

      final ok = compiled.run('hello?');
      check(ok.isSuccess).isTrue;
      check(ok.debugStepsTruncated).isFalse;
      check(ok.debugSteps).isNotEmpty;

      // Verify chronological enter/exit pairing, parentIndex links,
      // debugRuleStackAt, originSpan, and backtrack cliff (branchA advances to
      // 5, fails, branchB re-enters at 0).
      check(ok.debugSteps.first.phase).equals(RunDebugStepPhase.enter);
      check(ok.debugSteps.first.label).equals('start');
      check(ok.debugSteps.first.parentIndex).isNull;
      check(ok.debugRuleStackAt(0)).deepEquals(['start']);
      check(ok.debugSteps.first.originSpan).isNotNull();

      check(ok.debugSteps.last.phase).equals(RunDebugStepPhase.exit);
      check(ok.debugSteps.last.label).equals('start');
      check(ok.debugSteps.last.parentIndex).isNull;
      check(ok.debugRuleStackAt(ok.debugSteps.length - 1))
          .deepEquals(['start']);
      check(ok.debugSteps.last.outcome).equals(RunDebugStepOutcome.success);
      check(ok.debugSteps.last.startPosition).equals(0);
      check(ok.debugSteps.last.endPosition).equals(6);

      // `word` is visited twice at offset 0 (once in branchA, once in branchB).
      final wordEnters = ok.debugSteps
          .where((s) => s.label == 'word' && s.phase == RunDebugStepPhase.enter)
          .toList();
      check(wordEnters.length).equals(2);
      check(wordEnters[0].visitCount).equals(1);
      check(wordEnters[0].parentIndex)
          .isNotNull()
          .isLessThan(wordEnters[0].index);
      check(ok.debugSteps[wordEnters[0].parentIndex!].label).equals('branchA');
      check(ok.debugRuleStackAt(wordEnters[0].index))
          .deepEquals(['start', 'expr', 'branchA', 'word']);
      check(ok.debugCallStackAt(wordEnters[0].index))
          .deepEquals(['start', 'expr', 'branchA', 'word']);
      check(wordEnters[1].visitCount).equals(2);
      check(wordEnters[1].parentIndex)
          .isNotNull()
          .isLessThan(wordEnters[1].index);
      check(ok.debugSteps[wordEnters[1].parentIndex!].label).equals('branchB');
      check(ok.debugRuleStackAt(wordEnters[1].index))
          .deepEquals(['start', 'expr', 'branchB', 'word']);
      check(wordEnters[0].traceId).isNotNull();

      // Verify Progress SVG carries scrub plot metadata and zero inline hex colors.
      check(ok.progressSvg).contains('data-pad-left="8.0"');
      check(ok.progressSvg).contains('data-max-step="');
      check(ok.progressSvg).contains('data-max-pos="6"');
      check(ok.progressSvg).contains('data-input-length="6"');
      check(
        RegExp(r'#[0-9a-fA-F]{3,6}')
            .hasMatch(_stripStyleBlocks(ok.progressSvg)),
      ).isFalse;

      // Configurable cap: small cap truncates cleanly with non-dangling parentIndex links.
      final capped = compiled.run(
        'hello?',
        config: const StaticRunConfig(maxDebugSteps: 4),
      );
      check(capped.debugSteps.length).equals(4);
      check(capped.debugStepsTruncated).isTrue;
      for (final step in capped.debugSteps) {
        if (step.parentIndex != null) {
          check(step.parentIndex!).isGreaterOrEqual(0);
          check(step.parentIndex!).isLessThan(step.index);
        }
        check(capped.debugRuleStackAt(step.index)).isNotEmpty;
      }

      // Configurable cap: 0 disables debug step recording completely.
      final disabled = compiled.run(
        'hello?',
        config: const StaticRunConfig(maxDebugSteps: 0),
      );
      check(disabled.debugSteps).isEmpty;
      check(disabled.debugStepsTruncated).isFalse;
    });

    test('records parentIndex call stacks through non-rule combinators for standalone parsers', () {
      final parser = seq2(letter(), digit().plus()).end();
      final res = StaticRunner.compileParser(
        parser,
        targetLabel: 'standalone',
        labeledOnly: false,
      ).run('a12!');
      check(res.isSuccess).isFalse;
      final leafFail = res.debugSteps.firstWhere(
        (s) =>
            s.phase == RunDebugStepPhase.exit &&
            s.outcome == RunDebugStepOutcome.failure &&
            s.parentIndex != null,
      );
      check(res.debugRuleStackAt(leafFail.index)).isEmpty;
      final callStack = res.debugCallStackAt(leafFail.index);
      check(callStack.length).isGreaterThan(1);
      check(callStack.last).equals(leafFail.label);
      for (final step in res.debugSteps) {
        if (step.parentIndex != null) {
          check(step.parentIndex!).isGreaterOrEqual(0);
          check(step.parentIndex!).isLessThan(step.index);
        }
      }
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
        () => StaticRunner.runGrammar(grammar, '12+34'),
      );

      check(result.isSuccess).isTrue;
      check(result.isFullMatch).isTrue;
      check(result.skippedActionKinds).contains('.where');
      check(result.skippedActionKinds).contains('.map');
      check(result.skippedActionKinds).contains('ExpressionBuilder');
      check(result.valuePreview).equals('(12, +, 34)');
    });

    test('Static Mode preserves ExpressionBuilder operator trees, precedence, '
        'and wrappers as positional records', () async {
      final units = await _resolveFiles(tempDir, {
        'calc.dart': r'''
import 'package:petitparser/petitparser.dart';

Parser<num> buildParser() {
  final builder = ExpressionBuilder<num>();
  builder.primitive(digit().plus().flatten().trim().map(num.parse));
  builder.wrapper(char('(').trim(), char(')').trim(), (_, v, _) => v);
  builder.group().prefix(char('-').trim(), (_, a) => -a);
  builder.group().left(char('*').trim(), (a, _, b) => a * b);
  builder.group().left(char('+').trim(), (a, _, b) => a + b);
  return builder.build().end();
}
''',
      });

      final eval = SymbolicParserEvaluator.evaluate(units.single.unit);
      final standalone = eval.standaloneParsers.single;
      final res = StaticRunner.runStandalone(
        standalone,
        '-(1 + 2 * 3)',
        origins: eval.origins,
      );
      check(res.isSuccess).isTrue;
      check(res.isFullMatch).isTrue;
      check(res.skippedActionKinds).contains('ExpressionBuilder');
      check(res.valuePreview).equals('(-, ((, (1, +, (2, *, 3)), )))');
    });

    test('records staticLimitations with counts and source spans for custom, '
        '.where, and .callCC parsers', () async {
      final units = await _resolveFiles(tempDir, {
        'limited.dart': r'''
import 'package:petitparser/petitparser.dart';

class CustomParser extends Parser<String> {
  @override
  Result<String> parseOn(Context context) => context.failure('custom');
  @override
  Parser<String> copy() => CustomParser();
}

class LimitedGrammar extends GrammarDefinition {
  @override
  Parser start() => seq3(
    CustomParser(),
    letter().where((c) => c == 'a'),
    digit().callCC((cont, ctx) => cont(ctx)),
  );
}
''',
      });

      final eval = SymbolicParserEvaluator.evaluate(units.single.unit);
      final grammar = eval.grammars.single;
      final res = StaticRunner.runGrammar(grammar, 'a1');
      check(res.hasOpaque).isTrue;
      check(res.staticLimitations.map((l) => l.kind).toList())
          .deepEquals(['custom', '.where', '.callCC']);
      for (final lim in res.staticLimitations) {
        check(lim.count).equals(1);
        check(lim.span).isNotNull();
      }
      check(res.staticLimitations.first.label).contains('CustomParser');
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

      // 1. Empty input: heatmap must be empty and Progress SVG has no axis labels,
      // no rounded-corner border, and a single full-bleed baseline gridline.
      final emptyRes = StaticRunner.runGrammar(grammar, '');
      check(emptyRes.isSuccess).isFalse;
      check(emptyRes.heatmap).isEmpty;
      check(emptyRes.progressSvg.contains('pp-prog-axis')).isFalse;
      check(
        emptyRes.progressSvg.contains(
          '<rect class="pp-prog-bg" x="0" y="0" width="560.0" height="200.0"/>',
        ),
      ).isTrue;
      final emptyGridYs = [
        for (final m in RegExp(
          r'class="pp-prog-grid" x1="0\.0" y1="([^"]+)" x2="560\.0"',
        ).allMatches(emptyRes.progressSvg))
          m.group(1)!,
      ];
      check(emptyGridYs).deepEquals(['190.0']);

      // 2. Backtracking at EOF on input of length 2: all heatmap runs stay
      // strictly within [0, input.length].
      final eofRes = StaticRunner.runGrammar(grammar, 'aa');
      check(eofRes.backtrackHotspots).isNotEmpty;
      for (final run in eofRes.heatmap) {
        check(run.start).isGreaterOrEqual(0);
        check(run.end).isLessOrEqual(2);
        check(run.end).isGreaterThan(run.start);
      }

      // 3. CRLF and standalone CR line/column reporting on failure.
      final crlfFail = StaticRunner.runGrammar(
        grammar,
        'a\r\na\r?',
        ruleName: 'multiline',
      );
      check(crlfFail.isSuccess).isFalse;
      check(crlfFail.failureLine).equals(3);
      check(crlfFail.failureColumn).equals(1);

      // 4. labeledOnly: false with tiny maxTraceNodes sets traceTruncated cleanly.
      final truncated = StaticRunner.runGrammar(
        grammar,
        'aaaaa!',
        ruleName: 'multiline',
        config: const StaticRunConfig(labeledOnly: false, maxTraceNodes: 3),
      );
      check(truncated.isSuccess).isTrue;
      check(truncated.traceTruncated).isTrue;
      check(truncated.trace).isNotEmpty;

      // 5. Single-point Progress SVG aligns ellipse cx with (step / maxStep) * plotW.
      final singlePointSvg = renderProgressSvg(
        const [
          RunProgressPoint(
            step: 5,
            position: 3,
            isSuccess: true,
            ruleLabel: 'word',
          ),
        ],
        inputLength: 3,
        totalSteps: 5,
      );
      // padLeft = 8, padRight = 8, width = 560 => plotW = 544; step 5/5 => cx = 552.0.
      check(singlePointSvg).contains('preserveAspectRatio="none"');
      check(singlePointSvg).contains('data-pad-left="8.0"');
      check(singlePointSvg).contains('data-max-step="5"');
      check(singlePointSvg).contains('data-pad-bottom="10.0"');
      check(singlePointSvg.contains('vs. Input Offset')).isFalse;
      check(singlePointSvg.contains('pp-prog-axis')).isFalse;
      check(singlePointSvg.contains('rx="6"')).isFalse;
      check(singlePointSvg)
          .contains('<ellipse class="pp-prog-end-ok" cx="552.0"');

      // 6. Progress SVG full-bleed gridlines sit at exact integer positions without labels.
      final tick3Ys = [
        for (final m in RegExp(
          r'class="pp-prog-grid" x1="0\.0" y1="([^"]+)" x2="560\.0"',
        ).allMatches(singlePointSvg))
          m.group(1)!,
      ];
      check(tick3Ys).deepEquals(['190.0', '130.0', '70.0', '10.0']);

      final len5Svg = renderProgressSvg(
        const [],
        inputLength: 5,
        totalSteps: 0,
      );
      check(len5Svg).contains('preserveAspectRatio="xMidYMid meet"');
      check(len5Svg.contains('pp-prog-axis')).isFalse;
      final tick5Ys = [
        for (final m in RegExp(
          r'class="pp-prog-grid" x1="0\.0" y1="([^"]+)" x2="560\.0"',
        ).allMatches(len5Svg))
          m.group(1)!,
      ];
      check(tick5Ys).deepEquals(['190.0', '118.0', '10.0']);

      // 7. Immediate failure at position 0 still spans full timeline (0 .. N-1)
      // with stepped stack-depth background area.
      final failAtZero = StaticRunner.runGrammar(grammar, 'zzz');
      check(failAtZero.isSuccess).isFalse;
      check(failAtZero.debugSteps.length).isGreaterThan(2);
      for (var i = 0; i < failAtZero.debugSteps.length; i++) {
        check(failAtZero.debugSteps[i].step).equals(i);
      }
      check(failAtZero.progress.first.step).equals(0);
      check(failAtZero.progress.last.step)
          .equals(failAtZero.debugSteps.length - 1);
      check(failAtZero.progress.any((p) => p.depth > 0)).isTrue;
      final polyMatch = RegExp(
        r'<polyline class="pp-prog-line" points="([^"]+)"',
      ).firstMatch(failAtZero.progressSvg);
      check(polyMatch).isNotNull();
      final polyPts = polyMatch!.group(1)!.split(' ');
      check(polyPts.first).equals('8.0,190.0');
      check(polyPts.last).equals('552.0,190.0');
      check(failAtZero.progressSvg)
          .contains('<polygon class="pp-prog-depth-area"');
      final depthLineMatch = RegExp(
        r'<polyline class="pp-prog-depth-line" points="([^"]+)"',
      ).firstMatch(failAtZero.progressSvg);
      check(depthLineMatch).isNotNull();
      final depthPts = depthLineMatch!
          .group(1)!
          .split(' ')
          .map((pair) => pair.split(','))
          .toList();
      check(depthPts.length).isGreaterThan(2);
      for (var i = 1; i < depthPts.length; i++) {
        check(
          depthPts[i][0] == depthPts[i - 1][0] ||
              depthPts[i][1] == depthPts[i - 1][1],
        ).isTrue;
      }
      check(failAtZero.progressSvg).contains('data-max-depth="');
      check(failAtZero.progressSvg.contains('pp-prog-farthest-fail')).isFalse;
      check(failAtZero.progressSvg.contains('data-farthest-fail-pos')).isFalse;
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

// Independent standalone top-level variable parser.
final tagParser = char('#').seq(letter().plus()).flatten();

// Implicit grammar formed by directly-referencing top-level variables.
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
      tagParser.seq(char(':')).parse(line);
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
      check(recCodes).contains('deduplicate_shared_parser');
      check(recCodes).contains('extract_grammar_definition');
      check(recCodes.contains('cache_grammar_build')).isFalse;
      check(recCodes.contains('cache_parser_instance')).isFalse;
      check(recCodes.contains('add_end_matcher')).isFalse;

      // Implicit grammar for directly-referencing top-level variables (`kvParser`).
      final kvGrammar = report.evaluation.grammars.firstWhere(
        (g) => g.name == 'kvParser',
      );
      check(kvGrammar.isImplicit).isTrue;
      check({for (final k in kvGrammar.rules.keys) k.name})
          .deepEquals({'kvParser', 'keyParser', 'valueParser'});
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

      final result = StaticRunner.runGrammar(grammar, 'hello');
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

      // Circular standalone functions are synthesized into a cyclic implicit
      // grammar with parsers `fnA` and `fnB`.
      final circUnit = units
          .firstWhere((u) => u.path.endsWith('circular.dart'))
          .unit;
      final circReport = ParserDiscovery.discover([circUnit]);
      final circGrammar = circReport.evaluation.grammars.single;
      check(circGrammar.isImplicit).isTrue;
      check({for (final k in circGrammar.rules.keys) k.name})
          .deepEquals({'fnA', 'fnB'});
      final circGraph = DependencyGraphModel.fromGrammar(circGrammar);
      check(circGraph.edges.length).equals(2);
      check(circGraph.stronglyConnectedComponents).isNotEmpty;
    });

    test('direct variable/field/function references become parsers and '
        'parametrized helpers resolve statically', () async {
      final units = await _resolveFiles(tempDir, {
        'uri_like.dart': r'''
import 'package:petitparser/petitparser.dart';

final uri = seq5(
  _scheme.skip(after: ':'.toParser()).optional(),
  _authority.skip(before: '//'.toParser()).optional(),
  _path,
  _query.skip(before: '?'.toParser()).optional(),
  _fragment.skip(before: '#'.toParser()).optional(),
);

final _scheme = pattern('^:/?#').plusString(message: 'scheme');
final _authority = pattern('^/?#').starString(message: 'authority');
final _path = pattern('^?#').starString(message: 'path');
final _query = pattern('^#').starString(message: 'query');
final _fragment = any().starString(message: 'fragment');
''',
        'query_like.dart': r'''
import 'package:petitparser/petitparser.dart';

final query = _param.plusSeparated('&'.toParser());
final _param = seq2(_paramKey, _paramValue.skip(before: '='.toParser()).optional());
final _paramKey = pattern('^=&').starString();
final _paramValue = pattern('^&').starString();
''',
        'param_helpers.dart': r'''
import 'package:petitparser/petitparser.dart';

Parser<String> token(Object input, {bool trim = true}) {
  final Parser<String> base = input is String
      ? string(input)
      : (input as Parser<String>);
  return trim ? base.trim() : base;
}

class ParamGrammar extends GrammarDefinition<Object?> {
  @override
  Parser start() => delimited('(', ref0(item), ')').end();

  Parser delimited(String open, Parser body, String close) =>
      seq3(token(open), body, token(close));

  Parser item() => _ident;

  final _ident = letter().plusString();
}
''',
      });

      // 1. uri_like.dart -> implicit grammar with all 6 parsers.
      final uriUnit = units
          .firstWhere((u) => u.path.endsWith('uri_like.dart'))
          .unit;
      final uriEval = SymbolicParserEvaluator.evaluate(uriUnit);
      check(uriEval.grammars.length).equals(1);
      check(uriEval.standaloneParsers).isEmpty;
      final uriGrammar = uriEval.grammars.single;
      check(uriGrammar.isImplicit).isTrue;
      check(uriGrammar.name).equals('uri');
      check(uriGrammar.startRuleKey?.name).equals('uri');
      check({for (final k in uriGrammar.rules.keys) k.name}).deepEquals({
        'uri',
        '_scheme',
        '_authority',
        '_path',
        '_query',
        '_fragment',
      });

      final uriAnalysis = RuleAnalysis(uriGrammar);
      final uriSummary = uriAnalysis.summaryFor(uriGrammar.startRuleKey!)!;
      check({
        for (final c in uriSummary.callees) c.name,
      }).deepEquals({'_scheme', '_authority', '_path', '_query', '_fragment'});
      final schemeKey = uriGrammar.rules.keys.firstWhere(
        (k) => k.name == '_scheme',
      );
      check(uriAnalysis.summaryFor(schemeKey)!.callers.map((c) => c.name))
          .contains('uri');

      // Railroad renders non-terminal boxes for _scheme.._fragment.
      final rr = RailroadSvgRenderer.renderRule(
        uriGrammar,
        uriGrammar.startRuleKey!,
      );
      check(rr.svg).contains('data-rule="_scheme"');
      check(rr.svg).contains('data-rule="_authority"');

      // Dependencies graph has 6 nodes and 5 edges.
      final dep = DependencyGraphModel.fromGrammar(uriGrammar);
      check(dep.nodes.length).equals(6);
      check(dep.edges.length).equals(5);

      // Run executes cleanly with parser trace boundaries.
      final playRes = StaticRunner.runGrammar(
        uriGrammar,
        'https://example.com/a?b=1#c',
      );
      check(playRes.isSuccess).isTrue;
      check(playRes.isFullMatch).isTrue;
      check(playRes.profile.map((e) => e.label)).contains('_scheme');

      // 2. query_like.dart: plusSeparated with non-nullable '&' must NOT be
      // falsely blocked by Stage 1 fatal-lint gate!
      final queryUnit = units
          .firstWhere((u) => u.path.endsWith('query_like.dart'))
          .unit;
      final queryEval = SymbolicParserEvaluator.evaluate(queryUnit);
      final queryPlay = StaticRunner.runGrammar(
        queryEval.grammars.single,
        'a=1&b=2',
      );
      check(queryPlay.fatalErrors).isEmpty;
      check(queryPlay.isSuccess).isTrue;

      // 3. param_helpers.dart: parametrized top-level function + method +
      // field reference `_ident` resolve statically with zero OpaqueParser.
      final paramUnit = units
          .firstWhere((u) => u.path.endsWith('param_helpers.dart'))
          .unit;
      final paramEval = SymbolicParserEvaluator.evaluate(paramUnit);
      final paramGrammar = paramEval.grammars.single;
      final identKey = paramGrammar.rules.keys.firstWhere(
        (k) => k.name == '_ident',
      );
      // Locally-declared field promoted to auxiliary parser must be in
      // declaredRuleKeys (not falsely flagged as inherited).
      check(paramGrammar.declaredRuleKeys).contains(identKey);
      final paramPlay = StaticRunner.runGrammar(paramGrammar, '( hello )');
      check(paramPlay.hasOpaque).isFalse;
      check(paramPlay.isSuccess).isTrue;
      check(paramPlay.isFullMatch).isTrue;
    });

    test('links implicit grammar parsers transitively through parametrized helper functions', () async {
      final units = await _resolveFiles(tempDir, {
        'transitive_implicit.dart': r'''
import 'package:petitparser/petitparser.dart';

final root = _tok(letter().plusString());
final _ws = whitespace().star();
Parser<T> _tok<T>(Parser<T> inner) => inner.skip(before: _ws, after: _ws);
''',
      });
      final unit = units
          .firstWhere((u) => u.path.endsWith('transitive_implicit.dart'))
          .unit;
      final eval = SymbolicParserEvaluator.evaluate(unit);
      check(eval.grammars.length).equals(1);
      final g = eval.grammars.single;
      check(g.isImplicit).isTrue;
      check({for (final k in g.rules.keys) k.name}).deepEquals({'root', '_ws'});
      final run = StaticRunner.runGrammar(g, '  hello  ');
      check(run.hasOpaque).isFalse;
      check(run.isSuccess).isTrue;
      check(run.isFullMatch).isTrue;
    });

    test('resolves Dart 3 switch-expression token helpers statically with zero OpaqueParser', () async {
      final units = await _resolveFiles(tempDir, {
        'switch_token.dart': r'''
import 'package:petitparser/petitparser.dart';

class SwitchTokenGrammar extends GrammarDefinition {
  @override
  Parser start() => (ref0(kw) & ref0(numTok)).end();

  Parser token(Object input) => switch (input) {
    final Parser p => p.token().trim(),
    final String s => token(s.toParser()),
    _ => throw ArgumentError.value(input),
  };

  Parser kw() => token('let');
  Parser numTok() => token(digit().plus());
}
''',
      });
      final eval = SymbolicParserEvaluator.evaluate(units.single.unit);
      final grammar = eval.grammars.single;
      final analysis = RuleAnalysis(grammar);
      for (final key in grammar.rules.keys) {
        check(analysis.hasOpaque(key)).isFalse;
      }
      final res = StaticRunner.runGrammar(grammar, ' let 42 ');
      check(res.hasOpaque).isFalse;
      check(res.isSuccess).isTrue;
      check(res.isFullMatch).isTrue;
      check(res.valueType).isNotNull();
      check(res.valueTree).isNotNull();
      check(res.valueTree!['children']).isA<List<Object?>>().isNotEmpty;
    });

    test('StaticRunner builds structured valueTree for seq2 Records, Lists, and Tokens', () {
      final parser = seq2(letter().plusString().token(), digit().plus()).end();
      final result = StaticRunner.compileParser(parser).run('abc123');
      check(result.isSuccess).isTrue;
      check(result.valueTree).isNotNull();
      check(result.valueTree!['type']).equals('Record(2)');
      final children = (result.valueTree!['children'] as List)
          .cast<Map<String, Object?>>();
      check(children.length).equals(2);
      check(children[0]['key']).equals(r'$1');
      check(children[0]['type']).equals('Token<String>');
      check(children[1]['key']).equals(r'$2');
      check(children[1]['type']).equals('List<String>');
      check(children[1]['summary']).equals('[3 items]');
    });

    test('buildRunValueTree expands SeparatedList and formats truncated Iterables cleanly', () {
      final sepParser = digit().plusSeparated(char(',')).end();
      final sepResult = StaticRunner.compileParser(sepParser).run('1,2,3');
      check(sepResult.isSuccess).isTrue;
      final tree = sepResult.valueTree!;
      check(tree['type']).equals('SeparatedList<String, String>');
      check(tree['summary']).equals('(3 elements, 2 separators)');
      final sepChildren = (tree['children'] as List)
          .cast<Map<String, Object?>>();
      check(sepChildren.length).equals(2);
      check(sepChildren[0]['key']).equals('elements');
      check(sepChildren[1]['key']).equals('separators');

      final dynList = buildRunValueTree(<dynamic>[1, 'a']);
      check(dynList['type']).equals('List');
      final dynMap = buildRunValueTree(<dynamic, dynamic>{'k': 1});
      check(dynMap['type']).equals('Map');

      final truncatedIterable = buildRunValueTree(
        Iterable<int>.generate(45, (i) => i),
      );
      check(truncatedIterable['summary']).equals('(40+ items)');
    });

    test('StaticRunner executes standalone GrammarDefinition.build() and buildFrom() with labeled trace', () async {
      final units = await _resolveFiles(tempDir, {
        'run_build.dart': r'''
import 'package:petitparser/petitparser.dart';

class PairGrammar extends GrammarDefinition {
  @override
  Parser start() => seq3(ref0(word), char('='), ref0(number)).end();
  Parser word() => letter().plusString();
  Parser number() => digit().plusString();
}

final _pairDef = PairGrammar();
final Parser<dynamic> fullPair = PairGrammar().build();
final Parser<dynamic> subNumber = _pairDef.buildFrom(ref0(_pairDef.number)).end();
''',
      });
      final eval = SymbolicParserEvaluator.evaluate(units.single.unit);

      final full = eval.standaloneParsers.firstWhere(
        (s) => s.name == 'fullPair',
      );
      final fullRes = StaticRunner.runStandalone(
        full,
        'age=42',
        origins: eval.origins,
      );
      check(fullRes.hasOpaque).isFalse;
      check(fullRes.isSuccess).isTrue;
      check(fullRes.isFullMatch).isTrue;
      check(fullRes.trace).isNotEmpty;

      final sub = eval.standaloneParsers.firstWhere(
        (s) => s.name == 'subNumber',
      );
      final subRes = StaticRunner.runStandalone(
        sub,
        '123',
        origins: eval.origins,
      );
      check(subRes.hasOpaque).isFalse;
      check(subRes.isSuccess).isTrue;
      check(subRes.isFullMatch).isTrue;
      check(subRes.trace).isNotEmpty;
    });
  });
}
