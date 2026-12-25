// ignore: implementation_imports
import 'package:petitparser_tools/src/plugin/assists/assist_kinds.dart';
import 'package:petitparser_tools/src/plugin/assists/convert_choice_style.dart';
import 'package:petitparser_tools/src/plugin/assists/convert_sequence_style.dart';
import 'package:petitparser_tools/src/plugin/assists/convert_string_repeater.dart';
import 'package:petitparser_tools/src/plugin/assists/wrap_unwrap_combinator.dart';

import '../support/assist_test_base.dart';

void main() {
  assistGroup(
    'ConvertMapToTypedMapTest',
    kind: PetitParserAssistKinds.convertMapToTypedMap,
    assistGenerator: ConvertMapToTypedMap.new,
    defineTests: (assistTest) {
      assistTest('convertSeq2Map', (t) async {
        await t.resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = seq2(char('a'), char('b')).^map((x) => x.$1);
''');
        await t.assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

final p = seq2(char('a'), char('b')).map2((x1, _) => x1);
''');
      });

      assistTest('noAssistWhenRecordUsedWhole', (t) async {
        await t.resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

String useRecord((String, String) r) => r.$1;
final p = seq2(char('a'), char('b')).^map((x) => useRecord(x));
''');
        await t.assertNoAssist();
      });

      assistTest('noAssistWhenRecordUnused', (t) async {
        await t.resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = seq2(char('a'), char('b')).^map((_) => 1);
''');
        await t.assertNoAssist();
      });
    },
  );

  assistGroup(
    'ConvertListSequenceToTypedSequenceTest',
    kind: PetitParserAssistKinds.convertListToTypedSequence,
    assistGenerator: ConvertListSequenceToTypedSequence.new,
    defineTests: (assistTest) {
      assistTest('convertListToSeq2', (t) async {
        await t.resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = [char('a'), char('b')].^toSequenceParser();
''');
        await t.assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

final p = seq2(char('a'), char('b'));
''');
      });

      assistTest('upgradesChainedMapToMap3WithWildcardAndSideEffects', (
        t,
      ) async {
        await t.resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = [char('a'), char('b'), char('c')].^toSequenceParser().map(
  (v) => '${v[0]}:${v[2]}',
  hasSideEffects: true,
);
''');
        await t.assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

final p = seq3(char('a'), char('b'), char('c')).map3((v0, _, v2) => '${v0}:${v2}', hasSideEffects: true);
''');
      });

      assistTest('keepsMapWhenSequenceParamUnused', (t) async {
        await t.resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = [char('a'), char('b')].^toSequenceParser().map((_) => 1);
''');
        await t.assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

final p = seq2(char('a'), char('b')).map((_) => 1);
''');
      });

      assistTest('avoidsParameterNameCollisionInMapUpgrade', (t) async {
        await t.resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

String fmt(String v0, String b) => '$v0$b';
final p = [char('a'), char('b')].^toSequenceParser().map((v) {
  final v0 = 'prefix';
  return fmt(v0, '${v[0]}${v[1]}');
});
''');
        await t.assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

String fmt(String v0, String b) => '$v0$b';
final p = seq2(char('a'), char('b')).map2((v0_, v1) {
  final v0 = 'prefix';
  return fmt(v0, '${v0_}${v1}');
});
''');
      });

      assistTest('leavesComplexMapUntouchedWhenListUsedDirectly', (t) async {
        await t.resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = [char('a'), char('b')].^toSequenceParser().map((v) => v.length);
''');
        await t.assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

final p = seq2(char('a'), char('b')).map((v) => v.length);
''');
      });
    },
  );

  assistGroup(
    'ConvertTypedSequenceToListSequenceTest',
    kind: PetitParserAssistKinds.convertTypedSequenceToList,
    assistGenerator: ConvertTypedSequenceToListSequence.new,
    defineTests: (assistTest) {
      assistTest('convertSeq2ToList', (t) async {
        await t.resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = ^seq2(char('a'), char('b'));
''');
        await t.assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

final p = [char('a'), char('b')].toSequenceParser();
''');
      });
    },
  );

  assistGroup(
    'ConvertAmpersandToTypedSequenceTest',
    kind: PetitParserAssistKinds.convertAmpersandToTypedSequence,
    assistGenerator: ConvertAmpersandToTypedSequence.new,
    defineTests: (assistTest) {
      assistTest('convertChainToSeq3', (t) async {
        await t.resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = char('a') ^& char('b') & char('c');
''');
        await t.assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

final p = seq3(char('a'), char('b'), char('c'));
''');
      });

      assistTest('upgradesParenthesizedAmpersandMapToMap2', (t) async {
        await t.resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = (char('a') ^& char('b')).map((v) => [v[0], v[1]]);
''');
        await t.assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

final p = seq2(char('a'), char('b')).map2((v0, v1) => [v0, v1]);
''');
      });
    },
  );

  assistGroup(
    'ConvertTypedSequenceToAmpersandTest',
    kind: PetitParserAssistKinds.convertTypedSequenceToAmpersand,
    assistGenerator: ConvertTypedSequenceToAmpersand.new,
    defineTests: (assistTest) {
      assistTest('convertSeq2ToAmpersand', (t) async {
        await t.resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = ^seq2(char('a'), char('b'));
''');
        await t.assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

final p = char('a') & char('b');
''');
      });

      assistTest('preservesOuterParensWhenChained', (t) async {
        await t.resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = ^seq2(char('a'), char('b')).trim();
''');
        await t.assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

final p = (char('a') & char('b')).trim();
''');
      });
    },
  );

  assistGroup(
    'ConvertPipeChoiceToListChoiceTest',
    kind: PetitParserAssistKinds.convertPipeToListChoice,
    assistGenerator: ConvertPipeChoiceToListChoice.new,
    defineTests: (assistTest) {
      assistTest('convertPipeChainToListChoice', (t) async {
        await t.resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = char('a') ^| char('b') | char('c');
''');
        await t.assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

final p = [char('a'), char('b'), char('c')].toChoiceParser();
''');
      });
    },
  );

  assistGroup(
    'ConvertListChoiceToPipeChoiceTest',
    kind: PetitParserAssistKinds.convertListToPipeChoice,
    assistGenerator: ConvertListChoiceToPipeChoice.new,
    defineTests: (assistTest) {
      assistTest('convertListChoiceToPipe', (t) async {
        await t.resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = [char('a'), char('b')].^toChoiceParser();
''');
        await t.assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

final p = char('a') | char('b');
''');
      });

      assistTest('noAssistWhenFailureJoinerSpecified', (t) async {
        await t.resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = [char('a'), char('b')].^toChoiceParser(failureJoiner: selectFarthest);
''');
        await t.assertNoAssist();
      });

      assistTest('preservesOuterParensInsideAmpersand', (t) async {
        await t.resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = char('x') & [char('a'), char('b')].^toChoiceParser();
''');
        await t.assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

final p = char('x') & (char('a') | char('b'));
''');
      });
    },
  );

  assistGroup(
    'ConvertCharacterRepeaterToStringTest',
    kind: PetitParserAssistKinds.convertRepeaterToStringRepeater,
    assistGenerator: ConvertCharacterRepeaterToString.new,
    defineTests: (assistTest) {
      assistTest('convertPlusFlattenToPlusString', (t) async {
        await t.resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = digit().plus().^flatten(message: 'digits');
''');
        await t.assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

final p = digit().plusString(message: 'digits');
''');
      });

      assistTest('convertParenthesizedPlusFlatten', (t) async {
        await t.resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = (digit().plus()).^flatten();
''');
        await t.assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

