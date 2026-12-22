// ignore_for_file: non_constant_identifier_names

import 'package:analysis_server_plugin/src/correction/fix_generators.dart'; // ignore: implementation_imports
import 'package:analyzer_plugin/utilities/assist/assist.dart';
import 'package:petitparser_analyzer_plugin/src/assists/assist_kinds.dart';
import 'package:petitparser_analyzer_plugin/src/assists/extract_production.dart';
import 'package:petitparser_analyzer_plugin/src/assists/inline_production.dart';
import 'package:petitparser_analyzer_plugin/src/assists/move_choice_branch.dart';
import 'package:petitparser_analyzer_plugin/src/assists/wrap_in_grammar_definition.dart';
import 'package:test_reflective_loader/test_reflective_loader.dart';

import '../support/assist_test_base.dart';

void main() {
  defineReflectiveSuite(() {
    defineReflectiveTests(ExtractProductionAssistTest);
    defineReflectiveTests(InlineProductionAssistTest);
    defineReflectiveTests(MoveChoiceBranchUpAssistTest);
    defineReflectiveTests(MoveChoiceBranchDownAssistTest);
    defineReflectiveTests(WrapInGrammarDefinitionAssistTest);
  });
}

@reflectiveTest
class ExtractProductionAssistTest extends PetitParserAssistTest {
  @override
  AssistKind get kind => PetitParserAssistKinds.extractProduction;
  @override
  ProducerGenerator get assistGenerator => ExtractProductionAssist.new;

  Future<void> test_extractsZeroArgExpressionIntoSiblingMethod() async {
    await resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

class G extends GrammarDefinition<Object?> {
  @override
  Parser<Object?> start() => seq2(char('a'), [!digit().plusString()!]).end();
}
''');
    await assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

class G extends GrammarDefinition<Object?> {
  @override
  Parser<Object?> start() => seq2(char('a'), ref0(newRule)).end();

  Parser<String> newRule() => digit().plusString();
}
''');
  }

  Future<void> test_extractsWithCapturedParametersAndAutoRef2() async {
    await resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

class G extends GrammarDefinition<Object?> {
  @override
  Parser<Object?> start() => ref2(pair, char('('), char(')')).end();

  Parser<Object?> pair(Parser<String> open, Parser<String> close) =>
      [!seq3(open, digit().plusString(), close)!];

  Parser<String> newRule() => char('x');
}
''');
    await assertHasAssist(r'''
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
  }

  Future<void> test_worksInsideGrammarMixin() async {
    await resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

mixin M on GrammarDefinition<String> {
  Parser<String> item() => [!letter().plusString()!];
}
''');
    await assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

mixin M on GrammarDefinition<String> {
  Parser<String> item() => ref0(newRule);

  Parser<String> newRule() => letter().plusString();
}
''');
  }

  Future<void> test_notOfferedInPlainClass() async {
    await resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

class Plain {
  Parser<String> item() => [!letter().plusString()!];
}
''');
    await assertNoAssist();
  }

  Future<void>
  test_extractsWithAliasedImportAndIgnoresLocalPatternVariables() async {
    await resolveTestCode(r'''
import 'package:petitparser/petitparser.dart' as pp;

class G extends pp.GrammarDefinition<Object?> {
  @override
  pp.Parser<Object?> start() {
    final open = pp.char('(');
    return [!pp.seq2(open, pp.digit()).map((r) { final (a, b) = r; return '$a$b'; })!].end();
  }
}
''');
    await assertHasAssist(r'''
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
  }
}

@reflectiveTest
class InlineProductionAssistTest extends PetitParserAssistTest {
  @override
  AssistKind get kind => PetitParserAssistKinds.inlineProduction;
  @override
  ProducerGenerator get assistGenerator => InlineProductionAssist.new;

  Future<void> test_inlinesNonRecursiveRuleWithPrecedenceParens() async {
    await resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

class G extends GrammarDefinition<Object?> {
  @override
  Parser<Object?> start() => ^ref0(sign).optional().end();

  Parser<Object?> sign() => char('+') | char('-');
}
''');
    await assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

class G extends GrammarDefinition<Object?> {
  @override
  Parser<Object?> start() => (char('+') | char('-')).optional().end();

  Parser<Object?> sign() => char('+') | char('-');
}
''');
  }

  Future<void> test_rejectsDirectRecursiveProduction() async {
    await resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

class G extends GrammarDefinition<Object?> {
  @override
  Parser<Object?> start() => ^ref0(expr).end();

  Parser<Object?> expr() => seq2(char('a'), ref0(expr)) | char('b');
}
''');
    await assertNoAssist();
  }

  Future<void> test_rejectsIndirectRecursiveProduction() async {
    await resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

class G extends GrammarDefinition<Object?> {
  @override
  Parser<Object?> start() => ^ref0(a).end();

  Parser<Object?> a() => seq2(char('a'), ref0(b));
  Parser<Object?> b() => seq2(char('b'), ref0(a)) | char('z');
}
''');
    await assertNoAssist();
  }
}

