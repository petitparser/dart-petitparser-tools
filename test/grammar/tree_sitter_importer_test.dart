import 'dart:convert';

import 'package:checks/checks.dart';
import 'package:petitparser/petitparser.dart';
import 'package:petitparser/reflection.dart';
import 'package:petitparser_tools/petitparser_tools.dart';
import 'package:test/test.dart';

import 'test_helpers.dart';

void main() {
  group('Tree-sitter grammar.js importer', () {
    test('TreeSitterJsGrammarDefinition itself passes PetitParser linter', () {
      check(linter(TreeSitterJsGrammarDefinition().build())).isEmpty;
    });

    test(
      'distinguishes binary division from regex literals via PEG grammar',
      () {
        const js = r'''
const PREC = { add: 6 / 2 };
module.exports = grammar({
  name: 'div_test',
  rules: {
    expr: $ => choice(
      prec.left(PREC.add, seq($.expr, '+', $.expr)),
      /\d+/,
    ),
  }
});
''';
        final model = importTreeSitterGrammar(js);
        check(model.findRule('expr')!.body).isA<ExpressionExpr>();
        final compiled = compileGrammar(model);
        check(compiled.parser.parse('1 + 2')).isA<Success<Object?>>();
      },
    );

    test('evaluates const objects, template literals, map(), token.immediate, alias, prec.left/right, and passes dart analyze', () async {
      const grammarJs = r'''
const PREC = { add: 1, mul: 2, pow: 3 };
const HEX = '[0-9a-fA-F]';

module.exports = grammar({
  name: 'mini_calc',
  extras: $ => [/\s/],
  externals: $ => [$._indent],
  rules: {
    source_file: $ => $.expression,
    expression: $ => choice(
      prec.left(PREC.add, seq($.expression, '+', $.expression)),
      prec.left(PREC.mul, seq($.expression, '*', $.expression)),
      prec.right(PREC.pow, seq($.expression, '^', $.expression)),
      alias($.number, 'num'),
      seq('(', $.expression, ')'),
    ),
    number: $ => choice(
      token(seq('0x', new RegExp(`${HEX}+`))),
      /\d+/,
    ),
    string: $ => seq('"', repeat(token.immediate(/[^"]/)), '"'),
  }
});
''';
      final model = importTreeSitterGrammar(grammarJs);
      check(model.name).equals('mini_calc');
      check(model.startRule).equals('source_file');
      check(model.findRule('expression')!.body).isA<ExpressionExpr>();
      check(model.findRule('_indent')?.role).equals(GrammarRuleRole.stub);
      check(model.findRule('_trivia')).isNotNull();

      final compiled = compileGrammar(model);
      check(compiled.parser.parse('1 + 2 * 0x1a ^ 3')).isA<Success<Object?>>();
      check(compiled.rules['string']!.parse('"abc"')).isA<Success<Object?>>();

      final dart = exportDartGrammar(model);
      check(dart).contains('ExpressionBuilder<Object?>');
      check(dart)
          .contains("import 'package:petitparser/petitparser.dart' as pp;");
      final issues = await analyzeGeneratedDart(dart);
      check(issues).isEmpty;
    });
  });

  group('Tree-sitter grammar.json importer', () {
    test('decodes compiled src/grammar.json AST and lowers prec rules', () {
      final json = jsonEncode({
        'name': 'json_calc',
        'rules': {
          'expr': {
            'type': 'CHOICE',
            'members': [
              {
                'type': 'PREC_LEFT',
                'value': 1,
                'content': {
                  'type': 'SEQ',
                  'members': [
                    {'type': 'SYMBOL', 'name': 'expr'},
                    {'type': 'STRING', 'value': '+'},
                    {'type': 'SYMBOL', 'name': 'expr'},
                  ],
                },
              },
              {
                'type': 'PREC_RIGHT',
                'value': 2,
                'content': {
                  'type': 'SEQ',
                  'members': [
                    {'type': 'SYMBOL', 'name': 'expr'},
                    {'type': 'STRING', 'value': '^'},
                    {'type': 'SYMBOL', 'name': 'expr'},
                  ],
                },
              },
              {'type': 'SYMBOL', 'name': 'number'},
            ],
          },
          'number': {'type': 'PATTERN', 'value': r'\d+'},
        },
        'extras': [
          {'type': 'PATTERN', 'value': r'\s'},
        ],
      });

      final model = importTreeSitterJsonGrammar(json);
      check(model.name).equals('json_calc');
      check(model.findRule('expr')!.body).isA<ExpressionExpr>();
      final compiled = compileGrammar(model);
      check(compiled.parser.parse('1 + 2 ^ 3')).isA<Success<Object?>>();
    });
  });
}
