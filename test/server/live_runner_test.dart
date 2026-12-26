import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:checks/checks.dart';
import 'package:dart_mcp/client.dart';
import 'package:json_rpc_2/json_rpc_2.dart' as rpc;
import 'package:path/path.dart' as p;
import 'package:petitparser_tools/petitparser_tools.dart';
import 'package:stream_channel/stream_channel.dart';
import 'package:test/test.dart';

import '../static_analysis/test_helpers.dart';

/// Creates a realistic Dart package on disk with a valid `package_config.json`
/// (including the package itself + `petitparser` from the workspace pub cache).
Directory _createLivePackage({
  String packageName = 'live_sample_pkg',
  bool includePackageConfig = true,
}) {
  final dir = Directory.systemTemp.createTempSync('pp_live_test_');
  File(p.join(dir.path, 'pubspec.yaml')).writeAsStringSync('''
name: $packageName
environment:
  sdk: ^3.10.0
dependencies:
  petitparser: ^7.3.0
''');

  if (includePackageConfig) {
    final workspaceConfigPath = _locateWorkspacePackageConfig();
    writeResolvedPackageConfig(
      File(p.join(dir.path, '.dart_tool', 'package_config.json')),
      sourceConfig: File(workspaceConfigPath),
      extraPackage: {
        'name': packageName,
        'rootUri': '..',
        'packageUri': 'lib/',
        'languageVersion': '3.10',
      },
    );
  }

  // Main rich grammar with real AST nodes, .where(), .map(), print(),
  // dynamic keyword sets, custom Parser subclass, and various eligibility cases.
  File(p.join(dir.path, 'lib', 'rich_grammar.dart'))
    ..createSync(recursive: true)
    ..writeAsStringSync(r'''
import 'package:petitparser/petitparser.dart';

class SumExpr {
  const SumExpr(this.terms);
  final List<int> terms;
  int get total => terms.fold(0, (a, b) => a + b);
  @override
  String toString() => 'SumExpr(terms: $terms, total: $total)';
}

/// Custom Parser subclass testing live runtime execution impossible in Static Mode.
class BalancedParensParser extends Parser<String> {
  @override
  Result<String> parseOn(Context context) {
    final buf = context.buffer;
    var pos = context.position;
    if (pos >= buf.length || buf[pos] != '(') {
      return context.failure('expected "("');
    }
    var depth = 0;
    final start = pos;
    while (pos < buf.length) {
      if (buf[pos] == '(') depth++;
      if (buf[pos] == ')') depth--;
      pos++;
      if (depth == 0) {
        return context.success(buf.substring(start, pos), pos);
      }
    }
    return context.failure('unclosed "("');
  }

  @override
  BalancedParensParser copy() => BalancedParensParser();
}

const Set<String> _reservedKeywords = {'if', 'else', 'while'};

class RichCalcGrammar extends GrammarDefinition<SumExpr> {
  @override
  Parser<SumExpr> start() => ref0(expr).end();

  Parser<SumExpr> expr() => ref0(evenNumber)
      .plusSeparated(char('+').trim())
      .map((s) {
        print('parsed ${s.elements.length} term(s)');
        return SumExpr(s.elements);
      });

  /// Real .where() predicate rejecting odd numbers (Static Mode skips .where!).
  Parser<int> evenNumber() => digit()
      .plus()
      .flatten(message: 'number expected')
      .map(int.parse)
      .where((n) => n.isEven, message: 'even number required');

  /// Dynamic keyword exclusion via .where() + Set lookup.
  Parser<String> identifier() => letter()
      .seq(word().star())
      .flatten()
      .where((id) => !_reservedKeywords.contains(id), message: 'reserved keyword');

  /// Custom Parser<T> subclass.
  Parser<String> parens() => BalancedParensParser();

  Parser<String> _privateHelper() => char('x');

  Parser<T> spaced<T>(Parser<T> p) => p.trim();
}

/// Private grammar class (ineligible without factory).
class _SecretGrammar extends GrammarDefinition<String> {
  @override
  Parser<String> start() => char('s').end();
}

/// Abstract grammar class (ineligible without factory).
abstract class BaseGrammar extends GrammarDefinition<String> {
  @override
  Parser<String> start() => ref0(wordRule).end();

  Parser<String> wordRule();
}

class ConcreteSubGrammar extends BaseGrammar {
  @override
  Parser<String> wordRule() => letter().plus().flatten();
}

/// Abstract grammar with a public unnamed factory constructor (auto-eligible!).
abstract class FactoryBackedGrammar extends GrammarDefinition<String> {
  factory FactoryBackedGrammar() => _FactoryBackedImpl();

  @override
  Parser<String> start() => char('f').end();
}

class _FactoryBackedImpl extends GrammarDefinition<String>
    implements FactoryBackedGrammar {
  @override
  Parser<String> start() => string('ok').end();
}

/// Mixin grammar (ineligible without factory).
mixin SharedRuleMixin on GrammarDefinition {
  Parser<String> wordToken() => letter().plus().flatten();
}

/// Generic grammar (requires factory with type args).
class GenericBoxGrammar<T extends num> extends GrammarDefinition<List<T>> {
  @override
  Parser<List<T>> start() => digit().plus().flatten().map((_) => <T>[]).end();
}

/// Non-zero-arg constructor grammar with a named zero-arg constructor suggestion.
class ParametrizedGrammar extends GrammarDefinition<String> {
  ParametrizedGrammar(this.prefix, {required this.minDigits});
  ParametrizedGrammar.standard() : prefix = '#', minDigits = 2;

  final String prefix;
  final int minDigits;

  @override
  Parser<String> start() =>
      (string(prefix) & digit().repeat(minDigits, unbounded)).flatten().end();
}

/// Standalone parsers covering all declaration shapes.
final Parser<int> topLevelEven = digit()
    .plus()
    .flatten()
    .map(int.parse)
    .where((n) => n.isEven, message: 'must be even');

Parser<String> get topLevelGetter => string('hello').end();

Parser<String> topLevelZeroArgFn() => string('fn').end();

Parser<String> topLevelParamFn(String tag) => string(tag).end();

final Parser<String> _privateStandalone = char('p');

class ParserHolder {
  static final Parser<String> staticField = string('static').end();
  final Parser<String> instanceField = string('inst').end();
}

void helperWithInline() {
  final localP = char('z').plus();
  localP.parse('zz');
}
''');

  // Flutter-importing library (both direct and transitive).
  File(p.join(dir.path, 'lib', 'flutter_bridge.dart'))
    ..createSync(recursive: true)
    ..writeAsStringSync(r'''
import 'package:flutter/widgets.dart';
export 'package:flutter/widgets.dart';
''');

  File(p.join(dir.path, 'lib', 'flutter_grammar.dart'))
    ..createSync(recursive: true)
    ..writeAsStringSync(r'''
import 'package:petitparser/petitparser.dart';
import 'flutter_bridge.dart';

class FlutterGrammar extends GrammarDefinition<String> {
  @override
  Parser<String> start() => letter().plus().flatten().end();
}
''');

  // Safety fixtures: fatal left recursion, nullable repeater, and infinite loop in .map().
  File(p.join(dir.path, 'lib', 'unsafe_grammar.dart'))
    ..createSync(recursive: true)
    ..writeAsStringSync(r'''
import 'package:petitparser/petitparser.dart';

class LeftRecGrammar extends GrammarDefinition<Object?> {
  @override
  Parser start() => ref0(expr).end();
  Parser expr() => (ref0(expr) & char('a')) | char('a');
}

class NullableRepeatGrammar extends GrammarDefinition<Object?> {
  @override
  Parser start() => char('a').optional().star().end();
}

class InfiniteMapGrammar extends GrammarDefinition<String> {
  @override
  Parser<String> start() => char('!').map((v) {
    while (true) {}
  });
}

class ThrowingMapGrammar extends GrammarDefinition<String> {
  @override
  Parser<String> start() => char('!').map((v) {
    throw FormatException('boom from user map');
  });
}
''');

  return dir;
}

String _locateWorkspacePackageConfig() {
  var dir = Directory.current.path;
  while (true) {
    final candidate = p.join(dir, '.dart_tool', 'package_config.json');
    if (File(candidate).existsSync()) return candidate;
    final parent = p.dirname(dir);
    if (parent == dir) {
      throw StateError(
        'Could not locate workspace .dart_tool/package_config.json',
      );
    }
    dir = parent;
  }
}

