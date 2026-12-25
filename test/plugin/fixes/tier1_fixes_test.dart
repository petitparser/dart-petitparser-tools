// ignore: implementation_imports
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
import 'package:petitparser_tools/src/plugin/rules/ast/prefer_to_choice_parser.dart';
import 'package:petitparser_tools/src/plugin/rules/ast/prefer_typed_map.dart';
import 'package:petitparser_tools/src/plugin/rules/ast/prefer_typed_ref.dart';
import 'package:petitparser_tools/src/plugin/rules/ast/prefer_typed_sequence.dart';
import 'package:petitparser_tools/src/plugin/rules/ast/unoptimized_flatten.dart';

import '../support/fix_test_base.dart';

void main() {
  fixGroup(
    'ReplaceWithStringRepeaterFixTest',
    createRule: CharacterRepeaterRule.new,
    lintCode: CharacterRepeaterRule.code,
    fixGenerator: ReplaceWithStringRepeater.new,
    fixKind: PetitParserFixKinds.replaceWithStringRepeater,
    multiFixKind: PetitParserFixKinds.replaceWithStringRepeaterMulti,
    defineTests: (fixTest) {
      fixTest('plusAndMessageAndRepeatSingleArg', (t) async {
        await t.assertHasFix(
          r'''
import 'package:petitparser/petitparser.dart';

final p = digit().plus().flatten(message: 'digits');
''',
          r'''
import 'package:petitparser/petitparser.dart';

final p = digit().plusString(message: 'digits');
''',
        );

        await t.assertHasFix(
          r'''
import 'package:petitparser/petitparser.dart';

final p = digit().repeat(3).flatten();
''',
          r'''
import 'package:petitparser/petitparser.dart';

final p = digit().timesString(3);
''',
        );

        await t.assertHasFix(
          r'''
import 'package:petitparser/petitparser.dart';

final p = digit().repeat(3, null).flatten();
''',
          r'''
import 'package:petitparser/petitparser.dart';

final p = digit().timesString(3);
''',
        );

        await t.assertHasFix(
          r'''
import 'package:petitparser/petitparser.dart';

final p = (digit().plus()).flatten();
''',
          r'''
import 'package:petitparser/petitparser.dart';

final p = digit().plusString();
''',
        );
      });

      fixTest('fixAllInFile', (t) async {
        await t.assertHasFixAllInFile(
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
      });
    },
  );

  fixGroup(
    'AddFlattenMessageFixTest',
    createRule: UnoptimizedFlattenRule.new,
    lintCode: UnoptimizedFlattenRule.code,
    fixGenerator: AddFlattenMessage.new,
    fixKind: PetitParserFixKinds.addFlattenMessage,
    defineTests: (fixTest) {
      fixTest('addMessageAndReplaceNullMessage', (t) async {
        await t.assertHasFix(
          r'''
import 'package:petitparser/petitparser.dart';

final p = seq2(char('a'), char('b')).flatten();
''',
          r'''
import 'package:petitparser/petitparser.dart';

final p = seq2(char('a'), char('b')).flatten(message: 'expected');
''',
        );

        await t.assertHasFix(
          r'''
import 'package:petitparser/petitparser.dart';

final p = seq2(char('a'), char('b')).flatten(message: null);
''',
          r'''
import 'package:petitparser/petitparser.dart';

final p = seq2(char('a'), char('b')).flatten(message: 'expected');
''',
        );
      });
    },
  );

  fixGroup(
    'WrapWithRefFixTest',
    createRule: DirectCallInGrammarRule.new,
    lintCode: DirectCallInGrammarRule.code,
    fixGenerator: WrapWithRef.new,
    fixKind: PetitParserFixKinds.wrapWithRef,
    multiFixKind: PetitParserFixKinds.wrapWithRefMulti,
    defineTests: (fixTest) {
      fixTest('fixAllInFileAndAliasedImport', (t) async {
        await t.assertHasFixAllInFile(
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
      });

      fixTest('shadowedLocalAndGenericTypeArgs', (t) async {
        await t.assertHasFix(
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

        await t.assertHasFix(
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
      });
    },
  );

  fixGroup(
    'ReplaceRefWithTypedRefFixTest',
    createRule: PreferTypedRefRule.new,
    lintCode: PreferTypedRefRule.code,
    fixGenerator: ReplaceRefWithTypedRef.new,
    fixKind: PetitParserFixKinds.replaceRefWithTypedRef,
    multiFixKind: PetitParserFixKinds.replaceRefWithTypedRefMulti,
    defineTests: (fixTest) {
      fixTest('fixAllInFile', (t) async {
        await t.assertHasFixAllInFile(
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
      });
    },
  );

  fixGroup(
    'ReplaceWithTypedSequenceFixTest',
    createRule: PreferTypedSequenceRule.new,
    lintCode: PreferTypedSequenceRule.code,
    fixGenerator: ReplaceWithTypedSequence.new,
    fixKind: PetitParserFixKinds.replaceWithTypedSequence,
    multiFixKind: PetitParserFixKinds.replaceWithTypedSequenceMulti,
    defineTests: (fixTest) {
      fixTest('replaceWithSeq3', (t) async {
        await t.assertHasFix(
          r'''
import 'package:petitparser/petitparser.dart';

final p = [char('a'), char('b'), char('c')].toSequenceParser();
''',
          r'''
import 'package:petitparser/petitparser.dart';

final p = seq3(char('a'), char('b'), char('c'));
''',
        );
      });

      fixTest('replaceWithSeq3UpgradesChainedMap', (t) async {
        await t.assertHasFix(
          r'''
import 'package:petitparser/petitparser.dart';

final p = [char('a'), char('b'), char('c')].toSequenceParser().map((v) => v[1]);
''',
          r'''
import 'package:petitparser/petitparser.dart';

final p = seq3(char('a'), char('b'), char('c')).map3((_, v1, _) => v1);
''',
        );
      });

      fixTest('replaceAmpersandChainWithSeq3', (t) async {
        await t.assertHasFix(
          r'''
import 'package:petitparser/petitparser.dart';

final p = char('a') & char('b') & char('c');
''',
          r'''
import 'package:petitparser/petitparser.dart';

final p = seq3(char('a'), char('b'), char('c'));
''',
        );
      });

      fixTest('replaceAmpersandChainUpgradesChainedMap', (t) async {
        await t.assertHasFix(
          r'''
import 'package:petitparser/petitparser.dart';

final p = (char('a') & char('b')).map((v) => '${v[0]}${v[1]}');
''',
          r'''
import 'package:petitparser/petitparser.dart';

final p = seq2(char('a'), char('b')).map2((v0, v1) => '${v0}${v1}');
''',
        );
      });

      fixTest('replaceParenthesizedAmpersandChainUnwrapsParens', (t) async {
        await t.assertHasFix(
          r'''
import 'package:petitparser/petitparser.dart';

final p = (char('a') & char('b')).trim();
''',
          r'''
import 'package:petitparser/petitparser.dart';

final p = seq2(char('a'), char('b')).trim();
''',
        );
      });

      fixTest('replaceAmpersandChainWithPrefixedImport', (t) async {
        await t.assertHasFix(
          r'''
import 'package:petitparser/petitparser.dart' as pp;

final p = pp.char('a') & pp.char('b');
''',
          r'''
import 'package:petitparser/petitparser.dart' as pp;

final p = pp.seq2(pp.char('a'), pp.char('b'));
''',
        );
      });

      fixTest('fixAllInFile', (t) async {
        await t.assertHasFixAllInFile(
          r'''
import 'package:petitparser/petitparser.dart';

final p1 = [char('a'), char('b')].toSequenceParser();
final p2 = char('x') & char('y') & char('z');
final p3 = [char('('), digit(), char(')')].toSequenceParser().map((v) => v[1]);
''',
          r'''
import 'package:petitparser/petitparser.dart';

final p1 = seq2(char('a'), char('b'));
final p2 = seq3(char('x'), char('y'), char('z'));
final p3 = seq3(char('('), digit(), char(')')).map3((_, v1, _) => v1);
''',
        );
      });
    },
  );

  fixGroup(
    'ReplaceWithChoiceParserFixTest',
    createRule: PreferToChoiceParserRule.new,
    lintCode: PreferToChoiceParserRule.code,
    fixGenerator: ReplaceWithChoiceParser.new,
    fixKind: PetitParserFixKinds.replaceWithChoiceParser,
    multiFixKind: PetitParserFixKinds.replaceWithChoiceParserMulti,
    defineTests: (fixTest) {
      fixTest('replacePipeChainWithChoiceParser', (t) async {
        await t.assertHasFix(
          r'''
import 'package:petitparser/petitparser.dart';

final p = char('a') | char('b') | char('c');
''',
          r'''
import 'package:petitparser/petitparser.dart';

final p = [char('a'), char('b'), char('c')].toChoiceParser();
''',
        );
      });

      fixTest('replaceParenthesizedPipeChainUnwrapsParens', (t) async {
        await t.assertHasFix(
          r'''
import 'package:petitparser/petitparser.dart';

final p = (char('a') | char('b')).trim();
''',
          r'''
import 'package:petitparser/petitparser.dart';

final p = [char('a'), char('b')].toChoiceParser().trim();
''',
        );
      });

      fixTest('fixAllInFile', (t) async {
        await t.assertHasFixAllInFile(
          r'''
import 'package:petitparser/petitparser.dart';

final p1 = char('a') | char('b') | char('c');
final p2 = (char('x') | char('y')).trim();
''',
          r'''
import 'package:petitparser/petitparser.dart';

final p1 = [char('a'), char('b'), char('c')].toChoiceParser();
final p2 = [char('x'), char('y')].toChoiceParser().trim();
''',
        );
      });
    },
  );

  fixGroup(
    'ReplaceMapWithTypedMapFixTest',
    createRule: PreferTypedMapRule.new,
    lintCode: PreferTypedMapRule.code,
    fixGenerator: ReplaceMapWithTypedMap.new,
    fixKind: PetitParserFixKinds.replaceMapWithTypedMap,
    multiFixKind: PetitParserFixKinds.replaceMapWithTypedMapMulti,
    defineTests: (fixTest) {
      fixTest('replaceSeq2Map', (t) async {
        await t.assertHasFix(
          r'''
import 'package:petitparser/petitparser.dart';

final p = seq2(char('a'), char('b')).map((x) => x.$1 + x.$2);
''',
          r'''
import 'package:petitparser/petitparser.dart';

final p = seq2(char('a'), char('b')).map2((x1, x2) => x1 + x2);
''',
        );
      });

      fixTest('replaceSeq3MapWithWildcards', (t) async {
        await t.assertHasFix(
          r'''
import 'package:petitparser/petitparser.dart';

final p = seq3(char('('), digit(), char(')')).map((x) => x.$2);
''',
          r'''
import 'package:petitparser/petitparser.dart';

final p = seq3(char('('), digit(), char(')')).map3((_, x2, _) => x2);
''',
        );
      });

      fixTest('preservesTypeArgsSideEffectsAndParenthesizedAccess', (t) async {
        await t.assertHasFix(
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
      });

      fixTest('blockBodyAndCollisionAvoidance', (t) async {
        await t.assertHasFix(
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
      });

      fixTest('fixAllInFile', (t) async {
        await t.assertHasFixAllInFile(
          r'''
import 'package:petitparser/petitparser.dart';

final p1 = seq2(char('a'), char('b')).map((x) => x.$1 + x.$2);
final p2 = seq3(char('('), digit(), char(')')).map((x) => x.$2);
''',
          r'''
import 'package:petitparser/petitparser.dart';

final p1 = seq2(char('a'), char('b')).map2((x1, x2) => x1 + x2);
final p2 = seq3(char('('), digit(), char(')')).map3((_, x2, _) => x2);
''',
        );
      });
    },
  );

  fixGroup(
    'ReplaceStringWithCharFixTest',
    createRule: AvoidSingleCharStringRule.new,
    lintCode: AvoidSingleCharStringRule.code,
    fixGenerator: ReplaceStringWithChar.new,
    fixKind: PetitParserFixKinds.replaceStringWithChar,
    multiFixKind: PetitParserFixKinds.replaceStringWithCharMulti,
    defineTests: (fixTest) {
      fixTest('fixAllInFileIncludingAstralUnicode', (t) async {
        await t.assertHasFixAllInFile(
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
      });
    },
  );
}
