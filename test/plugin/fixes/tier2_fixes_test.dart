// ignore: implementation_imports
import 'package:petitparser_tools/src/plugin/fixes/collapse_string_sequence.dart';
import 'package:petitparser_tools/src/plugin/fixes/delete_unused_parser.dart';
import 'package:petitparser_tools/src/plugin/fixes/fix_kinds.dart';
import 'package:petitparser_tools/src/plugin/fixes/flatten_nested_choice.dart';
import 'package:petitparser_tools/src/plugin/fixes/merge_character_choice_branches.dart';
import 'package:petitparser_tools/src/plugin/fixes/remove_nullable_lookahead.dart';
import 'package:petitparser_tools/src/plugin/fixes/remove_redundant_skip_or_trim.dart';
import 'package:petitparser_tools/src/plugin/fixes/remove_repeated_choice_branch.dart';
import 'package:petitparser_tools/src/plugin/fixes/remove_unnecessary_flatten.dart';
import 'package:petitparser_tools/src/plugin/fixes/remove_unreachable_choice_branches.dart';
import 'package:petitparser_tools/src/plugin/fixes/remove_unreachable_optional.dart';
import 'package:petitparser_tools/src/plugin/fixes/swap_shadowed_choice_branches.dart';
import 'package:petitparser_tools/src/plugin/rules/graph/merge_string_sequence.dart';
import 'package:petitparser_tools/src/plugin/rules/graph/nested_choice.dart';
import 'package:petitparser_tools/src/plugin/rules/graph/nullable_lookahead.dart';
import 'package:petitparser_tools/src/plugin/rules/graph/redundant_skip_or_trim.dart';
import 'package:petitparser_tools/src/plugin/rules/graph/repeated_choice.dart';
import 'package:petitparser_tools/src/plugin/rules/graph/shadowed_choice.dart';
import 'package:petitparser_tools/src/plugin/rules/graph/unmerged_character_choice.dart';
import 'package:petitparser_tools/src/plugin/rules/graph/unnecessary_flatten.dart';
import 'package:petitparser_tools/src/plugin/rules/graph/unreachable_choice.dart';
import 'package:petitparser_tools/src/plugin/rules/graph/unreachable_optional.dart';
import 'package:petitparser_tools/src/plugin/rules/graph/unused_parser.dart';

import '../support/fix_test_base.dart';

