// ignore_for_file: non_constant_identifier_names

import 'package:analysis_server_plugin/src/correction/fix_generators.dart'; // ignore: implementation_imports
import 'package:analyzer/error/error.dart';
import 'package:analyzer_plugin/utilities/fixes/fixes.dart';
import 'package:petitparser_tools/src/plugin/fixes/add_end_to_start.dart';
import 'package:petitparser_tools/src/plugin/fixes/add_flatten_message.dart';
import 'package:petitparser_tools/src/plugin/fixes/fix_kinds.dart';
import 'package:petitparser_tools/src/plugin/fixes/replace_map_with_typed_map.dart';
import 'package:petitparser_tools/src/plugin/fixes/replace_ref_with_typed_ref.dart';
import 'package:petitparser_tools/src/plugin/fixes/replace_string_with_char.dart';
import 'package:petitparser_tools/src/plugin/fixes/replace_with_choice_parser.dart';
import 'package:petitparser_tools/src/plugin/fixes/replace_with_string_repeater.dart';
import 'package:petitparser_tools/src/plugin/fixes/replace_with_typed_sequence.dart';
import 'package:petitparser_tools/src/plugin/fixes/wrap_with_ref.dart';
import 'package:petitparser_tools/src/plugin/rules/ast/avoid_single_char_string.dart';
import 'package:petitparser_tools/src/plugin/rules/ast/character_repeater.dart';
import 'package:petitparser_tools/src/plugin/rules/ast/direct_call_in_grammar.dart';
import 'package:petitparser_tools/src/plugin/rules/ast/missing_end_on_start.dart';
import 'package:petitparser_tools/src/plugin/rules/ast/prefer_to_choice_parser.dart';
import 'package:petitparser_tools/src/plugin/rules/ast/prefer_typed_map.dart';
import 'package:petitparser_tools/src/plugin/rules/ast/prefer_typed_ref.dart';
import 'package:petitparser_tools/src/plugin/rules/ast/prefer_typed_sequence.dart';
import 'package:petitparser_tools/src/plugin/rules/ast/unoptimized_flatten.dart';
import 'package:test_reflective_loader/test_reflective_loader.dart';

import '../support/fix_test_base.dart';

void main() {
  defineReflectiveSuite(() {
    defineReflectiveTests(ReplaceWithStringRepeaterFixTest);
    defineReflectiveTests(AddFlattenMessageFixTest);
    defineReflectiveTests(WrapWithRefFixTest);
    defineReflectiveTests(ReplaceRefWithTypedRefFixTest);
    defineReflectiveTests(ReplaceWithTypedSequenceFixTest);
    defineReflectiveTests(ReplaceWithChoiceParserFixTest);
    defineReflectiveTests(ReplaceMapWithTypedMapFixTest);
    defineReflectiveTests(ReplaceStringWithCharFixTest);
    defineReflectiveTests(AddEndToStartFixTest);
  });
}

@reflectiveTest
class ReplaceWithStringRepeaterFixTest extends PetitParserFixTest {
  @override
  LintCode get lintCode => CharacterRepeaterRule.code;
  @override
  ProducerGenerator get fixGenerator => ReplaceWithStringRepeater.new;
  @override
  FixKind get fixKind => PetitParserFixKinds.replaceWithStringRepeater;
  @override
  FixKind get multiFixKind =>
      PetitParserFixKinds.replaceWithStringRepeaterMulti;

  @override
  void setUp() {
    rule = CharacterRepeaterRule();
    super.setUp();
  }

  Future<void> test_plusAndMessageAndRepeatSingleArg() async {
    await assertHasFix(
      r'''
import 'package:petitparser/petitparser.dart';

final p = digit().plus().flatten(message: 'digits');
''',
      r'''
import 'package:petitparser/petitparser.dart';

final p = digit().plusString(message: 'digits');
''',
    );

    await assertHasFix(
      r'''
import 'package:petitparser/petitparser.dart';

final p = digit().repeat(3).flatten();
''',
      r'''
import 'package:petitparser/petitparser.dart';

final p = digit().timesString(3);
''',
    );

    await assertHasFix(
      r'''
import 'package:petitparser/petitparser.dart';

final p = digit().repeat(3, null).flatten();
''',
      r'''
import 'package:petitparser/petitparser.dart';

final p = digit().timesString(3);
''',
    );

    await assertHasFix(
      r'''
import 'package:petitparser/petitparser.dart';

final p = (digit().plus()).flatten();
''',
      r'''
import 'package:petitparser/petitparser.dart';

final p = digit().plusString();
''',
    );
  }

