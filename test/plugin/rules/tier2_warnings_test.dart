// ignore_for_file: non_constant_identifier_names

import 'package:analyzer_testing/analysis_rule/analysis_rule.dart';
import 'package:petitparser_tools/src/plugin/rules/graph/left_recursion.dart';
import 'package:petitparser_tools/src/plugin/rules/graph/nullable_limit.dart';
import 'package:petitparser_tools/src/plugin/rules/graph/nullable_lookahead.dart';
import 'package:petitparser_tools/src/plugin/rules/graph/nullable_repeater.dart';
import 'package:petitparser_tools/src/plugin/rules/graph/repeated_choice.dart';
import 'package:petitparser_tools/src/plugin/rules/graph/shadowed_choice.dart';
import 'package:petitparser_tools/src/plugin/rules/graph/unnecessary_resolvable.dart';
import 'package:petitparser_tools/src/plugin/rules/graph/unreachable_choice.dart';
import 'package:petitparser_tools/src/plugin/rules/graph/unreachable_optional.dart';
import 'package:petitparser_tools/src/plugin/rules/graph/unresolved_settable.dart';
import 'package:test_reflective_loader/test_reflective_loader.dart';

import '../support/petitparser_mock.dart';

void main() {
  defineReflectiveSuite(() {
    defineReflectiveTests(LeftRecursionRuleTest);
    defineReflectiveTests(NullableRepeaterRuleTest);
    defineReflectiveTests(UnresolvedSettableRuleTest);
    defineReflectiveTests(UnnecessaryResolvableRuleTest);
    defineReflectiveTests(UnreachableChoiceRuleTest);
    defineReflectiveTests(ShadowedChoiceRuleTest);
    defineReflectiveTests(RepeatedChoiceRuleTest);
    defineReflectiveTests(NullableLimitRuleTest);
    defineReflectiveTests(NullableLookaheadRuleTest);
    defineReflectiveTests(UnreachableOptionalRuleTest);
  });
}

@reflectiveTest
class LeftRecursionRuleTest extends AnalysisRuleTest {
  @override
  void setUp() {
    addPetitParserPackage(newPackage);
    rule = LeftRecursionRule();
    super.setUp();
  }

  Future<void> test_rightRecursiveGrammar_noWarning() async {
    await assertNoDiagnostics(r'''
import 'package:petitparser/petitparser.dart';

class G extends GrammarDefinition<Object?> {
  @override
  Parser<Object?> start() => ref0(expr).end();

  Parser<Object?> expr() =>
      seq3(char('a'), char('+'), ref0(expr)) | char('a');
}
''');
  }

  Future<void>
  test_indirectLeftRecursion_reportsOnceWithCycleContextMessages() async {
    const code = r'''
import 'package:petitparser/petitparser.dart';

class G extends GrammarDefinition<Object?> {
  @override
  Parser<Object?> start() => ref0(expr).end();

  Parser<Object?> expr() => ref0(term);
  Parser<Object?> term() => seq2(char('x').optional(), ref0(expr));
}
''';
    final exprOffset = code.indexOf('expr()');
    final termOffset = code.indexOf('term()');
    await assertDiagnostics(code, [
      lint(
        exprOffset,
        4,
        contextMessages: [
          contextMessage(testFile, exprOffset, 4),
          contextMessage(testFile, termOffset, 4),
        ],
      ),
    ]);
  }

  Future<void> test_standaloneUndefinedDirectSelfLoop_doesNotCrash() async {
    const code = r'''
import 'package:petitparser/petitparser.dart';

Parser<Object?> buildLoop() {
  final p = undefined<Object?>();
  p.set(p);
  return resolve(p);
}
''';
    final undefOffset = code.indexOf('undefined<Object?>()');
    await assertDiagnostics(code, [lint(undefOffset, 20)]);
  }