void main() {
  group('LiveEligibilityChecker (static ClassElement checks)', () {
    late Directory pkgDir;
    late PetitParserIdeService service;

    setUp(() {
      pkgDir = _createLivePackage();
      service = PetitParserIdeService(
        livePool: LiveRunnerPool(defaultTimeout: const Duration(seconds: 45)),
      );
    });

    tearDown(() async {
      await service.dispose();
      if (pkgDir.existsSync()) pkgDir.deleteSync(recursive: true);
    });

    test('classifies concrete, private, abstract, factory-backed, mixin, generic, parametrized, and rules accurately', () async {
      final richFile = p.join(pkgDir.path, 'lib', 'rich_grammar.dart');

      // 1. Concrete zero-arg GrammarDefinition -> eligible.
      final concrete = await service.checkLiveEligibility(
        filePath: richFile,
        grammarName: 'RichCalcGrammar',
      );
      check(concrete['eligible']).equals(true);
      check(concrete['targetKind']).equals('grammar');
      check(concrete['libraryImportUri'])
          .equals('package:live_sample_pkg/rich_grammar.dart');
      check(concrete['factoryKey'])
          .equals('package:live_sample_pkg/rich_grammar.dart#RichCalcGrammar');
      check(concrete['hasUnsavedChanges']).equals(false);
      check(concrete['hasFlutterImport']).equals(false);

      // 2. Private class -> ineligible (private_class).
      final priv = await service.checkLiveEligibility(
        filePath: richFile,
        grammarName: '_SecretGrammar',
      );
      check(priv['eligible']).equals(false);
      check(priv['reasonKind']).equals('private_class');

      // 3. Abstract class -> ineligible (abstract_class), eligible with factory!
      final abs = await service.checkLiveEligibility(
        filePath: richFile,
        grammarName: 'BaseGrammar',
      );
      check(abs['eligible']).equals(false);
      check(abs['reasonKind']).equals('abstract_class');

      final absWithFactory = await service.checkLiveEligibility(
        filePath: richFile,
        grammarName: 'BaseGrammar',
        factories: {
          'package:live_sample_pkg/rich_grammar.dart#BaseGrammar':
              'ConcreteSubGrammar()',
        },
      );
      check(absWithFactory['eligible']).equals(true);
      check(absWithFactory['targetKind']).equals('factory');

      // 4. Abstract class with public unnamed factory constructor -> eligible!
      final factoryBacked = await service.checkLiveEligibility(
        filePath: richFile,
        grammarName: 'FactoryBackedGrammar',
      );
      check(factoryBacked['eligible']).equals(true);

      // 5. Mixin -> ineligible (mixin).
      final mix = await service.checkLiveEligibility(
        filePath: richFile,
        grammarName: 'SharedRuleMixin',
      );
      check(mix['eligible']).equals(false);
      check(mix['reasonKind']).equals('mixin');

      // 6. Generic class -> ineligible (generic_class) with suggestion, eligible with factory.
      final gen = await service.checkLiveEligibility(
        filePath: richFile,
        grammarName: 'GenericBoxGrammar',
      );
      check(gen['eligible']).equals(false);
      check(gen['reasonKind']).equals('generic_class');
      check(gen['suggestedFactories'] as List).isNotEmpty;

      final genFactory = await service.checkLiveEligibility(
        filePath: richFile,
        grammarName: 'GenericBoxGrammar',
        factoryExpression: 'GenericBoxGrammar<int>()',
      );
      check(genFactory['eligible']).equals(true);

      // 7. Non-zero-arg constructor -> ineligible (non_zero_arg_constructor) + suggests .standard().
      final param = await service.checkLiveEligibility(
        filePath: richFile,
        grammarName: 'ParametrizedGrammar',
      );
      check(param['eligible']).equals(false);
      check(param['reasonKind']).equals('non_zero_arg_constructor');
      check((param['suggestedFactories'] as List).cast<String>())
          .contains('ParametrizedGrammar.standard()');

      // 8. Private rule & parametrized parser -> ineligible.
      final privRule = await service.checkLiveEligibility(
        filePath: richFile,
        grammarName: 'RichCalcGrammar',
        ruleName: '_privateHelper',
      );
      check(privRule['eligible']).equals(false);
      check(privRule['reasonKind']).equals('private_rule');

      final parametrizedParser = await service.checkLiveEligibility(
        filePath: richFile,
        grammarName: 'RichCalcGrammar',
        ruleName: 'spaced',
      );
      check(parametrizedParser['eligible']).equals(false);
      check(parametrizedParser['reasonKind']).equals('parametrized_parser');

      // 9. Standalone parsers: top-level var, getter, zero-arg fn, param fn, private, class fields.
      check(
        (await service.checkLiveEligibility(
          filePath: richFile,
          parserName: 'topLevelEven',
        ))['eligible'],
      ).equals(true);
      check(
        (await service.checkLiveEligibility(
          filePath: richFile,
          parserName: 'topLevelGetter',
        ))['eligible'],
      ).equals(true);
      check(
        (await service.checkLiveEligibility(
          filePath: richFile,
          parserName: 'topLevelZeroArgFn',
        ))['eligible'],
      ).equals(true);
      final paramFn = await service.checkLiveEligibility(
        filePath: richFile,
        parserName: 'topLevelParamFn',
      );
      check(paramFn['eligible']).equals(false);
      check(paramFn['reasonKind']).equals('parametrized_function');

      final privStandalone = await service.checkLiveEligibility(
        filePath: richFile,
        parserName: '_privateStandalone',
      );
      check(privStandalone['eligible']).equals(false);
      check(privStandalone['reasonKind']).equals('private_parser');

      check(
        (await service.checkLiveEligibility(
          filePath: richFile,
          parserName: 'ParserHolder.staticField',
        ))['eligible'],
      ).equals(true);
      check(
        (await service.checkLiveEligibility(
          filePath: richFile,
          parserName: 'ParserHolder.instanceField',
        ))['eligible'],
      ).equals(true);
    });

    test('detects transitive Flutter imports, dirty overlays, and missing package_config.json', () async {
      final flutterFile = p.join(pkgDir.path, 'lib', 'flutter_grammar.dart');
      final flutterCheck = await service.checkLiveEligibility(
        filePath: flutterFile,
        grammarName: 'FlutterGrammar',
      );
      check(flutterCheck['eligible']).equals(false);
      check(flutterCheck['reasonKind']).equals('flutter_import');
      check(flutterCheck['hasFlutterImport']).equals(true);

      // Dirty overlay differs from disk -> hasUnsavedChanges: true.
      final richFile = p.join(pkgDir.path, 'lib', 'rich_grammar.dart');
      final originalText = File(richFile).readAsStringSync();
      await service.setOverlay(
        filePath: richFile,
        content: '$originalText\n// unsaved edit\n',
      );
      final dirtyCheck = await service.checkLiveEligibility(
        filePath: richFile,
        grammarName: 'RichCalcGrammar',
      );
      check(dirtyCheck['eligible']).equals(true);
      check(dirtyCheck['hasUnsavedChanges']).equals(true);
      check(dirtyCheck['unsavedFiles'] as List).isNotEmpty;

      await service.removeOverlay(filePath: richFile);

      // Package without .dart_tool/package_config.json -> missing_package_config.
      final noCfgDir = _createLivePackage(includePackageConfig: false);
      try {
        final noCfgFile = p.join(noCfgDir.path, 'lib', 'rich_grammar.dart');
        final noCfgCheck = await service.checkLiveEligibility(
          filePath: noCfgFile,
          grammarName: 'RichCalcGrammar',
        );
        check(noCfgCheck['eligible']).equals(false);
        check(noCfgCheck['reasonKind']).equals('missing_package_config');
      } finally {
        noCfgDir.deleteSync(recursive: true);
      }
    });
  });

  group('Warm resident Live runner end-to-end', () {
    late Directory pkgDir;
    late PetitParserIdeService service;

    setUp(() {
      pkgDir = _createLivePackage();
      service = PetitParserIdeService(
        livePool: LiveRunnerPool(defaultTimeout: const Duration(seconds: 45)),
      );
    });

    tearDown(() async {
      await service.dispose();
      if (pkgDir.existsSync()) pkgDir.deleteSync(recursive: true);
    });

    test('executes real .where(), .map() AST, custom Parser subclass, dynamic keywords, live Analyzer reflection, and reuses warm runner', () async {
      final richFile = p.join(pkgDir.path, 'lib', 'rich_grammar.dart');

      // Security gate: mode='live' without allowLive: true MUST fail.
      await check(
        service.runParser(
          filePath: richFile,
          grammarName: 'RichCalcGrammar',
          input: '2+4',
          mode: 'live',
        ),
      ).throws<ArgumentError>();

      // Static Mode skips .where() so odd number '3' succeeds in Static Mode!
      final staticOdd = await service.runParser(
        filePath: richFile,
        grammarName: 'RichCalcGrammar',
        input: '3',
        mode: 'static',
      );
      check(staticOdd['mode']).equals('static');
      check(staticOdd['isSuccess']).equals(true);
      check((staticOdd['skippedActionKinds'] as List)).contains('.where');

      // Live Mode enforces real .where() and rejects odd number '3'!
      final liveOdd = await service.runParser(
        filePath: richFile,
        grammarName: 'RichCalcGrammar',
        input: '3',
        mode: 'live',
        allowLive: true,
      );
      check(liveOdd['mode']).equals('live');
      check(liveOdd['warmRunnerReused']).equals(false);
      check(liveOdd['isSuccess']).equals(false);
      check(liveOdd['failureMessage'] as String)
          .contains('even number required');

      // Second run reuses the warm resident runner (< cold startup!) and builds real SumExpr AST!
      final liveEven = await service.runParser(
        filePath: richFile,
        grammarName: 'RichCalcGrammar',
        input: '2 + 4 + 6',
        mode: 'live',
        allowLive: true,
      );
      check(liveEven['mode']).equals('live');
      check(liveEven['warmRunnerReused']).equals(true);
      check(liveEven['isSuccess']).equals(true);
      check(liveEven['isFullMatch']).equals(true);
      check(liveEven['valueType']).equals('SumExpr');
      check(liveEven['valuePreview'])
          .equals('SumExpr(terms: [2, 4, 6], total: 12)');
      final valueTree = liveEven['valueTree'] as Map<String, Object?>;
      check(valueTree['type']).equals('SumExpr');
      check(valueTree['summary'] as String).contains('total: 12');
      final sumChildren = (valueTree['children'] as List)
          .cast<Map<String, Object?>>();
      final termsNode = sumChildren.firstWhere((c) => c['key'] == 'terms');
      check(termsNode['type'] as String).contains('List');
      final termsChildren = (termsNode['children'] as List)
          .cast<Map<String, Object?>>();
      check(termsChildren.map((c) => c['summary']).toList())
          .deepEquals(['2', '4', '6']);
      check(sumChildren.map((c) => c['key']).toList()).deepEquals(['terms']);

      // Captured user print() output ONCE (Stage 3 clean timing pass must not duplicate prints!).
      final printed = (liveEven['printedLines'] as List).cast<String>();
      check(printed).deepEquals(['parsed 3 term(s)']);

      // Live Analyzer(liveParser) reflection payload!
      final refl = liveEven['liveReflection'] as Map<String, Object?>;
      check(refl['nodeCount'] as int).isGreaterThan(0);
      check(refl['isRootNullable']).equals(false);
      check(refl['firstSet'] as List).isNotEmpty;
      check(refl['linterIssues']).isA<List<Object?>>();

      // Trace / profile carry clickable Dart originSpans for THIS grammar AND
      // preserve typed sub-rule labels (start -> expr -> evenNumber)!
      final trace = (liveEven['trace'] as List).cast<Map<String, Object?>>();
      check(trace).isNotEmpty;
      check(trace.first['ruleName']).equals('start');
      final startSpan = trace.first['originSpan'] as Map<String, Object?>?;
      check(startSpan).isNotNull();
      check(startSpan!['label']).equals('RichCalcGrammar.start');
      final profileRules = (liveEven['profile'] as List)
          .cast<Map<String, Object?>>()
          .map((e) => e['ruleName'])
          .whereType<String>()
          .toSet();
      check(profileRules).contains('start');
      check(profileRules).contains('expr');
      check(profileRules).contains('evenNumber');
      check(liveEven['progressSvg'] as String).contains('<svg');

      // Switching rules on the SAME warm runner (no restart!):
      // 1) Dynamic keyword set in `identifier`
      final kwFail = await service.runParser(
        filePath: richFile,
        grammarName: 'RichCalcGrammar',
        ruleName: 'identifier',
        input: 'while',
        mode: 'live',
        allowLive: true,
      );
      check(kwFail['warmRunnerReused']).equals(true);
      check(kwFail['isSuccess']).equals(false);

      final idOk = await service.runParser(
        filePath: richFile,
        grammarName: 'RichCalcGrammar',
        ruleName: 'identifier',
        input: 'myVar',
        mode: 'live',
        allowLive: true,
      );
      check(idOk['warmRunnerReused']).equals(true);
      check(idOk['isSuccess']).equals(true);
      check(idOk['valuePreview']).equals('myVar');

      // 2) Custom Parser<T> subclass `BalancedParensParser` in `parens`
      final parensOk = await service.runParser(
        filePath: richFile,
        grammarName: 'RichCalcGrammar',
        ruleName: 'parens',
        input: '((a)(b))',
        mode: 'live',
        allowLive: true,
      );
      check(parensOk['warmRunnerReused']).equals(true);
      check(parensOk['isSuccess']).equals(true);
      check(parensOk['valuePreview']).equals('((a)(b))');

      final parensFail = await service.runParser(
        filePath: richFile,
        grammarName: 'RichCalcGrammar',
        ruleName: 'parens',
        input: '((a)',
        mode: 'live',
        allowLive: true,
      );
      check(parensFail['isSuccess']).equals(false);
      check(parensFail['failureMessage'] as String).contains('unclosed');

      // 3) Optimized mode preserves labels and executes cleanly.
      final liveOpt = await service.runParser(
        filePath: richFile,
        grammarName: 'RichCalcGrammar',
        input: '10+20',
        optimized: true,
        mode: 'live',
        allowLive: true,
      );
      check(liveOpt['warmRunnerReused']).equals(true);
      check(liveOpt['optimized']).equals(true);
      check(liveOpt['isSuccess']).equals(true);
      check(liveOpt['valuePreview'])
          .equals('SumExpr(terms: [10, 20], total: 30)');
    });

    test('supports custom factories (parametrized, abstract, generic, standalone) and invalidates runner on disk save', () async {
      final richFile = p.join(pkgDir.path, 'lib', 'rich_grammar.dart');

      // ParametrizedGrammar via factories map (`petitparser.live.factories`).
      final paramRes = await service.runParser(
        filePath: richFile,
        grammarName: 'ParametrizedGrammar',
        input: 'ID:1234',
        mode: 'live',
        allowLive: true,
        factories: {
          'ParametrizedGrammar': "ParametrizedGrammar('ID:', minDigits: 3)",
        },
      );
      check(paramRes['isSuccess']).equals(true);
      check(paramRes['valuePreview']).equals('ID:1234');

      // Abstract BaseGrammar via ConcreteSubGrammar() factory.
      final absRes = await service.runParser(
        filePath: richFile,
        grammarName: 'BaseGrammar',
        input: 'hello',
        mode: 'live',
        allowLive: true,
        factoryExpression: 'ConcreteSubGrammar()',
      );
      check(absRes['isSuccess']).equals(true);
      check(absRes['valuePreview']).equals('hello');

      // Standalone parser `topLevelEven` (enforces .where()).
      final standaloneOk = await service.runParser(
        filePath: richFile,
        parserName: 'topLevelEven',
        input: '42',
        mode: 'live',
        allowLive: true,
      );
      check(standaloneOk['isSuccess']).equals(true);
      check(standaloneOk['valueType']).equals('int');
      check(standaloneOk['valuePreview']).equals('42');

      final standaloneFail = await service.runParser(
        filePath: richFile,
        parserName: 'topLevelEven',
        input: '41',
        mode: 'live',
        allowLive: true,
      );
      check(standaloneFail['warmRunnerReused']).equals(true);
      check(standaloneFail['isSuccess']).equals(false);

      // Edit file on disk -> content hash changes -> warm runner restarts cleanly!
      final updatedContent = File(richFile)
          .readAsStringSync()
          .replaceFirst("message: 'must be even'", "message: 'EVEN_ONLY_V2'");
      File(richFile).writeAsStringSync(updatedContent);

      final afterSave = await service.runParser(
        filePath: richFile,
        parserName: 'topLevelEven',
        input: '41',
        mode: 'live',
        allowLive: true,
      );
      check(afterSave['warmRunnerReused']).equals(false);
      check(afterSave['isSuccess']).equals(false);
      check(afterSave['failureMessage'] as String).contains('EVEN_ONLY_V2');
    });

    test('blocks fatal left recursion & nullable repeaters, catches runtime exceptions without crashing runner, and kills infinite loops on timeout/cancel', () async {
      final unsafeFile = p.join(pkgDir.path, 'lib', 'unsafe_grammar.dart');

      // 1. Fatal left recursion blocked in live Stage 1 before .parse().
      final lr = await service.runParser(
        filePath: unsafeFile,
        grammarName: 'LeftRecGrammar',
        input: 'aaa',
        mode: 'live',
        allowLive: true,
      );
      check(lr['isSuccess']).equals(false);
      check(lr['fatalErrors'] as List).isNotEmpty;
      check(((lr['fatalErrors'] as List).first as Map)['kind'])
          .equals('left_recursion');

      // 2. Fatal nullable repeater blocked in live Stage 1.
      final nr = await service.runParser(
        filePath: unsafeFile,
        grammarName: 'NullableRepeatGrammar',
        input: 'aaa',
        mode: 'live',
        allowLive: true,
      );
      check(nr['isSuccess']).equals(false);
      check(((nr['fatalErrors'] as List).first as Map)['kind'])
          .equals('nullable_repeater');

      // 3. Throwing user .map() returns structured runtimeError AND keeps warm runner alive!
      final thrown1 = await service.runParser(
        filePath: unsafeFile,
        grammarName: 'ThrowingMapGrammar',
        input: '!',
        mode: 'live',
        allowLive: true,
      );
      check(thrown1['isSuccess']).equals(false);
      check(thrown1['runtimeError'] as String).contains('boom from user map');

      final thrown2 = await service.runParser(
        filePath: unsafeFile,
        grammarName: 'ThrowingMapGrammar',
        input: '?',
        mode: 'live',
        allowLive: true,
      );
      check(thrown2['warmRunnerReused']).equals(true);
      check(thrown2['isSuccess']).equals(false);

      // 4. Infinite loop inside user .map() is killed by wall-clock timeout!
      await check(
        service.runParser(
          filePath: unsafeFile,
          grammarName: 'InfiniteMapGrammar',
          input: '!',
          mode: 'live',
          allowLive: true,
          timeout: const Duration(milliseconds: 1500),
        ),
      ).throws<WorkerTimeoutException>();

      // 5. Pool recovers cleanly and subsequent runs succeed.
      final recovered = await service.runParser(
        filePath: unsafeFile,
        grammarName: 'InfiniteMapGrammar',
        input: 'safe-non-match',
        mode: 'live',
        allowLive: true,
      );
      check(recovered['isSuccess']).equals(false);
    });

    test('preserves typed sub-rule labels, chained ref0 labels, custom build() overrides, ExpressionBuilder, generic factories, concurrent cold boots, non-lib main() files, part files, pure-Dart helpers, and factory-only files', () async {
      // Pure-Dart AST helper (does NOT import package:petitparser).
      final helperFile = p.join(pkgDir.path, 'lib', 'ast_helper.dart');
      File(helperFile).writeAsStringSync(r'''
class BoxedVal {
  const BoxedVal(this.value);
  final int value;
  @override
  String toString() => 'BoxV1($value)';
}
''');

      final edgeFile = p.join(pkgDir.path, 'lib', 'edge_grammars.dart');
      File(edgeFile).writeAsStringSync(r'''
import 'package:petitparser/petitparser.dart';
import 'ast_helper.dart';

class TypedMapGrammar extends GrammarDefinition<BoxedVal> {
  @override
  Parser<BoxedVal> start() => ref0(expr).end();
  Parser<BoxedVal> expr() => ref0(number).map((int n) => BoxedVal(n * 2));
  Parser<int> number() => digit().plus().flatten().map(int.parse);
}

class ChainedRefGrammar extends GrammarDefinition<String> {
  @override
  Parser<String> start() => ref0(expr);
  Parser<String> expr() => [
    (ref0(term) & char('+') & ref0(expr)).flatten(),
    ref0(term),
  ].toChoiceParser();
  Parser<String> term() => digit();
}

class ExprBuilderGrammar extends GrammarDefinition<num> {
  @override
  Parser<num> start() => ref0(expr).end();
  Parser<num> expr() {
    final builder = ExpressionBuilder<num>();
    builder.primitive(digit().plus().flatten().trim().map<num>(num.parse));
    builder.group().left(char('*').trim(), (a, op, b) => a * b);
    builder.group().left(char('+').trim(), (a, op, b) => a + b);
    return builder.build();
  }
}

class CustomBuildGrammar extends GrammarDefinition<String> {
  @override
  Parser<String> build({bool labeled = false, ResolveWrapper? wrap}) =>
      super.build(labeled: labeled, wrap: wrap).map((v) => 'WRAPPED:$v');
  @override
  Parser<String> start() => ref0(wordRule).end();
  Parser<String> wordRule() => letter().plus().flatten();
}
''');

      // 1. TypedMapGrammar: nested labels + exact originSpan + concurrent cold boot coalescing.
      final concurrent = await Future.wait([
        service.runParser(
          filePath: edgeFile,
          grammarName: 'TypedMapGrammar',
          input: '21',
          mode: 'live',
          allowLive: true,
        ),
        service.runParser(
          filePath: edgeFile,
          grammarName: 'TypedMapGrammar',
          input: '10',
          mode: 'live',
          allowLive: true,
        ),
      ]);
      check(concurrent[0]['isSuccess']).equals(true);
      check(concurrent[0]['valuePreview']).equals('BoxV1(42)');
      check(concurrent[1]['isSuccess']).equals(true);
      check(concurrent[1]['valuePreview']).equals('BoxV1(20)');
      check(service.livePool.activeRunnerCount).equals(1);

      final traceNames = <String>[];
      void collectTraceNames(List<Object?> nodes) {
        for (final n in nodes.cast<Map<String, Object?>>()) {
          final rn = n['ruleName'];
          if (rn is String) traceNames.add(rn);
          if (n['children'] is List) {
            collectTraceNames(n['children'] as List<Object?>);
          }
        }
      }

      collectTraceNames(concurrent[0]['trace'] as List<Object?>);
      check(traceNames).deepEquals(['start', 'expr', 'number']);
      final firstSpan =
          ((concurrent[0]['trace'] as List).first as Map)['originSpan']
              as Map<String, Object?>;
      check(firstSpan['label']).equals('TypedMapGrammar.start');

      // 2. Default grammarName: null reuses the same warm runner as explicit TypedMapGrammar.
      final defaultReuse = await service.runParser(
        filePath: edgeFile,
        input: '5',
        mode: 'live',
        allowLive: true,
      );
      check(defaultReuse['warmRunnerReused']).equals(true);
      check(defaultReuse['valuePreview']).equals('BoxV1(10)');

      // 3. Editing pure-Dart helper on disk invalidates the warm runner!
      File(helperFile).writeAsStringSync(
        File(helperFile).readAsStringSync().replaceFirst('BoxV1', 'BoxV2'),
      );
      final afterHelperEdit = await service.runParser(
        filePath: edgeFile,
        grammarName: 'TypedMapGrammar',
        input: '5',
        mode: 'live',
        allowLive: true,
      );
      check(afterHelperEdit['warmRunnerReused']).equals(false);
      check(afterHelperEdit['valuePreview']).equals('BoxV2(10)');

      // 4. ChainedRefGrammar keeps start invoked once and preserves expr + term labels.
      final chained = await service.runParser(
        filePath: edgeFile,
        grammarName: 'ChainedRefGrammar',
        input: '1+2+3',
        mode: 'live',
        allowLive: true,
      );
      check(chained['isSuccess']).equals(true);
      final chainedProf = (chained['profile'] as List)
          .cast<Map<String, Object?>>();
      final chainedLabels = chainedProf.map((e) => e['ruleName']).toSet();
      check(chainedLabels).contains('start');
      check(chainedLabels).contains('expr');
      check(chainedLabels).contains('term');
      check(
        chainedProf.firstWhere((e) => e['ruleName'] == 'start')['invocations'],
      ).equals(1);

      // 5. CustomBuildGrammar executes overridden build().
      final customBuild = await service.runParser(
        filePath: edgeFile,
        grammarName: 'CustomBuildGrammar',
        input: 'abc',
        mode: 'live',
        allowLive: true,
      );
      check(customBuild['isSuccess']).equals(true);
      check(customBuild['valuePreview']).equals('WRAPPED:abc');

      // 6. ExpressionBuilder grammar executes with proper precedence.
      final ebRes = await service.runParser(
        filePath: edgeFile,
        grammarName: 'ExprBuilderGrammar',
        input: '2 + 3 * 4',
        mode: 'live',
        allowLive: true,
      );
      check(ebRes['isSuccess']).equals(true);
      check(ebRes['valuePreview']).equals('14');

      // 6b. Top-level function named `buildParser()` (like example/calc.dart)
      // must NOT be shadowed by generated runner or debug harness locals.
      final calcFile = p.join(pkgDir.path, 'lib', 'calc_shadow.dart');
      File(calcFile).writeAsStringSync(r'''
import 'package:petitparser/petitparser.dart';

Parser<num> buildParser() {
  final builder = ExpressionBuilder<num>();
  builder.primitive(digit().plus().flatten().trim().map(num.parse));
  builder.group().left(char('*').trim(), (a, _, b) => a * b);
  builder.group().left(char('+').trim(), (a, _, b) => a + b);
  return builder.build().end();
}
''');
      final calcLive = await service.runParser(
        filePath: calcFile,
        parserName: 'buildParser',
        input: '1 + 2 * 3',
        mode: 'live',
        allowLive: true,
      );
      check(calcLive['isSuccess']).equals(true);
      check(calcLive['valuePreview']).equals('7');
      final calcHarness = await service.prepareDebugHarness(
        filePath: calcFile,
        parserName: 'buildParser',
        input: '1 + 2 * 3',
        allowLive: true,
      );
      check(calcHarness['eligible']).equals(true);
      final calcDebugProc = await Process.run(Platform.resolvedExecutable, [
        '--packages=${calcHarness['packageConfigPath']}',
        calcHarness['scriptPath'] as String,
      ], workingDirectory: calcHarness['workingDirectory'] as String);
      check(calcDebugProc.exitCode).equals(0);
      check(calcDebugProc.stdout as String).contains('Value (int): 7');

      // 7. GenericBoxGrammar<int>() executes via factoryExpression.
      final richFile = p.join(pkgDir.path, 'lib', 'rich_grammar.dart');
      final genRes = await service.runParser(
        filePath: richFile,
        grammarName: 'GenericBoxGrammar',
        input: '123',
        mode: 'live',
        allowLive: true,
        factoryExpression: 'GenericBoxGrammar<int>()',
      );
      check(genRes['isSuccess']).equals(true);
      check(genRes['valueType']).equals('List<int>');

      // 8. Non-lib example/calc.dart with top-level main() & clean factoryKey.
      final exampleFile = p.join(pkgDir.path, 'example', 'calc.dart');
      File(exampleFile)
        ..createSync(recursive: true)
        ..writeAsStringSync(r'''
import 'package:petitparser/petitparser.dart';

class ExampleGrammar extends GrammarDefinition<int> {
  @override
  Parser<int> start() => digit().plus().flatten().map(int.parse).end();
}

void main() {
  print(ExampleGrammar().build().parse('123'));
}
''');
      final exElig = await service.checkLiveEligibility(filePath: exampleFile);
      check(exElig['eligible']).equals(true);
      check(exElig['factoryKey']).equals('example/calc.dart#ExampleGrammar');
      final exRun = await service.runParser(
        filePath: exampleFile,
        input: '777',
        mode: 'live',
        allowLive: true,
      );
      check(exRun['isSuccess']).equals(true);
      check(exRun['valuePreview']).equals('777');

      // 9. Part file edits mark unsaved & invalidate warm runner on disk save.
      final splitMain = p.join(pkgDir.path, 'lib', 'split_grammar.dart');
      final splitPart = p.join(pkgDir.path, 'lib', 'split_rules.dart');
      File(splitMain).writeAsStringSync(r'''
import 'package:petitparser/petitparser.dart';
part 'split_rules.dart';
class SplitGrammar extends GrammarDefinition<String> {
  @override
  Parser<String> start() => ref0(greeting).end();
  Parser<String> greeting() => _makeGreeting();
}
''');
      File(splitPart).writeAsStringSync(r'''
part of 'split_grammar.dart';
Parser<String> _makeGreeting() => string('hi_v1');
''');
      final splitV1 = await service.runParser(
        filePath: splitMain,
        input: 'hi_v1',
        mode: 'live',
        allowLive: true,
      );
      check(splitV1['isSuccess']).equals(true);
      await service.setOverlay(
        filePath: splitPart,
        content: "part of 'split_grammar.dart';\nParser<String> _makeGreeting() => string('hi_v2');\n",
      );
      final splitDirty = await service.checkLiveEligibility(
        filePath: splitMain,
      );
      check(splitDirty['hasUnsavedChanges']).equals(true);
      await service.removeOverlay(filePath: splitPart);
      File(splitPart).writeAsStringSync(
        "part of 'split_grammar.dart';\nParser<String> _makeGreeting() => string('hi_v2');\n",
      );
      final splitV2 = await service.runParser(
        filePath: splitMain,
        input: 'hi_v2',
        mode: 'live',
        allowLive: true,
      );
      check(splitV2['warmRunnerReused']).equals(false);
      check(splitV2['isSuccess']).equals(true);

      // 10. Factory-only file with no statically recognized grammar/standalone.
      final factoryOnlyFile = p.join(pkgDir.path, 'lib', 'factory_only.dart');
      File(factoryOnlyFile).writeAsStringSync(r'''
import 'package:petitparser/petitparser.dart';
Object buildDynamic(String prefix) => (string(prefix) & digit()).flatten().end();
''');
      final factoryOnlyElig = await service.checkLiveEligibility(
        filePath: factoryOnlyFile,
        factoryExpression: "buildDynamic('X')",
      );
      check(factoryOnlyElig['eligible']).equals(true);
      check(factoryOnlyElig['targetKind']).equals('factory');
      final factoryOnlyRun = await service.runParser(
        filePath: factoryOnlyFile,
        input: 'X5',
        mode: 'live',
        allowLive: true,
        factoryExpression: "buildDynamic('X')",
      );
      check(factoryOnlyRun['isSuccess']).equals(true);
      check(factoryOnlyRun['valuePreview']).equals('X5');
    });
  });

  group('RPC & MCP Live gating (--allow-live)', () {
    late Directory pkgDir;

    setUp(() {
      pkgDir = _createLivePackage();
    });

    tearDown(() {
      if (pkgDir.existsSync()) pkgDir.deleteSync(recursive: true);
    });

    test('JSON-RPC exposes checkLiveEligibility, liveMode capability, and enforces allowLive', () async {
      final clientToServer = StreamController<String>();
      final serverToClient = StreamController<String>();
      final server = PetitParserRpcServer(
        StreamChannel(clientToServer.stream, serverToClient.sink),
        idleTimeout: null,
      );
      final client = rpc.Client(
        StreamChannel(serverToClient.stream, clientToServer.sink),
      );
      unawaited(server.listen());
      unawaited(client.listen());

      try {
        final ping = await client.sendRequest(
          'petitparser/ping',
        ) as Map<String, Object?>;
        check(ping['protocolVersion']).equals(6);
        check((ping['capabilities'] as List)).contains('checkLiveEligibility');
        check((ping['capabilities'] as List)).contains('liveMode');
        check((ping['capabilities'] as List)).contains('importGrammar');

        final richFile = p.join(pkgDir.path, 'lib', 'rich_grammar.dart');
        final elig = await client.sendRequest(
          'petitparser/checkLiveEligibility',
          {'filePath': richFile, 'grammarName': 'RichCalcGrammar'},
        ) as Map<String, Object?>;
        check(elig['eligible']).equals(true);

        // Live mode rejected when allowLive is omitted/false.
        await check(
          client.sendRequest('petitparser/run', {
            'filePath': richFile,
            'grammarName': 'RichCalcGrammar',
            'input': '2+4',
            'mode': 'live',
          }),
        ).throws<rpc.RpcException>();

        // Live mode succeeds when allowLive: true.
        final live = await client.sendRequest('petitparser/run', {
          'filePath': richFile,
          'grammarName': 'RichCalcGrammar',
          'input': '2+4',
          'mode': 'live',
          'allowLive': true,
        }) as Map<String, Object?>;
        check(live['mode']).equals('live');
        check(live['isSuccess']).equals(true);
        check(live['valueType']).equals('SumExpr');

        // Dispose runners RPC works cleanly.
        final disposed = await client.sendRequest(
          'petitparser/disposeLiveRunners',
        ) as Map<String, Object?>;
        check(disposed['ok']).equals(true);

        // Cancel an infinite Live loop via $/cancelRequest -> -32800!
        final unsafeFile = p.join(pkgDir.path, 'lib', 'unsafe_grammar.dart');
        final cancelPending = client.sendRequest('petitparser/run', {
          'filePath': unsafeFile,
          'grammarName': 'InfiniteMapGrammar',
          'input': '!',
          'mode': 'live',
          'allowLive': true,
          'timeoutMs': 45000,
        });
        await Future<void>.delayed(const Duration(milliseconds: 250));
        // The last assigned json_rpc_2 request id: cancel via raw notification.
        // We track ids sequentially: ping(0), checkElig(1), runBlocked(2),
        // runLive(3), dispose(4), runInfinite(5).
        client.sendNotification(r'$/cancelRequest', {'id': 5});
        try {
          await cancelPending;
          fail(r'Expected RpcException(-32800) on $/cancelRequest');
        } on rpc.RpcException catch (e) {
          check(e.code).equals(rpcRequestCancelledErrorCode);
        }
      } finally {
        await client.close();
        await server.close();
      }
    });

    test('PetitParserMcpServer rejects mode="live" by default and allows it only when allowLive is true', () async {
      final richFile = p.join(pkgDir.path, 'lib', 'rich_grammar.dart');

      // 1. Default MCP server (allowLive: false) rejects mode="live".
      {
        final c2s = StreamController<String>();
        final s2c = StreamController<String>();
        final mcpServer = PetitParserMcpServer.fromStreamChannel(
          StreamChannel(c2s.stream, s2c.sink),
        );
        final mcpClient = MCPClient(
          Implementation(name: 'test-client', version: '0.1.0'),
        );
        final conn = mcpClient.connectServer(
          StreamChannel(s2c.stream, c2s.sink),
        );
        try {
          await conn.initialize(
            InitializeRequest(
              protocolVersion: ProtocolVersion.latestSupported,
              capabilities: ClientCapabilities(),
              clientInfo: Implementation(name: 'test-client', version: '0.1.0'),
            ),
          );
          conn.notifyInitialized();

          final blocked = await conn.callTool(
            CallToolRequest(
              name: 'petitparser_run',
              arguments: {
                'filePath': richFile,
                'grammarName': 'RichCalcGrammar',
                'input': '2+4',
                'mode': 'live',
              },
            ),
          );
          check(blocked.isError).equals(true);
          check((blocked.content.first as TextContent).text)
              .contains('--allow-live');
        } finally {
          await conn.shutdown();
          await mcpServer.shutdown();
        }
      }

      // 2. Opt-in MCP server (allowLive: true) executes mode="live"!
      {
        final c2s = StreamController<String>();
        final s2c = StreamController<String>();
        final mcpServer = PetitParserMcpServer.fromStreamChannel(
          StreamChannel(c2s.stream, s2c.sink),
          allowLive: true,
        );
        final mcpClient = MCPClient(
          Implementation(name: 'test-client', version: '0.1.0'),
        );
        final conn = mcpClient.connectServer(
          StreamChannel(s2c.stream, c2s.sink),
        );
        try {
          await conn.initialize(
            InitializeRequest(
              protocolVersion: ProtocolVersion.latestSupported,
              capabilities: ClientCapabilities(),
              clientInfo: Implementation(name: 'test-client', version: '0.1.0'),
            ),
          );
          conn.notifyInitialized();

          final liveRes = await conn.callTool(
            CallToolRequest(
              name: 'petitparser_run',
              arguments: {
                'filePath': richFile,
                'grammarName': 'RichCalcGrammar',
                'input': '2+4',
                'mode': 'live',
              },
            ),
          );
          check(liveRes.isError ?? false).isFalse;
          final decoded = jsonDecode(
            (liveRes.content.first as TextContent).text,
          ) as Map<String, Object?>;
          check(decoded['mode']).equals('live');
          check(decoded['isSuccess']).equals(true);
          check(decoded['valueType']).equals('SumExpr');
          check(decoded['valuePreview'])
              .equals('SumExpr(terms: [2, 4], total: 6)');
        } finally {
          await conn.shutdown();
          await mcpServer.shutdown();
        }
      }
    });

    test('runs Live Mode and Debug Harness cleanly on implicit top-level grammars, SeparatedRepeatingParser, bounded repeaters, and public field auxiliary parsers', () async {
      final service = PetitParserIdeService();
      addTearDown(service.dispose);
      final uriLikeFile = p.join(pkgDir.path, 'lib', 'implicit_uri.dart');
      File(uriLikeFile).writeAsStringSync(r'''
import 'package:petitparser/petitparser.dart';

final uri = seq2(
  _scheme.skip(after: ':'.toParser()),
  _path,
).map2((scheme, path) => '$scheme|$path');

final _scheme = letter().plusString();
final _path = pattern('^#').starString();
''');

      final queryLikeFile = p.join(pkgDir.path, 'lib', 'implicit_query.dart');
      File(queryLikeFile).writeAsStringSync(r'''
import 'package:petitparser/petitparser.dart';

final query = _param
    .plusSeparated('&'.toParser())
    .map((list) => list.elements);

final _param = seq2(
  pattern('^=&').starString(),
  pattern('^&').starString().skip(before: '='.toParser()).optional(),
);

final boundedNullable = char('a').optional().repeat(0, 3);
''');

      final fieldAuxFile = p.join(pkgDir.path, 'lib', 'field_aux_grammar.dart');
      File(fieldAuxFile).writeAsStringSync(r'''
import 'package:petitparser/petitparser.dart';

class FieldAuxGrammar extends GrammarDefinition<String> {
  @override
  Parser<String> start() => seq2(type, char(':')).map2((t, _) => t).end();

  final type = letter().plusString(message: 'type expected');
}
''');

      // 1. Implicit top-level grammar (`uri.dart`-style): Live + Debug Harness.
      final uriLive = await service.runParser(
        filePath: uriLikeFile,
        grammarName: 'uri',
        ruleName: 'uri',
        input: 'https:/hello',
        mode: 'live',
        allowLive: true,
      );
      check(uriLive['mode']).equals('live');
      check(uriLive['isSuccess']).equals(true);
      check(uriLive['isFullMatch']).equals(true);
      check(uriLive['valuePreview']).equals('https|/hello');

      final uriDebug = await service.prepareDebugHarness(
        filePath: uriLikeFile,
        grammarName: 'uri',
        ruleName: 'uri',
        input: 'https:/hello',
        allowLive: true,
      );
      check(uriDebug['eligible']).equals(true);
      final uriDebugSrc = File(uriDebug['scriptPath']! as String)
          .readAsStringSync();
      check(uriDebugSrc.contains('target_lib.')).isFalse;
      await service.cleanupDebugHarness(
        scriptPath: uriDebug['scriptPath']! as String,
      );

      // 2. SeparatedRepeatingParser with nullable delegate + non-nullable
      // separator (`query.dart`) and bounded nullable repeater must NOT be
      // falsely blocked in Live Mode!
      final queryLive = await service.runParser(
        filePath: queryLikeFile,
        grammarName: 'query',
        ruleName: 'query',
        input: 'a=1&b=2',
        mode: 'live',
        allowLive: true,
      );
      check(queryLive['fatalErrors'] as List).isEmpty;
      check(queryLive['isSuccess']).equals(true);
      check(queryLive['isFullMatch']).equals(true);

      final boundedLive = await service.runParser(
        filePath: queryLikeFile,
        parserName: 'boundedNullable',
        input: 'aa',
        mode: 'live',
        allowLive: true,
      );
      check(boundedLive['fatalErrors'] as List).isEmpty;
      check(boundedLive['isSuccess']).equals(true);

      // 3. Public Parser field promoted to auxiliary parser on a
      // GrammarDefinition (e.g. BibTeXDefinition.type) runs in Live Mode
      // and generates a targeted Debug Harness (not silently falling back to start).
      final fieldLive = await service.runParser(
        filePath: fieldAuxFile,
        grammarName: 'FieldAuxGrammar',
        ruleName: 'type',
        input: 'article',
        mode: 'live',
        allowLive: true,
      );
      check(fieldLive['mode']).equals('live');
      check(fieldLive['isSuccess']).equals(true);
      check(fieldLive['isFullMatch']).equals(true);
      check(fieldLive['valuePreview']).equals('article');

      final fieldDebug = await service.prepareDebugHarness(
        filePath: fieldAuxFile,
        grammarName: 'FieldAuxGrammar',
        ruleName: 'type',
        input: 'article',
        allowLive: true,
      );
      check(fieldDebug['eligible']).equals(true);
      final fieldDebugSrc = File(fieldDebug['scriptPath']! as String)
          .readAsStringSync();
      check(fieldDebugSrc)
          .contains('_ppDefinition.buildFrom(_ppDefinition.type)');
      await service.cleanupDebugHarness(
        scriptPath: fieldDebug['scriptPath']! as String,
      );
    });

    test('supports implicit non-GrammarDefinition parser classes, package barrel auto-imports, and inline factory imports', () async {
      // 1. splitFactoryImports unit checks.
      final plain = LiveEligibilityChecker.splitFactoryImports(
        'MyParser(defaultConfig)',
      );
      check(plain.imports).isEmpty;
      check(plain.expression).equals('MyParser(defaultConfig)');

      final single = LiveEligibilityChecker.splitFactoryImports(
        "import 'package:foo/bar.dart' as b; MyParser(b.cfg)",
      );
      check(single.imports).deepEquals(["import 'package:foo/bar.dart' as b;"]);
      check(single.expression).equals('MyParser(b.cfg)');

      final multi = LiveEligibilityChecker.splitFactoryImports(
        'import "package:a/a.dart" show x, y;\n'
        "import 'package:b/b.dart' hide z;\n"
        'MyParser(x, y)',
      );
      check(multi.imports).deepEquals([
        'import "package:a/a.dart" show x, y;',
        "import 'package:b/b.dart' hide z;",
      ]);
      check(multi.expression).equals('MyParser(x, y)');

      final importsOnly = LiveEligibilityChecker.splitFactoryImports(
        "import 'package:a/a.dart';",
      );
      check(importsOnly.imports).isEmpty;
      check(importsOnly.expression).equals("import 'package:a/a.dart';");

      // 2. Implicit parser class with required constructor arg + barrel export.
      final srcDir = Directory(p.join(pkgDir.path, 'lib', 'src'))
        ..createSync(recursive: true);
      File(p.join(srcDir.path, 'event_config.dart')).writeAsStringSync(r'''
class EventConfig {
  const EventConfig(this.prefix);
  final String prefix;
}

const EventConfig defaultEventConfig = EventConfig('def');
''');
      File(p.join(srcDir.path, 'alt_config.dart')).writeAsStringSync(r'''
import 'event_config.dart';

const EventConfig altEventConfig = EventConfig('alt');
''');
      File(p.join(pkgDir.path, 'lib', 'live_sample_pkg.dart'))
          .writeAsStringSync(r'''
export 'src/event_config.dart' show EventConfig, defaultEventConfig;
''');
      final eventParserFile = p.join(srcDir.path, 'event_parser.dart');
      File(eventParserFile).writeAsStringSync(r'''
import 'package:petitparser/petitparser.dart';

import 'event_config.dart';

class MyEventParser {
  const MyEventParser(this.config);
  final EventConfig config;

  Parser<String> build() => resolve<String>(ref0(entry));
  Parser<String> entry() => ref0(element);
  Parser<String> element() => seq3(
    char('<'),
    letter().plusString(),
    char('>'),
  ).map3((_, name, _) => '${config.prefix}:$name');
}

class ZeroArgPlainParser {
  const ZeroArgPlainParser();

  Parser<String> build() => resolve<String>(ref0(expr));
  Parser<String> expr() => ref0(numToken).end();
  Parser<String> numToken() => digit().plusString();
}
''');

      final service = PetitParserIdeService();
      addTearDown(service.dispose);

      // Without factory: surfaces non_zero_arg_constructor with stub.
      final missingFactory = await service.checkLiveEligibility(
        filePath: eventParserFile,
        grammarName: 'MyEventParser',
        ruleName: 'build',
      );
      check(missingFactory['eligible']).equals(false);
      check(missingFactory['reasonKind']).equals('non_zero_arg_constructor');
      check(missingFactory['factoryKey'] as String).endsWith('#MyEventParser');
      check((missingFactory['suggestedFactories'] as List).cast<String>())
          .contains('MyEventParser(/* EventConfig config */)');

      // With barrel-provided factory (no manual import): runs both build & sub-rule!
      final buildLive = await service.runParser(
        filePath: eventParserFile,
        grammarName: 'MyEventParser',
        ruleName: 'build',
        input: '<ok>',
        mode: 'live',
        allowLive: true,
        factoryExpression: 'MyEventParser(defaultEventConfig)',
      );
      check(buildLive['isSuccess']).equals(true);
      check(buildLive['valuePreview']).equals('def:ok');

      final elementLive = await service.runParser(
        filePath: eventParserFile,
        grammarName: 'MyEventParser',
        ruleName: 'element',
        input: '<subrule>',
        mode: 'live',
        allowLive: true,
        factoryExpression: 'MyEventParser(defaultEventConfig)',
      );
      check(elementLive['isSuccess']).equals(true);
      check(elementLive['valuePreview']).equals('def:subrule');

      // With explicit inline import directive: runs cleanly.
      final inlineImportLive = await service.runParser(
        filePath: eventParserFile,
        grammarName: 'MyEventParser',
        ruleName: 'element',
        input: '<custom>',
        mode: 'live',
        allowLive: true,
        factoryExpression:
            "import 'package:live_sample_pkg/src/alt_config.dart'; "
            'MyEventParser(altEventConfig)',
      );
      check(inlineImportLive['isSuccess']).equals(true);
      check(inlineImportLive['valuePreview']).equals('alt:custom');

      // Zero-arg implicit parser class runs build & sub-rule with no factory!
      final zeroBuild = await service.runParser(
        filePath: eventParserFile,
        grammarName: 'ZeroArgPlainParser',
        ruleName: 'build',
        input: '42',
        mode: 'live',
        allowLive: true,
      );
      check(zeroBuild['isSuccess']).equals(true);
      check(zeroBuild['valuePreview']).equals('42');

      final zeroExpr = await service.runParser(
        filePath: eventParserFile,
        grammarName: 'ZeroArgPlainParser',
        ruleName: 'expr',
        input: '99',
        mode: 'live',
        allowLive: true,
      );
      check(zeroExpr['isSuccess']).equals(true);
      check(zeroExpr['valuePreview']).equals('99');
    });

    test(
      'Live Mode valueTree inspects Dart object fields via dart:mirrors',
      () async {
        final astFile = p.join(
          pkgDir.path,
          'lib',
          'ast_inspector_grammar.dart',
        );
        File(astFile).writeAsStringSync(r'''
import 'package:petitparser/petitparser.dart';

enum AstKind { atom, node }

mixin AstMeta {
  String tag = 'meta';
}

abstract class AstBase {
  AstBase(this.id);
  final int id;
}

class AstNode extends AstBase with AstMeta {
  AstNode(super.id, this.kind, this.child, this._secret);

  final AstKind kind;
  final AstNode? child;
  final String _secret;
  AstNode? parent;
  late String lazyNote;
}

class AstInspectorGrammar extends GrammarDefinition<AstNode> {
  @override
  Parser<AstNode> start() => string('ok').map((_) {
    final child = AstNode(2, AstKind.atom, null, 'inner');
    final root = AstNode(1, AstKind.node, child, 'top');
    child.parent = root;
    return root;
  });
}
''');

        final service = PetitParserIdeService();
        addTearDown(service.dispose);

        final result = await service.runParser(
          filePath: astFile,
          grammarName: 'AstInspectorGrammar',
          input: 'ok',
          mode: 'live',
          allowLive: true,
        );
        check(result['isSuccess']).equals(true);
        final tree = result['valueTree'] as Map<String, Object?>;
        check(tree['type']).equals('AstNode');
        check(tree['summary']).equals('(7 fields)');

        final children = (tree['children'] as List)
            .cast<Map<String, Object?>>();
        final keys = children.map((c) => c['key']).toList();
        // Public fields (including mixin & superclass) appear before private fields.
        check(keys.indexOf('_secret')).equals(keys.length - 1);
        check(keys).contains('id');
        check(keys).contains('tag');
        check(keys).contains('kind');
        check(keys).contains('child');
        check(keys).contains('parent');
        check(keys).contains('lazyNote');

        // Enum renders as a leaf with enum .name and no children.
        final kindNode = children.firstWhere((c) => c['key'] == 'kind');
        check(kindNode['type']).equals('AstKind');
        check(kindNode['summary']).equals('node');
        check(kindNode['children']).isNull;

        // Uninitialized late field degrades safely without crashing.
        final lazyNode = children.firstWhere((c) => c['key'] == 'lazyNote');
        check(lazyNode['type']).equals('LateError');
        check(lazyNode['summary']).equals('<uninitialized>');

        // Nested object expands recursively and handles cycles cleanly.
        final childNode = children.firstWhere((c) => c['key'] == 'child');
        check(childNode['type']).equals('AstNode');
        final childFields = (childNode['children'] as List)
            .cast<Map<String, Object?>>();
        final parentRef = childFields.firstWhere((c) => c['key'] == 'parent');
        check(parentRef['summary']).equals('(cyclic reference)');
        final childSecret = childFields.firstWhere(
          (c) => c['key'] == '_secret',
        );
        check(childSecret['summary']).equals('"inner"');
      },
    );

    test(
      'Live Mode dispatches rule switches and maps rule spans on implicit '
      'non-GrammarDefinition parser classes while reusing the warm runner',
      () async {
        final implicitFile = p.join(
          pkgDir.path,
          'lib',
          'implicit_class_parsers.dart',
        );
        File(implicitFile).writeAsStringSync(r'''
import 'package:petitparser/petitparser.dart';

class MultiParserClass {
  Parser<String> alpha() => letter().plusString();
  Parser<int> digits() => digit().plusString().map(int.parse);
  Parser<List<Object?>> both() => seq2(ref0(alpha), ref0(digits)).map2((a, d) => [a, d]);
}
''');

        final service = PetitParserIdeService();
        addTearDown(service.dispose);

        final first = await service.runParser(
          filePath: implicitFile,
          grammarName: 'MultiParserClass',
          ruleName: 'alpha',
          input: 'abc',
          mode: 'live',
          allowLive: true,
        );
        check(first['isSuccess']).equals(true);
        check(first['valuePreview']).equals('abc');

        // Switching to another rule on the same implicit class must execute
        // `digits` (not silently re-run the initial `alpha` default rule) and
        // attach Dart source definition spans for the class's rules.
        final second = await service.runParser(
          filePath: implicitFile,
          grammarName: 'MultiParserClass',
          ruleName: 'digits',
          input: '123',
          mode: 'live',
          allowLive: true,
        );
        check(second['isSuccess']).equals(true);
        check(second['valuePreview']).equals('123');
        check(second['warmRunnerReused']).equals(true);

        final bothRun = await service.runParser(
          filePath: implicitFile,
          grammarName: 'MultiParserClass',
          ruleName: 'both',
          input: 'ab12',
          mode: 'live',
          allowLive: true,
        );
        check(bothRun['isSuccess']).equals(true);
        final debugSpans = (bothRun['debugSpans'] as List)
            .cast<Map<String, Object?>>();
        check(debugSpans).isNotEmpty;
        check(debugSpans.any((s) => s['filePath'] == implicitFile)).isTrue;
      },
    );

    test('LiveRunnerPool cancels queued and cold-boot waiters without killing '
        'healthy concurrent requests', () async {
      final slowFile = p.join(pkgDir.path, 'lib', 'delayed_grammar.dart');
      File(slowFile).writeAsStringSync(r'''
import 'dart:io';
import 'package:petitparser/petitparser.dart';

class DelayedGrammar extends GrammarDefinition<String> {
  @override
  Parser<String> start() => letter().plusString().map((s) {
    if (s == 'slow') {
      sleep(const Duration(milliseconds: 250));
    }
    return s;
  }).end();
}
''');

      final service = PetitParserIdeService();
      addTearDown(service.dispose);

      // 1. Cold-boot waiter cancels immediately without breaking caller 1.
      final waiterToken = CancellationToken();
      final cold1 = service.runParser(
        filePath: slowFile,
        grammarName: 'DelayedGrammar',
        input: 'fast',
        mode: 'live',
        allowLive: true,
      );
      // Let cold1 register `_starting[startKey]` before cold2 joins it.
      await Future<void>.delayed(const Duration(milliseconds: 10));
      final cold2 = service.runParser(
        filePath: slowFile,
        grammarName: 'DelayedGrammar',
        input: 'fast',
        mode: 'live',
        allowLive: true,
        cancelToken: waiterToken,
      );
      waiterToken.cancel('Waiter cancelled during cold boot');
      await check(cold2).throws<WorkerCancelledException>();
      final cold1Result = await cold1;
      check(cold1Result['isSuccess']).equals(true);
      check(service.livePool.activeRunnerCount).equals(1);

      // 2. Queued request cancels before dispatch without killing the warm
      // runner or failing the active slow request.
      final queuedToken = CancellationToken();
      final activeRun = service.runParser(
        filePath: slowFile,
        grammarName: 'DelayedGrammar',
        input: 'slow',
        mode: 'live',
        allowLive: true,
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final queuedRun = service.runParser(
        filePath: slowFile,
        grammarName: 'DelayedGrammar',
        input: 'fast',
        mode: 'live',
        allowLive: true,
        cancelToken: queuedToken,
      );
      queuedToken.cancel('Cancelled while queued');
      await check(queuedRun).throws<WorkerCancelledException>();
      final activeResult = await activeRun;
      check(activeResult['isSuccess']).equals(true);
      check(activeResult['valuePreview']).equals('slow');
      check(service.livePool.activeRunnerCount).equals(1);

      // Warm runner is still alive and reused on the next request.
      final followUp = await service.runParser(
        filePath: slowFile,
        grammarName: 'DelayedGrammar',
        input: 'ok',
        mode: 'live',
        allowLive: true,
      );
      check(followUp['isSuccess']).equals(true);
      check(followUp['warmRunnerReused']).equals(true);
    });

    test('LiveEligibilityChecker classifies standalone functions, class '
        'members, and local parsers accurately', () async {
      final standaloneCases = p.join(
        pkgDir.path,
        'lib',
        'standalone_eligibility.dart',
      );
      File(standaloneCases).writeAsStringSync(r'''
import 'package:petitparser/petitparser.dart';

Parser<String> get topGetter => char('g');
Parser<String> topNoArgFn() => char('f');
Parser<String> topParamFn(String s) => string(s);

class StaticAndInstanceHost {
  static final Parser<String> staticField = char('s');
  static Parser<String> staticMethod() => char('m');
  static Parser<String> staticParamMethod(int n) => digit().timesString(n);
  final Parser<String> instanceField = char('i');
  Parser<String> get instanceGetter => char('k');
  Parser<String> instanceMethod() => char('j');
}

class ParamHost {
  ParamHost(this.tag);
  final String tag;
  Parser<String> tagged() => string(tag);
}
''');

      final service = PetitParserIdeService();
      addTearDown(service.dispose);

      Future<Map<String, Object?>> checkTarget(String parserName) =>
          service.checkLiveEligibility(
            filePath: standaloneCases,
            parserName: parserName,
          );

      check((await checkTarget('topGetter'))['eligible']).equals(true);
      check((await checkTarget('topNoArgFn'))['eligible']).equals(true);

      final paramFn = await checkTarget('topParamFn');
      check(paramFn['eligible']).equals(false);
      check(paramFn['reasonKind']).equals('parametrized_function');

      check(
        (await checkTarget('StaticAndInstanceHost.staticField'))['eligible'],
      ).equals(true);
      check(
        (await checkTarget('StaticAndInstanceHost.staticMethod'))['eligible'],
      ).equals(true);
      check(
        (await checkTarget('StaticAndInstanceHost.instanceField'))['eligible'],
      ).equals(true);
      check(
        (await checkTarget('StaticAndInstanceHost.instanceGetter'))['eligible'],
      ).equals(true);
      check(
        (await checkTarget('StaticAndInstanceHost.instanceMethod'))['eligible'],
      ).equals(true);

      final staticParam = await checkTarget(
        'StaticAndInstanceHost.staticParamMethod',
      );
      check(staticParam['eligible']).equals(false);
      check(staticParam['reasonKind']).equals('parametrized_function');

      final paramHost = await checkTarget('ParamHost.tagged');
      check(paramHost['eligible']).equals(false);
      check(paramHost['reasonKind']).equals('non_zero_arg_constructor');
    });
  });
}