  Future<void> test_fixAllInFile() async {
    await assertHasFixAllInFile(
      r'''
import 'package:petitparser/petitparser.dart';

final p1 = digit().plus().flatten();
final p2 = letter().star().flatten(message: 'letters');
final p3 = anyOf('ab').times(2).flatten();
''',
      r'''
import 'package:petitparser/petitparser.dart';

final p1 = digit().plusString();
final p2 = letter().starString(message: 'letters');
final p3 = anyOf('ab').timesString(2);
''',
    );
  }
}

@reflectiveTest
class AddFlattenMessageFixTest extends PetitParserFixTest {
  @override
  LintCode get lintCode => UnoptimizedFlattenRule.code;
  @override
  ProducerGenerator get fixGenerator => AddFlattenMessage.new;
  @override
  FixKind get fixKind => PetitParserFixKinds.addFlattenMessage;

  @override
  void setUp() {
    rule = UnoptimizedFlattenRule();
    super.setUp();
  }

  Future<void> test_addMessageAndReplaceNullMessage() async {
    await assertHasFix(
      r'''
import 'package:petitparser/petitparser.dart';

final p = digit().plus().flatten();
''',
      r'''
import 'package:petitparser/petitparser.dart';

final p = digit().plus().flatten(message: 'expected');
''',
    );

    await assertHasFix(
      r'''
import 'package:petitparser/petitparser.dart';

final p = digit().plus().flatten(message: null);
''',
      r'''
import 'package:petitparser/petitparser.dart';

final p = digit().plus().flatten(message: 'expected');
''',
    );
  }
}

@reflectiveTest
class WrapWithRefFixTest extends PetitParserFixTest {
  @override
  LintCode get lintCode => DirectCallInGrammarRule.code;
  @override
  ProducerGenerator get fixGenerator => WrapWithRef.new;
  @override
  FixKind get fixKind => PetitParserFixKinds.wrapWithRef;
  @override
  FixKind get multiFixKind => PetitParserFixKinds.wrapWithRefMulti;

  @override
  void setUp() {
    rule = DirectCallInGrammarRule();
    super.setUp();
  }

  Future<void> test_fixAllInFileAndAliasedImport() async {
    await assertHasFixAllInFile(
      r'''
import 'package:petitparser/petitparser.dart' as pp;

class G extends pp.GrammarDefinition<String> {
  @override
  pp.Parser<String> start() => a().end();
  pp.Parser<String> a() => this.tok(pp.char('x'));
  pp.Parser<String> tok(pp.Parser<String> p) => p.trim();
}
''',
      r'''
import 'package:petitparser/petitparser.dart' as pp;

class G extends pp.GrammarDefinition<String> {
  @override
  pp.Parser<String> start() => pp.ref0(a).end();
  pp.Parser<String> a() => pp.ref1(tok, pp.char('x'));
  pp.Parser<String> tok(pp.Parser<String> p) => p.trim();
}
''',
    );
  }

  Future<void> test_shadowedLocalAndGenericTypeArgs() async {
    await assertHasFix(
      r'''
import 'package:petitparser/petitparser.dart';

class G extends GrammarDefinition<String> {
  @override
  Parser<String> start() {
    final tok = char('x');
    return this.tok(tok).end();
  }
  Parser<String> tok(Parser<String> p) => p.trim();
}
''',
      r'''
import 'package:petitparser/petitparser.dart';

class G extends GrammarDefinition<String> {
  @override
  Parser<String> start() {
    final tok = char('x');
    return ref1(this.tok, tok).end();
  }
  Parser<String> tok(Parser<String> p) => p.trim();
}
''',
    );

    await assertHasFix(
      r'''
import 'package:petitparser/petitparser.dart';

class G extends GrammarDefinition<String> {
  @override
  Parser<String> start() => parens<String>(letter()).end();
  Parser<T> parens<T>(Parser<T> p) => p.trim();
}
''',
      r'''
import 'package:petitparser/petitparser.dart';

class G extends GrammarDefinition<String> {
  @override
  Parser<String> start() => ref1(parens<String>, letter()).end();
  Parser<T> parens<T>(Parser<T> p) => p.trim();
}
''',
    );
  }
}

@reflectiveTest
class ReplaceRefWithTypedRefFixTest extends PetitParserFixTest {
  @override
  LintCode get lintCode => PreferTypedRefRule.code;
  @override
  ProducerGenerator get fixGenerator => ReplaceRefWithTypedRef.new;
  @override
  FixKind get fixKind => PetitParserFixKinds.replaceRefWithTypedRef;
  @override
  FixKind get multiFixKind => PetitParserFixKinds.replaceRefWithTypedRefMulti;

  @override
  void setUp() {
    rule = PreferTypedRefRule();
    super.setUp();
  }

