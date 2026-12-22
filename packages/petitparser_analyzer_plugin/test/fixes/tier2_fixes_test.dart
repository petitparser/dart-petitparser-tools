// ignore_for_file: non_constant_identifier_names

import 'package:analysis_server_plugin/src/correction/fix_generators.dart'; // ignore: implementation_imports
import 'package:analyzer/error/error.dart';
import 'package:analyzer_plugin/utilities/fixes/fixes.dart';
import 'package:petitparser_analyzer_plugin/src/fixes/collapse_string_sequence.dart';
import 'package:petitparser_analyzer_plugin/src/fixes/delete_unused_production.dart';
import 'package:petitparser_analyzer_plugin/src/fixes/fix_kinds.dart';
import 'package:petitparser_analyzer_plugin/src/fixes/flatten_nested_choice.dart';
import 'package:petitparser_analyzer_plugin/src/fixes/merge_character_choice_branches.dart';
import 'package:petitparser_analyzer_plugin/src/fixes/remove_nullable_lookahead.dart';
import 'package:petitparser_analyzer_plugin/src/fixes/remove_redundant_skip_or_trim.dart';
import 'package:petitparser_analyzer_plugin/src/fixes/remove_repeated_choice_branch.dart';
import 'package:petitparser_analyzer_plugin/src/fixes/remove_unnecessary_flatten.dart';
import 'package:petitparser_analyzer_plugin/src/fixes/remove_unreachable_choice_branches.dart';
import 'package:petitparser_analyzer_plugin/src/fixes/remove_unreachable_optional.dart';
import 'package:petitparser_analyzer_plugin/src/fixes/swap_shadowed_choice_branches.dart';
import 'package:petitparser_analyzer_plugin/src/rules/graph/merge_string_sequence.dart';
import 'package:petitparser_analyzer_plugin/src/rules/graph/nested_choice.dart';
import 'package:petitparser_analyzer_plugin/src/rules/graph/nullable_lookahead.dart';
import 'package:petitparser_analyzer_plugin/src/rules/graph/redundant_skip_or_trim.dart';
import 'package:petitparser_analyzer_plugin/src/rules/graph/repeated_choice.dart';
import 'package:petitparser_analyzer_plugin/src/rules/graph/shadowed_choice.dart';
import 'package:petitparser_analyzer_plugin/src/rules/graph/unmerged_character_choice.dart';
import 'package:petitparser_analyzer_plugin/src/rules/graph/unnecessary_flatten.dart';
import 'package:petitparser_analyzer_plugin/src/rules/graph/unreachable_choice.dart';
import 'package:petitparser_analyzer_plugin/src/rules/graph/unreachable_optional.dart';
import 'package:petitparser_analyzer_plugin/src/rules/graph/unused_production.dart';
import 'package:test_reflective_loader/test_reflective_loader.dart';

import '../support/fix_test_base.dart';

void main() {
  defineReflectiveSuite(() {
    defineReflectiveTests(RemoveUnnecessaryFlattenFixTest);
    defineReflectiveTests(SwapShadowedChoiceBranchesFixTest);
    defineReflectiveTests(RemoveRepeatedChoiceBranchFixTest);
    defineReflectiveTests(RemoveUnreachableChoiceBranchesFixTest);
    defineReflectiveTests(RemoveUnreachableOptionalFixTest);
    defineReflectiveTests(FlattenNestedChoiceFixTest);
    defineReflectiveTests(MergeCharacterChoiceBranchesFixTest);
    defineReflectiveTests(DeleteUnusedProductionFixTest);
    defineReflectiveTests(RemoveNullableLookaheadFixTest);
    defineReflectiveTests(CollapseStringSequenceFixTest);
    defineReflectiveTests(RemoveRedundantSkipOrTrimFixTest);
  });
}

@reflectiveTest
class RemoveUnnecessaryFlattenFixTest extends PetitParserFixTest {
  @override
  LintCode get lintCode => UnnecessaryFlattenRule.code;
  @override
  ProducerGenerator get fixGenerator => RemoveUnnecessaryFlatten.new;
  @override
  FixKind get fixKind => PetitParserFixKinds.removeUnnecessaryFlatten;
  @override
  FixKind get multiFixKind => PetitParserFixKinds.removeUnnecessaryFlattenMulti;

  @override
  void setUp() {
    rule = UnnecessaryFlattenRule();
    super.setUp();
  }

