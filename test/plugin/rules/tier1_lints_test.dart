// ignore_for_file: non_constant_identifier_names

import 'package:analyzer_testing/analysis_rule/analysis_rule.dart';
import 'package:petitparser_tools/src/plugin/rules/ast/avoid_dynamic_parser_type.dart';
import 'package:petitparser_tools/src/plugin/rules/ast/avoid_single_char_string.dart';
import 'package:petitparser_tools/src/plugin/rules/ast/character_repeater.dart';
import 'package:petitparser_tools/src/plugin/rules/ast/missing_end_on_start.dart';
import 'package:petitparser_tools/src/plugin/rules/ast/prefer_to_choice_parser.dart';
import 'package:petitparser_tools/src/plugin/rules/ast/prefer_typed_map.dart';
import 'package:petitparser_tools/src/plugin/rules/ast/prefer_typed_ref.dart';
import 'package:petitparser_tools/src/plugin/rules/ast/prefer_typed_sequence.dart';
import 'package:petitparser_tools/src/plugin/rules/ast/unoptimized_flatten.dart';
import 'package:test_reflective_loader/test_reflective_loader.dart';

import '../support/petitparser_mock.dart';

void main() {
  defineReflectiveSuite(() {
    defineReflectiveTests(PreferTypedRefRuleTest);
    defineReflectiveTests(PreferTypedSequenceRuleTest);
    defineReflectiveTests(PreferToChoiceParserRuleTest);
    defineReflectiveTests(PreferTypedMapRuleTest);
    defineReflectiveTests(AvoidSingleCharStringRuleTest);
    defineReflectiveTests(UnoptimizedFlattenRuleTest);
    defineReflectiveTests(MissingEndOnStartRuleTest);
    defineReflectiveTests(AvoidDynamicParserTypeRuleTest);
    defineReflectiveTests(CharacterRepeaterRuleTest);
  });
}

@reflectiveTest
class PreferTypedRefRuleTest extends AnalysisRuleTest {
  @override
  void setUp() {
    addPetitParserPackage(newPackage);
    rule = PreferTypedRefRule();
    super.setUp();
  }

  Future<void> test_typedRef_noDiagnostic() async {
    await assertNoDiagnostics(r'''
import 'package:petitparser/petitparser.dart';

Parser<String> a() => letter();
final p = ref0(a);
''');
  }

  Future<void> test_untypedRef() async {
    await assertDiagnostics(
      r'''
import 'package:petitparser/petitparser.dart';

Parser<String> a() => letter();
// ignore: deprecated_member_use
final p = ref(a);
''',
      [lint(123, 6)],
    );
  }
}

@reflectiveTest
class PreferTypedSequenceRuleTest extends AnalysisRuleTest {
  @override
  void setUp() {
    addPetitParserPackage(newPackage);
    rule = PreferTypedSequenceRule();
    super.setUp();
  }

  Future<void> test_recordSequenceAndLongList_noDiagnostic() async {
    await assertNoDiagnostics(r'''
import 'package:petitparser/petitparser.dart';

final p1 = (char('a'), char('b')).toSequenceParser();
final p2 = seq2(char('a'), char('b'));
final list = [char('a'), char('b')];
final p3 = list.toSequenceParser();
final p4 = [char('a')].toSequenceParser();
''');
  }

  Future<void> test_listLiteralSequence() async {
    await assertDiagnostics(
      r'''
import 'package:petitparser/petitparser.dart';

final p = [char('a'), char('b')].toSequenceParser();
''',
      [lint(58, 41)],
    );
  }

  Future<void> test_ampersandChainSequence() async {
    await assertDiagnostics(
      r'''
import 'package:petitparser/petitparser.dart';

final p = char('a') & char('b') & char('c');
''',
      [lint(58, 33)],
    );
  }

  Future<void> test_longAmpersandChainAndNonParser_noDiagnostic() async {
    await assertNoDiagnostics(r'''
import 'package:petitparser/petitparser.dart';

final bits = 1 & 2;
final pLong = char('a') & char('b') & char('c') & char('d') & char('e') &
    char('f') & char('g') & char('h') & char('i') & char('j');
''');
  }
}