  Future<void> test_mixinOnGrammarDefinition_detectsLeftRecursion() async {
    const code = r'''
import 'package:petitparser/petitparser.dart';

mixin ExprMixin on GrammarDefinition<Object?> {
  Parser<Object?> expr() => seq2(ref0(expr), char('+'));
}
''';
    final exprOffset = code.indexOf('expr()');
    await assertDiagnostics(code, [
      lint(
        exprOffset,
        4,
        contextMessages: [contextMessage(testFile, exprOffset, 4)],
      ),
    ]);
  }

  Future<void>
  test_multiPartLibrary_reportsCrossFileCycleWithContextMessages() async {
    const partCode = r'''
part of 'test.dart';

mixin PartMixin on GrammarDefinition<Object?> {
  Parser<Object?> expr();
  Parser<Object?> term() => ref0(expr);
}
''';
    final partFile = newFile('$testPackageLibPath/part_mixin.dart', partCode);

    const mainCode = r'''
import 'package:petitparser/petitparser.dart';

part 'part_mixin.dart';

class G extends GrammarDefinition<Object?> with PartMixin {
  @override
  Parser<Object?> start() => ref0(expr).end();

  @override
  Parser<Object?> expr() => ref0(term);
}
''';
    final exprOffset = mainCode.indexOf('expr()');
    final termOffset = partCode.indexOf('term()');
    await assertDiagnostics(mainCode, [
      lint(
        exprOffset,
        4,
        contextMessages: [
          contextMessage(testFile, exprOffset, 4),
          contextMessage(partFile, termOffset, 4),
        ],
      ),
    ]);
  }
}

@reflectiveTest
class NullableRepeaterRuleTest extends AnalysisRuleTest {
  @override
  void setUp() {
    addPetitParserPackage(newPackage);
    rule = NullableRepeaterRule();
    super.setUp();
  }

  Future<void>
  test_nonNullableRepeaterAndNonNullableSeparator_noWarning() async {
    await assertNoDiagnostics(r'''
import 'package:petitparser/petitparser.dart';

final p1 = digit().star();
final p2 = char('a').optional().starSeparated(char(','));
final p3 = letter().trim(whitespace());
''');
  }

  Future<void> test_nullableStarAndNullableSeparatedAndNullableTrim() async {
    const code = r'''
import 'package:petitparser/petitparser.dart';

final p1 = char('a').optional().star();
final p2 = char('a').optional().starSeparated(char(',').optional());
final p3 = letter().trim(whitespace().star());
''';
    final p1Expr = "char('a').optional().star()";
    final p1Del = "char('a').optional()";
    final p2Expr = "char('a').optional().starSeparated(char(',').optional())";
    final p2Start = code.indexOf(p2Expr);
    final p2Del = code.indexOf("char('a').optional()", p2Start);
    final p2Sep = code.indexOf("char(',').optional()", p2Start);
    final p3Expr = 'letter().trim(whitespace().star())';
    final p3Trim = 'whitespace().star()';

    await assertDiagnostics(code, [
      lint(
        code.indexOf(p1Expr),
        p1Expr.length,
        contextMessages: [
          contextMessage(testFile, code.indexOf(p1Del), p1Del.length),
        ],
      ),
      lint(
        p2Start,
        p2Expr.length,
        contextMessages: [
          contextMessage(testFile, p2Del, "char('a').optional()".length),
          contextMessage(testFile, p2Sep, "char(',').optional()".length),
        ],
      ),
      lint(
        code.indexOf(p3Expr),
        p3Expr.length,
        contextMessages: [
          contextMessage(testFile, code.indexOf(p3Trim), p3Trim.length),
        ],
      ),
    ]);
  }

  Future<void> test_transitivelyNullableRuleInGrammarDefinition() async {
    const code = r'''
import 'package:petitparser/petitparser.dart';

class G extends GrammarDefinition<Object?> {
  @override
  Parser<Object?> start() => ref0(maybeDigits).plus().end();

  Parser<Object?> maybeDigits() => digit().star();
}
''';
    final expr = 'ref0(maybeDigits).plus()';
    final inner = 'ref0(maybeDigits)';
    await assertDiagnostics(code, [
      lint(
        code.indexOf(expr),
        expr.length,
        contextMessages: [
          contextMessage(testFile, code.indexOf(inner), inner.length),
        ],
      ),
    ]);
  }

