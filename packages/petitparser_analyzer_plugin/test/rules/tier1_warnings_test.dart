// ignore_for_file: non_constant_identifier_names

import 'package:analyzer_testing/analysis_rule/analysis_rule.dart';
import 'package:petitparser_analyzer_plugin/src/rules/ast/direct_call_in_grammar.dart';
import 'package:petitparser_analyzer_plugin/src/rules/ast/expression_builder_misuse.dart';
import 'package:petitparser_analyzer_plugin/src/rules/ast/invalid_pattern.dart';
import 'package:petitparser_analyzer_plugin/src/rules/ast/invalid_pick_or_permute_index.dart';
import 'package:petitparser_analyzer_plugin/src/rules/ast/invalid_repeat_bounds.dart';
import 'package:test_reflective_loader/test_reflective_loader.dart';

import '../support/petitparser_mock.dart';

void main() {
  defineReflectiveSuite(() {
    defineReflectiveTests(InvalidPatternRuleTest);
    defineReflectiveTests(InvalidRepeatBoundsRuleTest);
    defineReflectiveTests(InvalidPickOrPermuteIndexRuleTest);
    defineReflectiveTests(DirectCallInGrammarRuleTest);
    defineReflectiveTests(ExpressionBuilderMisuseRuleTest);
  });
}

@reflectiveTest
class InvalidPatternRuleTest extends AnalysisRuleTest {
  @override
  void setUp() {
    addPetitParserPackage(newPackage);
    rule = InvalidPatternRule();
    super.setUp();
  }

  Future<void> test_validPatterns() async {
    await assertNoDiagnostics(r'''
import 'package:petitparser/petitparser.dart';

final p1 = pattern('a-zA-Z0-9_-');
final p2 = pattern('-+0-9');
final p3 = pattern('^-a');
final p4 = pattern('😀-🙏', unicode: true);
final p5 = range('a', 'z');
final p6 = char('a');
final p7 = char('😀', unicode: true);
''');
  }

  Future<void> test_invalidPattern_reversedRange() async {
    await assertDiagnostics(
      r'''
import 'package:petitparser/petitparser.dart';

final p = pattern('z-a');
''',
      [lint(66, 5)],
    );
  }

  Future<void> test_invalidPattern_emptyAndAmbiguousDash() async {
    await assertDiagnostics(
      r'''
import 'package:petitparser/petitparser.dart';

final p1 = pattern('');
final p2 = pattern('^');
final p3 = pattern('a-z-9');
final p4 = pattern('aab');
''',
      [lint(67, 2), lint(91, 3), lint(116, 7), lint(145, 5)],
    );
  }

  Future<void> test_invalidRangeAndChar() async {
    await assertDiagnostics(
      r'''
import 'package:petitparser/petitparser.dart';

final p1 = range('z', 'a');
final p2 = char('ab');
final p3 = char('😀');
''',
      [lint(64, 10), lint(92, 4), lint(115, 4)],
    );
  }

  Future<void> test_unrelatedPatternFunction_noFalsePositive() async {
    await assertNoDiagnostics(r'''
String pattern(String s) => s;
final x = pattern('z-a');
''');
  }
}

@reflectiveTest
class InvalidRepeatBoundsRuleTest extends AnalysisRuleTest {
  @override
  void setUp() {
    addPetitParserPackage(newPackage);
    rule = InvalidRepeatBoundsRule();
    super.setUp();
  }

  Future<void> test_validBounds() async {
    await assertNoDiagnostics(r'''
import 'package:petitparser/petitparser.dart';

final p1 = digit().repeat(0, 5);
final p2 = digit().repeat(2, unbounded);
final p3 = digit().times(3);
final p4 = digit().repeatString(1, 4);
final p5 = digit().timesSeparated(char(','), 2);
''');
  }

  Future<void> test_invalidBounds() async {
    await assertDiagnostics(
      r'''
import 'package:petitparser/petitparser.dart';

final p1 = digit().repeat(-1, 3);
final p2 = digit().repeat(5, 2);
final p3 = digit().times(0);
final p4 = digit().times(-2);
final p5 = digit().repeat(0, 0);
final p6 = digit().timesSeparated(char(','), 0);
final p7 = digit().repeatLazy(char('x'), 4, 2);
final p8 = digit().repeat(0, null);
''',
      [
        lint(74, 2),
        lint(107, 6),
        lint(140, 1),
        lint(169, 2),
        lint(199, 6),
        lint(252, 1),
        lint(285, 17),
        lint(330, 1),
      ],
    );
  }

  Future<void> test_unrelatedRepeatMethod_noFalsePositive() async {
    await assertNoDiagnostics(r'''
class Custom {
  void repeat(int a, int b) {}
  void times(int n) {}
}
void f(Custom c) {
  c.repeat(5, 1);
  c.times(0);
}
''');
  }
}

@reflectiveTest
class InvalidPickOrPermuteIndexRuleTest extends AnalysisRuleTest {
  @override
  void setUp() {
    addPetitParserPackage(newPackage);
    rule = InvalidPickOrPermuteIndexRule();
    super.setUp();
  }

  Future<void> test_validIndices() async {
    await assertNoDiagnostics(r'''
import 'package:petitparser/petitparser.dart';

final p1 = [char('a'), char('b')].toSequenceParser().pick(0);
final p2 = [char('a'), char('b')].toSequenceParser().pick(-2);
final p3 = (char('a') & char('b') & char('c')).permute([2, -3]);
final p4 = digit().times(3).pick(2);
final p5 = digit().repeat(1, 4).pick(3);
final p6 = ([char('a'), char('b')].toSequenceParser() & char('c')).pick(2);
final p7 = (char('a').seq(char('b')) & char('c')).pick(2);
final seqVar = char('a') & char('b');
final p8 = (seqVar & char('c')).pick(2);
final p9 = seqVar.seq(char('c')).pick(2);
''');
  }

