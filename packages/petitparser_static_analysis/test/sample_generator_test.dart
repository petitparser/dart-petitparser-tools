import 'dart:io';

import 'package:analyzer/dart/analysis/analysis_context_collection.dart';
import 'package:analyzer/dart/analysis/results.dart';
import 'package:checks/checks.dart';
import 'package:petitparser/petitparser.dart';
import 'package:petitparser_static_analysis/petitparser_static_analysis.dart';
import 'package:test/test.dart';

Future<SymbolicEvaluationResult> _evaluateSource(String source) async {
  final tempDir = Directory.systemTemp.createTempSync('pp_sample_gen_');
  try {
    final pkgUri = Directory.current.absolute.path;
    final file = File('${tempDir.path}/lib/grammar.dart')
      ..createSync(recursive: true)
      ..writeAsStringSync(source);
    File('${tempDir.path}/pubspec.yaml').writeAsStringSync('''
name: sample_gen_fixture
environment:
  sdk: ^3.14.0
''');
    // Reuse workspace .dart_tool/package_config.json so package:petitparser resolves.
    final rootConfig = File('$pkgUri/.dart_tool/package_config.json');
    final parentConfig = File('$pkgUri/../../.dart_tool/package_config.json');
    final configSource = rootConfig.existsSync() ? rootConfig : parentConfig;
    if (configSource.existsSync()) {
      File('${tempDir.path}/.dart_tool/package_config.json')
        ..createSync(recursive: true)
        ..writeAsStringSync(configSource.readAsStringSync());
    }
    final collection = AnalysisContextCollection(
      includedPaths: [file.absolute.path],
    );
    try {
      final context = collection.contextFor(file.absolute.path);
      final resolved = await context.currentSession.getResolvedUnit(
        file.absolute.path,
      ) as ResolvedUnitResult;
      return SymbolicParserEvaluator.evaluate(resolved.unit);
    } finally {
      await collection.dispose();
    }
  } finally {
    tempDir.deleteSync(recursive: true);
  }
}

