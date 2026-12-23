// ignore_for_file: non_constant_identifier_names

import 'package:analysis_server_plugin/src/correction/fix_generators.dart'; // ignore: implementation_imports
import 'package:analyzer_plugin/utilities/assist/assist.dart';
import 'package:petitparser_tools/src/plugin/assists/assist_kinds.dart';
import 'package:petitparser_tools/src/plugin/assists/convert_choice_style.dart';
import 'package:petitparser_tools/src/plugin/assists/convert_sequence_style.dart';
import 'package:petitparser_tools/src/plugin/assists/convert_string_repeater.dart';
import 'package:petitparser_tools/src/plugin/assists/wrap_unwrap_combinator.dart';
import 'package:test_reflective_loader/test_reflective_loader.dart';

import '../support/assist_test_base.dart';

void main() {
  defineReflectiveSuite(() {
    defineReflectiveTests(ConvertListSequenceToTypedSequenceTest);
    defineReflectiveTests(ConvertTypedSequenceToListSequenceTest);
    defineReflectiveTests(ConvertMapToTypedMapTest);
    defineReflectiveTests(ConvertAmpersandToTypedSequenceTest);
    defineReflectiveTests(ConvertTypedSequenceToAmpersandTest);
    defineReflectiveTests(ConvertPipeChoiceToListChoiceTest);
    defineReflectiveTests(ConvertListChoiceToPipeChoiceTest);
    defineReflectiveTests(ConvertCharacterRepeaterToStringTest);
    defineReflectiveTests(ConvertStringRepeaterToFlattenTest);
    defineReflectiveTests(WrapWithTrimTest);
    defineReflectiveTests(WrapWithFlattenTest);
    defineReflectiveTests(WrapWithTokenTest);
    defineReflectiveTests(WrapWithOptionalTest);
    defineReflectiveTests(WrapWithStarTest);
    defineReflectiveTests(WrapWithPlusTest);
    defineReflectiveTests(WrapWithEndTest);
    defineReflectiveTests(WrapWithAndTest);
    defineReflectiveTests(WrapWithNotTest);
    defineReflectiveTests(WrapWithSkipTest);
    defineReflectiveTests(UnwrapCombinatorTest);
  });
}

@reflectiveTest
class ConvertMapToTypedMapTest extends PetitParserAssistTest {
  @override
  AssistKind get kind => PetitParserAssistKinds.convertMapToTypedMap;
  @override
  ProducerGenerator get assistGenerator => ConvertMapToTypedMap.new;

  Future<void> test_convertSeq2Map() async {
    await resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = seq2(char('a'), char('b')).^map((x) => x.$1);
''');
    await assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

final p = seq2(char('a'), char('b')).map2((x1, _) => x1);
''');
  }

  Future<void> test_noAssistWhenRecordUsedWhole() async {
    await resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

String useRecord((String, String) r) => r.$1;
final p = seq2(char('a'), char('b')).^map((x) => useRecord(x));
''');
    await assertNoAssist();
  }
}

@reflectiveTest
class ConvertListSequenceToTypedSequenceTest extends PetitParserAssistTest {
  @override
  AssistKind get kind => PetitParserAssistKinds.convertListToTypedSequence;
  @override
  ProducerGenerator get assistGenerator =>
      ConvertListSequenceToTypedSequence.new;

  Future<void> test_convertListToSeq2() async {
    await resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = [char('a'), char('b')].^toSequenceParser();
''');
    await assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

final p = seq2(char('a'), char('b'));
''');
  }

  Future<void> test_upgradesChainedMapToMap3WithWildcardAndSideEffects() async {
    await resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = [char('a'), char('b'), char('c')].^toSequenceParser().map(
  (v) => '${v[0]}:${v[2]}',
  hasSideEffects: true,
);
''');
    await assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

final p = seq3(char('a'), char('b'), char('c')).map3((v0, _, v2) => '${v0}:${v2}', hasSideEffects: true);
''');
  }

  Future<void> test_avoidsParameterNameCollisionInMapUpgrade() async {
    await resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

String fmt(String v0, String b) => '$v0$b';
final p = [char('a'), char('b')].^toSequenceParser().map((v) {
  final v0 = 'prefix';
  return fmt(v0, '${v[0]}${v[1]}');
});
''');
    await assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

String fmt(String v0, String b) => '$v0$b';
final p = seq2(char('a'), char('b')).map2((v0_, v1) {
  final v0 = 'prefix';
  return fmt(v0, '${v0_}${v1}');
});
''');
  }

  Future<void> test_leavesComplexMapUntouchedWhenListUsedDirectly() async {
    await resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = [char('a'), char('b')].^toSequenceParser().map((v) => v.length);
''');
    await assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