final p = digit().plusString();
''');
      });
    },
  );

  assistGroup(
    'ConvertStringRepeaterToFlattenTest',
    kind: PetitParserAssistKinds.convertStringRepeaterToFlatten,
    assistGenerator: ConvertStringRepeaterToFlatten.new,
    defineTests: (assistTest) {
      assistTest('convertPlusStringToPlusFlatten', (t) async {
        await t.resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = digit().^plusString(message: 'digits');
''');
        await t.assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

final p = digit().plus().flatten(message: 'digits');
''');
      });
    },
  );

  assistGroup(
    'WrapWithTrimTest',
    kind: PetitParserAssistKinds.wrapWithTrim,
    assistGenerator: WrapWithTrim.new,
    defineTests: (assistTest) {
      assistTest('wrapParserWithTrim', (t) async {
        await t.resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = ^char('a');
''');
        await t.assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

final p = char('a').trim();
''');
      });

      assistTest('noAssistOnNonParserString', (t) async {
        await t.resolveTestCode(r'''
final s = ^'hello';
''');
        await t.assertNoAssist();
      });
    },
  );

  assistGroup(
    'WrapWithFlattenTest',
    kind: PetitParserAssistKinds.wrapWithFlatten,
    assistGenerator: WrapWithFlatten.new,
    defineTests: (assistTest) {
      assistTest('wrapWithFlatten', (t) async {
        await t.resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = ^digit().plus();
''');
        await t.assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