  Future<void> test_fixAllInFile() async {
    await assertHasFixAllInFile(
      r'''
import 'package:petitparser/petitparser.dart';

Parser<String> a() => letter();
Parser<String> b(Parser<String> p) => p.trim();
// ignore: deprecated_member_use
final p1 = ref(a);
// ignore: deprecated_member_use
final p2 = ref<String>(b, char('x'));
''',
      r'''
import 'package:petitparser/petitparser.dart';

Parser<String> a() => letter();
Parser<String> b(Parser<String> p) => p.trim();
// ignore: deprecated_member_use
final p1 = ref0(a);
// ignore: deprecated_member_use
final p2 = ref1(b, char('x'));
''',
    );
  }
}

@reflectiveTest
class ReplaceWithTypedSequenceFixTest extends PetitParserFixTest {
  @override
  LintCode get lintCode => PreferTypedSequenceRule.code;
  @override
  ProducerGenerator get fixGenerator => ReplaceWithTypedSequence.new;
  @override
  FixKind get fixKind => PetitParserFixKinds.replaceWithTypedSequence;

  @override
  void setUp() {
    rule = PreferTypedSequenceRule();
    super.setUp();
  }

  Future<void> test_replaceWithSeq3() async {
    await assertHasFix(
      r'''
import 'package:petitparser/petitparser.dart';

final p = [char('a'), char('b'), char('c')].toSequenceParser();
''',
      r'''
import 'package:petitparser/petitparser.dart';

final p = seq3(char('a'), char('b'), char('c'));
''',
    );
  }

  Future<void> test_replaceWithSeq3UpgradesChainedMap() async {
    await assertHasFix(
      r'''
import 'package:petitparser/petitparser.dart';

final p = [char('a'), char('b'), char('c')].toSequenceParser().map((v) => v[1]);
''',
      r'''
import 'package:petitparser/petitparser.dart';

final p = seq3(char('a'), char('b'), char('c')).map3((_, v1, _) => v1);
''',
    );
  }

  Future<void> test_replaceAmpersandChainWithSeq3() async {
    await assertHasFix(
      r'''
import 'package:petitparser/petitparser.dart';

final p = char('a') & char('b') & char('c');
''',
      r'''
import 'package:petitparser/petitparser.dart';

final p = seq3(char('a'), char('b'), char('c'));
''',
    );
  }

  Future<void> test_replaceAmpersandChainUpgradesChainedMap() async {
    await assertHasFix(
      r'''
import 'package:petitparser/petitparser.dart';

final p = (char('a') & char('b')).map((v) => '${v[0]}${v[1]}');
''',
      r'''
import 'package:petitparser/petitparser.dart';

final p = seq2(char('a'), char('b')).map2((v0, v1) => '${v0}${v1}');
''',
    );
  }

  Future<void> test_replaceParenthesizedAmpersandChainUnwrapsParens() async {
    await assertHasFix(
      r'''
import 'package:petitparser/petitparser.dart';

final p = (char('a') & char('b')).trim();
''',
      r'''
import 'package:petitparser/petitparser.dart';

final p = seq2(char('a'), char('b')).trim();
''',
    );
  }

  Future<void> test_replaceAmpersandChainWithPrefixedImport() async {
    await assertHasFix(
      r'''
import 'package:petitparser/petitparser.dart' as pp;

final p = pp.char('a') & pp.char('b');
''',
      r'''
import 'package:petitparser/petitparser.dart' as pp;

final p = pp.seq2(pp.char('a'), pp.char('b'));
''',
    );
  }
}

@reflectiveTest
class ReplaceWithChoiceParserFixTest extends PetitParserFixTest {
  @override
  LintCode get lintCode => PreferToChoiceParserRule.code;
  @override
  ProducerGenerator get fixGenerator => ReplaceWithChoiceParser.new;
  @override
  FixKind get fixKind => PetitParserFixKinds.replaceWithChoiceParser;

  @override
  void setUp() {
    rule = PreferToChoiceParserRule();
    super.setUp();
  }

  Future<void> test_replacePipeChainWithChoiceParser() async {
    await assertHasFix(
      r'''
import 'package:petitparser/petitparser.dart';

final p = char('a') | char('b') | char('c');
''',
      r'''
import 'package:petitparser/petitparser.dart';

final p = [char('a'), char('b'), char('c')].toChoiceParser();
''',
    );
  }

  Future<void> test_replaceParenthesizedPipeChainUnwrapsParens() async {
    await assertHasFix(
      r'''
import 'package:petitparser/petitparser.dart';

final p = (char('a') | char('b')).trim();
''',
      r'''
import 'package:petitparser/petitparser.dart';

final p = [char('a'), char('b')].toChoiceParser().trim();
''',
    );
  }
}