@reflectiveTest
class PreferToChoiceParserRuleTest extends AnalysisRuleTest {
  @override
  void setUp() {
    addPetitParserPackage(newPackage);
    rule = PreferToChoiceParserRule();
    super.setUp();
  }

  Future<void> test_listChoiceAndNonParser_noDiagnostic() async {
    await assertNoDiagnostics(r'''
import 'package:petitparser/petitparser.dart';

final bits = 1 | 2;
final p = [char('a'), char('b')].toChoiceParser();
''');
  }

  Future<void> test_pipeChainChoice() async {
    await assertDiagnostics(
      r'''
import 'package:petitparser/petitparser.dart';

final p = char('a') | char('b') | char('c');
''',
      [lint(58, 33)],
    );
  }
}

@reflectiveTest
class PreferTypedMapRuleTest extends AnalysisRuleTest {
  @override
  void setUp() {
    addPetitParserPackage(newPackage);
    rule = PreferTypedMapRule();
    super.setUp();
  }

  Future<void>
  test_nonRecordNamedRecordWholeUseAndTearOff_noDiagnostic() async {
    await assertNoDiagnostics(r'''
import 'package:petitparser/petitparser.dart';

String useRecord((String, String) r) => '${r.$1}${r.$2}';
final Parser<({String a, String b})> named = throw '';

final p1 = seq2(char('a'), char('b')).map2((a, b) => a + b);
final p2 = seq2(char('a'), char('b')).map((x) => useRecord(x));
final p3 = seq2(char('a'), char('b')).map(useRecord);
final p4 = char('a').map((x) => x);
final p5 = named.map((x) => x.a);
''');
  }

  Future<void> test_recordMapInvocations() async {
    await assertDiagnostics(
      r'''
import 'package:petitparser/petitparser.dart';

final p1 = seq2(char('a'), char('b')).map((x) => x.$1 + x.$2);
final p2 = seq3(char('('), digit(), char(')')).map((x) => x.$2);
final p3 = (char('a'), char('b')).toSequenceParser().map((_) => 1);
final p4 = char('a').then(char('b')).map((x) => (x).$1);
''',
      [lint(86, 3), lint(158, 3), lint(229, 3), lint(281, 3)],
    );
  }
}

@reflectiveTest
class AvoidSingleCharStringRuleTest extends AnalysisRuleTest {
  @override
  void setUp() {
    addPetitParserPackage(newPackage);
    rule = AvoidSingleCharStringRule();
    super.setUp();
  }

  Future<void> test_multiCharAndEmptyString_noDiagnostic() async {
    await assertNoDiagnostics(r'''
import 'package:petitparser/petitparser.dart';

final p1 = string('ab');
final p2 = string('');
final p3 = char('a');
''');
  }

  Future<void> test_singleCharAndAstralRune() async {
    await assertDiagnostics(
      r'''
import 'package:petitparser/petitparser.dart';

final p1 = string('a');
final p2 = string('😀');
''',
      [lint(59, 11), lint(83, 12)],
    );
  }
}

@reflectiveTest
class UnoptimizedFlattenRuleTest extends AnalysisRuleTest {
  @override
  void setUp() {
    addPetitParserPackage(newPackage);
    rule = UnoptimizedFlattenRule();
    super.setUp();
  }

  Future<void> test_flattenWithMessage_noDiagnostic() async {
    await assertNoDiagnostics(r'''
import 'package:petitparser/petitparser.dart';

final p = digit().plus().flatten(message: 'digits expected');
''');
  }

  Future<void> test_flattenWithoutMessageOrNullMessage() async {
    await assertDiagnostics(
      r'''
import 'package:petitparser/petitparser.dart';

final p1 = digit().plus().flatten();
final p2 = digit().plus().flatten(message: null);
''',
      [lint(74, 7), lint(111, 7)],
    );
  }

  Future<void> test_unrelatedFlatten_noFalsePositive() async {
    await assertNoDiagnostics(r'''
class Custom {
  String flatten() => '';
}
final x = Custom().flatten();
''');
  }
}