final p = seq2(char('a'), char('b')).map((v) => v.length);
''');
  }
}

@reflectiveTest
class ConvertTypedSequenceToListSequenceTest extends PetitParserAssistTest {
  @override
  AssistKind get kind => PetitParserAssistKinds.convertTypedSequenceToList;
  @override
  ProducerGenerator get assistGenerator =>
      ConvertTypedSequenceToListSequence.new;

  Future<void> test_convertSeq2ToList() async {
    await resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = ^seq2(char('a'), char('b'));
''');
    await assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

final p = [char('a'), char('b')].toSequenceParser();
''');
  }
}

@reflectiveTest
class ConvertAmpersandToTypedSequenceTest extends PetitParserAssistTest {
  @override
  AssistKind get kind => PetitParserAssistKinds.convertAmpersandToTypedSequence;
  @override
  ProducerGenerator get assistGenerator => ConvertAmpersandToTypedSequence.new;

  Future<void> test_convertChainToSeq3() async {
    await resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = char('a') ^& char('b') & char('c');
''');
    await assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

final p = seq3(char('a'), char('b'), char('c'));
''');
  }

  Future<void> test_upgradesParenthesizedAmpersandMapToMap2() async {
    await resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = (char('a') ^& char('b')).map((v) => [v[0], v[1]]);
''');
    await assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

final p = seq2(char('a'), char('b')).map2((v0, v1) => [v0, v1]);
''');
  }
}

@reflectiveTest
class ConvertTypedSequenceToAmpersandTest extends PetitParserAssistTest {
  @override
  AssistKind get kind => PetitParserAssistKinds.convertTypedSequenceToAmpersand;
  @override
  ProducerGenerator get assistGenerator => ConvertTypedSequenceToAmpersand.new;

  Future<void> test_convertSeq2ToAmpersand() async {
    await resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = ^seq2(char('a'), char('b'));
''');
    await assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

final p = char('a') & char('b');
''');
  }

  Future<void> test_preservesOuterParensWhenChained() async {
    await resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = ^seq2(char('a'), char('b')).trim();
''');
    await assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

final p = (char('a') & char('b')).trim();
''');
  }
}

@reflectiveTest
class ConvertPipeChoiceToListChoiceTest extends PetitParserAssistTest {
  @override
  AssistKind get kind => PetitParserAssistKinds.convertPipeToListChoice;
  @override
  ProducerGenerator get assistGenerator => ConvertPipeChoiceToListChoice.new;

  Future<void> test_convertPipeChainToListChoice() async {
    await resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = char('a') ^| char('b') | char('c');
''');
    await assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

final p = [char('a'), char('b'), char('c')].toChoiceParser();
''');
  }
}

@reflectiveTest
class ConvertListChoiceToPipeChoiceTest extends PetitParserAssistTest {
  @override
  AssistKind get kind => PetitParserAssistKinds.convertListToPipeChoice;
  @override
  ProducerGenerator get assistGenerator => ConvertListChoiceToPipeChoice.new;

  Future<void> test_convertListChoiceToPipe() async {
    await resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = [char('a'), char('b')].^toChoiceParser();
''');
    await assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

final p = char('a') | char('b');
''');
  }

  Future<void> test_noAssistWhenFailureJoinerSpecified() async {
    await resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = [char('a'), char('b')].^toChoiceParser(failureJoiner: selectFarthest);
''');
    await assertNoAssist();
  }

  Future<void> test_preservesOuterParensInsideAmpersand() async {
    await resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = char('x') & [char('a'), char('b')].^toChoiceParser();
''');
    await assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

final p = char('x') & (char('a') | char('b'));
''');
  }
}

@reflectiveTest
class ConvertCharacterRepeaterToStringTest extends PetitParserAssistTest {
  @override
  AssistKind get kind => PetitParserAssistKinds.convertRepeaterToStringRepeater;
  @override
  ProducerGenerator get assistGenerator => ConvertCharacterRepeaterToString.new;

  Future<void> test_convertPlusFlattenToPlusString() async {
    await resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = digit().plus().^flatten(message: 'digits');
''');
    await assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

final p = digit().plusString(message: 'digits');
''');
  }

  Future<void> test_convertParenthesizedPlusFlatten() async {
    await resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = (digit().plus()).^flatten();
''');
    await assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

final p = digit().plusString();
''');
  }
}

@reflectiveTest
class ConvertStringRepeaterToFlattenTest extends PetitParserAssistTest {
  @override
  AssistKind get kind => PetitParserAssistKinds.convertStringRepeaterToFlatten;
  @override
  ProducerGenerator get assistGenerator => ConvertStringRepeaterToFlatten.new;

  Future<void> test_convertPlusStringToPlusFlatten() async {
    await resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = digit().^plusString(message: 'digits');
''');
    await assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

final p = digit().plus().flatten(message: 'digits');
''');
  }
}

@reflectiveTest
class WrapWithTrimTest extends PetitParserAssistTest {
  @override
  AssistKind get kind => PetitParserAssistKinds.wrapWithTrim;
  @override
  ProducerGenerator get assistGenerator => WrapWithTrim.new;