void main() {
  fixGroup(
    'RemoveUnnecessaryFlattenFixTest',
    createRule: UnnecessaryFlattenRule.new,
    lintCode: UnnecessaryFlattenRule.code,
    fixGenerator: RemoveUnnecessaryFlatten.new,
    fixKind: PetitParserFixKinds.removeUnnecessaryFlatten,
    multiFixKind: PetitParserFixKinds.removeUnnecessaryFlattenMulti,
    defineTests: (fixTest) {
      fixTest('singleAndFixAllInFile', (t) async {
        await t.assertHasFix(
          r'''
import 'package:petitparser/petitparser.dart';

final p = char('a').flatten();
''',
          r'''
import 'package:petitparser/petitparser.dart';

final p = char('a');
''',
        );

        await t.assertHasFixAllInFile(
          r'''
import 'package:petitparser/petitparser.dart';

final a = char('a').flatten();
final b = string('bc').flatten();
''',
          r'''
import 'package:petitparser/petitparser.dart';

final a = char('a');
final b = string('bc');
''',
        );
      });
    },
  );

  fixGroup(
    'SwapShadowedChoiceBranchesFixTest',
    createRule: ShadowedChoiceRule.new,
    lintCode: ShadowedChoiceRule.code,
    fixGenerator: SwapShadowedChoiceBranches.new,
    fixKind: PetitParserFixKinds.swapShadowedChoiceBranches,
    multiFixKind: PetitParserFixKinds.swapShadowedChoiceBranchesMulti,
    defineTests: (fixTest) {
      fixTest('swapsPipeAndListChoices', (t) async {
        await t.assertHasFix(
          r'''
import 'package:petitparser/petitparser.dart';

final p = string('=') | string('==');
''',
          r'''
import 'package:petitparser/petitparser.dart';

final p = string('==') | string('=');
''',
        );

        await t.assertHasFix(
          r'''
import 'package:petitparser/petitparser.dart';

final p = [letter(), char('a'), digit()].toChoiceParser();
''',
          r'''
import 'package:petitparser/petitparser.dart';

final p = [char('a'), letter(), digit()].toChoiceParser();
''',
        );

        await t.assertHasFix(
          r'''
import 'package:petitparser/petitparser.dart';

final p = char('a').or(char('a') & char('b'));
''',
          r'''
import 'package:petitparser/petitparser.dart';

final p = (char('a') & char('b')).or(char('a'));
''',
        );
      });

      fixTest('fixAllInFile', (t) async {
        await t.assertHasFixAllInFile(
          r'''
import 'package:petitparser/petitparser.dart';

final p1 = string('=') | string('==');
final p2 = [letter(), char('a'), digit()].toChoiceParser();
''',
          r'''
import 'package:petitparser/petitparser.dart';

final p1 = string('==') | string('=');
final p2 = [char('a'), letter(), digit()].toChoiceParser();
''',
        );
      });
    },
  );

  fixGroup(
    'RemoveRepeatedChoiceBranchFixTest',
    createRule: RepeatedChoiceRule.new,
    lintCode: RepeatedChoiceRule.code,
    fixGenerator: RemoveRepeatedChoiceBranch.new,
    fixKind: PetitParserFixKinds.removeRepeatedChoiceBranch,
    multiFixKind: PetitParserFixKinds.removeRepeatedChoiceBranchMulti,
    defineTests: (fixTest) {
      fixTest('removesDuplicateInListAndPipe', (t) async {
        await t.assertHasFix(
          r'''
import 'package:petitparser/petitparser.dart';

final p = [char('a'), char('b'), char('a')].toChoiceParser();
''',
          r'''
import 'package:petitparser/petitparser.dart';

final p = [char('a'), char('b')].toChoiceParser();
''',
        );

        await t.assertHasFix(
          r'''
import 'package:petitparser/petitparser.dart';

final p = char('a') | char('a');
''',
          r'''
import 'package:petitparser/petitparser.dart';

final p = char('a');
''',
        );

        await t.assertHasFix(
          r'''
import 'package:petitparser/petitparser.dart';

final p = [char('a') & char('b'), char('a') & char('b')].toChoiceParser().flatten();
''',
          r'''
import 'package:petitparser/petitparser.dart';

final p = (char('a') & char('b')).flatten();
''',
        );

        await t.assertHasFixAllInFile(
          r'''
import 'package:petitparser/petitparser.dart';

final a = char('a') | char('a') | char('a');
final b = char('x').or(char('x')).or(char('x'));
''',
          r'''
import 'package:petitparser/petitparser.dart';

final a = char('a');
final b = char('x');
''',
        );
      });

      fixTest('skipsSelectFarthestJoined', (t) async {
        await t.assertNoFix(r'''
import 'package:petitparser/petitparser.dart';

final p = [char('a'), char('a')].toChoiceParser(
  failureJoiner: selectFarthestJoined,
);
''');
      });
    },
  );

  fixGroup(
    'RemoveUnreachableChoiceBranchesFixTest',
    createRule: UnreachableChoiceRule.new,
    lintCode: UnreachableChoiceRule.code,
    fixGenerator: RemoveUnreachableChoiceBranches.new,
    fixKind: PetitParserFixKinds.removeUnreachableChoiceBranches,
    multiFixKind: PetitParserFixKinds.removeUnreachableChoiceBranchesMulti,
    defineTests: (fixTest) {
      fixTest('removesDeadBranchesAfterNullableInListAndPipe', (t) async {
        await t.assertHasFix(
          r'''
import 'package:petitparser/petitparser.dart';

final p = [char('a'), char('b').optional(), char('c'), char('d')].toChoiceParser();
''',
          r'''
import 'package:petitparser/petitparser.dart';

final p = [char('a'), char('b').optional()].toChoiceParser();
''',
        );

        await t.assertHasFix(
          r'''
import 'package:petitparser/petitparser.dart';

final p = char('a').optional() | char('b') | char('c');
''',
          r'''
import 'package:petitparser/petitparser.dart';

final p = char('a').optional();
''',
        );

        await t.assertHasFix(
          r'''
import 'package:petitparser/petitparser.dart';

final p = [char('a').optional() & char('b').optional(), char('c')].toChoiceParser().flatten();
''',
          r'''
import 'package:petitparser/petitparser.dart';

final p = (char('a').optional() & char('b').optional()).flatten();
''',
        );
      });

      fixTest('fixAllInFile', (t) async {
        await t.assertHasFixAllInFile(
          r'''
import 'package:petitparser/petitparser.dart';

final p1 = char('a').optional() | char('b') | char('c');
final p2 = [char('x'), char('y').optional(), char('z')].toChoiceParser();
''',
          r'''
import 'package:petitparser/petitparser.dart';

final p1 = char('a').optional();
final p2 = [char('x'), char('y').optional()].toChoiceParser();
''',
        );
      });
    },
  );

  fixGroup(
    'RemoveUnreachableOptionalFixTest',
    createRule: UnreachableOptionalRule.new,
    lintCode: UnreachableOptionalRule.code,
    fixGenerator: RemoveUnreachableOptional.new,
    fixKind: PetitParserFixKinds.removeUnreachableOptional,
    multiFixKind: PetitParserFixKinds.removeUnreachableOptionalMulti,
    defineTests: (fixTest) {
      fixTest('unwrapsOptionalAndSkipsOptionalWith', (t) async {
        await t.assertHasFix(
          r'''
import 'package:petitparser/petitparser.dart';

final p = char('a').star().optional();
''',
          r'''
import 'package:petitparser/petitparser.dart';

final p = char('a').star();
''',
        );

        await t.assertNoFix(r'''
import 'package:petitparser/petitparser.dart';

final p = char('a').star().optionalWith(const []);
''');
      });
    },
  );

  fixGroup(
    'FlattenNestedChoiceFixTest',
    createRule: NestedChoiceRule.new,
    lintCode: NestedChoiceRule.code,
    fixGenerator: FlattenNestedChoice.new,
    fixKind: PetitParserFixKinds.flattenNestedChoice,
    multiFixKind: PetitParserFixKinds.flattenNestedChoiceMulti,
    defineTests: (fixTest) {
      fixTest('flattensListAndPipeNestedChoice', (t) async {
        await t.assertHasFix(
          r'''
import 'package:petitparser/petitparser.dart';

final p = [string('aa'), [string('bb'), string('cc')].toChoiceParser()].toChoiceParser();
''',
          r'''
import 'package:petitparser/petitparser.dart';

final p = [string('aa'), string('bb'), string('cc')].toChoiceParser();
''',
        );

        await t.assertHasFix(
          r'''
import 'package:petitparser/petitparser.dart';

final p = string('aa') | (string('bb') | string('cc'));
''',
          r'''
import 'package:petitparser/petitparser.dart';

final p = string('aa') | string('bb') | string('cc');
''',
        );

        await t.assertHasFix(
          r'''
import 'package:petitparser/petitparser.dart';

final p = [string('aa'), (string('bb') | string('cc'))].toChoiceParser();
''',
          r'''
import 'package:petitparser/petitparser.dart';

final p = [string('aa'), string('bb'), string('cc')].toChoiceParser();
''',
        );

        await t.assertHasFixAllInFile(
          r'''
import 'package:petitparser/petitparser.dart';

final p = string('aa').or(string('bb') | string('cc')).or(string('dd') | string('ee'));
''',
          r'''
import 'package:petitparser/petitparser.dart';

final p = string('aa').or(string('bb')).or(string('cc')).or(string('dd')).or(string('ee'));
''',
        );

        await t.assertHasFix(
          r'''
import 'package:petitparser/petitparser.dart';

final p = string('aa').or(
  [string('bb'), string('cc')].toChoiceParser(failureJoiner: selectFarthest),
  failureJoiner: selectFarthest,
);
''',
          r'''
import 'package:petitparser/petitparser.dart';

final p = string('aa').or(string('bb'), failureJoiner: selectFarthest).or(string('cc'), failureJoiner: selectFarthest);
''',
        );

        // Named `failureJoiner:` before the positional argument must not emit
        // a duplicate named argument.
        await t.assertHasFix(
          r'''
import 'package:petitparser/petitparser.dart';

final p = string('aa').or(
  failureJoiner: selectFarthest,
  [string('bb'), string('cc')].toChoiceParser(failureJoiner: selectFarthest),
);
''',
          r'''
import 'package:petitparser/petitparser.dart';

final p = string('aa').or(string('bb'), failureJoiner: selectFarthest).or(string('cc'), failureJoiner: selectFarthest);
''',
        );
      });
    },
  );

  fixGroup(
    'MergeCharacterChoiceBranchesFixTest',
    createRule: UnmergedCharacterChoiceRule.new,
    lintCode: UnmergedCharacterChoiceRule.code,
    fixGenerator: MergeCharacterChoiceBranches.new,
    fixKind: PetitParserFixKinds.mergeCharacterChoiceBranches,
    multiFixKind: PetitParserFixKinds.mergeCharacterChoiceBranchesMulti,
    defineTests: (fixTest) {
      fixTest('mergesFullAndPartialRunsAndSkipsCustomMessage', (t) async {
        await t.assertHasFix(
          r'''
import 'package:petitparser/petitparser.dart';

final p = char('+') | char('-');
''',
          r'''
import 'package:petitparser/petitparser.dart';

final p = anyOf('+-');
''',
        );

        await t.assertHasFix(
          r'''
import 'package:petitparser/petitparser.dart';

final p = [char('a'), char('b'), string('cd')].toChoiceParser();
''',
          r'''
import 'package:petitparser/petitparser.dart';

final p = [anyOf('ab'), string('cd')].toChoiceParser();
''',
        );
      });

      fixTest('fixAllInFile', (t) async {
        await t.assertHasFixAllInFile(
          r'''
import 'package:petitparser/petitparser.dart';

final p1 = char('+') | char('-');
final p2 = [char('a'), char('b'), string('cd'), char('x'), char('y')].toChoiceParser();
final p3 = char('a') | char('b') | string('cd') | char('x') | char('y');
final p4 = char('a').or(char('b')).or(string('cd')).or(char('x')).or(char('y'));
final p5 = (char('a')) | char('b') | string('cd') | char('x') | char('y');
final p6 = (char('a')).or(char('b')).or(string('cd')).or(char('x')).or(char('y'));
''',
          r'''
import 'package:petitparser/petitparser.dart';

final p1 = anyOf('+-');
final p2 = [anyOf('ab'), string('cd'), anyOf('xy')].toChoiceParser();
final p3 = anyOf('ab') | string('cd') | anyOf('xy');
final p4 = anyOf('ab').or(string('cd')).or(anyOf('xy'));
final p5 = anyOf('ab') | string('cd') | anyOf('xy');
final p6 = anyOf('ab').or(string('cd')).or(anyOf('xy'));
''',
        );
      });

      fixTest('mergesBuiltinsAndPatternsIntoIdiomaticCalls', (t) async {
        await t.assertHasFix(
          r'''
import 'package:petitparser/petitparser.dart';

final p = [digit(), char('_')].toChoiceParser().plus();
''',
          r'''
import 'package:petitparser/petitparser.dart';

final p = pattern('0-9_').plus();
''',
        );

        await t.assertHasFix(
          r'''
import 'package:petitparser/petitparser.dart';

final p = [pattern('0-9a-fA-F'), char('_')].toChoiceParser();
''',
          r'''
import 'package:petitparser/petitparser.dart';

final p = pattern('0-9A-Fa-f_');
''',
        );

        await t.assertHasFix(
          r'''
import 'package:petitparser/petitparser.dart';

final p = [pattern('0-7'), char('_')].toChoiceParser();
''',
          r'''
import 'package:petitparser/petitparser.dart';

final p = pattern('0-7_');
''',
        );

        await t.assertHasFix(
          r'''
import 'package:petitparser/petitparser.dart';

final p = [pattern('01'), char('_')].toChoiceParser();
''',
          r'''
import 'package:petitparser/petitparser.dart';

final p = anyOf('01_');
''',
        );

        await t.assertHasFix(
          r'''
import 'package:petitparser/petitparser.dart';

final p = [letter(), char('_')].toChoiceParser();
''',
          r'''
import 'package:petitparser/petitparser.dart';

final p = pattern('A-Za-z_');
''',
        );

        await t.assertHasFix(
          r'''
import 'package:petitparser/petitparser.dart';

final p = [letter(), digit(), char('_')].toChoiceParser();
''',
          r'''
import 'package:petitparser/petitparser.dart';

final p = word();
''',
        );

        await t.assertHasFix(
          r'''
import 'package:petitparser/petitparser.dart';

final p = [uppercase(), lowercase()].toChoiceParser();
''',
          r'''
import 'package:petitparser/petitparser.dart';

final p = letter();
''',
        );

        await t.assertHasFix(
          r'''
import 'package:petitparser/petitparser.dart';

final p = range('a', 'f') | range('0', '9');
''',
          r'''
import 'package:petitparser/petitparser.dart';

final p = pattern('0-9a-f');
''',
        );
      });

      fixTest('handlesHyphenAndCaretSafely', (t) async {
        await t.assertHasFix(
          r'''
import 'package:petitparser/petitparser.dart';

final p = digit() | char('-');
''',
          r'''
import 'package:petitparser/petitparser.dart';

final p = pattern('0-9-');
''',
        );

        await t.assertHasFix(
          r'''
import 'package:petitparser/petitparser.dart';

final p = char('^') | digit();
''',
          r'''
import 'package:petitparser/petitparser.dart';

final p = pattern('0-9^');
''',
        );

        await t.assertHasFix(
          r'''
import 'package:petitparser/petitparser.dart';

final p = char('^') | range('_', 'z');
''',
          r'''
import 'package:petitparser/petitparser.dart';

final p = pattern('_-z^');
''',
        );
      });

      fixTest('handlesIgnoreCaseAndNegatedSets', (t) async {
        await t.assertHasFix(
          r'''
import 'package:petitparser/petitparser.dart';

final p = char('a', ignoreCase: true) | char('b', ignoreCase: true);
''',
          r'''
import 'package:petitparser/petitparser.dart';

final p = anyOf('ab', ignoreCase: true);
''',
        );

        await t.assertHasFix(
          r'''
import 'package:petitparser/petitparser.dart';

final p = range('a', 'f', ignoreCase: true) | digit();
''',
          r'''
import 'package:petitparser/petitparser.dart';

final p = pattern('0-9A-Fa-f');
''',
        );

        await t.assertHasFix(
          r'''
import 'package:petitparser/petitparser.dart';

final p = noneOf('ab') | char('a');
''',
          r'''
import 'package:petitparser/petitparser.dart';

final p = noneOf('b');
''',
        );

        await t.assertHasFix(
          r'''
import 'package:petitparser/petitparser.dart';

final p = noneOf('a') | noneOf('b');
''',
          r'''
import 'package:petitparser/petitparser.dart';

final p = any();
''',
        );
      });

      fixTest('unwrapsParenthesizedPipeAndRespectsImportPrefix', (t) async {
        await t.assertHasFix(
          r'''
import 'package:petitparser/petitparser.dart';

final p = (char('a') | char('b')).plus();
''',
          r'''
import 'package:petitparser/petitparser.dart';

final p = anyOf('ab').plus();
''',
        );

        await t.assertHasFix(
          r'''
import 'package:petitparser/petitparser.dart' as pp;

final p = [pp.letter(), pp.digit(), pp.char('_')].toChoiceParser();
''',
          r'''
import 'package:petitparser/petitparser.dart' as pp;

final p = pp.word();
''',
        );

        await t.assertHasFix(
          r'''
import 'package:petitparser/petitparser.dart' as pp;

final p = [pp.digit(), pp.char('_')].toChoiceParser();
''',
          r'''
import 'package:petitparser/petitparser.dart' as pp;

final p = pp.pattern('0-9_');
''',
        );
      });

      fixTest('skipsWhitespaceAndIdentifierBranches', (t) async {
        await t.assertNoFix(r'''
import 'package:petitparser/petitparser.dart';

final p = whitespace() | char('_');
''');

        await t.assertNoFix(r'''
import 'package:petitparser/petitparser.dart';

Parser<String> build() {
  final a = char('a');
  return a | char('b');
}
''');
      });
    },
  );

  fixGroup(
    'DeleteUnusedParserFixTest',
    createRule: UnusedParserRule.new,
    lintCode: UnusedParserRule.code,
    fixGenerator: DeleteUnusedParser.new,
    fixKind: PetitParserFixKinds.deleteUnusedParser,
    multiFixKind: PetitParserFixKinds.deleteUnusedParserMulti,
    defineTests: (fixTest) {
      fixTest('deletesUnusedMethodCleanly', (t) async {
        await t.assertHasFix(
          r'''
import 'package:petitparser/petitparser.dart';

class G extends GrammarDefinition<String> {
  @override
  Parser<String> start() => char('a').end();

  Parser<String> deadRule() => char('b');
}
''',
          r'''
import 'package:petitparser/petitparser.dart';

class G extends GrammarDefinition<String> {
  @override
  Parser<String> start() => char('a').end();
}
''',
        );
      });

      fixTest('fixAllInFileWithBlankLines', (t) async {
        await t.assertHasFixAllInFile(
          r'''
import 'package:petitparser/petitparser.dart';

class G extends GrammarDefinition<String> {
  @override
  Parser<String> start() => char('a').end();

  Parser<String> dead1() => char('b');

  Parser<String> dead2() => char('c');
}
''',
          r'''
import 'package:petitparser/petitparser.dart';

class G extends GrammarDefinition<String> {
  @override
  Parser<String> start() => char('a').end();
}
''',
        );
      });

      fixTest('fixAllInFileWithConsecutiveMethods', (t) async {
        await t.assertHasFixAllInFile(
          r'''
import 'package:petitparser/petitparser.dart';

class G extends GrammarDefinition<String> {
  @override
  Parser<String> start() => char('a').end();
  Parser<String> dead1() => char('b');
  Parser<String> dead2() => char('c');
}
''',
          r'''
import 'package:petitparser/petitparser.dart';

class G extends GrammarDefinition<String> {
  @override
  Parser<String> start() => char('a').end();
}
''',
        );
      });
    },
  );

  fixGroup(
    'RemoveNullableLookaheadFixTest',
    createRule: NullableLookaheadRule.new,
    lintCode: NullableLookaheadRule.code,
    fixGenerator: RemoveNullableLookahead.new,
    fixKind: PetitParserFixKinds.removeNullableLookahead,
    multiFixKind: PetitParserFixKinds.removeNullableLookaheadMulti,
    defineTests: (fixTest) {
      fixTest('removesAlwaysSucceedingAndAndSkipsNot', (t) async {
        await t.assertHasFix(
          r'''
import 'package:petitparser/petitparser.dart';

final p = char('a').optional().and() & char('b');
''',
          r'''
import 'package:petitparser/petitparser.dart';

final p = char('b');
''',
        );

        await t.assertHasFix(
          r'''
import 'package:petitparser/petitparser.dart';

final p = char('a').optional().and();
''',
          r'''
import 'package:petitparser/petitparser.dart';

final p = epsilon();
''',
        );

        await t.assertHasFix(
          r'''
import 'package:petitparser/petitparser.dart';

final p = (char('a') & char('b').optional().and()).pick(0);
''',
          r'''
import 'package:petitparser/petitparser.dart';

final p = (char('a') & epsilon()).pick(0);
''',
        );

        await t.assertNoFix(r'''
import 'package:petitparser/petitparser.dart';

final p = char('a').optional().not();
''');
      });

      fixTest('fixAllInFile', (t) async {
        await t.assertHasFixAllInFile(
          r'''
import 'package:petitparser/petitparser.dart';

final p1 = char('a').optional().and() & char('b');
final p2 = [char('x'), char('y').optional().and()].toSequenceParser();
final p3 = char('z').optional().and();
''',
          r'''
import 'package:petitparser/petitparser.dart';

final p1 = char('b');
final p2 = [char('x')].toSequenceParser();
final p3 = epsilon();
''',
        );
      });
    },
  );

  fixGroup(
    'CollapseStringSequenceFixTest',
    createRule: MergeStringSequenceRule.new,
    lintCode: MergeStringSequenceRule.code,
    fixGenerator: CollapseStringSequence.new,
    fixKind: PetitParserFixKinds.collapseStringSequence,
    multiFixKind: PetitParserFixKinds.collapseStringSequenceMulti,
    defineTests: (fixTest) {
      fixTest('collapsesSeq2IntoString', (t) async {
        await t.assertHasFix(
          r'''
import 'package:petitparser/petitparser.dart';

final p = seq2(char('a'), string('bc')).flatten(message: 'abc');
''',
          r'''
import 'package:petitparser/petitparser.dart';

final p = string('abc', message: 'abc');
''',
        );

        await t.assertHasFix(
          r'''
import 'package:petitparser/petitparser.dart';

final p = char('a').seq(char('b')).flatten(message: 'ab');
''',
          r'''
import 'package:petitparser/petitparser.dart';

final p = string('ab', message: 'ab');
''',
        );

        await t.assertHasFix(
          r'''
import 'package:petitparser/petitparser.dart';

final p = (char('a') & string('bc')).flatten(message: 'abc');
''',
          r'''
import 'package:petitparser/petitparser.dart';

final p = string('abc', message: 'abc');
''',
        );

        await t.assertHasFix(
          r'''
import 'package:petitparser/petitparser.dart';

final p = [char('a'), char('b'), char('c')].toSequenceParser().flatten(message: 'abc');
''',
          r'''
import 'package:petitparser/petitparser.dart';

final p = string('abc', message: 'abc');
''',
        );
      });

      fixTest('fixAllInFile', (t) async {
        await t.assertHasFixAllInFile(
          r'''
import 'package:petitparser/petitparser.dart';

final p1 = seq2(char('a'), string('bc')).flatten(message: 'abc');
final p2 = char('x').seq(char('y')).flatten(message: 'xy');
''',
          r'''
import 'package:petitparser/petitparser.dart';

final p1 = string('abc', message: 'abc');
final p2 = string('xy', message: 'xy');
''',
        );
      });
    },
  );

  fixGroup(
    'RemoveRedundantSkipOrTrimFixTest',
    createRule: RedundantSkipOrTrimRule.new,
    lintCode: RedundantSkipOrTrimRule.code,
    fixGenerator: RemoveRedundantSkipOrTrim.new,
    fixKind: PetitParserFixKinds.removeRedundantSkipOrTrim,
    multiFixKind: PetitParserFixKinds.removeRedundantSkipOrTrimMulti,
    defineTests: (fixTest) {
      fixTest('removesNoOpSkipAndOuterDuplicateTrim', (t) async {
        await t.assertHasFixAllInFile(
          r'''
import 'package:petitparser/petitparser.dart';

final a = char('a').skip();
final b = char('b').trim().trim();
''',
          r'''
import 'package:petitparser/petitparser.dart';

final a = char('a');
final b = char('b').trim();
''',
        );
      });
    },
  );
}