  Future<void> test_outOfBoundsIndices() async {
    await assertDiagnostics(
      r'''
import 'package:petitparser/petitparser.dart';

final p1 = [char('a'), char('b')].toSequenceParser().pick(2);
final p2 = [char('a'), char('b')].toSequenceParser().pick(-3);
final p3 = (char('a') & char('b')).permute([0, 2]);
final p4 = digit().times(2).pick(2);
final p5 = digit().repeat(1, 3).pick(3);
final p6 = ([char('a'), char('b')].toSequenceParser() & char('c')).pick(3);
''',
      [
        lint(106, 1),
        lint(168, 2),
        lint(220, 1),
        lint(258, 1),
        lint(299, 1),
        lint(375, 1),
      ],
    );
  }

  Future<void> test_unrelatedPickMethod_noFalsePositive() async {
    await assertNoDiagnostics(r'''
class Box {
  int pick(int i) => i;
}
final x = Box().pick(99);
''');
  }
}

@reflectiveTest
class DirectCallInGrammarRuleTest extends AnalysisRuleTest {
  @override
  void setUp() {
    addPetitParserPackage(newPackage);
    rule = DirectCallInGrammarRule();
    super.setUp();
  }

  Future<void> test_validRefAndSuperCalls() async {
    await assertNoDiagnostics(r'''
import 'package:petitparser/petitparser.dart';

class BaseGrammar extends GrammarDefinition<String> {
  @override
  Parser<String> start() => ref0(item).end();
  Parser<String> item() => ref1(token, letter());
  Parser<String> token(Parser<String> p) => p.trim();
  Parser<String> helper({bool trim = true}) => trim ? char('a').trim() : char('a');
  Parser<String> usingHelper() => helper(trim: false);
}

class SubGrammar extends BaseGrammar {
  @override
  Parser<String> start() => super.start();
}
''');
  }

  Future<void> test_directCallInsideClassAndMixin() async {
    await assertDiagnostics(
      r'''
import 'package:petitparser/petitparser.dart';

mixin Part on GrammarDefinition<String> {
  Parser<String> a() => b();
  Parser<String> b() => letter();
}

class MyGrammar extends GrammarDefinition<String> with Part {
  @override
  Parser<String> start() => a().end();
  Parser<String> c() => this.token(char('x'));
  Parser<String> token(Parser<String> p) => p.trim();
}
''',
      [lint(114, 3), lint(258, 3), lint(293, 21)],
    );
  }
}

@reflectiveTest
class ExpressionBuilderMisuseRuleTest extends AnalysisRuleTest {
  @override
  void setUp() {
    addPetitParserPackage(newPackage);
    rule = ExpressionBuilderMisuseRule();
    super.setUp();
  }

  Future<void> test_validExpressionBuilder() async {
    await assertNoDiagnostics(r'''
import 'package:petitparser/petitparser.dart';

Parser<num> expr() {
  final builder = ExpressionBuilder<num>();
  builder.primitive(digit().plusString().map((s) => 0));
  builder.group().left(char('+'), (a, _, b) => a + b);
  final g = builder.group()..right(char('^'), (a, _, b) => a);
  g.prefix(char('-'), (_, a) => -a);
  return builder.build();
}
''');
  }

  Future<void> test_missingOnlyPrimitive() async {
    await assertDiagnostics(
      r'''
import 'package:petitparser/petitparser.dart';

Parser<num> bad() {
  final builder = ExpressionBuilder<num>();
  return builder.build();
}
''',
      [lint(76, 7)],
    );
  }

  Future<void> test_missingOnlyBuild() async {
    await assertDiagnostics(
      r'''
import 'package:petitparser/petitparser.dart';

void bad() {
  final builder = ExpressionBuilder<num>();
  builder.primitive(digit().plusString().map((s) => 0));
}
''',
      [lint(69, 7)],
    );
  }

  Future<void> test_missingBuildMissingPrimitiveAndEmptyGroup() async {
    await assertDiagnostics(
      r'''
import 'package:petitparser/petitparser.dart';

void bad() {
  final builder = ExpressionBuilder<num>();
  builder.group();
}
''',
      [lint(69, 7), lint(69, 7), lint(107, 15)],
    );
  }

  Future<void> test_escapedBuilder_noFalsePositive() async {
    await assertNoDiagnostics(r'''
import 'package:petitparser/petitparser.dart';

ExpressionBuilder<num> makeBuilder() {
  final builder = ExpressionBuilder<num>();
  return builder;
}

Parser<num> aliasedAndParenthesized() {
  final builder = ExpressionBuilder<num>();
  final alias = builder;
  alias.primitive(digit().plusString().map((s) => 0));
  (alias.group())..left(char('+'), (a, _, b) => a + b);
  return alias.build();
}

Parser<num> capturedInClosure() {
  final builder = ExpressionBuilder<num>();
  void configure() {
    builder.primitive(digit().plusString().map((s) => 0));
  }
  configure();
  return builder.build();
}
''');
  }

  Future<void> test_nestedLocalFunction_noDuplicateDiagnostics() async {
    await assertDiagnostics(
      r'''
import 'package:petitparser/petitparser.dart';

void outer() {
  Parser<num> inner() {
    final b = ExpressionBuilder<num>();
    return b.build();
  }
  inner();
}
''',
      [lint(97, 1)],
    );
  }
}
