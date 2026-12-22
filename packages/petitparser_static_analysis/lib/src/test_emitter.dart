import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';

/// Assertion style emitted for generated Dart unit tests.
enum AssertionStyle {
  /// Uses `package:checks` (`check(result).isA<Success<dynamic>>()...`).
  checks,

  /// Uses `package:test` (`expect(result, isA<Success<dynamic>>())...`).
  test,
}

/// Target parser declaration kind for unit-test code generation.
enum UnitTestTargetKind {
  /// `GrammarDefinition` starting at its default `start()` rule.
  grammarStart,

  /// `GrammarDefinition` built at a specific production via `buildFrom(ref0(...))`.
  grammarRule,

  /// Top-level `Parser` variable or getter.
  standaloneVariable,

  /// Top-level zero-arg function returning `Parser`.
  standaloneFunction,

  /// Class field or getter returning `Parser`.
  classField,

  /// Class method returning `Parser`.
  classMethod,
}

/// Specification for emitting a Dart unit test from a Playground sample.
final class UnitTestSpec {
  const UnitTestSpec({
    required this.targetKind,
    required this.input,
    required this.expectedSuccess,
    required this.importUri,
    required this.assertionStyle,
    this.grammarName,
    this.ruleName,
    this.parserName,
    this.enclosingName,
    this.isStaticMember = true,
    this.isFullMatch = true,
    this.matchedPosition,
    this.failurePosition,
    this.failureMessage,
    this.testName,
  });

  final UnitTestTargetKind targetKind;
  final String? grammarName;
  final String? ruleName;
  final String? parserName;
  final String? enclosingName;
  final bool isStaticMember;
  final String input;
  final bool expectedSuccess;
  final bool isFullMatch;
  final int? matchedPosition;
  final int? failurePosition;
  final String? failureMessage;
  final String? testName;
  final String importUri;
  final AssertionStyle assertionStyle;
}

/// A minimal surgical UTF-16 text edit into an existing Dart file.
final class SurgicalTextEdit {
  const SurgicalTextEdit({
    required this.offset,
    required this.length,
    required this.newText,
  });

  final int offset;
  final int length;
  final String newText;
}

/// Result of emitting a Dart unit test for a sample input.
final class EmittedUnitTest {
  const EmittedUnitTest({
    required this.assertionStyle,
    required this.groupName,
    required this.testName,
    required this.testBlock,
    required this.fullFileContent,
    this.appendEdits = const [],
    this.missingImports = const [],
  });

  final AssertionStyle assertionStyle;
  final String groupName;
  final String testName;

  /// Standalone `test('...', () { ... });` snippet (2-space indented body).
  final String testBlock;

  /// Complete self-contained Dart test file content.
  final String fullFileContent;

  /// Minimal surgical edits (in ascending offset order) to append [testBlock]
  /// and any [missingImports] into an existing test file, when
  /// `existingFileContent` was provided.
  final List<SurgicalTextEdit> appendEdits;

  /// Primary edit inserting [testBlock], or `null` if no existing file was
  /// provided.
  SurgicalTextEdit? get appendEdit =>
      appendEdits.isEmpty ? null : appendEdits.last;

  /// Any `import '...';` directives required by [testBlock] that are not yet
  /// present in `existingFileContent`.
  final List<String> missingImports;
}

/// Pure-Dart unit test emitter for **"Save Sample as Unit Test"**.
///
/// Automatically adapts to `package:checks` vs `package:test` and computes
/// AST-guided minimal surgical insertions when appending to an existing
/// `test/..._test.dart` file.
final class UnitTestEmitter {
  const UnitTestEmitter._();

  /// Inspects a `pubspec.yaml` string to detect whether `package:checks` is
  /// declared as a dependency or dev dependency.
  ///
  /// Uses a lightweight line-based YAML section scan so `petitparser_static_analysis`
  /// stays free of extra dependencies.
  static AssertionStyle detectAssertionStyleFromPubspec(
    String? pubspecContent,
  ) {
    if (pubspecContent == null || pubspecContent.isEmpty) {
      return AssertionStyle.test;
    }
    var inDepsSection = false;
    for (final rawLine in pubspecContent.split('\n')) {
      final line = rawLine.replaceFirst(RegExp(r'#.*$'), '').trimRight();
      if (line.trim().isEmpty) continue;
      if (!line.startsWith(' ') && !line.startsWith('\t')) {
        final key = line.split(':').first.trim();
        inDepsSection = key == 'dependencies' || key == 'dev_dependencies';
        continue;
      }
      if (inDepsSection) {
        final match = RegExp(r'^\s{1,4}([A-Za-z0-9_]+)\s*:').firstMatch(line);
        if (match != null && match.group(1) == 'checks') {
          return AssertionStyle.checks;
        }
      }
    }
    return AssertionStyle.test;
  }

