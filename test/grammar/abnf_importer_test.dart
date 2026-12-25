import 'package:checks/checks.dart';
import 'package:petitparser/petitparser.dart';
import 'package:petitparser/reflection.dart';
import 'package:petitparser_tools/petitparser_tools.dart';
import 'package:petitparser_tools/src/grammar/importers/abnf_importer.dart';
import 'package:test/test.dart';

import 'test_helpers.dart';

void main() {
  group('ABNF importer (RFC 5234 & RFC 7405)', () {
    test('AbnfGrammarDefinition itself passes PetitParser linter', () {
      final issues = linter(AbnfGrammarDefinition().build());
      check(issues).isEmpty;
    });

    test(
      'imports RFC 3339 date-time with Core Rules injection and opt-out',
      () {
        const rfc3339 = '''
date-fullyear = 4DIGIT
date-month    = 2DIGIT
date-mday     = 2DIGIT
full-date     = date-fullyear "-" date-month "-" date-mday
''';
        final model = importAbnfGrammar(rfc3339, name: 'Rfc3339');
        check(model.findRule('DIGIT')).isNotNull();
        final compiled = compileGrammar(model);
        check(compiled.rules['full-date']!.parse('2026-12-23'))
            .isA<Success<Object?>>();
        check(compiled.rules['full-date']!.parse('26-12-23')).isA<Failure>();

        final noCore = importAbnfGrammar(
          rfc3339,
          name: 'Rfc3339',
          options: const GrammarImportOptions(injectAbnfCoreRules: false),
        );
        check(noCore.findRule('DIGIT')).isNull;
      },
    );

    test('imports RFC 8259 JSON, handles char/string collisions with as pp, and passes dart analyze', () async {
      const rfc8259 = r'''
JSON-text = ws value ws
ws = *( %x20 / %x09 / %x0A / %x0D )
value = false / null / true / object / array / number / string
false = %x66.61.6c.73.65
null  = %x6e.75.6c.6c
true  = %x74.72.75.65
object = %x7B ws [ member *( %x2C ws member ) ] %x7D
member = string %x3A ws value
array = %x5B ws [ value *( %x2C ws value ) ] %x5D
number = [ %x2D ] int [ frac ]
int = %x30 / ( %x31-39 *DIGIT )
frac = %x2E 1*DIGIT
string = %x22 *char %x22
char = %x20-21 / %x23-5B / %x5D-10FFFF / %x5C ( %x22 / %x5C / %x6E )
''';
      final model = importAbnfGrammar(rfc8259, name: 'Rfc8259');
      final compiled = compileGrammar(model);
      check(
        compiled.parser.parse(
          '{"a": [1, true, null, "hi\\n"], "emoji": "\u{1F600}"}',
        ),
      ).isA<Success<Object?>>();

      final dart = exportDartGrammar(model);
      check(dart)
          .contains("import 'package:petitparser/petitparser.dart' as pp;");
      final issues = await analyzeGeneratedDart(dart);
      check(issues).isEmpty;
    });

    test('supports RFC 7405 %s / %i, incremental =/, 0*0 epsilon, and <prose-val> warning', () {
      const src = '''
rule = %s"Foo" / %i"bar"
rule =/ "" / 0*0"x" / <custom prose>
''';
      final model = importAbnfGrammar(src, name: 'Rfc7405');
      check(
        model.diagnostics.any(
          (d) =>
              d.severity == GrammarDiagnosticSeverity.warning &&
              d.message.contains('custom prose'),
        ),
      ).isTrue;
      final compiled = compileGrammar(model);
      final full = compiled.parser.end();
      check(full.parse('Foo')).isA<Success<Object?>>();
      check(full.parse('foo')).isA<Failure>();
      check(full.parse('BAR')).isA<Success<Object?>>();
    });
  });
}
