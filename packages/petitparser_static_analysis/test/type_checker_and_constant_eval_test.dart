import 'dart:io';

import 'package:analyzer/dart/analysis/analysis_context_collection.dart';
import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:checks/checks.dart';
import 'package:petitparser_static_analysis/petitparser_static_analysis.dart';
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
    final workspaceConfig = locateWorkspacePackageConfig();
    final targetConfig = File('${tempDir.path}/.dart_tool/package_config.json')
      ..createSync(recursive: true);
    targetConfig.writeAsStringSync(workspaceConfig.readAsStringSync());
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
}