  /// Emits a clean Dart unit test for [spec], optionally computing a minimal
  /// [EmittedUnitTest.appendEdit] into [existingFileContent].
  static EmittedUnitTest emit(
    UnitTestSpec spec, {
    String? existingFileContent,
  }) {
    final groupName = _defaultGroupName(spec);
    final testName = spec.testName ?? _defaultTestName(spec);
    final testBlock = _buildTestBlock(spec, testName: testName, indent: '    ');
    final topLevelTestBlock = _buildTestBlock(
      spec,
      testName: testName,
      indent: '  ',
    );
    final requiredImports = _requiredImports(spec);

    final fullBuffer = StringBuffer();
    for (final imp in requiredImports) {
      fullBuffer.writeln("import '$imp';");
    }
    fullBuffer.writeln();
    fullBuffer.writeln('void main() {');
    fullBuffer.writeln('  group(${formatDartStringLiteral(groupName)}, () {');
    fullBuffer.writeln(testBlock);
    fullBuffer.writeln('  });');
    fullBuffer.writeln('}');

    var appendEdits = const <SurgicalTextEdit>[];
    var missingImports = const <String>[];
    if (existingFileContent != null) {
      final plan = _planAppendEdits(
        existingFileContent,
        groupName: groupName,
        indentedInGroupBlock: testBlock,
        indentedInMainBlock: topLevelTestBlock,
        requiredImports: requiredImports,
      );
      appendEdits = plan.edits;
      missingImports = plan.missingImports;
    }

    return EmittedUnitTest(
      assertionStyle: spec.assertionStyle,
      groupName: groupName,
      testName: testName,
      testBlock: topLevelTestBlock,
      fullFileContent: fullBuffer.toString(),
      appendEdits: appendEdits,
      missingImports: missingImports,
    );
  }

  /// Formats [value] as a lossless single-quoted Dart string literal.
  static String formatDartStringLiteral(String value) {
    final buf = StringBuffer("'");
    for (final unit in value.codeUnits) {
      switch (unit) {
        case 0x5C: // \
          buf.write(r'\\');
        case 0x27: // '
          buf.write(r"\'");
        case 0x24: // $
          buf.write(r'\$');
        case 0x0A: // \n
          buf.write(r'\n');
        case 0x0D: // \r
          buf.write(r'\r');
        case 0x09: // \t
          buf.write(r'\t');
        default:
          if (unit < 0x20 || unit == 0x7F) {
            buf.write('\\x${unit.toRadixString(16).padLeft(2, '0')}');
          } else {
            buf.writeCharCode(unit);
          }
      }
    }
    buf.write("'");
    return buf.toString();
  }

  static List<String> _requiredImports(UnitTestSpec spec) {
    final imports = <String>[
      if (spec.assertionStyle == AssertionStyle.checks)
        'package:checks/checks.dart',
      'package:petitparser/petitparser.dart',
      'package:test/test.dart',
      spec.importUri,
    ];
    return imports;
  }

  static String _defaultGroupName(UnitTestSpec spec) =>
      switch (spec.targetKind) {
        UnitTestTargetKind.grammarStart => spec.grammarName ?? 'Grammar',
        UnitTestTargetKind.grammarRule => spec.grammarName ?? 'Grammar',
        UnitTestTargetKind.standaloneVariable ||
        UnitTestTargetKind.standaloneFunction => spec.parserName ?? 'parser',
        UnitTestTargetKind.classField || UnitTestTargetKind.classMethod =>
          spec.enclosingName != null && spec.parserName != null
              ? '${spec.enclosingName}.${spec.parserName}'
              : (spec.parserName ?? 'parser'),
      };

  static String _defaultTestName(UnitTestSpec spec) {
    final action = spec.expectedSuccess
        ? (spec.isFullMatch ? 'parses' : 'matches prefix of')
        : 'rejects';
    final preview = _compactPreview(spec.input);
    final subject = switch (spec.targetKind) {
      UnitTestTargetKind.grammarRule when spec.ruleName != null =>
        '${spec.ruleName} $action',
      _ => action,
    };
    return '$subject $preview';
  }

  static String _compactPreview(String input) {
    if (input.isEmpty) return 'empty input';
    final singleLine = input
        .replaceAll('\r', r'\r')
        .replaceAll('\n', r'\n')
        .replaceAll('\t', r'\t');
    final clipped = singleLine.length > 36
        ? '${singleLine.substring(0, 33)}...'
        : singleLine;
    return '"$clipped"';
  }