  Future<void> test_singleAndFixAllInFile() async {
    await assertHasFix(
      r'''
import 'package:petitparser/petitparser.dart';

final p = char('a').flatten();
''',
      r'''
import 'package:petitparser/petitparser.dart';

final p = char('a');
''',
    );

    await assertHasFixAllInFile(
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
  }
}

@reflectiveTest
class SwapShadowedChoiceBranchesFixTest extends PetitParserFixTest {
  @override
  LintCode get lintCode => ShadowedChoiceRule.code;
  @override
  ProducerGenerator get fixGenerator => SwapShadowedChoiceBranches.new;
  @override
  FixKind get fixKind => PetitParserFixKinds.swapShadowedChoiceBranches;

  @override
  void setUp() {
    rule = ShadowedChoiceRule();
    super.setUp();
  }

  Future<void> test_swapsPipeAndListChoices() async {
    await assertHasFix(
      r'''
import 'package:petitparser/petitparser.dart';

final p = string('=') | string('==');
''',
      r'''
import 'package:petitparser/petitparser.dart';

final p = string('==') | string('=');
''',
    );

    await assertHasFix(
      r'''
import 'package:petitparser/petitparser.dart';

final p = [letter(), char('a'), digit()].toChoiceParser();
''',
      r'''
import 'package:petitparser/petitparser.dart';

final p = [char('a'), letter(), digit()].toChoiceParser();
''',
    );

    await assertHasFix(
      r'''
import 'package:petitparser/petitparser.dart';

final p = char('a').or(char('a') & char('b'));
''',
      r'''
import 'package:petitparser/petitparser.dart';

final p = (char('a') & char('b')).or(char('a'));
''',
    );
  }
}

@reflectiveTest
class RemoveRepeatedChoiceBranchFixTest extends PetitParserFixTest {
  @override
  LintCode get lintCode => RepeatedChoiceRule.code;
  @override
  ProducerGenerator get fixGenerator => RemoveRepeatedChoiceBranch.new;
  @override
  FixKind get fixKind => PetitParserFixKinds.removeRepeatedChoiceBranch;
  @override
  FixKind get multiFixKind =>
      PetitParserFixKinds.removeRepeatedChoiceBranchMulti;

  @override
  void setUp() {
    rule = RepeatedChoiceRule();
    super.setUp();
  }

  Future<void> test_removesDuplicateInListAndPipe() async {
    await assertHasFix(
      r'''
import 'package:petitparser/petitparser.dart';

final p = [char('a'), char('b'), char('a')].toChoiceParser();
''',
      r'''
import 'package:petitparser/petitparser.dart';

final p = [char('a'), char('b')].toChoiceParser();
''',
    );

    await assertHasFix(
      r'''
import 'package:petitparser/petitparser.dart';

final p = char('a') | char('a');
''',
      r'''
import 'package:petitparser/petitparser.dart';

final p = char('a');
''',
    );

    await assertHasFix(
      r'''
import 'package:petitparser/petitparser.dart';

final p = [char('a') & char('b'), char('a') & char('b')].toChoiceParser().flatten();
''',
      r'''
import 'package:petitparser/petitparser.dart';

final p = (char('a') & char('b')).flatten();
''',
    );

    await assertHasFixAllInFile(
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
  }

  Future<void> test_skipsSelectFarthestJoined() async {
    await assertNoFix(r'''
import 'package:petitparser/petitparser.dart';

final p = [char('a'), char('a')].toChoiceParser(
  failureJoiner: selectFarthestJoined,
);
''');
  }
}

@reflectiveTest
class RemoveUnreachableChoiceBranchesFixTest extends PetitParserFixTest {
  @override
  LintCode get lintCode => UnreachableChoiceRule.code;
  @override
  ProducerGenerator get fixGenerator => RemoveUnreachableChoiceBranches.new;
  @override
  FixKind get fixKind => PetitParserFixKinds.removeUnreachableChoiceBranches;

  @override
  void setUp() {
    rule = UnreachableChoiceRule();
    super.setUp();
  }