@reflectiveTest
class ReplaceMapWithTypedMapFixTest extends PetitParserFixTest {
  @override
  LintCode get lintCode => PreferTypedMapRule.code;
  @override
  ProducerGenerator get fixGenerator => ReplaceMapWithTypedMap.new;
  @override
  FixKind get fixKind => PetitParserFixKinds.replaceMapWithTypedMap;

  @override
  void setUp() {
    rule = PreferTypedMapRule();
    super.setUp();
  }

  Future<void> test_replaceSeq2Map() async {
    await assertHasFix(
      r'''
import 'package:petitparser/petitparser.dart';

final p = seq2(char('a'), char('b')).map((x) => x.$1 + x.$2);
''',
      r'''
import 'package:petitparser/petitparser.dart';

final p = seq2(char('a'), char('b')).map2((x1, x2) => x1 + x2);
''',
    );
  }

  Future<void> test_replaceSeq3MapWithWildcards() async {
    await assertHasFix(
      r'''
import 'package:petitparser/petitparser.dart';

final p = seq3(char('('), digit(), char(')')).map((x) => x.$2);
''',
      r'''
import 'package:petitparser/petitparser.dart';

final p = seq3(char('('), digit(), char(')')).map3((_, x2, _) => x2);
''',
    );
  }

  Future<void> test_preservesTypeArgsSideEffectsAndParenthesizedAccess() async {
    await assertHasFix(
      r'''
import 'package:petitparser/petitparser.dart';

final p = seq2(char('a'), char('b')).map<String>(
  (x) => (x).$1 + x.$2,
  hasSideEffects: true,
);
''',
      r'''
import 'package:petitparser/petitparser.dart';

final p = seq2(char('a'), char('b')).map2<String>((x1, x2) => x1 + x2, hasSideEffects: true);
''',
    );
  }

  Future<void> test_blockBodyAndCollisionAvoidance() async {
    await assertHasFix(
      r'''
import 'package:petitparser/petitparser.dart';

final p = seq2(char('a'), char('b')).map((x) {
  final x1 = 'prefix';
  return x1 + x.$1;
});
''',
      r'''
import 'package:petitparser/petitparser.dart';

final p = seq2(char('a'), char('b')).map2((x1_, _) {
  final x1 = 'prefix';
  return x1 + x1_;
});
''',
    );
  }
}

@reflectiveTest
class ReplaceStringWithCharFixTest extends PetitParserFixTest {
  @override
  LintCode get lintCode => AvoidSingleCharStringRule.code;
  @override
  ProducerGenerator get fixGenerator => ReplaceStringWithChar.new;
  @override
  FixKind get fixKind => PetitParserFixKinds.replaceStringWithChar;
  @override
  FixKind get multiFixKind => PetitParserFixKinds.replaceStringWithCharMulti;

  @override
  void setUp() {
    rule = AvoidSingleCharStringRule();
    super.setUp();
  }

  Future<void> test_fixAllInFileIncludingAstralUnicode() async {
    await assertHasFixAllInFile(
      r'''
import 'package:petitparser/petitparser.dart';

final p1 = string('a', ignoreCase: true);
final p2 = string('😀');
''',
      r'''
import 'package:petitparser/petitparser.dart';

final p1 = char('a', ignoreCase: true);
final p2 = char('😀', unicode: true);
''',
    );
  }
}

@reflectiveTest
class AddEndToStartFixTest extends PetitParserFixTest {
  @override
  LintCode get lintCode => MissingEndOnStartRule.code;
  @override
  ProducerGenerator get fixGenerator => AddEndToStart.new;
  @override
  FixKind get fixKind => PetitParserFixKinds.addEndToStart;

  @override
  void setUp() {
    rule = MissingEndOnStartRule();
    super.setUp();
  }

  Future<void> test_expressionBodyAndBinaryNeedsParens() async {
    await assertHasFix(
      r'''
import 'package:petitparser/petitparser.dart';

class G extends GrammarDefinition<Object?> {
  @override
  Parser<Object?> start() => char('a') | char('b');
}
''',
      r'''
import 'package:petitparser/petitparser.dart';

class G extends GrammarDefinition<Object?> {
  @override
  Parser<Object?> start() => (char('a') | char('b')).end();
}
''',
    );
  }

  Future<void> test_blockBodyWithMultipleReturns() async {
    await assertHasFix(
      r'''
import 'package:petitparser/petitparser.dart';

class G extends GrammarDefinition<String> {
  G(this.flag);
  final bool flag;
  @override
  Parser<String> start() {
    if (flag) {
      return char('a');
    }
    return char('b').end();
  }
}
''',
      r'''
import 'package:petitparser/petitparser.dart';

class G extends GrammarDefinition<String> {
  G(this.flag);
  final bool flag;
  @override
  Parser<String> start() {
    if (flag) {
      return char('a').end();
    }
    return char('b').end();
  }
}
''',
    );
  }
}
