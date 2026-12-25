import 'package:checks/checks.dart';
import 'package:petitparser/petitparser.dart';
import 'package:petitparser/reflection.dart';
import 'package:petitparser_tools/petitparser_tools.dart';
import 'package:petitparser_tools/src/grammar/importers/antlr_importer.dart';
import 'package:test/test.dart';

import 'test_helpers.dart';

void main() {
  group('ANTLR4 importer (single combined grammar)', () {
    test('AntlrGrammarDefinition itself passes PetitParser linter', () {
      check(linter(AntlrGrammarDefinition().build())).isEmpty;
    });

    const exprGrammar = r'''
grammar Expr;

prog: expr EOF;

expr
    : expr '^'<assoc=right> expr
    | expr ('*'|'/') expr
    | expr ('+'|'-') expr
    | '-' expr
    | '(' expr ')'
    | INT
    ;

INT : [0-9]+ ;
WS  : [ \t\r\n]+ -> skip ;
''';

    test('imports, trims trivia, lowers ExpressionBuilder, parses, and passes dart analyze', () async {
      final model = importAntlrGrammar(exprGrammar);
      check(model.name).equals('Expr');
      check(model.startRule).equals('prog');
      check(model.findRule('_trivia')).isNotNull();
      check(model.findRule('expr')!.body).isA<ExpressionExpr>();

      final compiled = compileGrammar(model);
      check(compiled.parser.parse('1 + 2 * (3 - 4)')).isA<Success<Object?>>();
      check(compiled.parser.parse('2 ^ 3 ^ 2')).isA<Success<Object?>>();
      check(compiled.parser.parse('1 + ')).isA<Failure>();

      final dart = exportDartGrammar(model);
      final issues = await analyzeGeneratedDart(dart);
      check(issues).isEmpty;
    });

    test(
      'respects eliminateLeftRecursion: false and triviaStrategy: preserve',
      () {
        final model = importAntlrGrammar(
          exprGrammar,
          options: const GrammarImportOptions(
            eliminateLeftRecursion: false,
            triviaStrategy: TriviaStrategy.preserve,
          ),
        );
        check(model.findRule('_trivia')).isNull;
        check(model.findRule('expr')!.body).isA<ChoiceExpr>();
      },
    );

    test('does not swallow parser rules named import', () {
      const g = r'''
grammar Imports;
program : importStmt EOF ;
importStmt : import ;
import : 'import' ID ;
ID : [a-zA-Z]+ ;
''';
      final model = importAntlrGrammar(g);
      check(model.findRule('import')).isNotNull();
    });

    test('handles supplementary Unicode ranges, negated sets, element options with >, and catch/finally', () {
      const g = r'''
grammar EdgeCases;
doc : line+ EOF ;
line : ~('\r' | '\n')+ <fail='expected >'>
catch [Exception e] { /* ignore */ }
finally { /* done */ }
;

EMOJI : '\u{1F600}'..'\u{1F605}' ;
LINE_COMMENT : '//' ~[\r\n]* -> channel(HIDDEN) ;
''';
      final model = importAntlrGrammar(g);
      check(model.findRule('doc')).isNotNull();
      check(model.findRule('line')).isNotNull();
      check(model.findRule('EMOJI')).isNotNull();
      final lineBody = model.findRule('line')!.body;
      check(lineBody).isA<RepeatExpr>();
      check((lineBody as RepeatExpr).child).isA<CharClassExpr>();

      final compiled = compileGrammar(model);
      check(compiled.rules['EMOJI']!.parse('\u{1F602}'))
          .isA<Success<Object?>>();
      check(compiled.rules['EMOJI']!.parse('a')).isA<Failure>();
    });

    test('warns on lexer modes, trailing lazy repeaters, ~TOKEN in parser rules, and \\p{} escapes', () {
      const g = r'''
grammar Modes;
options { caseInsensitive = true; }
channels { COMMENTS }
entry : ~ID EOF ;
OPEN : '<' -> pushMode(TAG) ;
BAD  : 'x' .*? ;
PROP : [\p{Letter}a-z]+ ;
ID   : 'foo' ;
mode TAG;
CLOSE : '>' -> popMode ;
''';
      final model = importAntlrGrammar(g);
      check(model.diagnostics.any((d) => d.message.contains('modes'))).isTrue;
      check(model.diagnostics.any((d) => d.message.contains('Lazy repeater')))
          .isTrue;
      check(model.diagnostics.any((d) => d.message.contains('Negated token')))
          .isTrue;
      check(
        model.diagnostics.any((d) => d.message.contains('Unicode property')),
      ).isTrue;
      final compiled = compileGrammar(model);
      check(compiled.rules['ID']!.parse('FOO')).isA<Success<Object?>>();
    });

    test(
      'reports parse error diagnostic and unresolved tokenVocab warning',
      () {
        final broken = importAntlrGrammar(
          'grammar Broken; @@@',
          name: 'Broken',
        );
        check(
          broken.diagnostics.any(
            (d) => d.severity == GrammarDiagnosticSeverity.error,
          ),
        ).isTrue;

        final missingDep = importAntlrGrammar(
          'parser grammar Missing;\noptions { tokenVocab = NoSuchLexer; }\n'
          'import a = NoSuchBase;\nr : EOF ;\n',
        );
        check(
          missingDep.diagnostics.any((d) => d.message.contains('NoSuchLexer')),
        ).isTrue;
        check(
          missingDep.diagnostics.any((d) => d.message.contains('NoSuchBase')),
        ).isTrue;
      },
    );
  });

  group('ANTLR4 importer (split lexer/parser grammars)', () {
    const lexerG4 = r'''
lexer grammar MiniLexer;
tokens { VIRTUAL_TOK }

NUMBER : [0-9]+ ;
IDENT  : [a-zA-Z_] [a-zA-Z0-9_]* ;
PLUS   : '+' ;
SEMI   : ';' ;
ALT_PLUS : 'plus' -> type(PLUS) ;
WS     : [ \t\r\n]+ -> skip ;
''';

    const parserG4 = r'''
parser grammar MiniParser;
options { tokenVocab = MiniLexer; }

file : stmt+ EOF ;
stmt : IDENT PLUS NUMBER SEMI ;
''';

    test('merges split files order-independently and handles type() & virtual tokens', () async {
      final parserFirst = importAntlrGrammars([
        const GrammarImportSource(content: parserG4, path: 'MiniParser.g4'),
        const GrammarImportSource(content: lexerG4, path: 'MiniLexer.g4'),
      ]);
      final lexerFirst = importAntlrGrammars([
        const GrammarImportSource(content: lexerG4, path: 'MiniLexer.g4'),
        const GrammarImportSource(content: parserG4, path: 'MiniParser.g4'),
      ]);

      check(parserFirst.name).equals('MiniParser');
      check(lexerFirst.name).equals('MiniParser');
      check(parserFirst.startRule).equals('file');
      check(lexerFirst.startRule).equals('file');

      check(parserFirst.findRule('VIRTUAL_TOK')?.role)
          .equals(GrammarRuleRole.virtualToken);
      check(
        parserFirst.diagnostics.any((d) => d.message.contains('VIRTUAL_TOK')),
      ).isTrue;

      final compiled = compileGrammar(parserFirst);
      check(compiled.parser.parse('foo + 42 ;')).isA<Success<Object?>>();
      check(compiled.parser.parse('foo plus 42 ;')).isA<Success<Object?>>();

      final dart = exportDartGrammar(parserFirst);
      final issues = await analyzeGeneratedDart(dart);
      check(issues).isEmpty;
    });

    test('resolves tokenVocab and import via GrammarSourceResolver', () {
      const commonG4 = r'''
parser grammar CommonRules;
atom : NUMBER ;
''';
      const mainG4 = r'''
parser grammar MainParser;
options { tokenVocab = MiniLexer; }
import CommonRules;
root : atom EOF ;
''';
      final model = importAntlrGrammars(
        [const GrammarImportSource(content: mainG4, path: 'MainParser.g4')],
        resolver: (name, {fromPath}) => switch (name) {
          'MiniLexer' => const GrammarImportSource(
            content: lexerG4,
            path: 'MiniLexer.g4',
          ),
          'CommonRules' => const GrammarImportSource(
            content: commonG4,
            path: 'CommonRules.g4',
          ),
          _ => null,
        },
      );

      check(model.name).equals('MainParser');
      check(model.startRule).equals('root');
      check(model.findRule('atom')).isNotNull();
      check(model.findRule('NUMBER')).isNotNull();
      final compiled = compileGrammar(model);
      check(compiled.parser.parse(' 123 ')).isA<Success<Object?>>();
    });
  });
}