  Future<void>
  test_emptyStringAndPositionAndSuperOverrideAndExpressionBuilder() async {
    const code = r'''
import 'package:petitparser/petitparser.dart';

final p1 = string('').star();
final p2 = position().plus();

class Base extends GrammarDefinition<Object?> {
  @override
  Parser<Object?> start() => ref0(item).end();
  Parser<Object?> item() => char('a').optional();
}

class Sub extends Base {
  @override
  Parser<Object?> start() => ref0(item).star().end();

  @override
  Parser<Object?> item() => ref0(super.item).map((v) => v);
}
''';
    final e1 = "string('').star()";
    final d1 = "string('')";
    final e2 = 'position().plus()';
    final d2 = 'position()';
    final e3 = 'ref0(item).star()';
    final d3 = 'ref0(item)';
    await assertDiagnostics(code, [
      lint(
        code.indexOf(e1),
        e1.length,
        contextMessages: [
          contextMessage(testFile, code.indexOf(d1), d1.length),
        ],
      ),
      lint(
        code.indexOf(e2),
        e2.length,
        contextMessages: [
          contextMessage(testFile, code.indexOf(d2), d2.length),
        ],
      ),
      lint(
        code.indexOf(e3),
        e3.length,
        contextMessages: [
          contextMessage(
            testFile,
            code.indexOf(d3, code.indexOf('class Sub')),
            d3.length,
          ),
        ],
      ),
    ]);
  }

  Future<void>
  test_expressionBuilderWithNullablePrefix_reportsNullableRepeater() async {
    const code = r'''
import 'package:petitparser/petitparser.dart';

Parser<Object?> buildExpr() {
  final builder = ExpressionBuilder<Object?>();
  builder.primitive(digit());
  builder.group()..prefix(char('-').optional(), (_, v) => v);
  return builder.build();
}
''';
    // `ExpressionBuilder.build()` wraps prefix operators in a repeater; the
    // nullable prefix operator triggers `nullable_repeater`.
    final prefixOp = "char('-').optional()";
    await assertDiagnostics(code, [
      lint(code.indexOf(prefixOp), prefixOp.length),
    ]);
  }

  Future<void>
  test_oneArgTrimVariableAndCascadedBuilderAndEmptyStarString() async {
    const code = r'''
import 'package:petitparser/petitparser.dart';

final wsStar = whitespace().star();
final p1 = letter().trim(wsStar);
final p2 = string('').starString();
final p3 = (ExpressionBuilder<Object?>()
      ..primitive(digit())
      ..group().prefix(char('-').optional(), (_, v) => v))
    .build();
final badRepeat = char('a').repeat(5, 2);
''';
    final p1Expr = 'letter().trim(wsStar)';
    final p1Trim = 'wsStar';
    final p2Expr = "string('').starString()";
    final p2Inner = "string('')";
    final p3Op = "char('-').optional()";

    await assertDiagnostics(code, [
      lint(
        code.indexOf(p1Expr),
        p1Expr.length,
        contextMessages: [
          contextMessage(
            testFile,
            code.indexOf(p1Trim, code.indexOf(p1Expr)),
            p1Trim.length,
          ),
        ],
      ),
      lint(
        code.indexOf(p2Expr),
        p2Expr.length,
        contextMessages: [
          contextMessage(testFile, code.indexOf(p2Inner), p2Inner.length),
        ],
      ),
      lint(code.indexOf(p3Op), p3Op.length),
    ]);
  }
}

@reflectiveTest
class UnresolvedSettableRuleTest extends AnalysisRuleTest {
  @override
  void setUp() {
    addPetitParserPackage(newPackage);
    rule = UnresolvedSettableRule();
    super.setUp();
  }

