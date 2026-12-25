import 'package:petitparser_tools/src/plugin/rules/ast/avoid_dynamic_parser_type.dart';
import 'package:petitparser_tools/src/plugin/rules/ast/avoid_single_char_string.dart';
import 'package:petitparser_tools/src/plugin/rules/ast/character_repeater.dart';
import 'package:petitparser_tools/src/plugin/rules/ast/prefer_to_choice_parser.dart';
import 'package:petitparser_tools/src/plugin/rules/ast/prefer_typed_map.dart';
import 'package:petitparser_tools/src/plugin/rules/ast/prefer_typed_ref.dart';
import 'package:petitparser_tools/src/plugin/rules/ast/prefer_typed_sequence.dart';
import 'package:petitparser_tools/src/plugin/rules/ast/unoptimized_flatten.dart';

import '../support/rule_test_base.dart';

void main() {
  ruleGroup('PreferTypedRefRuleTest', PreferTypedRefRule.new, (ruleTest) {
    ruleTest('typedRef noDiagnostic', (t) async {
      await t.assertNoDiagnostics(r'''
import 'package:petitparser/petitparser.dart';

Parser<String> a() => letter();
final p = ref0(a);
''');
    });

    ruleTest('untypedRef', (t) async {
      await t.assertDiagnostics(
        r'''
import 'package:petitparser/petitparser.dart';

Parser<String> a() => letter();
// ignore: deprecated_member_use
final p = ref(a);
''',
        [t.lint(123, 6)],
      );
    });
  });

  ruleGroup('PreferTypedSequenceRuleTest', PreferTypedSequenceRule.new, (
    ruleTest,
  ) {
    ruleTest('recordSequenceAndLongList noDiagnostic', (t) async {
      await t.assertNoDiagnostics(r'''
import 'package:petitparser/petitparser.dart';

final p1 = (char('a'), char('b')).toSequenceParser();
final p2 = seq2(char('a'), char('b'));
final list = [char('a'), char('b')];
final p3 = list.toSequenceParser();
final p4 = [char('a')].toSequenceParser();
''');
    });

    ruleTest('listLiteralSequence', (t) async {
      await t.assertDiagnostics(
        r'''
import 'package:petitparser/petitparser.dart';

final p = [char('a'), char('b')].toSequenceParser();
''',
        [t.lint(58, 41)],
      );
    });

    ruleTest('ampersandChainSequence', (t) async {
      await t.assertDiagnostics(
        r'''
import 'package:petitparser/petitparser.dart';

final p = char('a') & char('b') & char('c');
''',
        [t.lint(58, 33)],
      );
    });

    ruleTest('longAmpersandChainAndNonParser noDiagnostic', (t) async {
      await t.assertNoDiagnostics(r'''
import 'package:petitparser/petitparser.dart';

final bits = 1 & 2;
final pLong = char('a') & char('b') & char('c') & char('d') & char('e') &
    char('f') & char('g') & char('h') & char('i') & char('j');
''');
    });

    ruleTest('listParserContext noDiagnostic', (t) async {
      await t.assertNoDiagnostics(r'''
import 'package:petitparser/petitparser.dart';

Parser<List<dynamic>> seqHelper(Parser<String> a, Parser<String> b) =>
    [a, b].toSequenceParser();

Parser<List<dynamic>> seqSwitch(bool flag, Parser<String> a, Parser<String> b) =>
    switch (flag) {
      true => [a, b].toSequenceParser(),
      false => (a & b).trim(),
    };

final Parser<List<String>> typedList = [char('a'), char('b')].toSequenceParser();

void consume(Parser<List<String>> parser) {}
void passArg() {
  consume([char('a'), char('b')].toSequenceParser());
}
''');
    });

    ruleTest('dynamicReturnTypeStillReports', (t) async {
      const code = r'''
import 'package:petitparser/petitparser.dart';

Parser<dynamic> f() => [char('a'), char('b')].toSequenceParser();
''';
      final expr = "[char('a'), char('b')].toSequenceParser()";
      await t.assertDiagnostics(code, [
        t.lint(code.indexOf(expr), expr.length),
      ]);
    });
  });

  ruleGroup('PreferToChoiceParserRuleTest', PreferToChoiceParserRule.new, (
    ruleTest,
  ) {
    ruleTest('listChoiceAndNonParser noDiagnostic', (t) async {
      await t.assertNoDiagnostics(r'''
import 'package:petitparser/petitparser.dart';

final bits = 1 | 2;
final p = [char('a'), char('b')].toChoiceParser();
''');
    });

    ruleTest('pipeChainChoice', (t) async {
      await t.assertDiagnostics(
        r'''
import 'package:petitparser/petitparser.dart';

final p = char('a') | char('b') | char('c');
''',
        [t.lint(58, 33)],
      );
    });
  });

  ruleGroup('PreferTypedMapRuleTest', PreferTypedMapRule.new, (ruleTest) {
    ruleTest('nonRecordNamedRecordWholeUseAndTearOff noDiagnostic', (t) async {
      await t.assertNoDiagnostics(r'''
import 'package:petitparser/petitparser.dart';

String useRecord((String, String) r) => '${r.$1}${r.$2}';
final Parser<({String a, String b})> named = throw '';

final p1 = seq2(char('a'), char('b')).map2((a, b) => a + b);
final p2 = seq2(char('a'), char('b')).map((x) => useRecord(x));
final p3 = seq2(char('a'), char('b')).map(useRecord);
final p4 = char('a').map((x) => x);
final p5 = named.map((x) => x.a);
final p6 = (char('a'), char('b')).toSequenceParser().map((_) => 1);
final p7 = seq2(char('a'), char('b')).map((x) => 1);
''');
    });

    ruleTest('recordMapInvocations', (t) async {
      const code = r'''
import 'package:petitparser/petitparser.dart';

final p1 = seq2(char('a'), char('b')).map((x) => x.$1 + x.$2);
final p2 = seq3(char('('), digit(), char(')')).map((x) => x.$2);
final p3 = char('a').then(char('b')).map((x) => (x).$1);
''';
      final m1 = code.indexOf('.map(') + 1;
      final m2 = code.indexOf('.map(', m1) + 1;
      final m3 = code.indexOf('.map(', m2) + 1;
      await t.assertDiagnostics(code, [
        t.lint(m1, 3),
        t.lint(m2, 3),
        t.lint(m3, 3),
      ]);
    });
  });

  ruleGroup('AvoidSingleCharStringRuleTest', AvoidSingleCharStringRule.new, (
    ruleTest,
  ) {
    ruleTest('multiCharAndEmptyString noDiagnostic', (t) async {
      await t.assertNoDiagnostics(r'''
import 'package:petitparser/petitparser.dart';

final p1 = string('ab');
final p2 = string('');
final p3 = char('a');
''');
    });

    ruleTest('singleCharAndAstralRune', (t) async {
      await t.assertDiagnostics(
        r'''
import 'package:petitparser/petitparser.dart';

final p1 = string('a');
final p2 = string('😀');
''',
        [t.lint(59, 11), t.lint(83, 12)],
      );
    });
  });

  ruleGroup('UnoptimizedFlattenRuleTest', UnoptimizedFlattenRule.new, (
    ruleTest,
  ) {
    ruleTest('flattenWithMessage noDiagnostic', (t) async {
      await t.assertNoDiagnostics(r'''
import 'package:petitparser/petitparser.dart';

final p = digit().plus().flatten(message: 'digits expected');
''');
    });

    ruleTest('flattenWithoutMessageOrNullMessage', (t) async {
      const code = r'''
import 'package:petitparser/petitparser.dart';

final p1 = seq2(char('a'), char('b')).flatten();
final p2 = seq2(char('a'), char('b')).flatten(message: null);
''';
      final firstFlatten = code.indexOf('flatten');
      final secondFlatten = code.indexOf('flatten', firstFlatten + 1);
      await t.assertDiagnostics(code, [
        t.lint(firstFlatten, 7),
        t.lint(secondFlatten, 7),
      ]);
    });

    ruleTest('characterRepeaterFlatten suppressed', (t) async {
      await t.assertNoDiagnostics(r'''
import 'package:petitparser/petitparser.dart';

final p = digit().plus().flatten();
''');
    });

    ruleTest('unrelatedFlatten noFalsePositive', (t) async {
      await t.assertNoDiagnostics(r'''
class Custom {
  String flatten() => '';
}
final x = Custom().flatten();
''');
    });
  });

  ruleGroup('AvoidDynamicParserTypeRuleTest', AvoidDynamicParserTypeRule.new, (
    ruleTest,
  ) {
    ruleTest('concreteTypes noDiagnostic', (t) async {
      await t.assertNoDiagnostics(r'''
import 'package:petitparser/petitparser.dart';

class Good extends GrammarDefinition<Object?> {
  @override
  Parser<Object?> start() => ref0(item).end();
  Parser<String> item() => letter();
  Parser<void> ws() => whitespace();
}
''');
    });

    ruleTest('rawAndDynamicParserTypes', (t) async {
      await t.assertDiagnostics(
        r'''
import 'package:petitparser/petitparser.dart';

class Bad extends GrammarDefinition<dynamic> {
  @override
  Parser start() => ref0(a).end();
  Parser<dynamic> a() => letter();
}
''',
        [t.lint(109, 6), t.lint(144, 15)],
      );
    });
  });

  ruleGroup('CharacterRepeaterRuleTest', CharacterRepeaterRule.new, (ruleTest) {
    ruleTest('nonCharacterAndUnicodeAndMinGt1WithMessage noDiagnostic', (
      t,
    ) async {
      await t.assertNoDiagnostics(r'''
import 'package:petitparser/petitparser.dart';

final p1 = string('ab').plus().flatten();
final p2 = letter(unicode: true).plus().flatten();
final p3 = digit().times(4).flatten(message: '4 digits');
final p4 = digit().plusString();
Parser<String> p5(int? max) => digit().repeat(2, max).flatten();
''');
    });

    ruleTest('syntacticCharacterRepeaters', (t) async {
      await t.assertDiagnostics(
        r'''
import 'package:petitparser/petitparser.dart';

final p1 = digit().plus().flatten();
final p2 = letter().star().flatten(message: 'letters');
final p3 = anyOf('ab').times(3).flatten();
final p4 = pattern('a-z').repeat(1, 5).flatten(message: 'word');
''',
        [t.lint(59, 24), t.lint(96, 43), t.lint(152, 30), t.lint(195, 52)],
      );
    });
  });
}
