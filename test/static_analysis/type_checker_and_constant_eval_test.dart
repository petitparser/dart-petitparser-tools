import 'dart:io';

import 'package:analyzer/dart/analysis/analysis_context_collection.dart';
import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:checks/checks.dart';
import 'package:petitparser_tools/petitparser_tools.dart';
import 'package:petitparser_tools/src/static_analysis/constant_eval.dart';
import 'package:test/test.dart';

import 'test_helpers.dart';

Future<ResolvedUnitResult> _resolveSnippet(
  Directory tempDir,
  String fileName,
  String source,
) async {
  final file = File('${tempDir.path}/lib/$fileName')
    ..createSync(recursive: true)
    ..writeAsStringSync(source);
  final collection = AnalysisContextCollection(
    includedPaths: [file.absolute.path],
  );
  try {
    final context = collection.contextFor(file.absolute.path);
    final result = await context.currentSession.getResolvedUnit(
      file.absolute.path,
    );
    return result as ResolvedUnitResult;
  } finally {
    await collection.dispose();
  }
}

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('pp_static_analysis_test_');
    // Point the temporary package at the workspace's resolved package_config.json
    // so `package:petitparser` resolves cleanly with zero network/pub calls.
    final targetConfig = File('${tempDir.path}/.dart_tool/package_config.json');
    writeResolvedPackageConfig(targetConfig);
    File('${tempDir.path}/pubspec.yaml').writeAsStringSync('''
name: temp_test_pkg
environment:
  sdk: ^3.14.0
dependencies:
  petitparser: ^7.3.0
''');
  });

  tearDown(() {
    tempDir.deleteSync(recursive: true);
  });

  test('usesPetitParser detects direct, aliased, and non-PetitParser files', () async {
    final direct = await _resolveSnippet(
      tempDir,
      'direct.dart',
      "import 'package:petitparser/petitparser.dart';\nfinal p = char('a');\n",
    );
    check(PetitParserTypeChecker.usesPetitParser(direct.libraryElement)).isTrue;

    final aliased = await _resolveSnippet(
      tempDir,
      'aliased.dart',
      "import 'package:petitparser/petitparser.dart' as pp;\nfinal p = pp.char('a');\n",
    );
    check(PetitParserTypeChecker.usesPetitParser(aliased.libraryElement))
        .isTrue;
    check(
      PetitParserTypeChecker.importPrefixFor(aliased.libraryFragment, 'ref0'),
    ).equals('pp');

    final unrelated = await _resolveSnippet(
      tempDir,
      'unrelated.dart',
      "final s = 'hello'.trim();\n",
    );
    check(PetitParserTypeChecker.usesPetitParser(unrelated.libraryElement))
        .isFalse;
  });

  test('importPrefixFor inherits prefixed import from defining library in part files', () async {
    final libFile = File('${tempDir.path}/lib/parent_lib.dart')
      ..createSync(recursive: true)
      ..writeAsStringSync(
        "import 'package:petitparser/petitparser.dart' as pp;\n"
        "part 'child_part.dart';\n",
      );
    final partFile = File('${tempDir.path}/lib/child_part.dart')
      ..writeAsStringSync(
        "part of 'parent_lib.dart';\n"
        "final p = pp.char('a');\n",
      );
    final collection = AnalysisContextCollection(
      includedPaths: [libFile.absolute.path, partFile.absolute.path],
    );
    try {
      final context = collection.contextFor(partFile.absolute.path);
      final partResult = await context.currentSession.getResolvedUnit(
        partFile.absolute.path,
      ) as ResolvedUnitResult;
      check(
        PetitParserTypeChecker.importPrefixFor(
          partResult.libraryFragment,
          'ref0',
        ),
      ).equals('pp');
    } finally {
      await collection.dispose();
    }
  });

  test(
    'identifies Parser, GrammarDefinition, mixin, and ExpressionBuilder',
    () async {
      final result = await _resolveSnippet(tempDir, 'types.dart', '''
import 'package:petitparser/petitparser.dart';

mixin HelperMixin on GrammarDefinition<String> {
  Parser<String> letterRule() => letter();
}

class MyGrammar extends GrammarDefinition<String> with HelperMixin {
  @override
  Parser<String> start() => ref0(letterRule).end();
}

Parser<num> expr() {
  final builder = ExpressionBuilder<num>();
  builder.primitive(digit().plusString().map(num.parse));
  final group = builder.group();
  group.left(char('+'), (a, _, b) => a + b);
  return builder.build();
}
''');

      final classes = result.unit.declarations.whereType<ClassDeclaration>();
      final mixins = result.unit.declarations.whereType<MixinDeclaration>();

      check(
        PetitParserTypeChecker.isGrammarDefinitionSubtype(
          classes.single.declaredFragment!.element,
        ),
      ).isTrue;
      check(
        PetitParserTypeChecker.isGrammarDefinitionSubtype(
          mixins.single.declaredFragment!.element,
        ),
      ).isTrue;

      final exprFn = result.unit.declarations
          .whereType<FunctionDeclaration>()
          .single;
      final returnType = exprFn.declaredFragment!.element.returnType;
      check(PetitParserTypeChecker.isParserType(returnType)).isTrue;
      check(
        PetitParserTypeChecker.parserResultType(returnType)?.getDisplayString(),
      ).equals('num');
    },
  );

  test(
    'ConstantEval evaluates strings, ints, bools, nulls, and int lists',
    () async {
      final result = await _resolveSnippet(tempDir, 'constants.dart', '''
const kStr = 'abc';
const kInt = 2 + 3;
const kNeg = -4;
const kBool = !false;
const kList = [0, -1, 2];
const String? kNull = null;
final a = '\$kStr' 'def';
final b = kInt * 2;
final c = kNeg;
final d = kBool;
final e = kList;
final f = kNull;
''');

      Expression initOf(String name) {
        for (final decl
            in result.unit.declarations
                .whereType<TopLevelVariableDeclaration>()) {
          for (final variable in decl.variables.variables) {
            if (variable.name.lexeme == name) {
              return variable.initializer!;
            }
          }
        }
        throw StateError('Missing $name');
      }

      check(ConstantEval.evalString(initOf('a'))).equals('abcdef');
      check(ConstantEval.evalInt(initOf('b'))).equals(10);
      check(ConstantEval.evalInt(initOf('c'))).equals(-4);
      check(ConstantEval.evalBool(initOf('d'))).equals(true);
      check(ConstantEval.evalIntList(initOf('e')))
          .isNotNull()
          .deepEquals([0, -1, 2]);
      check(ConstantEval.isNullConstant(initOf('f'))).isTrue;
    },
  );

  test('ConstantEval handles doubles, string lists, int binary ops, and interpolations', () async {
    final result = await _resolveSnippet(tempDir, 'constants_extra.dart', '''
const kDouble = 1.5;
const kStrList = ['x', 'y'];
const kZero = 0;
final d1 = -kDouble;
final d2 = (2.25);
final s1 = kStrList;
final s2 = ['a', 'b'];
final s3 = [s1.length.toString()];
final iAdd = 2 + 3;
final iSub = 7 - 4;
final iMul = 3 * 5;
final iDiv = 9 ~/ 2;
final iMod = 9 % 4;
final iDivZero = 9 ~/ kZero;
final iModZero = 9 % kZero;
final interp = 'n=\${2 + 1},b=\${true}';
final notNull = 42;
''');

    Expression initOf(String name) {
      for (final decl
          in result.unit.declarations
              .whereType<TopLevelVariableDeclaration>()) {
        for (final variable in decl.variables.variables) {
          if (variable.name.lexeme == name) {
            return variable.initializer!;
          }
        }
      }
      throw StateError('Missing $name');
    }

    check(ConstantEval.evalDouble(initOf('d1'))).equals(-1.5);
    check(ConstantEval.evalDouble(initOf('d2'))).equals(2.25);
    check(ConstantEval.evalDouble(null)).isNull;
    check(ConstantEval.evalStringList(initOf('s1')))
        .isNotNull()
        .deepEquals(['x', 'y']);
    check(ConstantEval.evalStringList(initOf('s2')))
        .isNotNull()
        .deepEquals(['a', 'b']);
    check(ConstantEval.evalStringList(initOf('s3'))).isNull;
    check(ConstantEval.evalStringList(null)).isNull;
    check(ConstantEval.evalInt(initOf('iAdd'))).equals(5);
    check(ConstantEval.evalInt(initOf('iSub'))).equals(3);
    check(ConstantEval.evalInt(initOf('iMul'))).equals(15);
    check(ConstantEval.evalInt(initOf('iDiv'))).equals(4);
    check(ConstantEval.evalInt(initOf('iMod'))).equals(1);
    check(ConstantEval.evalInt(initOf('iDivZero'))).isNull;
    check(ConstantEval.evalInt(initOf('iModZero'))).isNull;
    check(ConstantEval.evalString(initOf('interp'))).equals('n=3,b=true');
    check(ConstantEval.isNullConstant(initOf('notNull'))).isFalse;
  });

  test('ConstantEval evaluates bounded string methods, repetition, constructors, and length', () async {
    final result = await _resolveSnippet(tempDir, 'constants_strings.dart', r'''
const base = '  Hello:World  ';
const flag = true;
const rep = 'ab' * 3;
const repTooBig = 'a' * 2000;
const repNeg = 'a' * -1;
const cond = flag ? 'yes' : 'no';
const fromCode = String.fromCharCode(65);
const fromCodeInvalid = String.fromCharCode(0x110000);
const fromCodes = String.fromCharCodes([65, 66, 67]);
final rf = base.replaceFirst(':', '-');
final rfStart = 'a:b:c'.replaceFirst(':', '-', 2);
final rfBadStart = 'a:b'.replaceFirst(':', '-', 99);
final ra = 'a-b-c'.replaceAll('-', '_');
final sub1 = 'abcdef'.substring(2);
final sub2 = 'abcdef'.substring(1, 4);
final subBad = 'abc'.substring(5);
final low = 'AbC'.toLowerCase();
final up = 'AbC'.toUpperCase();
final tr = base.trim();
final tl = base.trimLeft();
final trr = base.trimRight();
final joined = ['a', 'b', 'c'].join(',');
final joinedDefault = ['x', 'y'].join();
final len1 = 'hello'.length;
final len2 = ('ab' * 3).length;
final condInt = flag ? 10 : 20;
''');

    Expression initOf(String name) {
      for (final decl
          in result.unit.declarations
              .whereType<TopLevelVariableDeclaration>()) {
        for (final variable in decl.variables.variables) {
          if (variable.name.lexeme == name) {
            return variable.initializer!;
          }
        }
      }
      throw StateError('Missing $name');
    }

    check(ConstantEval.evalString(initOf('rep'))).equals('ababab');
    check(ConstantEval.evalString(initOf('repTooBig'))).isNull;
    check(ConstantEval.evalString(initOf('repNeg'))).isNull;
    check(ConstantEval.evalString(initOf('cond'))).equals('yes');
    check(ConstantEval.evalString(initOf('fromCode'))).equals('A');
    check(ConstantEval.evalString(initOf('fromCodeInvalid'))).isNull;
    check(ConstantEval.evalString(initOf('fromCodes'))).equals('ABC');
    check(ConstantEval.evalString(initOf('rf'))).equals('  Hello-World  ');
    check(ConstantEval.evalString(initOf('rfStart'))).equals('a:b-c');
    check(ConstantEval.evalString(initOf('rfBadStart'))).isNull;
    check(ConstantEval.evalString(initOf('ra'))).equals('a_b_c');
    check(ConstantEval.evalString(initOf('sub1'))).equals('cdef');
    check(ConstantEval.evalString(initOf('sub2'))).equals('bcd');
    check(ConstantEval.evalString(initOf('subBad'))).isNull;
    check(ConstantEval.evalString(initOf('low'))).equals('abc');
    check(ConstantEval.evalString(initOf('up'))).equals('ABC');
    check(ConstantEval.evalString(initOf('tr'))).equals('Hello:World');
    check(ConstantEval.evalString(initOf('tl'))).equals('Hello:World  ');
    check(ConstantEval.evalString(initOf('trr'))).equals('  Hello:World');
    check(ConstantEval.evalString(initOf('joined'))).equals('a,b,c');
    check(ConstantEval.evalString(initOf('joinedDefault'))).equals('xy');
    check(ConstantEval.evalInt(initOf('len1'))).equals(5);
    check(ConstantEval.evalInt(initOf('len2'))).equals(6);
    check(ConstantEval.evalInt(initOf('condInt'))).equals(10);
    check(ConstantEval.evalStringRepeat('a', 0)).equals('');
    check(ConstantEval.evalStringRepeat('', 10)).equals('');
    check(ConstantEval.evalStringRepeat('x' * 100, 700)).isNull;
    check(ConstantEval.evalStringMethod('abc', 'unknown')).isNull;
    check(
      ConstantEval.evalStringMethod(
        'abc',
        'replaceAll',
        str0: '',
        str1: 'z' * 20000,
      ),
    ).isNull;
  });

  test('OpaqueParser exposes failure messages, identity equality, copy, and parse behavior', () {
    final descriptions = <String, String>{
      'external:foo': "External parser 'foo'",
      'external_parametrized:bar': "External parametrized parser 'bar'",
      'external_set:x': 'Dynamically assigned SettableParser',
      'parametrized_depth:rec': "recursion limit reached in 'rec'",
      'call:helper': "Dynamic call 'helper()'",
      'method:foo': "Unsupported parser method '.foo()'",
      'ref:missing': "Unresolved reference 'missing'",
      'binary:+': "Unsupported operator '+'",
      'budget_exceeded': 'Static analysis node budget exceeded',
      'conditional': 'Dynamic conditional expression',
      'switch': 'Dynamic switch expression',
      'cascade': 'Dynamic cascade expression',
      'block': 'Complex function body',
      'unresolved_id': 'Unresolved parser reference',
      'conditional_set': 'Dynamically assigned SettableParser',
      'parametrized_depth': 'Parametrized parser recursion limit reached',
      'parametrized_arg': 'Dynamic parser argument',
      'opaque': 'Dynamic parser cannot run in Static mode',
      'custom_xyz': "Dynamic parser 'custom_xyz'",
    };
    for (final entry in descriptions.entries) {
      final parser = OpaqueParser(description: entry.key);
      check(parser.failureMessage).contains(entry.value);
    }

    final explicit = OpaqueParser(description: 'foo', reason: 'custom msg');
    check(explicit.failureMessage).equals('custom msg');
    check(explicit.fastParseOn('abc', 0)).equals(-1);
    final parsed = explicit.parse('abc');
    check(parsed.message).equals('custom msg');

    final copy = explicit.copy();
    check(copy.id).equals(explicit.id);
    check(explicit.hasEqualProperties(copy)).isTrue;
    check(explicit.equalHash).equals(copy.equalHash);

    final other = OpaqueParser(description: 'foo', reason: 'custom msg');
    check(explicit.hasEqualProperties(other)).isFalse;
  });
}