  Future<void> test_setAndResolved_noWarning() async {
    await assertNoDiagnostics(r'''
import 'package:petitparser/petitparser.dart';

Parser<String> build() {
  final p = undefined<String>();
  p.set(char('a'));
  return resolve(p);
}

Parser<String> buildConditional(bool flag) {
  final p = undefined<String>();
  if (flag) {
    p.set(char('a'));
  } else {
    p.set(char('b'));
  }
  return resolve(p);
}

final pCascade = resolve(undefined<String>()..set(char('a')));

void wireHelper(SettableParser<String> p) => p.set(char('a'));

Parser<String> buildHelperWired() {
  final p = undefined<String>();
  wireHelper(p);
  return resolve(p);
}

Parser<String> buildLocalFnWired() {
  final p = undefined<String>();
  void wire() => p.set(char('a'));
  wire();
  return resolve(p);
}

final topSlot = undefined<String>();
final topResolved = resolve(topSlot..set(char('a')));
''');
  }

  Future<void> test_unsetUndefinedInStandaloneAndGrammar() async {
    const code = r'''
import 'package:petitparser/petitparser.dart';

Parser<String> buildBroken() {
  final p = undefined<String>();
  return resolve(p);
}

class G extends GrammarDefinition<String> {
  @override
  Parser<String> start() {
    final p = undefined<String>();
    return p.end();
  }
}

void main() {
  final p = undefined<String>();
  final r = resolve(p);
  r.parse('a');
}
''';
    final first = code.indexOf('undefined<String>()');
    final second = code.indexOf('undefined<String>()', first + 1);
    final third = code.indexOf('undefined<String>()', second + 1);
    await assertDiagnostics(code, [
      lint(first, 'undefined<String>()'.length),
      lint(second, 'undefined<String>()'.length),
      lint(third, 'undefined<String>()'.length),
    ]);
  }
}

@reflectiveTest
class UnnecessaryResolvableRuleTest extends AnalysisRuleTest {
  @override
  void setUp() {
    addPetitParserPackage(newPackage);
    rule = UnnecessaryResolvableRule();
    super.setUp();
  }

  Future<void> test_resolvedStandaloneAndGrammarDefinition_noWarning() async {
    await assertNoDiagnostics(r'''
import 'package:petitparser/petitparser.dart';

Parser<String> buildOk() {
  final p = undefined<String>();
  p.set(char('a'));
  return resolve(p);
}

class G extends GrammarDefinition<String> {
  @override
  Parser<String> start() => ref0(a).end();
  Parser<String> a() => char('a');
}

void resolvedViaCompositeInMain() {
  final p = undefined<String>();
  p.set(char('a'));
  final q = seq2(char('('), p);
  final r = resolve(q);
  r.parse('(a');
}

Parser<Object?> topExpr() => seq2(char('a'), ref0(topTerm));
Parser<Object?> topTerm() => char('b');
final resolvedTop = resolve(ref0(topExpr));

SettableParser<String> makeSlot() => undefined<String>()..set(char('a'));
''');
  }

  Future<void> test_partialResolveStillReportsUnresolvedSibling() async {
    const code = r'''
import 'package:petitparser/petitparser.dart';

Parser<Object?> partialResolve() {
  final a = undefined<String>()..set(char('a'));
  final ra = resolve(a);
  final b = undefined<String>()..set(char('b'));
  return seq2(ra, b);
}
''';
    final bUndef = code.indexOf('undefined<String>()', code.indexOf('final b'));
    final fnName = code.indexOf('partialResolve');
    await assertDiagnostics(code, [
      lint(
        bUndef,
        'undefined<String>()'.length,
        contextMessages: [
          contextMessage(testFile, fnName, 'partialResolve'.length),
        ],
      ),
    ]);
  }

