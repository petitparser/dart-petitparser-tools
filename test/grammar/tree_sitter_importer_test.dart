import 'dart:convert';

import 'package:checks/checks.dart';
import 'package:petitparser/petitparser.dart';
import 'package:petitparser/reflection.dart';
import 'package:petitparser_tools/petitparser_tools.dart';
import 'package:petitparser_tools/src/grammar/importers/tree_sitter_importer.dart';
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

    test('supports helper functions, block rules, spread, map(), Object.entries/values, require warning, and preserve trivia', () {
      const js = r'''
const base = require('./other');
function commaSep(rule) {
  return optional(seq(rule, repeat(seq(',', rule))));
}
const OPS = ['+', '-'];
const MAP = { a: 'x', b: 'y' };
module.exports = grammar(base, {
  name: 'helpers',
  rules: {
    list: $ => {
      const item = choice(...OPS.map(o => o), ...Object.values(MAP), unknownCall());
      return commaSep(item);
    },
    entries_check: $ => choice(...Object.entries(MAP).map(e => e[0])),
  }
});
''';
      final model = importTreeSitterGrammar(
        js,
        options: const GrammarImportOptions(
          triviaStrategy: TriviaStrategy.preserve,
        ),
      );
      check(model.findRule('_trivia')).isNull;
      check(model.findRule('list')).isNotNull();
      check(model.findRule('entries_check')).isNotNull();
      check(model.diagnostics.any((d) => d.message.contains('require(')))
          .isTrue;
      check(model.diagnostics.any((d) => d.message.contains('unknownCall')))
          .isTrue;
    });

    test(
      'reports error diagnostic on invalid grammar.js or missing grammar()',
      () {
        final syntaxErr = importTreeSitterGrammar('const = ;');
        check(
          syntaxErr.diagnostics.any(
            (d) => d.severity == GrammarDiagnosticSeverity.error,
          ),
        ).isTrue;

        final missingGrammar = importTreeSitterGrammar('const x = 1;');
        check(
          missingGrammar.diagnostics.any(
            (d) => d.message.contains('Unable to evaluate grammar'),
          ),
        ).isTrue;
      },
    );
  });

  group('Tree-sitter grammar.json importer', () {
    test(
      'decodes all compiled node types, externals, and warns on unknown nodes',
      () {
        final json = jsonEncode({
          'name': 'json_calc',
          'externals': [
            {'type': 'SYMBOL', 'name': '_ext'},
          ],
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
            'misc': {
              'type': 'SEQ',
              'members': [
                {'type': 'BLANK'},
                {
                  'type': 'REPEAT',
                  'content': {'type': 'STRING', 'value': 'a'},
                },
                {
                  'type': 'REPEAT1',
                  'content': {
                    'type': 'TOKEN',
                    'content': {'type': 'STRING', 'value': 'b'},
                  },
                },
                {
                  'type': 'IMMEDIATE_TOKEN',
                  'content': {'type': 'STRING', 'value': 'c'},
                },
                {
                  'type': 'FIELD',
                  'name': 'f',
                  'content': {
                    'type': 'ALIAS',
                    'value': 'x',
                    'content': {'type': 'STRING', 'value': 'd'},
                  },
                },
                {'type': 'NO_SUCH_NODE'},
              ],
            },
          },
          'extras': [
            {'type': 'PATTERN', 'value': r'\s'},
          ],
        });

        final model = importTreeSitterJsonGrammar(json);
        check(model.name).equals('json_calc');
        check(model.findRule('expr')!.body).isA<ExpressionExpr>();
        check(model.findRule('_ext')?.role).equals(GrammarRuleRole.stub);
        check(model.diagnostics.any((d) => d.message.contains('NO_SUCH_NODE')))
            .isTrue;
        final compiled = compileGrammar(model);
        check(compiled.parser.parse('1 + 2 ^ 3')).isA<Success<Object?>>();

        check(() => importTreeSitterJsonGrammar('[]'))
            .throws<FormatException>();
        check(() => importTreeSitterJsonGrammar('{"name": "x"}'))
            .throws<FormatException>();
      },
    );
  });
}
