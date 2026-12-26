import 'dart:io';

import 'package:analyzer/dart/analysis/analysis_context_collection.dart';
import 'package:analyzer/dart/analysis/results.dart';
import 'package:checks/checks.dart';
import 'package:petitparser/petitparser.dart';
import 'package:petitparser/reflection.dart';
import 'package:petitparser_tools/petitparser_tools.dart';
import 'package:petitparser_tools/src/static_analysis/unit_graph_cache.dart';
import 'package:test/test.dart';

import 'test_helpers.dart';

Future<List<ResolvedUnitResult>> _resolveFiles(
  Directory tempDir,
  Map<String, String> files,
) async {
  final paths = <String>[];
  for (final entry in files.entries) {
    final file = File('${tempDir.path}/lib/${entry.key}')
      ..createSync(recursive: true)
      ..writeAsStringSync(entry.value);
    paths.add(file.absolute.path);
  }
  final collection = AnalysisContextCollection(includedPaths: paths);
  try {
    final results = <ResolvedUnitResult>[];
    for (final path in paths) {
      final context = collection.contextFor(path);
      final result = await context.currentSession.getResolvedUnit(path);
      results.add(result as ResolvedUnitResult);
    }
    return results;
  } finally {
    await collection.dispose();
  }
}

void main() {
  group('OpaqueParser soundness invariants', () {
    test('is non-nullable, uniquely identified, and non-subsuming', () {
      final a = OpaqueParser(description: 'a');
      final b = OpaqueParser(description: 'b');

      check(a.isEqualTo(b)).isFalse;
      check(a.isEqualTo(a)).isTrue;
      check(a.isEqualTo(a.copy())).isTrue;
      check(a.parse('abc')).isA<Failure>();

      // Never triggers false positives across all 10 correctness checks.
      final p = undefined<Object?>();
      p.set(<Parser<Object?>>[seq2(a, p), b].toChoiceParser());

      final root = seq6(
        a.star(),
        <Parser<Object?>>[a, b, char('x')].toChoiceParser(),
        a.optional(),
        a.and(),
        any().starLazy(a),
        resolve(p),
      );
      final analyzer = Analyzer(root);
      check(analyzer.isNullable(a)).isFalse;
      check(analyzer.isNullable(b)).isFalse;

      final issues = GraphCorrectnessLinter.lintAnalyzer(
        analyzer,
        origins: ParserOriginMap(),
      );
      check(issues).isEmpty;
    });

    test('produces intention-revealing failure messages and preserves reason on copy', () {
      final explicit = OpaqueParser(
        description: 'MyCustomParser()',
        reason: "Custom parser 'MyCustomParser()' cannot run in Static mode; switch to Live mode",
      );
      check(explicit.parse('x').message).equals(
        "Custom parser 'MyCustomParser()' cannot run in Static mode; switch to Live mode",
      );
      check(explicit.copy().parse('x').message).equals(explicit.failureMessage);

      check(OpaqueParser(description: 'conditional').parse('x').message).equals(
        'Dynamic conditional expression cannot run in Static mode; switch to Live mode',
      );
      check(OpaqueParser(description: 'external:Foo.bar').parse('x').message)
          .equals(
            "External parser 'Foo.bar' cannot run in Static mode; switch to Live mode",
          );
      check(OpaqueParser(description: 'call:helper').parse('x').message).equals(
        "Dynamic call 'helper()' cannot run in Static mode; switch to Live mode",
      );
      check(OpaqueParser(description: 'budget_exceeded').parse('x').message)
          .equals('Static analysis node budget exceeded; switch to Live mode');
      check(OpaqueParser(description: 'customTag').parse('x').message).equals(
        "Dynamic parser 'customTag' cannot run in Static mode; switch to Live mode",
      );
    });

    test(
      'characterPredicateSubsumes handles standard and negated predicates',
      () {
        final letterP = letter() as SingleCharacterParser;
        final lowerP = lowercase() as SingleCharacterParser;
        final charAP = char('a') as SingleCharacterParser;
        final digitP = digit() as SingleCharacterParser;
        final wordP = word() as SingleCharacterParser;

        check(
          GraphCorrectnessLinter.characterPredicateSubsumes(
            letterP.predicate,
            charAP.predicate,
          ),
        ).isTrue;
        check(
          GraphCorrectnessLinter.characterPredicateSubsumes(
            letterP.predicate,
            lowerP.predicate,
          ),
        ).isTrue;
        check(
          GraphCorrectnessLinter.characterPredicateSubsumes(
            wordP.predicate,
            digitP.predicate,
          ),
        ).isTrue;
        check(
          GraphCorrectnessLinter.characterPredicateSubsumes(
            charAP.predicate,
            letterP.predicate,
          ),
        ).isFalse;
        check(
          GraphCorrectnessLinter.characterPredicateSubsumes(
            digitP.predicate,
            letterP.predicate,
          ),
        ).isFalse;
      },
    );
  });

  group('SymbolicParserEvaluator, ParserOriginMap & UnitGraphCache', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('pp_symbolic_core_test_');
      final targetConfig = File(
        '${tempDir.path}/.dart_tool/package_config.json',
      );
      writeResolvedPackageConfig(targetConfig);
      File('${tempDir.path}/pubspec.yaml').writeAsStringSync('''
name: temp_symbolic_pkg
environment:
  sdk: ^3.14.0
dependencies:
  petitparser: ^7.3.0
''');
    });

    tearDown(() {
      tempDir.deleteSync(recursive: true);
    });

    test(
      'preserves boundary-aware owningRuleOf even when user calls .labeled()',
      () async {
        final units = await _resolveFiles(tempDir, {
          'labeled.dart': r'''
import 'package:petitparser/petitparser.dart';

class G extends GrammarDefinition<String> {
  @override
  Parser<String> start() => seq2(ref0(first), ref0(second)).flatten().end();

  Parser<String> first() => char('a').labeled('second');
  Parser<String> second() => char('b');
}
''',
        });

        final eval = SymbolicParserEvaluator.evaluate(units.single.unit);
        check(eval.grammars).length.equals(1);
        final grammar = eval.grammars.single;
        final analysis = GrammarGraphAnalysis.build(grammar);

        final firstKey = grammar.rules.keys.singleWhere(
          (k) => k.name == 'first',
        );
        final secondKey = grammar.rules.keys.singleWhere(
          (k) => k.name == 'second',
        );

        final firstWrapper = grammar.rules[firstKey]!;
        final innerUserLabeled = firstWrapper.children.single as LabelParser;
        check(innerUserLabeled.label).equals('second');
        check(grammar.origins.isRuleWrapper(innerUserLabeled)).isFalse;
        // User `.labeled('second')` inside `first()` MUST still be owned by `first`.
        check(analysis.owningRuleOf(innerUserLabeled)).equals(firstKey);
        check(analysis.owningRuleOf(innerUserLabeled.delegate))
            .equals(firstKey);

        final secondWrapper = grammar.rules[secondKey]!;
        check(grammar.origins.isRuleWrapper(secondWrapper)).isTrue;
        check(analysis.owningRuleOf(secondWrapper.children.single))
            .equals(secondKey);
      },
    );

    test('preserves collision-free childOrigins across shared ref0 call sites and choice flattening', () async {
      final units = await _resolveFiles(tempDir, {
        'shared_refs.dart': r'''
import 'package:petitparser/petitparser.dart';

class G extends GrammarDefinition<Object?> {
  @override
  Parser<Object?> start() => ref0(a) | ref0(b) | ref0(a);

  Parser<String> a() => char('a');
  Parser<String> b() => char('b');
}
''',
      });

      final unit = units.single.unit;
      final cache1 = UnitGraphCache.forUnit(unit);
      final cache2 = UnitGraphCache.forUnit(unit);
      // Expando cache returns identical instance on repeated queries.
      check(identical(cache1, cache2)).isTrue;

      final repeated = cache1.issuesFor(GraphIssueKind.repeatedChoice);
      check(repeated).length.equals(1);
      final issue = repeated.single;
      check(issue.primaryChildIndex).equals(2);
      check(issue.primarySpan).isNotNull();
      check(issue.relatedLocations).length.equals(1);
      // Distinct spans for first `ref0(a)` vs second `ref0(a)` despite
      // sharing the same underlying `LabeledParser` target.
      check(issue.primarySpan!.offset)
          .isGreaterThan(issue.relatedLocations.single.span.offset);
    });

    test('replays ExpressionBuilder with multiple builders, loopback, and asymmetric lower-prefix RHS (2 ^ -3)', () async {
      final units = await _resolveFiles(tempDir, {
        'expr.dart': r'''
import 'package:petitparser/petitparser.dart';

Parser<Object?> buildExpr() {
  final builder = ExpressionBuilder<Object?>();
  builder.primitive(digit().plusString());
  builder.wrapper(char('('), char(')'), (_, v, _) => v);
  builder.group().right(char('^'), (a, _, b) => [a, '^', b]);
  builder.group().prefix(char('-'), (_, a) => ['-', a]);
  builder.group().left(char('+'), (a, _, b) => [a, '+', b]);

  final aux = ExpressionBuilder<Object?>();
  aux.primitive(letter());
  aux.group().postfix(char('!'), (a, _) => [a, '!']);

  return seq2(builder.build(), aux.build()).end();
}
''',
      });

      final eval = SymbolicParserEvaluator.evaluate(units.single.unit);
      check(eval.standaloneParsers).length.equals(1);
      final root = eval.standaloneParsers.single.parser;

      // Verify live ExpressionBuilder replay parses `2^-3a!` faithfully!
      check(root.accept('2^-3a!')).isTrue;
      check(root.accept('(1+2)^-3x!')).isTrue;

      final issues = GraphCorrectnessLinter.lint(eval);
      check(issues).isEmpty;
    });

    test('evaluates parametrized ref1..ref9 parsers, preserves MapParser.hasSideEffects, and caps recursion depth', () async {
      final units = await _resolveFiles(tempDir, {
        'parametrized.dart': r'''
import 'package:petitparser/petitparser.dart';

class ParametrizedGrammar extends GrammarDefinition<Object?> {
  @override
  Parser<Object?> start() => seq2(
    ref1(token, char('a')),
    ref1(sideEffectRule, char('b')),
  ).end();

  Parser<String> token(Parser<String> p) => p.trim();
  Parser<String> sideEffectRule(Parser<String> p) =>
      p.map((v) => v, hasSideEffects: true);

  // Pathological recursive parametrized parser must degrade cleanly via maxParametrizedDepth.
  Parser<Object?> runaway(Parser<Object?> p) => ref1(runaway, p.optional());
  Parser<Object?> unreachableParametrizedCaller() => ref1(runaway, char('x'));
}
''',
      });

      final eval = SymbolicParserEvaluator.evaluate(units.single.unit);
      final grammar = eval.grammars.single;
      final start = grammar.startParser!;
      final mapParsers = allParser(start)
          .whereType<MapParser<dynamic, dynamic>>()
          .toList();
      check(mapParsers).length.equals(1);
      check(mapParsers.single.hasSideEffects).isTrue;

      // Parametrized recursion cap degraded runaway parser to OpaqueParser without
      // stack overflow.
      final callerKey = grammar.rules.keys.singleWhere(
        (k) => k.name == 'unreachableParametrizedCaller',
      );
      final callerParsers = allParser(grammar.rules[callerKey]!);
      check(callerParsers.whereType<OpaqueParser>()).isNotEmpty;
    });

    test('resolves part-file mixins completely and degrades external library mixins to OpaqueParser', () async {
      final units = await _resolveFiles(tempDir, {
        'external_mixin.dart': r'''
import 'package:petitparser/petitparser.dart';

mixin ExternalMixin on GrammarDefinition<String> {
  Parser<String> extRule() => epsilon().cast<String>();
}
''',
        'main_grammar.dart': r'''
import 'package:petitparser/petitparser.dart';
import 'external_mixin.dart';

part 'part_mixin.dart';

class CombinedGrammar extends GrammarDefinition<Object?>
    with PartMixin, ExternalMixin {
  @override
  Parser<Object?> start() => seq2(ref0(fromPart), ref0(extRule).star()).end();
}
''',
        'part_mixin.dart': r'''
part of 'main_grammar.dart';

mixin PartMixin on GrammarDefinition<Object?> {
  Parser<Object?> fromPart() => ref0(fromPart);
}
''',
      });

      final mainUnit = units[1].unit;
      final partUnit = units[2].unit;
      final cache = UnitGraphCache.forUnit(
        mainUnit,
        allUnits: [mainUnit, partUnit],
      );

      // `fromPart()` in the `part` file has direct left recursion and IS caught.
      final leftRec = cache.issuesFor(GraphIssueKind.leftRecursion);
      check(leftRec).length.equals(1);
      check(leftRec.single.primarySpan!.filePath).endsWith('part_mixin.dart');

      // `extRule()` from imported library degraded to OpaqueParser, so
      // `ref0(extRule).star()` emits ZERO false `nullable_repeater` warnings.
      check(cache.issuesFor(GraphIssueKind.nullableRepeater)).isEmpty;
    });

    test('evaluates dynamic sorted choice list conservatively with zero false shadowing', () async {
      final units = await _resolveFiles(tempDir, {
        'sorted_ops.dart': r'''
import 'package:petitparser/petitparser.dart';

const _ops = ['=', '=='];
final p = (_ops.toList()..sort((a, b) => b.length.compareTo(a.length)))
    .map(string)
    .toChoiceParser();
''',
      });

      final cache = UnitGraphCache.forUnit(units.single.unit);
      check(cache.issuesFor(GraphIssueKind.shadowedChoice)).isEmpty;
    });

    test(
      'degrades invalid PetitParser assertions cleanly without crashing',
      () async {
        final units = await _resolveFiles(tempDir, {
          'invalid_asserts.dart': r'''
import 'package:petitparser/petitparser.dart';

final badRepeat = char('a').repeat(5, 2);
final badTimes = char('a').times(-1);
final badRepeatStr = char('a').repeatString(5, 2);
final badLazy = any().repeatLazy(char(';'), 4, 1);
final badGreedy = any().repeatGreedy(char(';'), 4, 1);
final badSep = char('a').repeatSeparated(char(','), 4, 1);
final badRange = range('z', 'a');
final badPred = predicate(0, (s) => true, 'empty');

Parser<Object?> badGroupOptional() {
  final b = ExpressionBuilder<Object?>();
  b.primitive(digit());
  b.group()
    ..optional(1)
    ..optional(2);
  return b.build();
}
''',
        });

        final cache = UnitGraphCache.forUnit(units.single.unit);
        check(cache.evaluation.standaloneParsers).length.equals(9);
        check(cache.issues).isEmpty;
      },
    );

    test('preserves AST-keyed callback/constant identity and handles const lists, collection-for, and .then() non-flattening', () async {
      final units = await _resolveFiles(tempDir, {
        'callbacks_and_collections.dart': r'''
import 'package:petitparser/petitparser.dart';

final kwOrIdent =
    letter().plusString().where((s) => s == 'if') |
    letter().plusString().where((s) => s == 'else');

final predChoice =
    predicate(1, (s) => s == 'a', 'id') |
    predicate(1, (s) => s == 'b', 'id');

final callCcChoice =
    any().callCC((c, ctx) => c(ctx)) |
    any().callCC((c, ctx) => ctx.failure('no'));

final diffConstants = char('a').constant(1) | char('a').constant(2);
final sameConstants = char('a').constant(1) | char('a').constant(1);

final sharedWhere = char('a').where((c) => c == 'a');
final dupWhere = sharedWhere | sharedWhere;

const kOps = ['=', '=='];
final mappedConstOps = kOps.map(string).toChoiceParser();
final forConstOps = [for (final op in const ['+', '++']) string(op)]
    .toChoiceParser();

final trimThenChar = letter().trim().then(char('a'));
''',
      });

      final unit = units.single.unit;
      final src = units.single.content;
      final cache = UnitGraphCache.forUnit(unit);

      // Distinct .where / predicate / .callCC / .constant(1 vs 2) produce
      // zero false positives, while same constant & shared variable repeat DO
      // fire `repeated_choice`.
      final repeated = cache.issuesFor(GraphIssueKind.repeatedChoice);
      check(repeated).length.equals(2);
      final repeatedTexts = [
        for (final issue in repeated)
          src.substring(issue.primarySpan!.offset, issue.primarySpan!.end),
      ];
      check(repeatedTexts).contains("char('a').constant(1)");
      check(repeatedTexts).contains('sharedWhere');

      // Both `kOps.map(string)` and `[for (final op in const ['+', '++']) ...]`
      // catch `shadowed_choice`.
      final shadowed = cache.issuesFor(GraphIssueKind.shadowedChoice);
      check(shadowed).length.equals(2);

      // `letter().trim().then(char('a'))` does NOT flatten TrimmingParser;
      // child 0 is `letter().trim()` and child 1 is `char('a')`.
      final trimThen = cache.evaluation.standaloneParsers.singleWhere(
        (p) => p.name == 'trimThenChar',
      );
      final origins = cache.evaluation.origins;
      final child0 = origins.childSpanFor(trimThen.parser, 0)!;
      final child1 = origins.childSpanFor(trimThen.parser, 1)!;
      check(src.substring(child0.offset, child0.end)).equals('letter().trim()');
      check(src.substring(child1.offset, child1.end)).equals("char('a')");
    });

    test('handles partial resolve, composite resolve in main, escaping settables, cascaded ExpressionBuilder, and top-level ref0', () async {
      final units = await _resolveFiles(tempDir, {
        'edge_cases.dart': r'''
import 'package:petitparser/petitparser.dart';

// 1. Partial resolve: `a` resolved, `b` left unresolved.
Parser<Object?> partialResolve() {
  final a = undefined<String>()..set(char('a'));
  final ra = resolve(a);
  final b = undefined<String>()..set(char('b'));
  return seq2(ra, b);
}

// 2. Imperative block: `p` embedded in `q` and resolved via `resolve(q)`.
void resolvedViaCompositeInMain() {
  final p = undefined<String>();
  p.set(char('a'));
  final q = seq2(char('('), p);
  final r = resolve(q);
  r.parse('(a');
}

// 3. Imperative block: unset `p` resolved via `resolve(p)` MUST still warn.
void unsetResolvedInMain() {
  final p = undefined<String>();
  final r = resolve(p);
  r.parse('a');
}

// 4. Escaping settables via helper & local function: zero false warnings.
void wireHelper(SettableParser<String> p) => p.set(char('a'));

Parser<String> setViaHelper() {
  final p = undefined<String>();
  wireHelper(p);
  return resolve(p);
}

Parser<String> setViaLocalFn() {
  final p = undefined<String>();
  void wire() => p.set(char('a'));
  wire();
  return resolve(p);
}

// 5. Top-level cascade & class field `.set(...)`.
final topUndef = undefined<String>();
final topResolved = resolve(topUndef..set(char('a')));

class FieldSetGrammar extends GrammarDefinition<String> {
  final _p = undefined<String>();
  @override
  Parser<String> start() {
    _p.set(char('a'));
    return _p.end();
  }
}

// 6. Cascaded `ExpressionBuilder()..primitive(...)..group().prefix(...)`.
final cascadedBuilder = (ExpressionBuilder<Object?>()
      ..primitive(digit())
      ..group().prefix(char('-').optional(), (_, v) => v))
    .build();

// 7. Top-level recursive functions resolved via `resolve(ref0(...))` &
//    independent unresolved `ref0(...)` span isolation.
Parser<Object?> topExpr() => seq2(char('a'), ref0(topTerm));
Parser<Object?> topTerm() => char('b');
final resolvedTop = resolve(ref0(topExpr));

Parser<String> sharedRule() => char('z');
final okRef = resolve(ref0(sharedRule));
final badRef = ref0(sharedRule);

// 8. Factory explicitly returning `SettableParser` by design.
SettableParser<String> makeSlot() => undefined<String>()..set(char('a'));
''',
      });

      final src = units.single.content;
      final cache = UnitGraphCache.forUnit(units.single.unit);

      // Unnecessary resolvable: ONLY `b` in `partialResolve` AND `badRef`'s
      // `ref0(sharedRule)` (NOT `okRef`'s `ref0(sharedRule)`!).
      final unnec = cache.issuesFor(GraphIssueKind.unnecessaryResolvable);
      check(unnec).length.equals(2);
      final bOffset = src.indexOf(
        'undefined<String>()',
        src.indexOf('final b ='),
      );
      final badRefOffset = src.indexOf(
        'ref0(sharedRule)',
        src.indexOf('final badRef ='),
      );
      check(unnec.map((i) => i.primarySpan!.offset).toSet())
          .deepEquals({bOffset, badRefOffset});

      // Unresolved settable: ONLY `p` inside `unsetResolvedInMain`.
      final unres = cache.issuesFor(GraphIssueKind.unresolvedSettable);
      check(unres).length.equals(1);
      final unsetMainOffset = src.indexOf(
        'undefined<String>()',
        src.indexOf('unsetResolvedInMain'),
      );
      check(unres.single.primarySpan!.offset).equals(unsetMainOffset);

      // Cascaded `ExpressionBuilder..group().prefix(char('-').optional(), ...)`.
      final nullRep = cache.issuesFor(GraphIssueKind.nullableRepeater);
      check(nullRep).length.equals(1);
      final prefixSpan = nullRep.single.primarySpan!;
      check(src.substring(prefixSpan.offset, prefixSpan.end))
          .equals("char('-').optional()");
    });

    test('captures static Dart return types on RuleSummary', () async {
      final units = await _resolveFiles(tempDir, {
        'types.dart': '''
import 'package:petitparser/petitparser.dart';

class TypedGrammar extends GrammarDefinition<String> {
  @override
  Parser<String> start() => ref0(word).end();

  Parser<int> count() => digit().plus().flatten().map(int.parse);

  Parser word() => letter().plus().flatten();
}

final rootParser = seq2(partA, partB);
final Parser<String> partA = char('a');
final partB = char('b');
''',
      });

      final cache = UnitGraphCache.forUnit(units.single.unit);
      final typed = cache.evaluation.grammars.firstWhere(
        (g) => g.name == 'TypedGrammar',
      );
      final typedAnalysis = RuleAnalysis(typed);
      String? typeOf(RuleAnalysis analysis, String name) {
        final key = analysis.grammar.rules.keys.firstWhere(
          (k) => k.name == name,
        );
        return analysis.summaryFor(key)?.returnType;
      }

      check(typeOf(typedAnalysis, 'start')).equals('Parser<String>');
      check(typeOf(typedAnalysis, 'count')).equals('Parser<int>');
      check(typeOf(typedAnalysis, 'word')).equals('Parser<dynamic>');

      final implicit = cache.evaluation.grammars.firstWhere(
        (g) => g.isImplicit && g.name == 'rootParser',
      );
      final implicitAnalysis = RuleAnalysis(implicit);
      check(typeOf(implicitAnalysis, 'partA')).equals('Parser<String>');
      check(typeOf(implicitAnalysis, 'partB')).equals('Parser<String>');
      check(typeOf(implicitAnalysis, 'rootParser')).isNotNull();
    });

    test('resolves ref/ref0/ref1 across non-GrammarDefinition classes, '
        'external methods, and local functions', () async {
      final units = await _resolveFiles(tempDir, {
        'non_grammar_refs.dart': r'''
import 'package:petitparser/petitparser.dart';

class PlainParser {
  Parser<String> build() => resolve<String>(ref0(event));

  Parser<String> event() => [
    ref0(tag),
    ref0(number),
  ].toChoiceParser();

  Parser<String> tag() => ref1(token, letter().plusString());
  Parser<String> number() => ref1(token, digit().plusString());
  Parser<String> token(Parser<String> inner) => inner.trim();
}

class Helper {
  static Parser<String> staticRule() => char('s');
  Parser<String> expr() => char('h');
}

class GrammarWithExternalRef extends GrammarDefinition<String> {
  final Helper other = Helper();

  @override
  Parser<String> start() => seq2(ref0(expr), ref0(other.expr)).flatten().end();

  Parser<String> expr() => char('g');
}

Parser<String> sharedStandalone() => char('z');
final okHelperRef = resolve(ref0(Helper.staticRule));
final okStandaloneRef = resolve(ref0(sharedStandalone));
final badStandaloneRef = ref0(sharedStandalone);

Parser<String> withLocalRefs() {
  Parser<String> localParam(Parser<String> p, [String sep = ',']) =>
      seq2(p, string(sep)).flatten();
  Parser<String> localRule() => ref1(localParam, letter());
  return resolve(ref0(localRule));
}
''',
      });

      final src = units.single.content;
      final cache = UnitGraphCache.forUnit(units.single.unit);

      // PlainParser is synthesized as an implicit grammar whose
      // declarationSpan sits on the class name, with all rules resolved,
      // zero OpaqueParser nodes, populated callers/callees, and tracked
      // parametrized helper `token`.
      final plain = cache.evaluation.grammars.firstWhere(
        (g) => g.isImplicit && g.name == 'PlainParser',
      );
      check(plain.declarationSpan.offset).equals(src.indexOf('PlainParser'));
      check(plain.rules.keys.map((k) => k.name).toSet())
          .deepEquals({'build', 'event', 'tag', 'number'});
      for (final wrapper in plain.rules.values) {
        check(allParser(wrapper).any((n) => n is OpaqueParser)).isFalse;
      }

      final analysis = RuleAnalysis(plain);
      RuleKey keyOf(String name) =>
          plain.rules.keys.firstWhere((k) => k.name == name);
      final buildSummary = analysis.summaryFor(keyOf('build'))!;
      final eventSummary = analysis.summaryFor(keyOf('event'))!;
      check(buildSummary.callees.map((k) => k.name)).deepEquals(['event']);
      check(eventSummary.callers.map((k) => k.name)).deepEquals(['build']);
      check(eventSummary.callees.map((k) => k.name).toSet())
          .deepEquals({'tag', 'number'});

      final tokenKey = plain.parametrizedRules.keys.firstWhere(
        (k) => k.name == 'token',
      );
      check(plain.parametrizedRules[tokenKey]).equals(1);
      check(plain.origins.refCallSites[tokenKey]!.length).equals(2);

      // `ref0(other.expr)` inside GrammarWithExternalRef must resolve to
      // `Helper.expr` ('h'), NOT `this.expr` ('g').
      final extGrammar = cache.evaluation.grammars.firstWhere(
        (g) => g.name == 'GrammarWithExternalRef',
      );
      final extStart = extGrammar.startParser!;
      final extResult = extStart.parse('gh');
      check(extResult is Success).isTrue;
      check(extStart.parse('gg') is Failure).isTrue;

      // Local ref0/ref1 + default arg resolves without opaque nodes.
      final localStandalone = cache.evaluation.standaloneParsers.firstWhere(
        (s) => s.name == 'withLocalRefs',
      );
      check(allParser(localStandalone.parser).any((n) => n is OpaqueParser))
          .isFalse;
      check(localStandalone.parser.parse('a,') is Success).isTrue;

      // `okHelperRef` is wrapped in resolve(...); only `badStandaloneRef`
      // should be flagged as `unnecessary_resolvable`, and no false
      // `unresolved_settable` should be emitted for PlainParser.
      final unnec = cache.issuesFor(GraphIssueKind.unnecessaryResolvable);
      check(unnec.length).equals(1);
      check(unnec.single.primarySpan!.offset).equals(
        src.indexOf(
          'ref0(sharedStandalone)',
          src.indexOf('final badStandaloneRef ='),
        ),
      );
      check(cache.issuesFor(GraphIssueKind.unresolvedSettable)).isEmpty;
    });

    test('describes opaque constructor and indexed expressions without AST Impl names', () async {
      final units = await _resolveFiles(tempDir, {
        'custom_opaque.dart': r'''
import 'package:petitparser/petitparser.dart';

class MyCustomParser extends Parser<String> {
  MyCustomParser();
  MyCustomParser.named(int minLen) : _minLen = minLen;
  final int _minLen = 0;

  @override
  Result<String> parseOn(Context context) => context.failure('nope');

  @override
  MyCustomParser copy() => MyCustomParser.named(_minLen);
}

final List<Parser<String>> parsers = [char('a')];

class CustomOpaqueGrammar extends GrammarDefinition<Object?> {
  @override
  Parser<Object?> start() => MyCustomParser();

  Parser<Object?> namedCtor() => MyCustomParser.named(42);

  Parser<Object?> indexed() => parsers[0];
}
''',
      });

      final cache = UnitGraphCache.forUnit(units.single.unit);
      final grammar = cache.evaluation.grammars.firstWhere(
        (g) => g.name == 'CustomOpaqueGrammar',
      );
      final startOpaque = allParser(grammar.startParser!)
          .whereType<OpaqueParser>()
          .single;
      check(startOpaque.description).equals('MyCustomParser()');
      check(startOpaque.description.contains('Impl')).isFalse;
      check(startOpaque.failureMessage).equals(
        "Custom parser 'MyCustomParser()' cannot run in Static mode; "
        'switch to Live mode',
      );

      final namedParser = grammar.rules.entries
          .firstWhere((e) => e.key.name == 'namedCtor')
          .value;
      final namedOpaque = allParser(namedParser)
          .whereType<OpaqueParser>()
          .single;
      check(namedOpaque.description).equals('MyCustomParser.named(...)');
      check(namedOpaque.description.contains('Impl')).isFalse;

      final indexedParser = grammar.rules.entries
          .firstWhere((e) => e.key.name == 'indexed')
          .value;
      final indexedOpaque = allParser(indexedParser)
          .whereType<OpaqueParser>()
          .single;
      check(indexedOpaque.description).equals('parsers[...]');
      check(indexedOpaque.failureMessage).equals(
        "Dynamic indexed expression 'parsers[...]' cannot run in Static mode; "
        'switch to Live mode',
      );

      final runResult = StaticRunner.runGrammar(grammar, 'abc');
      check(runResult.isSuccess).isFalse;
      check(runResult.failureMessage).equals(
        "Custom parser 'MyCustomParser()' cannot run in Static mode; "
        'switch to Live mode',
      );
    });
  });

  group('GrammarDefinition build() / buildFrom() and scope-aware string evaluation', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('pp_build_and_strings_');
      final targetConfig = File(
        '${tempDir.path}/.dart_tool/package_config.json',
      );
      writeResolvedPackageConfig(targetConfig);
      File('${tempDir.path}/pubspec.yaml').writeAsStringSync('''
name: temp_build_pkg
environment:
  sdk: ^3.14.0
dependencies:
  petitparser: ^7.3.0
''');
    });

    tearDown(() {
      tempDir.deleteSync(recursive: true);
    });

    test('resolves build() and buildFrom() statically including forward refs, supertype vars, and mixins', () async {
      final units = await _resolveFiles(tempDir, {
        'build_cases.dart': r'''
import 'package:petitparser/petitparser.dart';

final _def = CalcGrammar();
final Parser<dynamic> builtBeforeDecl = _def.build();
final Parser<dynamic> builtInline = CalcGrammar().build();
final Parser<dynamic> builtRef0 = _def.buildFrom(ref0(_def.item));
final Parser<dynamic> builtDirect = _def.buildFrom(_def.item());
final Parser<dynamic> builtParam = _def.buildFrom(ref1(_def.delim, '"'));
final Parser<dynamic> builtSeq = _def.buildFrom(seq2(ref0(_def.item), char('!')));
final GrammarDefinition _asBase = CalcGrammar();
final Parser<dynamic> builtBase = _asBase.build();

class CalcGrammar extends GrammarDefinition {
  late final Parser<dynamic> selfBuilt = buildFrom(ref0(item)).end();

  @override
  Parser start() => ref0(item).plusSeparated(char(',')).end();

  Parser item() => digit().plusString();

  Parser delim(String q) => seq3(char(q), letter().plusString(), char(q));

  Parser<dynamic> useSelfBuilt() => selfBuilt;
}

class NullableGrammar extends GrammarDefinition {
  @override
  Parser start() => char('a').optional();
}

final Parser<dynamic> badOuter = NullableGrammar().build().star();

abstract class AbstractGrammar extends GrammarDefinition {
  Parser helper() => char('x');
}

final AbstractGrammar? _maybeAbstract = null;
final Parser<dynamic> abstractBuilt = _maybeAbstract!.build();

class CycleA extends GrammarDefinition {
  @override
  Parser start() => CycleB().build();
}

class CycleB extends GrammarDefinition {
  @override
  Parser start() => CycleA().build();
}
''',
      });

      final cache = UnitGraphCache.forUnit(units.single.unit);
      final eval = cache.evaluation;

      EvaluatedStandaloneParser findStandalone(String name) =>
          eval.standaloneParsers.firstWhere((s) => s.name == name);

      for (final name in [
        'builtBeforeDecl',
        'builtInline',
        'builtRef0',
        'builtDirect',
        'builtParam',
        'builtSeq',
        'builtBase',
      ]) {
        final p = findStandalone(name).parser;
        check(
          because: '$name should contain no OpaqueParser',
          allParser(p).whereType<OpaqueParser>(),
        ).isEmpty;
      }

      check(findStandalone('builtInline').parser.parse('1,23') is Success)
          .isTrue;
      check(findStandalone('builtBeforeDecl').parser.parse('42') is Success)
          .isTrue;
      check(findStandalone('builtRef0').parser.parse('99') is Success).isTrue;
      check(findStandalone('builtDirect').parser.parse('7') is Success).isTrue;
      check(findStandalone('builtParam').parser.parse('"ok"') is Success)
          .isTrue;
      check(findStandalone('builtSeq').parser.parse('5!') is Success).isTrue;
      check(findStandalone('builtBase').parser.parse('1,2') is Success).isTrue;

      final calcGrammar = eval.grammars.firstWhere(
        (g) => g.name == 'CalcGrammar',
      );
      final selfBuiltKey = calcGrammar.rules.keys.firstWhere(
        (k) => k.name == 'selfBuilt',
      );
      check(
        allParser(calcGrammar.rules[selfBuiltKey]!).whereType<OpaqueParser>(),
      ).isEmpty;

      // Mutual build cycle degrades cleanly to OpaqueParser without crashing.
      final cycleA = eval.grammars.firstWhere((g) => g.name == 'CycleA');
      check(allParser(cycleA.startParser!).whereType<OpaqueParser>())
          .isNotEmpty;

      // Abstract/nullable receiver degrades cleanly.
      check(
        allParser(findStandalone('abstractBuilt').parser)
            .whereType<OpaqueParser>(),
      ).isNotEmpty;

      // Zero false `unnecessary_resolvable` or `unused_parser` for CalcGrammar.
      final calcUnused = cache.issues.where(
        (i) =>
            i.kind == GraphIssueKind.unusedParser &&
            i.message.contains("'item'"),
      );
      check(calcUnused).isEmpty;
      final unnec = cache.issues.where(
        (i) => i.kind == GraphIssueKind.unnecessaryResolvable,
      );
      check(unnec).isEmpty;

      // Real outer bug `NullableGrammar().build().star()` is still reported.
      final outerNullable = cache.issues.where(
        (i) => i.kind == GraphIssueKind.nullableRepeater,
      );
      check(outerNullable).isNotEmpty;
    });

    test(
      'resolves cross-library GrammarDefinition.build() via supplementaryUnits',
      () async {
        final units = await _resolveFiles(tempDir, {
          'lib_grammar.dart': r'''
import 'package:petitparser/petitparser.dart';

class SharedGrammar extends GrammarDefinition {
  @override
  Parser start() => ref0(word).end();
  Parser word() => letter().plusString();
}
''',
          'consumer.dart': r'''
import 'package:petitparser/petitparser.dart';
import 'lib_grammar.dart';

final Parser<dynamic> sharedParser = SharedGrammar().build();
''',
        });

        final eval = SymbolicParserEvaluator.evaluate(
          units[1].unit,
          supplementaryUnits: [units[0].unit],
        );
        final standalone = eval.standaloneParsers.singleWhere(
          (s) => s.name == 'sharedParser',
        );
        check(allParser(standalone.parser).whereType<OpaqueParser>()).isEmpty;
        check(standalone.parser.parse('hello') is Success).isTrue;
        check(standalone.parser.parse('123') is Success).isFalse;
      },
    );

    test('resolves dynamic string concatenation, repetition, final vars, +=, and pure string methods', () async {
      final units = await _resolveFiles(tempDir, {
        'string_ops.dart': r'''
import 'package:petitparser/petitparser.dart';

final String topChars = 'abc:def';
final String strippedChars = topChars.replaceFirst(':', '');
String mutableGlobal = 'dyn';

class StringOpsGrammar extends GrammarDefinition {
  final String prefix = 'kw_';

  @override
  Parser start() => seq5(
    ref1(delimitedString, '"'),
    char(' '),
    ref1(repeated, 'x'),
    char(' '),
    ref0(combined),
  ).end();

  Parser<String> delimitedString(String quote) => seq3(
    char(quote),
    [
      string(r'\' + quote),
      char(r'\').seq(any()),
      pattern('^$quote' '\r\n\\\\'),
    ].toChoiceParser().star().flatten(),
    char(quote),
  ).map3((_, content, _) => content);

  Parser<String> repeated(String ch) => string(ch * 3);

  Parser<String> combined() {
    var acc = prefix;
    acc += ['1', '2'].join('');
    final ch = String.fromCharCode(33);
    final flag = acc.length > 0;
    final tag = flag ? acc + ch : 'fallback';
    return string(tag);
  }

  Parser<String> fromTopFinal() => pattern(strippedChars);

  Parser<String> fromMutableGlobal() => string(mutableGlobal);

  Parser<String> fromParamDynamic(String s) => string(s);
}
''',
      });

      final cache = UnitGraphCache.forUnit(units.single.unit);
      final grammar = cache.evaluation.grammars.single;
      final start = grammar.startParser!;
      check(allParser(start).whereType<OpaqueParser>()).isEmpty;
      check(start.parse(r'"hello \"world\"" xxx kw_12!') is Success).isTrue;

      final fromTopFinal = grammar.rules.entries
          .firstWhere((e) => e.key.name == 'fromTopFinal')
          .value;
      check(allParser(fromTopFinal).whereType<OpaqueParser>()).isEmpty;
      check(fromTopFinal.parse('a') is Success).isTrue;
      check(fromTopFinal.parse(':') is Success).isFalse;

      // Mutable top-level variables must remain opaque (soundness).
      final fromMutable = grammar.rules.entries
          .firstWhere((e) => e.key.name == 'fromMutableGlobal')
          .value;
      check(allParser(fromMutable).whereType<OpaqueParser>()).isNotEmpty;
    });

    test(
      'GrammarGraphAnalysis computes order-independent followSets for mixins '
      'with one scoped Analyzer and zero spurious synthetic-root diagnostics',
      () async {
        final units = await _resolveFiles(tempDir, {
          'callee_first.dart': r'''
import 'package:petitparser/petitparser.dart';

mixin CalleeFirst on GrammarDefinition {
  Parser<String> number() => digit().plusString();
  Parser<Object?> stmt() => seq2(ref0(number), char(';'));
  Parser<Object?> item() => seq2(ref0(number), char(','));
}
''',
          'caller_first.dart': r'''
import 'package:petitparser/petitparser.dart';

mixin CallerFirst on GrammarDefinition {
  Parser<Object?> stmt() => seq2(ref0(number), char(';'));
  Parser<Object?> item() => seq2(ref0(number), char(','));
  Parser<String> number() => digit().plusString();
}
''',
        });

        List<String> followLabelsForNumber(SymbolicEvaluationResult eval) {
          final grammar = eval.grammars.single;
          final analysis = GrammarGraphAnalysis.build(grammar);
          // All uncovered rules share a single combined scoped Analyzer.
          check(analysis.startAnalyzer).isNull;
          check(analysis.allAnalyzers.length).equals(1);

          // Synthetic scoped root must never leak spurious diagnostics.
          check(
            GraphCorrectnessLinter.lint(
              eval,
              grammarAnalyses: {grammar: analysis},
            ),
          ).isEmpty;
          check(
            GraphCorrectnessLinter.lintPerformance(
              eval,
              grammarAnalyses: {grammar: analysis},
            ),
          ).isEmpty;
          check(
            GraphCorrectnessLinter.lintDuplicates(
              eval,
              grammarAnalyses: {grammar: analysis},
            ),
          ).isEmpty;
          check(
            GraphCorrectnessLinter.lintOverlappingChoices(
              eval,
              grammarAnalyses: {grammar: analysis},
            ),
          ).isEmpty;

          final ruleAnalysis = RuleAnalysis(grammar, graphAnalysis: analysis);
          final numKey = grammar.rules.keys.singleWhere(
            (k) => k.name == 'number',
          );
          final labels =
              ruleAnalysis.followSet(numKey).map((t) => t.label).toList()
                ..sort();
          return labels;
        }

        final evalCalleeFirst = SymbolicParserEvaluator.evaluate(units[0].unit);
        final evalCallerFirst = SymbolicParserEvaluator.evaluate(units[1].unit);
        final labels1 = followLabelsForNumber(evalCalleeFirst);
        final labels2 = followLabelsForNumber(evalCallerFirst);

        check(labels1).deepEquals(labels2);
        check(labels1.any((l) => l.contains(';'))).isTrue;
        check(labels1.any((l) => l.contains(','))).isTrue;
      },
    );
  });
}
