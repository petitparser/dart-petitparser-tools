// ignore: implementation_imports
import 'package:petitparser_tools/src/plugin/assists/assist_kinds.dart';
import 'package:petitparser_tools/src/plugin/assists/extract_parser.dart';
import 'package:petitparser_tools/src/plugin/assists/inline_parser.dart';
import 'package:petitparser_tools/src/plugin/assists/move_choice_branch.dart';
import 'package:petitparser_tools/src/plugin/assists/wrap_in_grammar_definition.dart';

import '../support/assist_test_base.dart';

void main() {
  assistGroup(
    'ExtractParserAssistTest',
    kind: PetitParserAssistKinds.extractParser,
    assistGenerator: ExtractParserAssist.new,
    defineTests: (assistTest) {
      assistTest('extractsZeroArgExpressionIntoSiblingMethod', (t) async {
        await t.resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

class G extends GrammarDefinition<Object?> {
  @override
  Parser<Object?> start() => seq2(char('a'), [!digit().plusString()!]).end();
}
''');
        await t.assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

class G extends GrammarDefinition<Object?> {
  @override
  Parser<Object?> start() => seq2(char('a'), ref0(newRule)).end();

  Parser<String> newRule() => digit().plusString();
}
''');
      });

      assistTest('extractsWithCapturedParametersAndAutoRef2', (t) async {
        await t.resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

class G extends GrammarDefinition<Object?> {
  @override
  Parser<Object?> start() => ref2(pair, char('('), char(')')).end();

  Parser<Object?> pair(Parser<String> open, Parser<String> close) =>
      [!seq3(open, digit().plusString(), close)!];

  Parser<String> newRule() => char('x');
}
''');
        await t.assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

class G extends GrammarDefinition<Object?> {
  @override
  Parser<Object?> start() => ref2(pair, char('('), char(')')).end();

  Parser<Object?> pair(Parser<String> open, Parser<String> close) =>
      ref2(newRule2, open, close);

  Parser<(String, String, String)> newRule2(Parser<String> open, Parser<String> close) => seq3(open, digit().plusString(), close);

  Parser<String> newRule() => char('x');
}
''');
      });

      assistTest('worksInsideGrammarMixin', (t) async {
        await t.resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

mixin M on GrammarDefinition<String> {
  Parser<String> item() => [!letter().plusString()!];
}
''');
        await t.assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

mixin M on GrammarDefinition<String> {
  Parser<String> item() => ref0(newRule);

  Parser<String> newRule() => letter().plusString();
}
''');
      });

      assistTest('notOfferedInPlainClass', (t) async {
        await t.resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

class Plain {
  Parser<String> item() => [!letter().plusString()!];
}
''');
        await t.assertNoAssist();
      });

      assistTest('extractsWithAliasedImportAndIgnoresLocalPatternVariables', (
        t,
      ) async {
        await t.resolveTestCode(r'''
import 'package:petitparser/petitparser.dart' as pp;

class G extends pp.GrammarDefinition<Object?> {
  @override
  pp.Parser<Object?> start() {
    final open = pp.char('(');
    return [!pp.seq2(open, pp.digit()).map((r) { final (a, b) = r; return '$a$b'; })!].end();
  }
}
''');
        await t.assertHasAssist(r'''
import 'package:petitparser/petitparser.dart' as pp;

class G extends pp.GrammarDefinition<Object?> {
  @override
  pp.Parser<Object?> start() {
    final open = pp.char('(');
    return pp.ref1(newRule, open).end();
  }

  pp.Parser<String> newRule(pp.Parser<String> open) => pp.seq2(open, pp.digit()).map((r) { final (a, b) = r; return '$a$b'; });
}
''');
      });
    },
  );

  assistGroup(
    'InlineParserAssistTest',
    kind: PetitParserAssistKinds.inlineParser,
    assistGenerator: InlineParserAssist.new,
    defineTests: (assistTest) {
      assistTest('inlinesNonRecursiveRuleWithPrecedenceParens', (t) async {
        await t.resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

class G extends GrammarDefinition<Object?> {
  @override
  Parser<Object?> start() => ^ref0(sign).optional().end();

  Parser<Object?> sign() => char('+') | char('-');
}
''');
        await t.assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

class G extends GrammarDefinition<Object?> {
  @override
  Parser<Object?> start() => (char('+') | char('-')).optional().end();

  Parser<Object?> sign() => char('+') | char('-');
}
''');
      });

      assistTest('rejectsDirectRecursiveProduction', (t) async {
        await t.resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

class G extends GrammarDefinition<Object?> {
  @override
  Parser<Object?> start() => ^ref0(expr).end();

  Parser<Object?> expr() => seq2(char('a'), ref0(expr)) | char('b');
}
''');
        await t.assertNoAssist();
      });

      assistTest('rejectsIndirectRecursiveProduction', (t) async {
        await t.resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

class G extends GrammarDefinition<Object?> {
  @override
  Parser<Object?> start() => ^ref0(a).end();

  Parser<Object?> a() => seq2(char('a'), ref0(b));
  Parser<Object?> b() => seq2(char('b'), ref0(a)) | char('z');
}
''');
        await t.assertNoAssist();
      });
    },
  );

  assistGroup(
    'MoveChoiceBranchUpAssistTest',
    kind: PetitParserAssistKinds.moveChoiceBranchUp,
    assistGenerator: MoveChoiceBranchUpAssist.new,
    defineTests: (assistTest) {
      assistTest('movesBranchUpInListPreservingComments', (t) async {
        await t.resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = [
  char('a'), // first
  ^char('b'), // second
  char('c'),
].toChoiceParser();
''');
        await t.assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

final p = [
  char('b'), // first
  char('a'), // second
  char('c'),
].toChoiceParser();
''');
      });

      assistTest('movesBranchUpInPipeChain', (t) async {
        await t.resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = char('a') | ^char('b') | char('c');
''');
        await t.assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

