import 'package:petitparser_tools/src/plugin/rules/graph/duplicate_parser.dart';
import 'package:petitparser_tools/src/plugin/rules/graph/merge_string_sequence.dart';
import 'package:petitparser_tools/src/plugin/rules/graph/nested_choice.dart';
import 'package:petitparser_tools/src/plugin/rules/graph/overlapping_choice.dart';
import 'package:petitparser_tools/src/plugin/rules/graph/redundant_skip_or_trim.dart';
import 'package:petitparser_tools/src/plugin/rules/graph/unmerged_character_choice.dart';
import 'package:petitparser_tools/src/plugin/rules/graph/unnecessary_flatten.dart';
import 'package:petitparser_tools/src/plugin/rules/graph/unused_parser.dart';
import 'package:petitparser_tools/src/plugin/rules/graph/unused_result.dart';

import '../support/rule_test_base.dart';

void main() {
  ruleGroup('UnusedParserRuleTest', UnusedParserRule.new, (ruleTest) {
    ruleTest('unusedPublicProduction reportsWarning', (t) async {
      const code = r'''
import 'package:petitparser/petitparser.dart';

class G extends GrammarDefinition<String> {
  @override
  Parser<String> start() => ref0(used).end();

  Parser<String> used() => char('a');

  Parser<String> deadRule() => char('b');
}
''';
      final deadOffset = code.indexOf('deadRule');
      final startOffset = code.indexOf('start');
      await t.assertDiagnostics(code, [
        t.lint(
          deadOffset,
          'deadRule'.length,
          contextMessages: [
            contextMessage(t.testFile, startOffset, 'start'.length),
          ],
        ),
      ]);
    });

    ruleTest('skipsMixinAbstractOverridePrivateAndExternalBuild', (t) async {
      await t.assertNoDiagnostics(r'''
import 'package:petitparser/petitparser.dart';

mixin MixinRules on GrammarDefinition<String> {
  Parser<String> mixinHelper() => char('m');
}

abstract class BaseGrammar extends GrammarDefinition<String> {
  Parser<String> baseHelper() => char('b');
}

class ConcreteGrammar extends BaseGrammar with MixinRules {
  @override
  Parser<String> start() => ref0(used).end();

  Parser<String> used() => char('u');

  @override
  Parser<String> baseHelper() => char('o');

  Parser<String> _privateHelper() => char('p');

  Parser<String> secondaryEntry() => char('s');
}

final alt = ConcreteGrammar().build(start: ConcreteGrammar().secondaryEntry);
''');
    });

    ruleTest('rulesReferencedInsideSwitchAndCollectionIf noFalsePositive', (
      t,
    ) async {
      const code = r'''
import 'package:petitparser/petitparser.dart';

class DynamicGrammar extends GrammarDefinition<Object?> {
  DynamicGrammar({this.enableExtra = true});

  final bool enableExtra;

  @override
  Parser<Object?> start() => ref0(item).end();

  Parser<Object?> item() => [
    if (enableExtra) ref0(extra),
    ref1(token, ref0(number)),
  ].toChoiceParser();

  Parser<String> extra() => string('extra');

  Parser<String> number() => digit().plusString();

  Parser<void> space() => whitespace();

  Parser<Object?> token(Object source) => switch (source) {
    final Parser p => p.trim(ref0(space)),
    _ => failure(),
  };

  Parser<String> trulyDead() => string('never');
}
''';
      final deadOffset = code.indexOf('trulyDead');
      final startOffset = code.indexOf('start');
      await t.assertDiagnostics(code, [
        t.lint(
          deadOffset,
          'trulyDead'.length,
          contextMessages: [
            contextMessage(t.testFile, startOffset, 'start'.length),
          ],
        ),
      ]);
    });
  });

  ruleGroup('UnnecessaryFlattenRuleTest', UnnecessaryFlattenRule.new, (
    ruleTest,
  ) {
    ruleTest('flattenOnCharStringAndRepeatingChar reportsLint', (t) async {
      const code = r'''
import 'package:petitparser/petitparser.dart';

final a = char('a').flatten();
final b = string('hi').flatten();
final c = digit().plusString().flatten();
''';
      await t.assertDiagnostics(code, [
        t.lint(
          code.indexOf("char('a').flatten()"),
          "char('a').flatten()".length,
        ),
        t.lint(
          code.indexOf("string('hi').flatten()"),
          "string('hi').flatten()".length,
        ),
        t.lint(
          code.indexOf('digit().plusString().flatten()'),
          'digit().plusString().flatten()'.length,
        ),
      ]);
    });

    ruleTest('flattenWithCustomMessageOrSequence noLint', (t) async {
      await t.assertNoDiagnostics(r'''
import 'package:petitparser/petitparser.dart';

final a = char('a').flatten(message: 'expected a');
final b = seq2(char('a'), char('b')).flatten();

class G extends GrammarDefinition<String> {
  @override
  Parser<String> start() => seq2(
    ref0(ident).flatten(),
    ref1(tok, char('x')),
  ).flatten().end();

  Parser<String> ident() => letter();

  Parser<String> tok(Parser<String> p) => p.flatten();
}

Parser<String> dynamicMsg(String label) =>
    char('a').flatten(message: 'Expected $label');
''');
    });
  });

  ruleGroup('NestedChoiceRuleTest', NestedChoiceRule.new, (ruleTest) {
    ruleTest('nestedListAndParenthesizedPipeChoice reportsLint', (t) async {
      const code = r'''
import 'package:petitparser/petitparser.dart';

final a = [string('aa'), [string('bb'), string('cc')].toChoiceParser()].toChoiceParser();
final b = string('xx') | (string('yy') | string('zz'));
''';
      final innerList = "[string('bb'), string('cc')].toChoiceParser()";
      final innerPipe = "(string('yy') | string('zz'))";
      await t.assertDiagnostics(code, [
        t.lint(
          code.indexOf(innerList),
          innerList.length,
          contextMessages: [
            contextMessage(
              t.testFile,
              code.indexOf("[string('aa')"),
              "[string('aa'), [string('bb'), string('cc')].toChoiceParser()].toChoiceParser()"
                  .length,
            ),
          ],
        ),
        t.lint(
          code.indexOf(innerPipe),
          innerPipe.length,
          contextMessages: [
            contextMessage(
              t.testFile,
              code.indexOf("string('xx')"),
              "string('xx') | (string('yy') | string('zz'))".length,
            ),
          ],
        ),
      ]);
    });

    ruleTest('incompatibleFailureJoinerAndRuleRef noLint', (t) async {
      await t.assertNoDiagnostics(r'''
import 'package:petitparser/petitparser.dart';

final a = [
  string('aa'),
  [string('bb'), string('cc')].toChoiceParser(failureJoiner: selectFarthest),
].toChoiceParser();

class G extends GrammarDefinition<Object?> {
  @override
  Parser<Object?> start() => (string('aa') | ref0(sub)).end();
  Parser<Object?> sub() => string('bb') | string('cc');
}
''');
    });
  });

  ruleGroup(
    'UnmergedCharacterChoiceRuleTest',
    UnmergedCharacterChoiceRule.new,
    (ruleTest) {
      ruleTest('adjacentSingleCharAlternatives reportsLint', (t) async {
        const code = r'''
import 'package:petitparser/petitparser.dart';

final p = [char('a'), char('b'), string('cd')].toChoiceParser();
''';
        final runStart = code.indexOf("char('a')");
        final runEnd = code.indexOf("char('b')") + "char('b')".length;
        await t.assertDiagnostics(code, [
          t.lint(
            runStart,
            runEnd - runStart,
            contextMessages: [
              contextMessage(
                t.testFile,
                code.indexOf('['),
                "[char('a'), char('b'), string('cd')].toChoiceParser()".length,
              ),
            ],
          ),
        ]);
      });

      ruleTest('nonAdjacentCharsOrSelectFarthestJoined noLint', (t) async {
        await t.assertNoDiagnostics(r'''
import 'package:petitparser/petitparser.dart';

final a = [char('a'), string('bc'), char('d')].toChoiceParser();
final b = [char('a'), char('b')].toChoiceParser(
  failureJoiner: selectFarthestJoined,
);
final c = [char('a', message: 'custom'), char('b')].toChoiceParser();
''');
      });
    },
  );

  ruleGroup('MergeStringSequenceRuleTest', MergeStringSequenceRule.new, (
    ruleTest,
  ) {
    ruleTest('flattenedLiteralSequenceWithMessage reportsLint', (t) async {
      const code = r'''
import 'package:petitparser/petitparser.dart';

final p = seq2(char('a'), string('bc')).flatten(message: 'abc');
''';
      const expr = "seq2(char('a'), string('bc')).flatten(message: 'abc')";
      await t.assertDiagnostics(code, [
        t.lint(code.indexOf(expr), expr.length),
      ]);
    });

    ruleTest('withoutMessageOrWithCharacterClass noLint', (t) async {
      await t.assertNoDiagnostics(r'''
import 'package:petitparser/petitparser.dart';

final a = seq2(char('a'), string('bc')).flatten();
final b = seq2(digit(), string('bc')).flatten(message: 'x');
final c = seq2(char('a'), string('bc', ignoreCase: true)).flatten(message: 'x');
''');
    });
  });

  ruleGroup('UnusedResultRuleTest', UnusedResultRule.new, (ruleTest) {
    ruleTest('flattenAndSkipDiscardingMap reportsWithContextMessage', (
      t,
    ) async {
      const code = r'''
import 'package:petitparser/petitparser.dart';

final a = digit().map((v) => int.parse(v)).flatten();
final b = char('x').skip(before: char(' ').token());
''';
      const mapExpr = 'digit().map((v) => int.parse(v))';
      const flattenExpr = 'digit().map((v) => int.parse(v)).flatten()';
      const tokExpr = "char(' ').token()";
      const skipExpr = "char('x').skip(before: char(' ').token())";
      await t.assertDiagnostics(code, [
        t.lint(
          code.indexOf(flattenExpr),
          flattenExpr.length,
          contextMessages: [
            contextMessage(t.testFile, code.indexOf(mapExpr), mapExpr.length),
          ],
        ),
        t.lint(
          code.indexOf(skipExpr),
          skipExpr.length,
          contextMessages: [
            contextMessage(t.testFile, code.indexOf(tokExpr), tokExpr.length),
          ],
        ),
      ]);
    });

    ruleTest('hasSideEffectsTrueAndSyntheticCasts noLint', (t) async {
      await t.assertNoDiagnostics(r'''
import 'package:petitparser/petitparser.dart';

final a = digit().map((v) => v, hasSideEffects: true).flatten();
final b = char('x').skip(before: whitespace());
final c = digit().plusString().flatten().where((s) => s.isNotEmpty).not();

class G extends GrammarDefinition<Object?> {
  @override
  Parser<Object?> start() => seq3(
    ref0(mappedRule).flatten(),
    char('x').skip(before: ref0(mappedRule)),
    ref0(mappedRule).not(),
  ).end();

  Parser<int> mappedRule() => digit().map(int.parse);
}
''');
    });
  });

  ruleGroup('RedundantSkipOrTrimRuleTest', RedundantSkipOrTrimRule.new, (
    ruleTest,
  ) {
    ruleTest('emptySkipAndDoubleTrim reportsLint', (t) async {
      const code = r'''
import 'package:petitparser/petitparser.dart';

final a = char('a').skip();
final b = char('b').trim().trim();
''';
      const skipExpr = "char('a').skip()";
      const innerTrim = "char('b').trim()";
      const outerTrim = "char('b').trim().trim()";
      await t.assertDiagnostics(code, [
        t.lint(code.indexOf(skipExpr), skipExpr.length),
        t.lint(
          code.indexOf(outerTrim),
          outerTrim.length,
          contextMessages: [
            contextMessage(
              t.testFile,
              code.indexOf(innerTrim),
              innerTrim.length,
            ),
          ],
        ),
      ]);
    });

    ruleTest('nonEmptySkipAndDistinctTrimmers noLint', (t) async {
      await t.assertNoDiagnostics(r'''
import 'package:petitparser/petitparser.dart';

final a = char('a').skip(before: char('('), after: char(')'));
final b = char('b').trim(char(' ')).trim(char('\t'));
''');
    });
  });

  ruleGroup('DuplicateParserRuleTest', DuplicateParserRule.new, (ruleTest) {
    ruleTest('duplicateParserInstances reportsWithContextMessage', (t) async {
      const code = r'''
import 'package:petitparser/petitparser.dart';

final p = seq2(
  seq3(char('('), digit().plusString(), char(')')),
  seq3(char('('), digit().plusString(), char(')')),
);
''';
      const dup = "seq3(char('('), digit().plusString(), char(')'))";
      final firstIdx = code.indexOf(dup);
      final secondIdx = code.indexOf(dup, firstIdx + 1);
      await t.assertDiagnostics(code, [
        t.lint(
          secondIdx,
          dup.length,
          contextMessages: [contextMessage(t.testFile, firstIdx, dup.length)],
        ),
      ]);
    });

    ruleTest('smallLeavesAndTrivialWrappers noLint', (t) async {
      await t.assertNoDiagnostics(r'''
import 'package:petitparser/petitparser.dart';

final p = seq4(
  char(','),
  char(','),
  string('token'),
  string('token'),
);
final w = seq2(whitespace().star(), whitespace().star());

class G extends GrammarDefinition<Object?> {
  @override
  Parser<Object?> start() => seq2(ref0(a).optional(), ref0(a).optional()).end();

  Parser<String> a() => letter();
}
''');
    });

    ruleTest('parametrizedParserExpansionsOfSameAstNode noFalsePositive', (
      t,
    ) async {
      await t.assertNoDiagnostics(r'''
import 'package:petitparser/petitparser.dart';

class G extends GrammarDefinition<Object?> {
  @override
  Parser<Object?> start() => seq2(ref1(tok, char('a')), ref1(tok, char('b'))).end();

  Parser<T> tok<T>(Parser<T> p) => p.trim();
}
''');
    });
  });

  ruleGroup('OverlappingChoiceRuleTest', OverlappingChoiceRule.new, (ruleTest) {
    ruleTest('sharedPrefixBranches reportsWithContextMessage', (t) async {
      const code = r'''
import 'package:petitparser/petitparser.dart';

final p = seq2(char('a'), char('b')) | seq2(char('a'), char('c'));
''';
      const first = "seq2(char('a'), char('b'))";
      const second = "seq2(char('a'), char('c'))";
      await t.assertDiagnostics(code, [
        t.lint(
          code.indexOf(second),
          second.length,
          contextMessages: [
            contextMessage(t.testFile, code.indexOf(first), first.length),
          ],
        ),
      ]);
    });

    ruleTest('disjointShadowedOrDuplicateBranches noLint', (t) async {
      await t.assertNoDiagnostics(r'''
import 'package:petitparser/petitparser.dart';

final disjoint = char('a') | char('b');
final shadowed = char('a') | seq2(char('a'), char('b'));
final duplicate = char('a') | char('a');

class G extends GrammarDefinition<Object?> {
  @override
  Parser<Object?> start() => (ref0(branchA) | ref0(branchB)).end();

  Parser<Object?> branchA() => seq2(char('a'), char('b'));
  Parser<Object?> branchB() => seq2(char('a'), char('c'));
}
''');
    });
  });
}