  Future<void> test_unwrappedSettableInStandaloneFunctionAndMain() async {
    const code = r'''
import 'package:petitparser/petitparser.dart';

Parser<String> buildForgotResolve() {
  final p = undefined<String>();
  p.set(char('a'));
  return p;
}

void main() {
  final q = undefined<String>();
  q.set(char('b'));
  q.parse('b');
}
''';
    final firstUndef = code.indexOf('undefined<String>()');
    final fnName = code.indexOf('buildForgotResolve');
    final secondUndef = code.indexOf('undefined<String>()', firstUndef + 1);
    final qName = code.indexOf('q =');

    await assertDiagnostics(code, [
      lint(
        firstUndef,
        'undefined<String>()'.length,
        contextMessages: [
          contextMessage(testFile, fnName, 'buildForgotResolve'.length),
        ],
      ),
      lint(
        secondUndef,
        'undefined<String>()'.length,
        contextMessages: [contextMessage(testFile, qName, 1)],
      ),
    ]);
  }

  Future<void>
  test_parameterizedParserHelperLocalPlaceholder_noWarning() async {
    await assertNoDiagnostics(r'''
import 'package:petitparser/petitparser.dart';

Parser<Object?> makeCached(Map<String, Parser<Object?>> cache) {
  final existing = cache['a'];
  if (existing != null) return existing;
  final placeholder = undefined<Object?>();
  cache['a'] = placeholder;
  placeholder.set(char('a'));
  return placeholder;
}
''');
  }
}

@reflectiveTest
class UnreachableChoiceRuleTest extends AnalysisRuleTest {
  @override
  void setUp() {
    addPetitParserPackage(newPackage);
    rule = UnreachableChoiceRule();
    super.setUp();
  }

  Future<void> test_nullableLastBranch_noWarning() async {
    await assertNoDiagnostics(r'''
import 'package:petitparser/petitparser.dart';

final p = char('a') | char('b') | epsilon();
''');
  }

  Future<void>
  test_nullableEarlierBranch_reportsDeadBranchesWithContext() async {
    const code = r'''
import 'package:petitparser/petitparser.dart';

final p = char('a').optional() | char('b') | char('c');
''';
    final first = "char('a').optional()";
    final second = "char('b')";
    final third = "char('c')";
    await assertDiagnostics(code, [
      lint(
        code.indexOf(second),
        second.length,
        contextMessages: [
          contextMessage(testFile, code.indexOf(first), first.length),
        ],
      ),
      lint(
        code.indexOf(third),
        third.length,
        contextMessages: [
          contextMessage(testFile, code.indexOf(first), first.length),
        ],
      ),
    ]);
  }
}

@reflectiveTest
class ShadowedChoiceRuleTest extends AnalysisRuleTest {
  @override
  void setUp() {
    addPetitParserPackage(newPackage);
    rule = ShadowedChoiceRule();
    super.setUp();
  }

  Future<void> test_longerOrMoreSpecificFirst_noWarning() async {
    await assertNoDiagnostics(r'''
import 'package:petitparser/petitparser.dart';

final p1 = string('==') | string('=');
final p2 = char('a') | letter();
final p3 = seq2(char('a'), char('b')) | char('a');
''');
  }

  Future<void> test_stringPrefixAndCharSubsumptionAndSequenceHead() async {
    const code = r'''
import 'package:petitparser/petitparser.dart';

final p1 = string('=') | string('==');
final p2 = letter() | char('a');
final p3 = char('x') | seq2(char('x'), char('y'));
''';
    final s1First = "string('=')";
    final s1Second = "string('==')";
    final s2First = 'letter()';
    final s2Second = "char('a')";
    final s3First = "char('x')";
    final s3Second = "seq2(char('x'), char('y'))";

    await assertDiagnostics(code, [
      lint(
        code.indexOf(s1Second),
        s1Second.length,
        contextMessages: [
          contextMessage(testFile, code.indexOf(s1First), s1First.length),
        ],
      ),
      lint(
        code.indexOf(s2Second),
        s2Second.length,
        contextMessages: [
          contextMessage(testFile, code.indexOf(s2First), s2First.length),
        ],
      ),
      lint(
        code.indexOf(s3Second),
        s3Second.length,
        contextMessages: [
          contextMessage(testFile, code.indexOf(s3First), s3First.length),
        ],
      ),
    ]);
  }