void main() {
  group('SampleGenerator direct-from-Parser', () {
    test('synthesizes verified samples for literals, char classes, sequences, '
        'choices, trim, skip, and separatedBy', () {
      final parser =
          (string('let', ignoreCase: true).trim() &
                  letter().plus().flatten() &
                  char('=').trim() &
                  digit().plus().flatten().plusSeparated(char(',')))
              .end();

      final result = SampleGenerator.generateForParser(
        parser,
        targetLabel: 'assignment',
        config: const SampleGenerationConfig(count: 5, seed: 42),
      );

      check(result.uninhabited).isFalse;
      check(result.hasOpaque).isFalse;
      check(result.samples.length).equals(5);
      final uniqueTexts = result.samples.map((s) => s.text).toSet();
      check(uniqueTexts.length).equals(5);
      for (final sample in result.samples) {
        check(sample.verified).isTrue;
        final parsed = parser.parse(sample.text);
        check(parsed).isA<Success<dynamic>>();
        check(parsed.position).equals(sample.length);
      }
    });

    test(
      'is deterministic for the same seed and varies with different seeds',
      () {
        final parser = (letter() & digit().plus()).end();
        final r1 = SampleGenerator.generateForParser(
          parser,
          config: const SampleGenerationConfig(count: 4, seed: 123),
        );
        final r2 = SampleGenerator.generateForParser(
          parser,
          config: const SampleGenerationConfig(count: 4, seed: 123),
        );
        final r3 = SampleGenerator.generateForParser(
          parser,
          config: const SampleGenerationConfig(count: 4, seed: 999),
        );

        final t1 = r1.samples.map((s) => s.text).toList();
        final t2 = r2.samples.map((s) => s.text).toList();
        final t3 = r3.samples.map((s) => s.text).toList();
        check(t1).deepEquals(t2);
        check(t1.join('\u0000') == t3.join('\u0000')).isFalse;
      },
    );

    test('terminates cleanly on deeply recursive and mutually recursive '
        'grammars via min-depth DP', () async {
      final eval = await _evaluateSource(r'''
import 'package:petitparser/petitparser.dart';

class NestedExpr extends GrammarDefinition<Object?> {
  @override
  Parser start() => ref0(expr).end();

  Parser expr() => ref0(term) & (char('+') & ref0(term)).star();

  Parser term() =>
      (char('(') & ref0(expr) & char(')')) |
      (char('[') & ref0(list) & char(']')) |
      digit().plus();

  Parser list() => (ref0(expr) & (char(',') & ref0(expr)).star()).optional();
}
''');
      final grammar = eval.grammars.single;
      final result = SampleGenerator.generateForGrammar(
        grammar,
        config: const SampleGenerationConfig(count: 6, seed: 7, maxDepth: 4),
      );

      check(result.targetLabel).equals('NestedExpr.start');
      check(result.uninhabited).isFalse;
      check(result.samples.length).isGreaterOrEqual(4);
      for (final sample in result.samples) {
        check(sample.verified).isTrue;
      }

      // Specific rule targeting works too.
      final listResult = SampleGenerator.generateForGrammar(
        grammar,
        ruleName: 'list',
        config: const SampleGenerationConfig(count: 3, seed: 7, maxDepth: 3),
      );
      check(listResult.targetLabel).equals('NestedExpr.list');
      check(listResult.samples.isNotEmpty).isTrue;
      check(listResult.samples.every((s) => s.verified)).isTrue;
    });

    test('applies character-predicate subtraction for !endChar any and '
        'LimitedRepeatingParser patterns', () {
      // Quoted string: '"' (!'"' any)* '"'
      final quotedString =
          (char('"') & (char('"').not() & any()).star() & char('"')).end();
      final quotedRes = SampleGenerator.generateForParser(
        quotedString,
        config: const SampleGenerationConfig(count: 5, seed: 11),
      );
      check(quotedRes.samples.length).equals(5);
      for (final sample in quotedRes.samples) {
        check(sample.verified).isTrue;
        check(sample.text.startsWith('"')).isTrue;
        check(sample.text.endsWith('"')).isTrue;
      }

      // Block comment with starLazy: '/*' any().starLazy(string('*/')) '*/'
      final blockComment =
          (string('/*') & any().starLazy(string('*/')) & string('*/')).end();
      final commentRes = SampleGenerator.generateForParser(
        blockComment,
        config: const SampleGenerationConfig(count: 4, seed: 19),
      );
      check(commentRes.samples.length).equals(4);
      for (final sample in commentRes.samples) {
        check(sample.verified).isTrue;
        check(sample.text.startsWith('/*')).isTrue;
        check(sample.text.endsWith('*/')).isTrue;
      }
    });

    test('handles AndParser and NotParser lookahead constraints', () {
      // Identifier that cannot start with 'if'
      final notKeyword = (string('if').not() & letter().plus()).end();
      final res = SampleGenerator.generateForParser(
        notKeyword,
        config: const SampleGenerationConfig(count: 4, seed: 3),
      );
      check(res.samples.isNotEmpty).isTrue;
      for (final s in res.samples) {
        check(s.verified).isTrue;
        check(s.text.startsWith('if')).isFalse;
      }

      // Positive lookahead: &digit() word()+
      final startsWithDigit = (digit().and() & word().plus()).end();
      final andRes = SampleGenerator.generateForParser(
        startsWithDigit,
        config: const SampleGenerationConfig(count: 4, seed: 5),
      );
      check(andRes.samples.isNotEmpty).isTrue;
      for (final s in andRes.samples) {
        check(s.verified).isTrue;
        check(RegExp(r'^[0-9]').hasMatch(s.text)).isTrue;
      }
    });

    test('never stack-overflows on left-recursive grammars', () async {
      final eval = await _evaluateSource(r'''
import 'package:petitparser/petitparser.dart';

class LeftRecGrammar extends GrammarDefinition<Object?> {
  @override
  Parser start() => ref0(expr).end();

  Parser expr() => (ref0(expr) & char('+') & digit()) | digit();
}
''');
      final result = SampleGenerator.generateForGrammar(
        eval.grammars.single,
        config: const SampleGenerationConfig(count: 2, seed: 1, maxDepth: 3),
      );
      // Terminates cleanly without throwing StackOverflowError.
      check(result.uninhabited).isFalse;
      check(result.samples.isNotEmpty).isTrue;
      // Verifier catches left recursion cleanly via call-depth guard.
      check(result.samples.every((s) => !s.verified)).isTrue;
      check(result.reason).isNotNull();
    });

    test('detects uninhabited rules vs OpaqueParser-blocked rules', () {
      final failRes = SampleGenerator.generateForParser(failure<Object?>());
      check(failRes.uninhabited).isTrue;
      check(failRes.hasOpaque).isFalse;
      check(failRes.samples).isEmpty;
      check(failRes.reason).isNotNull();

      final opaqueOnly = SampleGenerator.generateForParser(
        OpaqueParser(description: 'customDynamic'),
      );
      check(opaqueOnly.hasOpaque).isTrue;
      check(opaqueOnly.uninhabited).isFalse;
      check(opaqueOnly.samples).isEmpty;
      check(opaqueOnly.reason).isNotNull().contains('OpaqueParser');

      // Choice with one opaque branch and one concrete branch picks the concrete branch.
      final mixedChoice = OpaqueParser(description: 'dyn') | digit().plus();
      final mixedRes = SampleGenerator.generateForParser(
        mixedChoice,
        config: const SampleGenerationConfig(count: 3, seed: 2),
      );
      check(mixedRes.hasOpaque).isTrue;
      check(mixedRes.uninhabited).isFalse;
      check(mixedRes.samples.length).equals(3);
      check(mixedRes.samples.every((s) => s.verified)).isTrue;
    });

    test('rejects parameterized macros and unknown rules explicitly', () async {
      final eval = await _evaluateSource(r'''
import 'package:petitparser/petitparser.dart';

class MacroGrammar extends GrammarDefinition<Object?> {
  @override
  Parser start() => ref1(token, digit().plus()).end();

  Parser<T> token<T>(Parser<T> p) => p.trim();
}
''');
      final grammar = eval.grammars.single;
      check(
        () => SampleGenerator.generateForGrammar(grammar, ruleName: 'token'),
      ).throws<ArgumentError>();
      check(() => SampleGenerator.generateForGrammar(grammar, ruleName: 'nope'))
          .throws<ArgumentError>();
    });

    test('returns empty list when count <= 0 and supports SkipParser', () {
      final skipped = digit().plus().skip(before: char('['), after: char(']'));
      final empty = SampleGenerator.generateForParser(
        skipped,
        config: const SampleGenerationConfig(count: 0),
      );
      check(empty.samples).isEmpty;

      final res = SampleGenerator.generateForParser(
        skipped.end(),
        config: const SampleGenerationConfig(count: 3, seed: 9),
      );
      check(res.samples.length).equals(3);
      for (final s in res.samples) {
        check(s.verified).isTrue;
        check(s.text.startsWith('[')).isTrue;
        check(s.text.endsWith(']')).isTrue;
      }
    });

    test('supports UnicodeCharacterParser (including astral emoji code points) '
        'and PatternParser', () {
      final unicodeWord =
          (char('😀', unicode: true) & range('😀', '🙏', unicode: true).plus())
              .end();
      final unicodeRes = SampleGenerator.generateForParser(
        unicodeWord,
        config: const SampleGenerationConfig(count: 4, seed: 13),
      );
      check(unicodeRes.uninhabited).isFalse;
      check(unicodeRes.samples.length).equals(4);
      for (final s in unicodeRes.samples) {
        check(s.verified).isTrue;
        check(s.text.startsWith('😀')).isTrue;
      }

      final patternLit = PatternParser('hello', 'expected hello').end();
      final patLitRes = SampleGenerator.generateForParser(
        patternLit,
        config: const SampleGenerationConfig(count: 2, seed: 1),
      );
      check(patLitRes.samples.length).equals(1);
      check(patLitRes.samples.single.text).equals('hello');
      check(patLitRes.samples.single.verified).isTrue;

      final regexParser = PatternParser(
        RegExp(r'[0-9]+'),
        'expected digits',
      ).end();
      final regexRes = SampleGenerator.generateForParser(
        regexParser,
        config: const SampleGenerationConfig(count: 3, seed: 5),
      );
      check(regexRes.samples.isNotEmpty).isTrue;
      for (final s in regexRes.samples) {
        check(s.verified).isTrue;
        check(RegExp(r'^[0-9]+$').hasMatch(s.text)).isTrue;
      }
    });

    test(
      'handles NotParser before RepeatingCharacterParser, wrapped lookahead, '
      'TrimmingParser before non-trimmed token, and uninhabited optional/sep',
      () {
        // word().not() before any().plus() AND any().plusString() both require
        // a non-alphanumeric first char.
        for (final nonWordStart in [
          (word().not() & any().plus()).end(),
          (word().not() & any().plusString()).end(),
        ]) {
          final nonWordRes = SampleGenerator.generateForParser(
            nonWordStart,
            config: const SampleGenerationConfig(count: 4, seed: 21),
          );
          check(nonWordRes.samples.length).equals(4);
          for (final s in nonWordRes.samples) {
            check(s.verified).isTrue;
          }
        }

        // Non-zero integer: !'0' digit()+
        final nonZeroInt = (char('0').not() & digit().plus()).end();
        final intRes = SampleGenerator.generateForParser(
          nonZeroInt,
          config: const SampleGenerationConfig(count: 5, seed: 3),
        );
        check(intRes.samples.length).equals(5);
        for (final s in intRes.samples) {
          check(s.verified).isTrue;
          check(s.text.startsWith('0')).isFalse;
        }

        // Wrapped NotParser inside a labeled rule.
        final wrappedNot =
            (string('if').not().labeled('notIf') & letter().plus()).end();
        final wrappedRes = SampleGenerator.generateForParser(
          wrappedNot,
          config: const SampleGenerationConfig(count: 4, seed: 8),
        );
        check(wrappedRes.samples.length).equals(4);
        for (final s in wrappedRes.samples) {
          check(s.verified).isTrue;
          check(s.text.startsWith('if')).isFalse;
        }

        // TrimmingParser immediately followed by non-trimmed greedy token.
        final trimThenRaw = (letter().plus().trim() & letter().plus()).end();
        final trimRes = SampleGenerator.generateForParser(
          trimThenRaw,
          config: const SampleGenerationConfig(count: 4, seed: 17),
        );
        check(trimRes.samples.length).equals(4);
        for (final s in trimRes.samples) {
          check(s.verified).isTrue;
          check(s.text).contains(' ');
        }

        // SeparatedRepeatingParser with min == 1 and uninhabited separator.
        final singleOnlySep = digit().plusSeparated(failure<String>()).end();
        final sepRes = SampleGenerator.generateForParser(
          singleOnlySep,
          config: const SampleGenerationConfig(count: 3, seed: 4),
        );
        check(sepRes.samples.length).equals(3);
        for (final s in sepRes.samples) {
          check(s.verified).isTrue;
          check(s.length).equals(1);
        }

        // not(epsilon()) is uninhabited.
        final impossibleNot = epsilon().not();
        final impRes = SampleGenerator.generateForParser(impossibleNot);
        check(impRes.uninhabited).isTrue;
        check(impRes.samples).isEmpty;
      },
    );
  });
}