final p = char('b') | char('a') | char('c');
''');
      });

      assistTest('notOfferedAtIndexZero', (t) async {
        await t.resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = ^char('a') | char('b');
''');
        await t.assertNoAssist();
      });

      assistTest('parenthesizesLowPrecedenceBranchMovedToOrReceiver', (
        t,
      ) async {
        await t.resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = char('a').or(^char('b') & char('c'));
''');
        await t.assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

final p = (char('b') & char('c')).or(char('a'));
''');
      });
    },
  );

  assistGroup(
    'MoveChoiceBranchDownAssistTest',
    kind: PetitParserAssistKinds.moveChoiceBranchDown,
    assistGenerator: MoveChoiceBranchDownAssist.new,
    defineTests: (assistTest) {
      assistTest('movesBranchDownInList', (t) async {
        await t.resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = [char('a'), ^char('b'), char('c')].toChoiceParser();
''');
        await t.assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

final p = [char('a'), char('c'), char('b')].toChoiceParser();
''');
      });

      assistTest('notOfferedAtLastIndex', (t) async {
        await t.resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = char('a') | ^char('b');
''');
        await t.assertNoAssist();
      });
    },
  );

  assistGroup(
    'WrapInGrammarDefinitionAssistTest',
    kind: PetitParserAssistKinds.wrapInGrammarDefinition,
    assistGenerator: WrapInGrammarDefinitionAssist.new,
    defineTests: (assistTest) {
      assistTest('wrapsExpressionBodyFunction', (t) async {
        await t.resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

Parser<String> ^identifier() => letter().plusString().end();
''');
        await t.assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

class IdentifierGrammarDefinition extends GrammarDefinition<String> {
  @override
  Parser<String> start() => letter().plusString().end();
}
''');
      });

      assistTest('wrapsBlockBodyFunctionWithAliasedImport', (t) async {
        await t.resolveTestCode(r'''
import 'package:petitparser/petitparser.dart' as pp;

pp.Parser<String> ^jsonGrammar() {
  final item = pp.digit().plusString();
  return item.end();
}
''');
        await t.assertHasAssist(r'''
import 'package:petitparser/petitparser.dart' as pp;

class JsonGrammarDefinition extends pp.GrammarDefinition<String> {
  @override
  pp.Parser<String> start() {
    final item = pp.digit().plusString();
    return item.end();
  }
}
''');
      });

      assistTest('rejectsParameterizedFunctions', (t) async {
        await t.resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

Parser<String> ^wrapped(Parser<String> inner) => inner.trim();
''');
        await t.assertNoAssist();
      });

      assistTest('preservesDocCommentAndQualifiesAliasedReturnTypeArgument', (
        t,
      ) async {
        await t.resolveTestCode(r'''
import 'package:petitparser/petitparser.dart' as pp;

/// Parses a single letter token.
pp.Parser<pp.Token<String>> ^letterTok() => pp.letter().token().end();
''');
        await t.assertHasAssist(r'''
import 'package:petitparser/petitparser.dart' as pp;

/// Parses a single letter token.
class LetterTokGrammarDefinition extends pp.GrammarDefinition<pp.Token<String>> {
  @override
  pp.Parser<pp.Token<String>> start() => pp.letter().token().end();
}
''');
      });

      assistTest('rejectsGenericTopLevelFunctions', (t) async {
        await t.resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

Parser<T> ^genericParser<T>() => failure<T>();
''');
        await t.assertNoAssist();
      });
    },
  );
}