  Future<void> test_removesDeadBranchesAfterNullableInListAndPipe() async {
    await assertHasFix(
      r'''
import 'package:petitparser/petitparser.dart';

final p = [char('a'), char('b').optional(), char('c'), char('d')].toChoiceParser();
''',
      r'''
import 'package:petitparser/petitparser.dart';

final p = [char('a'), char('b').optional()].toChoiceParser();
''',
    );

    await assertHasFix(
      r'''
import 'package:petitparser/petitparser.dart';

final p = char('a').optional() | char('b') | char('c');
''',
      r'''
import 'package:petitparser/petitparser.dart';

final p = char('a').optional();
''',
    );

    await assertHasFix(
      r'''
import 'package:petitparser/petitparser.dart';

final p = [char('a').optional() & char('b').optional(), char('c')].toChoiceParser().flatten();
''',
      r'''
import 'package:petitparser/petitparser.dart';

final p = (char('a').optional() & char('b').optional()).flatten();
''',
    );
  }
}

@reflectiveTest
class RemoveUnreachableOptionalFixTest extends PetitParserFixTest {
  @override
  LintCode get lintCode => UnreachableOptionalRule.code;
  @override
  ProducerGenerator get fixGenerator => RemoveUnreachableOptional.new;
  @override
  FixKind get fixKind => PetitParserFixKinds.removeUnreachableOptional;
  @override
  FixKind get multiFixKind =>
      PetitParserFixKinds.removeUnreachableOptionalMulti;

  @override
  void setUp() {
    rule = UnreachableOptionalRule();
    super.setUp();
  }

  Future<void> test_unwrapsOptionalAndSkipsOptionalWith() async {
    await assertHasFix(
      r'''
import 'package:petitparser/petitparser.dart';

final p = char('a').star().optional();
''',
      r'''
import 'package:petitparser/petitparser.dart';

final p = char('a').star();
''',
    );

    await assertNoFix(r'''
import 'package:petitparser/petitparser.dart';

final p = char('a').star().optionalWith(const []);
''');
  }
}

@reflectiveTest
class FlattenNestedChoiceFixTest extends PetitParserFixTest {
  @override
  LintCode get lintCode => NestedChoiceRule.code;
  @override
  ProducerGenerator get fixGenerator => FlattenNestedChoice.new;
  @override
  FixKind get fixKind => PetitParserFixKinds.flattenNestedChoice;
  @override
  FixKind get multiFixKind => PetitParserFixKinds.flattenNestedChoiceMulti;

  @override
  void setUp() {
    rule = NestedChoiceRule();
    super.setUp();
  }

  Future<void> test_flattensListAndPipeNestedChoice() async {
    await assertHasFix(
      r'''
import 'package:petitparser/petitparser.dart';

final p = [string('aa'), [string('bb'), string('cc')].toChoiceParser()].toChoiceParser();
''',
      r'''
import 'package:petitparser/petitparser.dart';

final p = [string('aa'), string('bb'), string('cc')].toChoiceParser();
''',
    );

    await assertHasFix(
      r'''
import 'package:petitparser/petitparser.dart';

final p = string('aa') | (string('bb') | string('cc'));
''',
      r'''
import 'package:petitparser/petitparser.dart';

final p = string('aa') | string('bb') | string('cc');
''',
    );

    await assertHasFix(
      r'''
import 'package:petitparser/petitparser.dart';

final p = [string('aa'), (string('bb') | string('cc'))].toChoiceParser();
''',
      r'''
import 'package:petitparser/petitparser.dart';

final p = [string('aa'), string('bb'), string('cc')].toChoiceParser();
''',
    );

    await assertHasFixAllInFile(
      r'''
import 'package:petitparser/petitparser.dart';

final p = string('aa').or(string('bb') | string('cc')).or(string('dd') | string('ee'));
''',
      r'''
import 'package:petitparser/petitparser.dart';

final p = string('aa').or(string('bb')).or(string('cc')).or(string('dd')).or(string('ee'));
''',
    );
  }
}

@reflectiveTest
class MergeCharacterChoiceBranchesFixTest extends PetitParserFixTest {
  @override
  LintCode get lintCode => UnmergedCharacterChoiceRule.code;
  @override
  ProducerGenerator get fixGenerator => MergeCharacterChoiceBranches.new;
  @override
  FixKind get fixKind => PetitParserFixKinds.mergeCharacterChoiceBranches;

  @override
  void setUp() {
    rule = UnmergedCharacterChoiceRule();
    super.setUp();
  }

