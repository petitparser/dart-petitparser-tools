import 'package:checks/checks.dart';
import 'package:petitparser/petitparser.dart';
import 'package:petitparser/reflection.dart';
import 'package:petitparser_tools/petitparser_tools.dart';
import 'package:test/test.dart';

void main() {
  group('JS RegExp translator', () {
    test('JsRegexGrammarDefinition itself passes PetitParser linter', () {
      check(linter(JsRegexGrammarDefinition().build())).isEmpty;
    });

    test('dot excludes line terminators unless /s (dotAll) is set', () {
      final normal = compileGrammar(
        GrammarModel(
          name: 'Dot',
          startRule: 'ch',
          rules: [GrammarRule(name: 'ch', body: parseJsRegex('.'))],
        ),
      );
      check(normal.parser.parse('a')).isA<Success<Object?>>();
      check(normal.parser.parse('\n')).isA<Failure>();
      check(normal.parser.parse('\r')).isA<Failure>();
      check(normal.parser.parse('\u2028')).isA<Failure>();

      final dotAll = compileGrammar(
        GrammarModel(
          name: 'DotAll',
          startRule: 'ch',
          rules: [
            GrammarRule(
              name: 'ch',
              body: parseJsRegex('.', flags: 's'),
            ),
          ],
        ),
      );
      check(dotAll.parser.parse('\n')).isA<Success<Object?>>();
    });

    test(r'expands \s, \d, \w inside character classes without duplicates', () {
      final expr = parseJsRegex(r'[0-9\s\w]+');
      check(expr).isA<RepeatExpr>();
      final inner = (expr as RepeatExpr).child as CharClassExpr;
      check(PatternValidator.validatePattern(inner.pattern)).isEmpty;

      final compiled = compileGrammar(
        GrammarModel(
          name: 'Cls',
          startRule: 'c',
          rules: [GrammarRule(name: 'c', body: expr)],
        ),
      );
      check(compiled.parser.parse('a9 _\t')).isA<Success<Object?>>();
    });

    test('supports /i ASCII case folding and warns on anchors/lookbehind', () {
      final diags = <GrammarDiagnostic>[];
      final expr = parseJsRegex(r'^foo(?<=a)$', flags: 'i', diagnostics: diags);
      check(diags.length).equals(3);
      final compiled = compileGrammar(
        GrammarModel(
          name: 'CI',
          startRule: 'r',
          rules: [GrammarRule(name: 'r', body: expr)],
        ),
      );
      check(compiled.parser.parse('FOO')).isA<Success<Object?>>();
    });
  });
}