  static String _buildTestBlock(
    UnitTestSpec spec, {
    required String testName,
    required String indent,
  }) {
    final bodyIndent = '$indent  ';
    final lines = <String>[
      '${indent}test(${formatDartStringLiteral(testName)}, () {',
      ..._buildParserSetupLines(spec, bodyIndent),
      '${bodyIndent}final result = parser.parse(${formatDartStringLiteral(spec.input)});',
      ..._buildAssertionLines(spec, bodyIndent),
      '$indent});',
    ];
    return lines.join('\n');
  }

  static List<String> _buildParserSetupLines(UnitTestSpec spec, String indent) {
    switch (spec.targetKind) {
      case UnitTestTargetKind.grammarStart:
        final name = spec.grammarName ?? 'MyGrammar';
        return ['${indent}final parser = $name().build();'];
      case UnitTestTargetKind.grammarRule:
        final grammar = spec.grammarName ?? 'MyGrammar';
        final rule = spec.ruleName ?? 'start';
        return [
          '${indent}final definition = $grammar();',
          '${indent}final parser = definition.buildFrom(ref0(definition.$rule));',
        ];
      case UnitTestTargetKind.standaloneVariable:
        final name = spec.parserName ?? 'parser';
        return ['${indent}final parser = $name;'];
      case UnitTestTargetKind.standaloneFunction:
        final name = spec.parserName ?? 'buildParser';
        return ['${indent}final parser = $name();'];
      case UnitTestTargetKind.classField:
        final owner = spec.enclosingName;
        final name = spec.parserName ?? 'parser';
        if (owner == null) return ['${indent}final parser = $name;'];
        final receiver = spec.isStaticMember ? owner : '$owner()';
        return ['${indent}final parser = $receiver.$name;'];
      case UnitTestTargetKind.classMethod:
        final owner = spec.enclosingName;
        final name = spec.parserName ?? 'parser';
        if (owner == null) return ['${indent}final parser = $name();'];
        final receiver = spec.isStaticMember ? owner : '$owner()';
        return ['${indent}final parser = $receiver.$name();'];
    }
  }

  static List<String> _buildAssertionLines(UnitTestSpec spec, String indent) {
    final expectedPos = spec.expectedSuccess
        ? (spec.matchedPosition ?? spec.input.length)
        : spec.failurePosition;

    if (spec.assertionStyle == AssertionStyle.checks) {
      if (spec.expectedSuccess) {
        return [
          '${indent}check(result).isA<Success<dynamic>>();',
          '${indent}check(result.position).equals($expectedPos);',
        ];
      }
      return [
        '${indent}check(result).isA<Failure>();',
        if (expectedPos != null)
          '${indent}check(result.position).equals($expectedPos);',
      ];
    }

    // package:test expect(...) style
    if (spec.expectedSuccess) {
      return [
        '${indent}expect(result, isA<Success<dynamic>>());',
        '${indent}expect(result.position, $expectedPos);',
      ];
    }
    return [
      '${indent}expect(result, isA<Failure>());',
      if (expectedPos != null)
        '${indent}expect(result.position, $expectedPos);',
    ];
  }