@reflectiveTest
class MissingEndOnStartRuleTest extends AnalysisRuleTest {
  @override
  void setUp() {
    addPetitParserPackage(newPackage);
    rule = MissingEndOnStartRule();
    super.setUp();
  }

  Future<void> test_anchoredAndAbstractAndMixin_noDiagnostic() async {
    await assertNoDiagnostics(r'''
import 'package:petitparser/petitparser.dart';

mixin M on GrammarDefinition<String> {
  Parser<String> part() => letter();
}

abstract class Base extends GrammarDefinition<String> {
  @override
  Parser<String> start() => letter();
}

class Good1 extends GrammarDefinition<String> {
  @override
  Parser<String> start() => letter().end();
}

class Good2 extends GrammarDefinition<String> {
  @override
  Parser<String> start() => letter().end().map((v) => v);
}

class Good3 extends GrammarDefinition<String> {
  @override
  Parser<String> start() => letter().skip(after: endOfInput());
}

class Good4 extends GrammarDefinition<(String, void)> {
  @override
  Parser<(String, void)> start() => letter().then(endOfInput());
}

class Good5 extends GrammarDefinition<List<dynamic>> {
  @override
  Parser<List<dynamic>> start() => letter().seq(endOfInput());
}

class Good6 extends GrammarDefinition<String> {
  Good6(this.flag);
  final bool flag;
  @override
  Parser<String> start() => flag ? letter().end() : digit().end();
}
''');
  }

  Future<void> test_missingEndOnConcreteStart() async {
    await assertDiagnostics(
      r'''
import 'package:petitparser/petitparser.dart';

class Bad extends GrammarDefinition<String> {
  @override
  Parser<String> start() => letter();
}
''',
      [lint(123, 5)],
    );
  }
}

@reflectiveTest
class AvoidDynamicParserTypeRuleTest extends AnalysisRuleTest {
  @override
  void setUp() {
    addPetitParserPackage(newPackage);
    rule = AvoidDynamicParserTypeRule();
    super.setUp();
  }

  Future<void> test_concreteTypes_noDiagnostic() async {
    await assertNoDiagnostics(r'''
import 'package:petitparser/petitparser.dart';

class Good extends GrammarDefinition<Object?> {
  @override
  Parser<Object?> start() => ref0(item).end();
  Parser<String> item() => letter();
  Parser<void> ws() => whitespace();
}
''');
  }

  Future<void> test_rawAndDynamicParserTypes() async {
    await assertDiagnostics(
      r'''
import 'package:petitparser/petitparser.dart';

class Bad extends GrammarDefinition<dynamic> {
  @override
  Parser start() => ref0(a).end();
  Parser<dynamic> a() => letter();
}
''',
      [lint(109, 6), lint(144, 15)],
    );
  }
}

@reflectiveTest
class CharacterRepeaterRuleTest extends AnalysisRuleTest {
  @override
  void setUp() {
    addPetitParserPackage(newPackage);
    rule = CharacterRepeaterRule();
    super.setUp();
  }

  Future<void>
  test_nonCharacterAndUnicodeAndMinGt1WithMessage_noDiagnostic() async {
    await assertNoDiagnostics(r'''
import 'package:petitparser/petitparser.dart';

final p1 = string('ab').plus().flatten();
final p2 = letter(unicode: true).plus().flatten();
final p3 = digit().times(4).flatten(message: '4 digits');
final p4 = digit().plusString();
Parser<String> p5(int? max) => digit().repeat(2, max).flatten();
''');
  }

  Future<void> test_syntacticCharacterRepeaters() async {
    await assertDiagnostics(
      r'''
import 'package:petitparser/petitparser.dart';

final p1 = digit().plus().flatten();
final p2 = letter().star().flatten(message: 'letters');
final p3 = anyOf('ab').times(3).flatten();
final p4 = pattern('a-z').repeat(1, 5).flatten(message: 'word');
''',
      [lint(59, 24), lint(96, 43), lint(152, 30), lint(195, 52)],
    );
  }
}