  Future<void> test_shadowedAcrossGrammarDefinitionRefs() async {
    const code = r'''
import 'package:petitparser/petitparser.dart';

class G extends GrammarDefinition<Object?> {
  @override
  Parser<Object?> start() => [ref0(eq), ref0(eqEq)].toChoiceParser().end();

  Parser<String> eq() => string('=');
  Parser<String> eqEq() => string('==');
}
''';
    final first = 'ref0(eq)';
    final second = 'ref0(eqEq)';
    await assertDiagnostics(code, [
      lint(
        code.indexOf(second),
        second.length,
        contextMessages: [
          contextMessage(testFile, code.indexOf(first), first.length),
        ],
      ),
    ]);
  }

  Future<void> test_stringToParserAndConstInterpolation() async {
    const code = r'''
import 'package:petitparser/petitparser.dart';

const kEq = '=';
final p1 = 'a'.toParser() | 'ab'.toParser();
final p2 = string(kEq) | string('$kEq$kEq');
''';
    final p1First = "'a'.toParser()";
    final p1Second = "'ab'.toParser()";
    final p2First = 'string(kEq)';
    final p2Second = r"string('$kEq$kEq')";
    await assertDiagnostics(code, [
      lint(
        code.indexOf(p1Second),
        p1Second.length,
        contextMessages: [
          contextMessage(testFile, code.indexOf(p1First), p1First.length),
        ],
      ),
      lint(
        code.indexOf(p2Second),
        p2Second.length,
        contextMessages: [
          contextMessage(testFile, code.indexOf(p2First), p2First.length),
        ],
      ),
    ]);
  }

  Future<void> test_nonPetitParserFile_earlyExitNoDiagnostics() async {
    await assertNoDiagnostics(r'''
class MyChoice {
  MyChoice operator |(MyChoice other) => this;
}
final c = MyChoice() | MyChoice();
''');
  }
}

@reflectiveTest
class RepeatedChoiceRuleTest extends AnalysisRuleTest {
  @override
  void setUp() {
    addPetitParserPackage(newPackage);
    rule = RepeatedChoiceRule();
    super.setUp();
  }

  Future<void> test_distinctAlternativesAndOpaqueCalls_noWarning() async {
    await assertNoDiagnostics(r'''
import 'package:petitparser/petitparser.dart';

Parser<String> dynamicHelper(String s) => string(s);

final p1 = char('a') | char('b');
final p2 = dynamicHelper('a') | dynamicHelper('b');
final p3 = char('a').constant(1) | char('a').constant(2);
final p4 =
    letter().plusString().where((s) => s == 'if') |
    letter().plusString().where((s) => s == 'else');
''');
  }

  Future<void> test_duplicateChoiceBranchWithContextMessage() async {
    const code = r'''
import 'package:petitparser/petitparser.dart';

final p = [char('a'), char('b'), char('a')].toChoiceParser();
''';
    final first = code.indexOf("char('a')");
    final second = code.lastIndexOf("char('a')");
    await assertDiagnostics(code, [
      lint(
        second,
        "char('a')".length,
        contextMessages: [contextMessage(testFile, first, "char('a')".length)],
      ),
    ]);
  }
}

@reflectiveTest
class NullableLimitRuleTest extends AnalysisRuleTest {
  @override
  void setUp() {
    addPetitParserPackage(newPackage);
    rule = NullableLimitRule();
    super.setUp();
  }

  Future<void> test_nonNullableLimit_noWarning() async {
    await assertNoDiagnostics(r'''
import 'package:petitparser/petitparser.dart';

final p1 = any().starLazy(char(';'));
final p2 = any().plusGreedy(endOfInput());
''');
  }