  static ({List<SurgicalTextEdit> edits, List<String> missingImports})
  _planAppendEdits(
    String existingContent, {
    required String groupName,
    required String indentedInGroupBlock,
    required String indentedInMainBlock,
    required List<String> requiredImports,
  }) {
    final parsed = parseString(
      content: existingContent,
      throwIfDiagnostics: false,
    );
    final unit = parsed.unit;

    final existingImports = unit.directives.whereType<ImportDirective>().toList(
      growable: false,
    );
    final existingUris = <String>{
      for (final d in existingImports)
        if (d.uri.stringValue != null) d.uri.stringValue!,
    };
    final missingImports = <String>[
      for (final uri in requiredImports)
        if (!existingUris.contains(uri)) "import '$uri';",
    ];

    final edits = <SurgicalTextEdit>[];
    if (missingImports.isNotEmpty) {
      if (existingImports.isNotEmpty) {
        final lastImportEnd = existingImports.last.end;
        edits.add(
          SurgicalTextEdit(
            offset: lastImportEnd,
            length: 0,
            newText: '\n${missingImports.join('\n')}',
          ),
        );
      } else {
        final libraryDirective = unit.directives
            .whereType<LibraryDirective>()
            .firstOrNull;
        if (libraryDirective != null) {
          edits.add(
            SurgicalTextEdit(
              offset: libraryDirective.end,
              length: 0,
              newText: '\n\n${missingImports.join('\n')}',
            ),
          );
        } else {
          edits.add(
            SurgicalTextEdit(
              offset: 0,
              length: 0,
              newText: '${missingImports.join('\n')}\n\n',
            ),
          );
        }
      }
    }

    // 1. Prefer appending inside an existing `group('<groupName>', () { ... })`
    //    inside `main()`.
    FunctionDeclaration? mainDecl;
    for (final decl in unit.declarations.whereType<FunctionDeclaration>()) {
      if (decl.name.lexeme == 'main') {
        mainDecl = decl;
        break;
      }
    }

    if (mainDecl != null) {
      final body = mainDecl.functionExpression.body;
      if (body is BlockFunctionBody) {
        final matchingGroupBlock = _findGroupBlock(body.block, groupName);
        if (matchingGroupBlock != null) {
          edits.add(
            _insertBeforeClosingBrace(
              existingContent,
              matchingGroupBlock.rightBracket.offset,
              indentedInGroupBlock,
            ),
          );
          return (edits: edits, missingImports: missingImports);
        }

        // 2. Otherwise append directly before the closing `}` of `main()`.
        edits.add(
          _insertBeforeClosingBrace(
            existingContent,
            body.block.rightBracket.offset,
            indentedInMainBlock,
          ),
        );
        return (edits: edits, missingImports: missingImports);
      }
      if (body is ExpressionFunctionBody) {
        // Convert `void main() => expr;` into a block body instead of
        // appending a duplicate `void main()` declaration.
        final exprSource = existingContent.substring(
          body.expression.offset,
          body.expression.end,
        );
        final asyncPrefix = body.keyword != null
            ? '${body.keyword!.lexeme} '
            : '';
        edits.add(
          SurgicalTextEdit(
            offset: body.offset,
            length: body.length,
            newText: '$asyncPrefix{\n  $exprSource;\n\n$indentedInMainBlock\n}',
          ),
        );
        return (edits: edits, missingImports: missingImports);
      }
    }

    // 3. Fallback: append a fresh `void main()` at EOF.
    final suffix = existingContent.isEmpty || existingContent.endsWith('\n')
        ? '\n'
        : '\n\n';
    final fallback = '${suffix}void main() {\n$indentedInMainBlock\n}\n';
    edits.add(
      SurgicalTextEdit(
        offset: existingContent.length,
        length: 0,
        newText: fallback,
      ),
    );
    return (edits: edits, missingImports: missingImports);
  }

  static SurgicalTextEdit _insertBeforeClosingBrace(
    String content,
    int braceOffset,
    String block,
  ) {
    final lineStart = _whitespaceLineStart(content, braceOffset);
    if (lineStart != null) {
      final before = content.substring(0, lineStart);
      final endsWithBlankLine =
          before.endsWith('\n\n') || before.endsWith('\r\n\r\n');
      final endsWithNewline = before.endsWith('\n');
      final leading = before.isEmpty || endsWithBlankLine
          ? ''
          : (endsWithNewline ? '\n' : '\n\n');
      return SurgicalTextEdit(
        offset: lineStart,
        length: 0,
        newText: '$leading$block\n',
      );
    }
    return SurgicalTextEdit(
      offset: braceOffset,
      length: 0,
      newText: '\n$block\n',
    );
  }

  /// If all characters between the start of [offset]'s line and [offset] are
  /// horizontal whitespace, returns that line-start offset; otherwise `null`.
  static int? _whitespaceLineStart(String content, int offset) {
    final prevNl = offset > 0 ? content.lastIndexOf('\n', offset - 1) : -1;
    final lineStart = prevNl == -1 ? 0 : prevNl + 1;
    final prefix = content.substring(lineStart, offset);
    return prefix.trim().isEmpty ? lineStart : null;
  }

  static Block? _findGroupBlock(Block mainBlock, String groupName) {
    for (final stmt in mainBlock.statements) {
      if (stmt is! ExpressionStatement) continue;
      final expr = stmt.expression;
      if (expr is! MethodInvocation) continue;
      if (expr.methodName.name != 'group') continue;
      final args = expr.argumentList.arguments;
      if (args.length < 2) continue;
      final labelArg = args[0];
      final callbackArg = args[1];
      if (labelArg is SimpleStringLiteral &&
          labelArg.value == groupName &&
          callbackArg is FunctionExpression &&
          callbackArg.body is BlockFunctionBody) {
        return (callbackArg.body as BlockFunctionBody).block;
      }
    }
    return null;
  }
}