  Future<void> test_wrapParserWithTrim() async {
    await resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = ^char('a');
''');
    await assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

final p = char('a').trim();
''');
  }

  Future<void> test_noAssistOnNonParserString() async {
    await resolveTestCode(r'''
final s = ^'hello';
''');
    await assertNoAssist();
  }
}

@reflectiveTest
class WrapWithFlattenTest extends PetitParserAssistTest {
  @override
  AssistKind get kind => PetitParserAssistKinds.wrapWithFlatten;
  @override
  ProducerGenerator get assistGenerator => WrapWithFlatten.new;

  Future<void> test_wrapWithFlatten() async {
    await resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = ^digit().plus();
''');
    await assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

final p = digit().flatten().plus();
''');
  }
}

@reflectiveTest
class WrapWithTokenTest extends PetitParserAssistTest {
  @override
  AssistKind get kind => PetitParserAssistKinds.wrapWithToken;
  @override
  ProducerGenerator get assistGenerator => WrapWithToken.new;

  Future<void> test_wrapWithToken() async {
    await resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = ^letter();
''');
    await assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

final p = letter().token();
''');
  }
}

@reflectiveTest
class WrapWithOptionalTest extends PetitParserAssistTest {
  @override
  AssistKind get kind => PetitParserAssistKinds.wrapWithOptional;
  @override
  ProducerGenerator get assistGenerator => WrapWithOptional.new;

  Future<void> test_wrapBinaryWithOptional() async {
    await resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = char('a') ^| char('b');
''');
    await assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

final p = (char('a') | char('b')).optional();
''');
  }
}

@reflectiveTest
class WrapWithStarTest extends PetitParserAssistTest {
  @override
  AssistKind get kind => PetitParserAssistKinds.wrapWithStar;
  @override
  ProducerGenerator get assistGenerator => WrapWithStar.new;

  Future<void> test_wrapWithStar() async {
    await resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = ^letter();
''');
    await assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

final p = letter().star();
''');
  }
}

@reflectiveTest
class WrapWithPlusTest extends PetitParserAssistTest {
  @override
  AssistKind get kind => PetitParserAssistKinds.wrapWithPlus;
  @override
  ProducerGenerator get assistGenerator => WrapWithPlus.new;

  Future<void> test_wrapWithPlus() async {
    await resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = ^digit();
''');
    await assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

final p = digit().plus();
''');
  }
}

@reflectiveTest
class WrapWithEndTest extends PetitParserAssistTest {
  @override
  AssistKind get kind => PetitParserAssistKinds.wrapWithEnd;
  @override
  ProducerGenerator get assistGenerator => WrapWithEnd.new;

  Future<void> test_wrapWithEnd() async {
    await resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = ^letter();
''');
    await assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

final p = letter().end();
''');
  }
}

@reflectiveTest
class WrapWithAndTest extends PetitParserAssistTest {
  @override
  AssistKind get kind => PetitParserAssistKinds.wrapWithAnd;
  @override
  ProducerGenerator get assistGenerator => WrapWithAnd.new;

  Future<void> test_wrapWithAnd() async {
    await resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = ^letter();
''');
    await assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

final p = letter().and();
''');
  }
}

@reflectiveTest
class WrapWithNotTest extends PetitParserAssistTest {
  @override
  AssistKind get kind => PetitParserAssistKinds.wrapWithNot;
  @override
  ProducerGenerator get assistGenerator => WrapWithNot.new;

  Future<void> test_wrapWithNot() async {
    await resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = ^letter();
''');
    await assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

final p = letter().not();
''');
  }
}

@reflectiveTest
class WrapWithSkipTest extends PetitParserAssistTest {
  @override
  AssistKind get kind => PetitParserAssistKinds.wrapWithSkip;
  @override
  ProducerGenerator get assistGenerator => WrapWithSkip.new;

  Future<void> test_wrapWithSkip() async {
    await resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = ^letter();
''');
    await assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

final p = letter().skip();
''');
  }
}

@reflectiveTest
class UnwrapCombinatorTest extends PetitParserAssistTest {
  @override
  AssistKind get kind => PetitParserAssistKinds.unwrapCombinator;
  @override
  ProducerGenerator get assistGenerator => UnwrapCombinator.new;

  Future<void> test_unwrapTrim() async {
    await resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = char('a').^trim();
''');
    await assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

final p = char('a');
''');
  }

  Future<void> test_unwrapPreservesParensWhenOuterChained() async {
    await resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = (char('a') | char('b')).^trim().end();
''');
    await assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

final p = (char('a') | char('b')).end();
''');
  }

  Future<void> test_unwrapSkip() async {
    await resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = digit().^skip(before: char('('), after: char(')'));
''');
    await assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

final p = digit();
''');
  }

  Future<void> test_unwrapNot() async {
    await resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = char('a').^not();
''');
    await assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

final p = char('a');
''');
  }
}
