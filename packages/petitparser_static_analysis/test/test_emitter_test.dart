import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:checks/checks.dart';
import 'package:petitparser_static_analysis/petitparser_static_analysis.dart';
import 'package:test/test.dart';

String _applyEdits(String source, List<SurgicalTextEdit> edits) {
  final sorted = [...edits]..sort((a, b) => b.offset.compareTo(a.offset));
  var result = source;
  for (final e in sorted) {
    result = result.replaceRange(e.offset, e.offset + e.length, e.newText);
  }
  return result;
}

void main() {
  group('UnitTestEmitter pubspec detection', () {
    test('detects package:checks in dev_dependencies or dependencies', () {
      check(
        UnitTestEmitter.detectAssertionStyleFromPubspec('''
name: demo
dev_dependencies:
  checks: ^0.4.0
  test: ^1.30.0
'''),
      ).equals(AssertionStyle.checks);

      check(
        UnitTestEmitter.detectAssertionStyleFromPubspec('''
name: demo
dependencies:
  petitparser: ^7.3.0
  checks: any
'''),
      ).equals(AssertionStyle.checks);
    });

    test(
      'falls back to package:test when checks is absent or commented out',
      () {
        check(
          UnitTestEmitter.detectAssertionStyleFromPubspec('''
name: demo
dev_dependencies:
  # checks: ^0.4.0
  test: ^1.30.0
'''),
        ).equals(AssertionStyle.test);

        check(UnitTestEmitter.detectAssertionStyleFromPubspec(null))
            .equals(AssertionStyle.test);
      },
    );
  });

  group('UnitTestEmitter code generation', () {
    test(
      'emits valid package:checks test for GrammarDefinition start rule',
      () {
        final emitted = UnitTestEmitter.emit(
          const UnitTestSpec(
            targetKind: UnitTestTargetKind.grammarStart,
            grammarName: 'CalcGrammar',
            input: '1+2',
            expectedSuccess: true,
            isFullMatch: true,
            matchedPosition: 3,
            importUri: 'package:demo/calc.dart',
            assertionStyle: AssertionStyle.checks,
          ),
        );

        check(emitted.fullFileContent)
            .contains("import 'package:checks/checks.dart';");
        check(emitted.fullFileContent)
            .contains("import 'package:petitparser/petitparser.dart';");
        check(emitted.fullFileContent)
            .contains("import 'package:test/test.dart';");
        check(emitted.fullFileContent)
            .contains("import 'package:demo/calc.dart';");
        check(emitted.fullFileContent)
            .contains('final parser = CalcGrammar().build();');
        check(emitted.fullFileContent)
            .contains('check(result).isA<Success<dynamic>>();');
        check(emitted.fullFileContent)
            .contains('check(result.position).equals(3);');

        final parsed = parseString(
          content: emitted.fullFileContent,
          throwIfDiagnostics: false,
        );
        check(parsed.errors).isEmpty;
      },
    );

    test('emits valid package:test expect() test for specific rule using buildFrom', () {
      final emitted = UnitTestEmitter.emit(
        const UnitTestSpec(
          targetKind: UnitTestTargetKind.grammarRule,
          grammarName: 'CalcGrammar',
          ruleName: 'number',
          input: 'abc',
          expectedSuccess: false,
          failurePosition: 0,
          importUri: 'package:demo/calc.dart',
          assertionStyle: AssertionStyle.test,
        ),
      );

      check(emitted.fullFileContent.contains('package:checks')).isFalse;
      check(emitted.fullFileContent)
          .contains('final definition = CalcGrammar();');
      check(emitted.fullFileContent).contains(
        'final parser = definition.buildFrom(ref0(definition.number));',
      );
      check(emitted.fullFileContent)
          .contains('expect(result, isA<Failure>());');
      check(emitted.fullFileContent).contains('expect(result.position, 0);');

      final parsed = parseString(
        content: emitted.fullFileContent,
        throwIfDiagnostics: false,
      );
      check(parsed.errors).isEmpty;
    });

    test('safely escapes quotes, dollar signs, backslashes, newlines, and control chars', () {
      const tricky = "a'b\$c\\d\ne\r\tf\x00";
      final literal = UnitTestEmitter.formatDartStringLiteral(tricky);
      check(literal).equals(r"'a\'b\$c\\d\ne\r\tf\x00'");

      final emitted = UnitTestEmitter.emit(
        const UnitTestSpec(
          targetKind: UnitTestTargetKind.standaloneVariable,
          parserName: 'myParser',
          input: tricky,
          expectedSuccess: true,
          importUri: 'package:demo/p.dart',
          assertionStyle: AssertionStyle.test,
        ),
      );
      final parsed = parseString(
        content: emitted.fullFileContent,
        throwIfDiagnostics: false,
      );
      check(parsed.errors).isEmpty;
    });

    test('appends surgically into matching group() and adds missing imports cleanly', () {
      const existing = '''
import 'package:test/test.dart';

// Keep this header comment intact!
void main() {
  group('CalcGrammar', () {
    test('existing test', () {
      expect(1 + 1, 2);
    });
  });
}
''';

      final emitted = UnitTestEmitter.emit(
        const UnitTestSpec(
          targetKind: UnitTestTargetKind.grammarStart,
          grammarName: 'CalcGrammar',
          input: '42',
          expectedSuccess: true,
          importUri: 'package:demo/calc.dart',
          assertionStyle: AssertionStyle.checks,
        ),
        existingFileContent: existing,
      );

      check(emitted.missingImports.length).equals(3);
      check(emitted.appendEdits.length).equals(2);

      final updated = _applyEdits(existing, emitted.appendEdits);
      check(updated).contains('// Keep this header comment intact!');
      check(updated).contains("test('existing test'");
      check(updated).contains('final parser = CalcGrammar().build();');
      check(updated).contains("import 'package:checks/checks.dart';");
      check(updated).contains("import 'package:demo/calc.dart';");
      final parsed = parseString(content: updated, throwIfDiagnostics: false);
      check(parsed.errors).isEmpty;
    });

    test('appends into main() when no matching group exists', () {
      const existing = '''
import 'package:petitparser/petitparser.dart';
import 'package:test/test.dart';
import 'package:demo/calc.dart';

void main() {
  test('other', () {
    expect(true, isTrue);
  });
}
''';

      final emitted = UnitTestEmitter.emit(
        const UnitTestSpec(
          targetKind: UnitTestTargetKind.standaloneFunction,
          parserName: 'buildTagParser',
          input: '#hello',
          expectedSuccess: true,
          importUri: 'package:demo/calc.dart',
          assertionStyle: AssertionStyle.test,
        ),
        existingFileContent: existing,
      );

      check(emitted.missingImports).isEmpty;
      check(emitted.appendEdits.length).equals(1);
      final updated = _applyEdits(existing, emitted.appendEdits);
      check(updated).contains('final parser = buildTagParser();');
      final parsed = parseString(content: updated, throwIfDiagnostics: false);
      check(parsed.errors).isEmpty;
    });

    test('inserts missing imports AFTER library directive and converts arrow main() '
        'without creating duplicate main()', () {
      const existingWithLibrary = '''
library;

void main() => test('initial', () {
  expect(1, 1);
});
''';
      final emitted = UnitTestEmitter.emit(
        const UnitTestSpec(
          targetKind: UnitTestTargetKind.grammarStart,
          grammarName: 'CalcGrammar',
          input: '1+2',
          expectedSuccess: true,
          importUri: 'package:demo/calc.dart',
          assertionStyle: AssertionStyle.test,
        ),
        existingFileContent: existingWithLibrary,
      );

      final updated = _applyEdits(existingWithLibrary, emitted.appendEdits);
      final libIdx = updated.indexOf('library;');
      final impIdx = updated.indexOf(
        "import 'package:petitparser/petitparser.dart';",
      );
      check(libIdx).isGreaterOrEqual(0);
      check(impIdx).isGreaterThan(libIdx);
      // Must not contain two `void main()` definitions.
      check('void main()'.allMatches(updated).length).equals(1);
      check(updated).contains("test('initial'");
      check(updated).contains('final parser = CalcGrammar().build();');
      final parsed = parseString(content: updated, throwIfDiagnostics: false);
      check(parsed.errors).isEmpty;
    });

    test('preserves CRLF files without doubling blank lines', () {
      const crlf =
          "import 'package:petitparser/petitparser.dart';\r\n"
          "import 'package:test/test.dart';\r\n"
          "import 'package:demo/calc.dart';\r\n"
          '\r\n'
          'void main() {\r\n'
          "  test('one', () {});\r\n"
          '\r\n'
          '}\r\n';
      final emitted = UnitTestEmitter.emit(
        const UnitTestSpec(
          targetKind: UnitTestTargetKind.standaloneVariable,
          parserName: 'myParser',
          input: 'abc',
          expectedSuccess: true,
          importUri: 'package:demo/calc.dart',
          assertionStyle: AssertionStyle.test,
        ),
        existingFileContent: crlf,
      );
      final updated = _applyEdits(crlf, emitted.appendEdits);
      check(updated.contains('\r\n\r\n\n')).isFalse;
      final parsed = parseString(content: updated, throwIfDiagnostics: false);
      check(parsed.errors).isEmpty;
    });
  });
}
