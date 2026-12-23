import 'package:checks/checks.dart';
import 'package:petitparser/petitparser.dart';
import 'package:petitparser_tools/petitparser_tools.dart';
import 'package:test/test.dart';

import 'test_helpers.dart';

void main() {
  group('eliminateDirectLeftRecursion', () {
    test('rewrites A -> A sep B | B to SeparatedExpr (plusSeparated)', () {
      final raw = GrammarModel(
        name: 'ListGrammar',
        startRule: 'list',
        rules: [
          GrammarRule(
            name: 'list',
            body: ChoiceExpr([
              SequenceExpr([
                RefExpr('list'),
                const StringLiteralExpr(','),
                RefExpr('item'),
              ]),
              RefExpr('item'),
            ]),
          ),
          GrammarRule(
            name: 'item',
            body: const RepeatExpr(BuiltinCharExpr(BuiltinChar.letter), min: 1),
          ),
        ],
      );
      final rewritten = eliminateDirectLeftRecursion(raw);
      check(rewritten.findRule('list')!.body).isA<SeparatedExpr>();

      final compiled = compileGrammar(rewritten);
      check(compiled.parser.parse('a,b,c')).isA<Success<Object?>>();
      check(compiled.parser.parse('a')).isA<Success<Object?>>();

      final dart = exportDartGrammar(rewritten);
      check(dart).contains('plusSeparated');
    });

    test('lowers operator-precedence rule to ExpressionExpr and exports ExpressionBuilder', () async {
      final raw = GrammarModel(
        name: 'Calc',
        startRule: 'expr',
        rules: [
          GrammarRule(
            name: 'expr',
            body: ChoiceExpr([
              SequenceExpr([
                RefExpr('expr'),
                const StringLiteralExpr('^'),
                RefExpr('expr'),
              ]),
              SequenceExpr([
                RefExpr('expr'),
                const StringLiteralExpr('*'),
                RefExpr('expr'),
              ]),
              SequenceExpr([
                RefExpr('expr'),
                const StringLiteralExpr('+'),
                RefExpr('expr'),
              ]),
              SequenceExpr([const StringLiteralExpr('-'), RefExpr('expr')]),
              SequenceExpr([
                const StringLiteralExpr('('),
                RefExpr('expr'),
                const StringLiteralExpr(')'),
              ]),
              RefExpr('INT'),
            ]),
          ),
          GrammarRule(
            name: 'INT',
            body: const RepeatExpr(BuiltinCharExpr(BuiltinChar.digit), min: 1),
          ),
        ],
      );
      final rewritten = eliminateDirectLeftRecursion(
        raw,
        precedenceHints: const {
          'expr': OperatorPrecedenceMetadata(
            alternativeAssociativity: {0: OperatorAssociativity.right},
            orderedHighToLow: true,
          ),
        },
      );
      check(rewritten.findRule('expr')!.body).isA<ExpressionExpr>();

      final compiled = compileGrammar(rewritten);
      final result = compiled.parser.parse('1+2*3^4^5');
      check(result).isA<Success<Object?>>();

      final dart = exportDartGrammar(rewritten);
      check(dart).contains('ExpressionBuilder<Object?>');
      check(dart).contains('..right(');
      check(dart).contains('..left(');
      check(dart).contains('..prefix(');
      check(dart).contains('builder.wrapper(');

      final issues = await analyzeGeneratedDart(dart);
      check(issues).isEmpty;
    });

    test('rewrites general direct LR to (beta) & (alpha).star()', () {
      final raw = GrammarModel(
        name: 'Gen',
        startRule: 'a',
        rules: [
          GrammarRule(
            name: 'a',
            body: ChoiceExpr([
              SequenceExpr([RefExpr('a'), const StringLiteralExpr('x')]),
              SequenceExpr([RefExpr('a'), const StringLiteralExpr('y')]),
              const StringLiteralExpr('z'),
            ]),
          ),
        ],
      );
      final rewritten = eliminateDirectLeftRecursion(raw);
      final body = rewritten.findRule('a')!.body;
      check(body).isA<SequenceExpr>();

      final compiled = compileGrammar(rewritten);
      check(compiled.parser.parse('zxyx')).isA<Success<Object?>>();
      check(compiled.parser.parse('x')).isA<Failure>();
    });

    test(
      'reports indirect left-recursion cycle as warning without rewriting',
      () {
        final raw = GrammarModel(
          name: 'Indirect',
          startRule: 'a',
          rules: [
            GrammarRule(
              name: 'a',
              body: SequenceExpr([RefExpr('b'), const StringLiteralExpr('x')]),
            ),
            GrammarRule(
              name: 'b',
              body: ChoiceExpr([
                SequenceExpr([RefExpr('a'), const StringLiteralExpr('y')]),
                const StringLiteralExpr('z'),
              ]),
            ),
          ],
        );
        final rewritten = eliminateDirectLeftRecursion(raw);
        check(
          rewritten.diagnostics.any(
            (d) =>
                d.severity == GrammarDiagnosticSeverity.warning &&
                d.message.contains('Indirect left-recursion'),
          ),
        ).isTrue;
        // Rule structure preserved untouched.
        check(rewritten.findRule('a')).equals(raw.findRule('a'));
      },
    );

    test(
      'auto-prefixes petitparser import when rule collides with char/string',
      () async {
        final model = GrammarModel(
          name: 'JsonCollision',
          startRule: 'string',
          rules: [
            GrammarRule(
              name: 'string',
              body: SequenceExpr([
                const StringLiteralExpr('"'),
                RepeatExpr(RefExpr('char'), min: 0),
                const StringLiteralExpr('"'),
              ]),
            ),
            GrammarRule(name: 'char', body: const CharClassExpr('^"')),
          ],
        );
        final dart = exportDartGrammar(model);
        check(dart)
            .contains("import 'package:petitparser/petitparser.dart' as pp;");
        check(dart).contains('pp.Parser<Object?> string()');
        check(dart).contains('pp.Parser<Object?> char()');

        final issues = await analyzeGeneratedDart(dart);
        check(issues).isEmpty;
      },
    );
  });
}