  Future<void> test_nullableLimitInLazyAndGreedyRepeaters() async {
    const code = r'''
import 'package:petitparser/petitparser.dart';

final p1 = any().starLazy(char(';').optional());
final p2 = any().plusGreedy(epsilon());
''';
    final p1Whole = "any().starLazy(char(';').optional())";
    final p1Limit = "char(';').optional()";
    final p2Whole = 'any().plusGreedy(epsilon())';
    final p2Limit = 'epsilon()';

    await assertDiagnostics(code, [
      lint(
        code.indexOf(p1Limit),
        p1Limit.length,
        contextMessages: [
          contextMessage(testFile, code.indexOf(p1Whole), p1Whole.length),
        ],
      ),
      lint(
        code.indexOf(p2Limit),
        p2Limit.length,
        contextMessages: [
          contextMessage(testFile, code.indexOf(p2Whole), p2Whole.length),
        ],
      ),
    ]);
  }
}

@reflectiveTest
class NullableLookaheadRuleTest extends AnalysisRuleTest {
  @override
  void setUp() {
    addPetitParserPackage(newPackage);
    rule = NullableLookaheadRule();
    super.setUp();
  }

  Future<void> test_nonNullableLookahead_noWarning() async {
    await assertNoDiagnostics(r'''
import 'package:petitparser/petitparser.dart';

final p1 = digit().and();
final p2 = letter().not();
''');
  }

  Future<void> test_nullableAndAndNot() async {
    const code = r'''
import 'package:petitparser/petitparser.dart';

final p1 = digit().star().and();
final p2 = letter().optional().not();
final p3 = char('a').optional().neg();
''';
    final p1Whole = 'digit().star().and()';
    final p1Inner = 'digit().star()';
    final p2Whole = 'letter().optional().not()';
    final p2Inner = 'letter().optional()';
    final p3Whole = "char('a').optional().neg()";
    final p3Inner = "char('a').optional()";

    await assertDiagnostics(code, [
      lint(
        code.indexOf(p1Whole),
        p1Whole.length,
        contextMessages: [
          contextMessage(testFile, code.indexOf(p1Inner), p1Inner.length),
        ],
      ),
      lint(
        code.indexOf(p2Whole),
        p2Whole.length,
        contextMessages: [
          contextMessage(testFile, code.indexOf(p2Inner), p2Inner.length),
        ],
      ),
      lint(
        code.indexOf(p3Whole),
        p3Whole.length,
        contextMessages: [
          contextMessage(testFile, code.indexOf(p3Inner), p3Inner.length),
        ],
      ),
    ]);
  }
}

@reflectiveTest
class UnreachableOptionalRuleTest extends AnalysisRuleTest {
  @override
  void setUp() {
    addPetitParserPackage(newPackage);
    rule = UnreachableOptionalRule();
    super.setUp();
  }

  Future<void> test_nonNullableOptional_noWarning() async {
    await assertNoDiagnostics(r'''
import 'package:petitparser/petitparser.dart';

final p = digit().optional();
''');
  }

  Future<void> test_optionalOverNullableParser() async {
    const code = r'''
import 'package:petitparser/petitparser.dart';

final p1 = digit().star().optional();
final p2 = letter().optional().optionalWith('x');
''';
    final p1Whole = 'digit().star().optional()';
    final p1Inner = 'digit().star()';
    final p2Whole = "letter().optional().optionalWith('x')";
    final p2Inner = 'letter().optional()';

    await assertDiagnostics(code, [
      lint(
        code.indexOf(p1Whole),
        p1Whole.length,
        contextMessages: [
          contextMessage(testFile, code.indexOf(p1Inner), p1Inner.length),
        ],
      ),
      lint(
        code.indexOf(p2Whole),
        p2Whole.length,
        contextMessages: [
          contextMessage(testFile, code.indexOf(p2Inner), p2Inner.length),
        ],
      ),
    ]);
  }
}
