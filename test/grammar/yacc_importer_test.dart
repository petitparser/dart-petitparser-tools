import 'package:checks/checks.dart';
import 'package:petitparser/petitparser.dart';
import 'package:petitparser/reflection.dart';
import 'package:petitparser_tools/petitparser_tools.dart';
import 'package:petitparser_tools/src/grammar/importers/yacc_importer.dart';
import 'package:test/test.dart';

import 'test_helpers.dart';

void main() {
  group('Yacc / Bison importer', () {
    test('YaccGrammarDefinition itself passes PetitParser linter', () {
      check(linter(YaccGrammarDefinition().build())).isEmpty;
    });

    test('imports arithmetic grammar with %left/%right/%prec into ExpressionBuilder and passes dart analyze', () async {
      const yacc = r'''
%{
  /* "%}" inside comment/string must not end prologue early */
  const char *s = "%}";
%}
%start expr
%token <std::vector<int>> NUM
%token IDENT _("identifier")
%token LE "<="
%left '+' '-'
%left '*' '/'
%right '^'
%nonassoc LE
%precedence NEG
%%
expr
    : expr[left] '+' expr[right]  { $$ = $left + $right; }
    | expr '-' expr
    | expr '*' expr
    | expr '/' expr
    | expr '^' expr
    | expr LE expr
    | '-' expr %prec NEG
    | '(' expr ')'
    | NUM
    | error YYEOF
    ;
%%
int main(void) { return 0; }
''';
      final model = importYaccGrammar(yacc, name: 'CalcYacc');
      check(model.startRule).equals('expr');
      check(model.findRule('expr')!.body).isA<ExpressionExpr>();
      check(model.findRule('NUM')?.role).equals(GrammarRuleRole.stub);
      check(model.findRule('YYEOF')).isNull;
      check(model.diagnostics.any((d) => d.message.contains('prologue')))
          .isTrue;
      check(model.diagnostics.any((d) => d.message.contains('epilogue')))
          .isTrue;
      check(model.diagnostics.any((d) => d.message.contains('error recovery')))
          .isTrue;

      final dart = exportDartGrammar(model);
      check(dart).contains('ExpressionBuilder<Object?>');
      final issues = await analyzeGeneratedDart(dart);
      check(issues).isEmpty;
    });

    test('supports optional semicolons, %empty, typed mid-rule actions, GLR predicates, hex/octal escapes, and string aliases', () {
      const bison = r'''
%glr-parser
%union { int val; }
%token EQ "=="
%%
stmts
    : %empty
    | stmts stmt
stmt
    : $<int>{ $$ = 1; } %?{ true } "==" '\x41' '\102'
    ;
''';
      final model = importYaccGrammar(bison, name: 'BisonFeatures');
      check(model.findRule('stmts')).isNotNull();
      check(model.findRule('stmt')).isNotNull();
      final compiled = compileGrammar(model);
      check(compiled.rules['stmt']!.parse('==AB')).isA<Success<Object?>>();

      final preserved = importYaccGrammar(
        bison,
        name: 'BisonFeatures',
        options: const GrammarImportOptions(eliminateLeftRecursion: false),
      );
      check(preserved.findRule('stmts')!.body).isA<ChoiceExpr>();
    });

    test('reports parse error diagnostic for malformed Yacc input', () {
      final broken = importYaccGrammar('%%\n: ;\n', name: 'Broken');
      check(
        broken.diagnostics.any(
          (d) => d.severity == GrammarDiagnosticSeverity.error,
        ),
      ).isTrue;
    });
  });
}