@reflectiveTest
class MoveChoiceBranchUpAssistTest extends PetitParserAssistTest {
  @override
  AssistKind get kind => PetitParserAssistKinds.moveChoiceBranchUp;
  @override
  ProducerGenerator get assistGenerator => MoveChoiceBranchUpAssist.new;

  Future<void> test_movesBranchUpInListPreservingComments() async {
    await resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = [
  char('a'), // first
  ^char('b'), // second
  char('c'),
].toChoiceParser();
''');
    await assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

final p = [
  char('b'), // first
  char('a'), // second
  char('c'),
].toChoiceParser();
''');
  }

  Future<void> test_movesBranchUpInPipeChain() async {
    await resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = char('a') | ^char('b') | char('c');
''');
    await assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

final p = char('b') | char('a') | char('c');
''');
  }

  Future<void> test_notOfferedAtIndexZero() async {
    await resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = ^char('a') | char('b');
''');
    await assertNoAssist();
  }

  Future<void> test_parenthesizesLowPrecedenceBranchMovedToOrReceiver() async {
    await resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = char('a').or(^char('b') & char('c'));
''');
    await assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

final p = (char('b') & char('c')).or(char('a'));
''');
  }
}

@reflectiveTest
class MoveChoiceBranchDownAssistTest extends PetitParserAssistTest {
  @override
  AssistKind get kind => PetitParserAssistKinds.moveChoiceBranchDown;
  @override
  ProducerGenerator get assistGenerator => MoveChoiceBranchDownAssist.new;

  Future<void> test_movesBranchDownInList() async {
    await resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = [char('a'), ^char('b'), char('c')].toChoiceParser();
''');
    await assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

final p = [char('a'), char('c'), char('b')].toChoiceParser();
''');
  }

  Future<void> test_notOfferedAtLastIndex() async {
    await resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

final p = char('a') | ^char('b');
''');
    await assertNoAssist();
  }
}

@reflectiveTest
class WrapInGrammarDefinitionAssistTest extends PetitParserAssistTest {
  @override
  AssistKind get kind => PetitParserAssistKinds.wrapInGrammarDefinition;
  @override
  ProducerGenerator get assistGenerator => WrapInGrammarDefinitionAssist.new;

  Future<void> test_wrapsExpressionBodyFunction() async {
    await resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

Parser<String> ^identifier() => letter().plusString().end();
''');
    await assertHasAssist(r'''
import 'package:petitparser/petitparser.dart';

class IdentifierGrammarDefinition extends GrammarDefinition<String> {
  @override
  Parser<String> start() => letter().plusString().end();
}
''');
  }

  Future<void> test_wrapsBlockBodyFunctionWithAliasedImport() async {
    await resolveTestCode(r'''
import 'package:petitparser/petitparser.dart' as pp;

pp.Parser<String> ^jsonGrammar() {
  final item = pp.digit().plusString();
  return item.end();
}
''');
    await assertHasAssist(r'''
import 'package:petitparser/petitparser.dart' as pp;

class JsonGrammarDefinition extends pp.GrammarDefinition<String> {
  @override
  pp.Parser<String> start() {
    final item = pp.digit().plusString();
    return item.end();
  }
}
''');
  }

  Future<void> test_rejectsParameterizedFunctions() async {
    await resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

Parser<String> ^wrapped(Parser<String> inner) => inner.trim();
''');
    await assertNoAssist();
  }

  Future<void>
  test_preservesDocCommentAndQualifiesAliasedReturnTypeArgument() async {
    await resolveTestCode(r'''
import 'package:petitparser/petitparser.dart' as pp;

/// Parses a single letter token.
pp.Parser<pp.Token<String>> ^letterTok() => pp.letter().token().end();
''');
    await assertHasAssist(r'''
import 'package:petitparser/petitparser.dart' as pp;

/// Parses a single letter token.
class LetterTokGrammarDefinition extends pp.GrammarDefinition<pp.Token<String>> {
  @override
  pp.Parser<pp.Token<String>> start() => pp.letter().token().end();
}
''');
  }

  Future<void> test_rejectsGenericTopLevelFunctions() async {
    await resolveTestCode(r'''
import 'package:petitparser/petitparser.dart';

Parser<T> ^genericParser<T>() => failure<T>();
''');
    await assertNoAssist();
  }
}