  Future<void> test_mergesFullAndPartialRunsAndSkipsCustomMessage() async {
    await assertHasFix(
      r'''
import 'package:petitparser/petitparser.dart';

final p = char('+') | char('-');
''',
      r'''
import 'package:petitparser/petitparser.dart';

final p = anyOf('+-');
''',
    );

    await assertHasFix(
      r'''
import 'package:petitparser/petitparser.dart';

final p = [char('a'), char('b'), string('cd')].toChoiceParser();
''',
      r'''
import 'package:petitparser/petitparser.dart';

final p = [anyOf('ab'), string('cd')].toChoiceParser();
''',
    );

    await assertNoFix(r'''
import 'package:petitparser/petitparser.dart';

final p = char('a', message: 'custom') | char('b');
''');
  }
}

@reflectiveTest
class DeleteUnusedProductionFixTest extends PetitParserFixTest {
  @override
  LintCode get lintCode => UnusedProductionRule.code;
  @override
  ProducerGenerator get fixGenerator => DeleteUnusedProduction.new;
  @override
  FixKind get fixKind => PetitParserFixKinds.deleteUnusedProduction;

  @override
  void setUp() {
    rule = UnusedProductionRule();
    super.setUp();
  }

  Future<void> test_deletesUnusedMethodCleanly() async {
    await assertHasFix(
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
  }
}

@reflectiveTest
class RemoveNullableLookaheadFixTest extends PetitParserFixTest {
  @override
  LintCode get lintCode => NullableLookaheadRule.code;
  @override
  ProducerGenerator get fixGenerator => RemoveNullableLookahead.new;
  @override
  FixKind get fixKind => PetitParserFixKinds.removeNullableLookahead;

  @override
  void setUp() {
    rule = NullableLookaheadRule();
    super.setUp();
  }

  Future<void> test_removesAlwaysSucceedingAndAndSkipsNot() async {
    await assertHasFix(
      r'''
import 'package:petitparser/petitparser.dart';

final p = char('a').optional().and() & char('b');
''',
      r'''
import 'package:petitparser/petitparser.dart';

final p = char('b');
''',
    );

    await assertHasFix(
      r'''
import 'package:petitparser/petitparser.dart';

final p = char('a').optional().and();
''',
      r'''
import 'package:petitparser/petitparser.dart';

final p = epsilon();
''',
    );

    await assertHasFix(
      r'''
import 'package:petitparser/petitparser.dart';

final p = (char('a') & char('b').optional().and()).pick(0);
''',
      r'''
import 'package:petitparser/petitparser.dart';

final p = (char('a') & epsilon()).pick(0);
''',
    );

    await assertNoFix(r'''
import 'package:petitparser/petitparser.dart';

final p = char('a').optional().not();
''');
  }
}

@reflectiveTest
class CollapseStringSequenceFixTest extends PetitParserFixTest {
  @override
  LintCode get lintCode => MergeStringSequenceRule.code;
  @override
  ProducerGenerator get fixGenerator => CollapseStringSequence.new;
  @override
  FixKind get fixKind => PetitParserFixKinds.collapseStringSequence;

  @override
  void setUp() {
    rule = MergeStringSequenceRule();
    super.setUp();
  }

  Future<void> test_collapsesSeq2IntoString() async {
    await assertHasFix(
      r'''
import 'package:petitparser/petitparser.dart';

final p = seq2(char('a'), string('bc')).flatten(message: 'abc');
''',
      r'''
import 'package:petitparser/petitparser.dart';

final p = string('abc', message: 'abc');
''',
    );

    await assertHasFix(
      r'''
import 'package:petitparser/petitparser.dart';

final p = char('a').seq(char('b')).flatten(message: 'ab');
''',
      r'''
import 'package:petitparser/petitparser.dart';

final p = string('ab', message: 'ab');
''',
    );
  }
}

@reflectiveTest
class RemoveRedundantSkipOrTrimFixTest extends PetitParserFixTest {
  @override
  LintCode get lintCode => RedundantSkipOrTrimRule.code;
  @override
  ProducerGenerator get fixGenerator => RemoveRedundantSkipOrTrim.new;
  @override
  FixKind get fixKind => PetitParserFixKinds.removeRedundantSkipOrTrim;
  @override
  FixKind get multiFixKind =>
      PetitParserFixKinds.removeRedundantSkipOrTrimMulti;

  @override
  void setUp() {
    rule = RedundantSkipOrTrimRule();
    super.setUp();
  }

  Future<void> test_removesNoOpSkipAndOuterDuplicateTrim() async {
    await assertHasFixAllInFile(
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
  }
}