final p = digit().flatten().plus();
''');
      });
    },
  );

  assistGroup(
    'WrapWithTokenTest',
    kind: PetitParserAssistKinds.wrapWithToken,
    assistGenerator: WrapWithToken.new,
    defineTests: (assistTest) {
      assistTest('wrapWithToken', (t) async {
        await t.resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = ^letter();
''');
        await t.assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

final p = letter().token();
''');
      });
    },
  );

  assistGroup(
    'WrapWithOptionalTest',
    kind: PetitParserAssistKinds.wrapWithOptional,
    assistGenerator: WrapWithOptional.new,
    defineTests: (assistTest) {
      assistTest('wrapBinaryWithOptional', (t) async {
        await t.resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = char('a') ^| char('b');
''');
        await t.assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

final p = (char('a') | char('b')).optional();
''');
      });
    },
  );

  assistGroup(
    'WrapWithStarTest',
    kind: PetitParserAssistKinds.wrapWithStar,
    assistGenerator: WrapWithStar.new,
    defineTests: (assistTest) {
      assistTest('wrapWithStar', (t) async {
        await t.resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = ^letter();
''');
        await t.assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

final p = letter().star();
''');
      });
    },
  );

  assistGroup(
    'WrapWithPlusTest',
    kind: PetitParserAssistKinds.wrapWithPlus,
    assistGenerator: WrapWithPlus.new,
    defineTests: (assistTest) {
      assistTest('wrapWithPlus', (t) async {
        await t.resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = ^digit();
''');
        await t.assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

final p = digit().plus();
''');
      });
    },
  );

  assistGroup(
    'WrapWithEndTest',
    kind: PetitParserAssistKinds.wrapWithEnd,
    assistGenerator: WrapWithEnd.new,
    defineTests: (assistTest) {
      assistTest('wrapWithEnd', (t) async {
        await t.resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = ^letter();
''');
        await t.assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

final p = letter().end();
''');
      });
    },
  );

  assistGroup(
    'WrapWithAndTest',
    kind: PetitParserAssistKinds.wrapWithAnd,
    assistGenerator: WrapWithAnd.new,
    defineTests: (assistTest) {
      assistTest('wrapWithAnd', (t) async {
        await t.resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = ^letter();
''');
        await t.assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

final p = letter().and();
''');
      });
    },
  );

  assistGroup(
    'WrapWithNotTest',
    kind: PetitParserAssistKinds.wrapWithNot,
    assistGenerator: WrapWithNot.new,
    defineTests: (assistTest) {
      assistTest('wrapWithNot', (t) async {
        await t.resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = ^letter();
''');
        await t.assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

final p = letter().not();
''');
      });
    },
  );

  assistGroup(
    'WrapWithSkipTest',
    kind: PetitParserAssistKinds.wrapWithSkip,
    assistGenerator: WrapWithSkip.new,
    defineTests: (assistTest) {
      assistTest('wrapWithSkip', (t) async {
        await t.resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = ^letter();
''');
        await t.assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

final p = letter().skip();
''');
      });
    },
  );

  assistGroup(
    'UnwrapCombinatorTest',
    kind: PetitParserAssistKinds.unwrapCombinator,
    assistGenerator: UnwrapCombinator.new,
    defineTests: (assistTest) {
      assistTest('unwrapTrim', (t) async {
        await t.resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = char('a').^trim();
''');
        await t.assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

final p = char('a');
''');
      });

      assistTest('unwrapPreservesParensWhenOuterChained', (t) async {
        await t.resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = (char('a') | char('b')).^trim().end();
''');
        await t.assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

final p = (char('a') | char('b')).end();
''');
      });

      assistTest('unwrapSkip', (t) async {
        await t.resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = digit().^skip(before: char('('), after: char(')'));
''');
        await t.assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

final p = digit();
''');
      });

      assistTest('unwrapNot', (t) async {
        await t.resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = char('a').^not();
''');
        await t.assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

final p = char('a');
''');
      });
    },
  );
}
