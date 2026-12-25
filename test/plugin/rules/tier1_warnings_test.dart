import 'package:petitparser_tools/src/plugin/rules/ast/direct_call_in_grammar.dart';
import 'package:petitparser_tools/src/plugin/rules/ast/expression_builder_misuse.dart';
import 'package:petitparser_tools/src/plugin/rules/ast/invalid_pattern.dart';
import 'package:petitparser_tools/src/plugin/rules/ast/invalid_pick_or_permute_index.dart';
import 'package:petitparser_tools/src/plugin/rules/ast/invalid_repeat_bounds.dart';

import '../support/rule_test_base.dart';

void main() {
  ruleGroup('InvalidPatternRuleTest', InvalidPatternRule.new, (ruleTest) {
    ruleTest('validPatterns', (t) async {
      await t.assertNoDiagnostics(r'''
import 'package:petitparser/petitparser.dart';

final p1 = pattern('a-zA-Z0-9_-');
final p2 = pattern('-+0-9');
final p3 = pattern('^-a');
final p4 = pattern('😀-🙏', unicode: true);
final p5 = range('a', 'z');
final p6 = char('a');
final p7 = char('😀', unicode: true);
''');
    });

    ruleTest('invalidPattern reversedRange', (t) async {
      await t.assertDiagnostics(
        r'''
import 'package:petitparser/petitparser.dart';

final p = pattern('z-a');
''',
        [t.lint(66, 5)],
      );
    });

    ruleTest('invalidPattern emptyAndAmbiguousDash', (t) async {
      await t.assertDiagnostics(
        r'''
import 'package:petitparser/petitparser.dart';

final p1 = pattern('');
final p2 = pattern('^');
final p3 = pattern('a-z-9');
final p4 = pattern('aab');
''',
        [t.lint(67, 2), t.lint(91, 3), t.lint(116, 7), t.lint(145, 5)],
      );
    });

    ruleTest('invalidRangeAndChar', (t) async {
      await t.assertDiagnostics(
        r'''
import 'package:petitparser/petitparser.dart';

final p1 = range('z', 'a');
final p2 = char('ab');
final p3 = char('😀');
''',
        [t.lint(64, 10), t.lint(92, 4), t.lint(115, 4)],
      );
    });

    ruleTest('unrelatedPatternFunction noFalsePositive', (t) async {
      await t.assertNoDiagnostics(r'''
String pattern(String s) => s;
final x = pattern('z-a');
''');
    });
  });

  ruleGroup('InvalidRepeatBoundsRuleTest', InvalidRepeatBoundsRule.new, (
    ruleTest,
  ) {
    ruleTest('validBounds', (t) async {
      await t.assertNoDiagnostics(r'''
import 'package:petitparser/petitparser.dart';

final p1 = digit().repeat(0, 5);
final p2 = digit().repeat(2, unbounded);
final p3 = digit().times(3);
final p4 = digit().repeatString(1, 4);
final p5 = digit().timesSeparated(char(','), 2);
''');
    });

    ruleTest('invalidBounds', (t) async {
      await t.assertDiagnostics(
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
          t.lint(74, 2),
          t.lint(107, 6),
          t.lint(140, 1),
          t.lint(169, 2),
          t.lint(199, 6),
          t.lint(252, 1),
          t.lint(285, 17),
          t.lint(330, 1),
        ],
      );
    });

    ruleTest('unrelatedRepeatMethod noFalsePositive', (t) async {
      await t.assertNoDiagnostics(r'''
class Custom {
  void repeat(int a, int b) {}
  void times(int n) {}
}
void f(Custom c) {
  c.repeat(5, 1);
  c.times(0);
}
''');
    });
  });

  ruleGroup(
    'InvalidPickOrPermuteIndexRuleTest',
    InvalidPickOrPermuteIndexRule.new,
    (ruleTest) {
      ruleTest('validIndices', (t) async {
        await t.assertNoDiagnostics(r'''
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
      });

      ruleTest('outOfBoundsIndices', (t) async {
        await t.assertDiagnostics(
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
            t.lint(106, 1),
            t.lint(168, 2),
            t.lint(220, 1),
            t.lint(258, 1),
            t.lint(299, 1),
            t.lint(375, 1),
          ],
        );
      });

      ruleTest('unrelatedPickMethod noFalsePositive', (t) async {
        await t.assertNoDiagnostics(r'''
class Box {
  int pick(int i) => i;
}
final x = Box().pick(99);
''');
      });
    },
  );

  ruleGroup('DirectCallInGrammarRuleTest', DirectCallInGrammarRule.new, (
    ruleTest,
  ) {
    ruleTest('validRefAndSuperCalls', (t) async {
      await t.assertNoDiagnostics(r'''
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
    });

    ruleTest('directCallInsideClassAndMixin', (t) async {
      await t.assertDiagnostics(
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
        [t.lint(114, 3), t.lint(258, 3), t.lint(293, 21)],
      );
    });
  });

  ruleGroup(
    'ExpressionBuilderMisuseRuleTest',
    ExpressionBuilderMisuseRule.new,
    (ruleTest) {
      ruleTest('validExpressionBuilder', (t) async {
        await t.assertNoDiagnostics(r'''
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
      });

      ruleTest('missingOnlyPrimitive', (t) async {
        await t.assertDiagnostics(
          r'''
import 'package:petitparser/petitparser.dart';

Parser<num> bad() {
  final builder = ExpressionBuilder<num>();
  return builder.build();
}
''',
          [t.lint(76, 7)],
        );
      });

      ruleTest('buildTearOffCountsAsBuild noWarning', (t) async {
        await t.assertNoDiagnostics(r'''
import 'package:petitparser/petitparser.dart';

Parser<num> Function() ok() {
  final builder = ExpressionBuilder<num>();
  builder.primitive(digit().plusString().map((s) => 0));
  return builder.build;
}

Parser<num> Function() okParens() {
  final builder = ExpressionBuilder<num>();
  builder.primitive(digit().plusString().map((s) => 0));
  return (builder).build;
}
''');
      });

      ruleTest('buildTearOffStillReportsMissingPrimitive', (t) async {
        const code = r'''
import 'package:petitparser/petitparser.dart';

Parser<num> Function() missingPrimitive() {
  final builder = ExpressionBuilder<num>();
  return builder.build;
}
''';
        await t.assertDiagnostics(code, [t.lint(code.indexOf('builder'), 7)]);
      });

      ruleTest('missingOnlyBuild', (t) async {
        await t.assertDiagnostics(
          r'''
import 'package:petitparser/petitparser.dart';

void bad() {
  final builder = ExpressionBuilder<num>();
  builder.primitive(digit().plusString().map((s) => 0));
}
''',
          [t.lint(69, 7)],
        );
      });

      ruleTest('missingBuildMissingPrimitiveAndEmptyGroup', (t) async {
        await t.assertDiagnostics(
          r'''
import 'package:petitparser/petitparser.dart';

void bad() {
  final builder = ExpressionBuilder<num>();
  builder.group();
}
''',
          [t.lint(69, 7), t.lint(69, 7), t.lint(107, 15)],
        );
      });

      ruleTest('escapedBuilder noFalsePositive', (t) async {
        await t.assertNoDiagnostics(r'''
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
      });

      ruleTest('nestedLocalFunction noDuplicateDiagnostics', (t) async {
        await t.assertDiagnostics(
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
          [t.lint(97, 1)],
        );
      });
    },
  );
}
