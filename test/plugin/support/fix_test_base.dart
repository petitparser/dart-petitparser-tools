// ignore_for_file: implementation_imports

import 'package:analysis_server_plugin/edit/fix/dart_fix_context.dart';
import 'package:analysis_server_plugin/edit/fix/fix.dart';
import 'package:analysis_server_plugin/src/correction/dart_change_workspace.dart';
import 'package:analysis_server_plugin/src/correction/fix_generators.dart';
import 'package:analysis_server_plugin/src/correction/fix_processor.dart';
import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/diagnostic/diagnostic.dart';
import 'package:analyzer/error/error.dart';
import 'package:analyzer_plugin/protocol/protocol_common.dart';
import 'package:analyzer_testing/analysis_rule/analysis_rule.dart';
import 'package:analyzer_testing/src/test_instrumentation_service.dart';
import 'package:test/test.dart';

import 'petitparser_mock.dart';

/// Base class for testing quick fixes (both single-location and "Fix all in
/// file") against a registered `AnalysisRule` and `ProducerGenerator`.
abstract class PetitParserFixTest extends AnalysisRuleTest {
  LintCode get lintCode;
  ProducerGenerator get fixGenerator;
  FixKind get fixKind;
  FixKind? get multiFixKind => null;

  @override
  void setUp() {
    addPetitParserPackage(newPackage);
    registeredFixGenerators.registerFixForLint(lintCode, fixGenerator);
    super.setUp();
  }

  @override
  Future<void> tearDown() async {
    registeredFixGenerators.clearLintProducers();
    await super.tearDown();
  }

  Future<ResolvedUnitResult> _resolveSource(String source) async {
    newFile(testFilePath, source);
    return resolveFile(testFilePath);
  }

  /// Resolves [source], locates the [diagnosticIndex]-th matching diagnostic,
  /// applies the single-location fix matching [fixKind], asserts exact output
  /// equals [expected], and optionally checks idempotency (zero remaining
  /// diagnostics for [lintCode] after applying the fix).
  Future<void> assertHasFix(
    String source,
    String expected, {
    int diagnosticIndex = 0,
    bool checkIdempotent = true,
  }) async {
    final unitResult = await _resolveSource(source);
    final matching = _matchingDiagnostics(unitResult);
    expect(
      matching.length,
      greaterThan(diagnosticIndex),
      reason:
          'Expected at least ${diagnosticIndex + 1} diagnostic(s) for '
          '${lintCode.lowerCaseName}, got: ${unitResult.diagnostics}',
    );
    final diagnostic = matching[diagnosticIndex];
    final fixes = await _computeFixesFor(unitResult, diagnostic, matching);
    final fix = fixes.where((f) => f.kind == fixKind).firstOrNull;
    expect(
      fix,
      isNotNull,
      reason: 'Expected fix $fixKind in ${fixes.map((f) => f.kind).toList()}',
    );
    final fileEdit = fix!.change.getFileEdit(testFile.path);
    expect(fileEdit, isNotNull);
    final actual = SourceEdit.applySequence(source, fileEdit!.edits);
    expect(actual, expected);

    if (checkIdempotent) {
      final afterResult = await _resolveSource(actual);
      expect(
        _compileErrors(afterResult),
        isEmpty,
        reason: 'Fixed source must compile cleanly without analyzer errors.',
      );
      expect(
        _matchingDiagnostics(afterResult),
        isEmpty,
        reason:
            'Expected zero remaining ${lintCode.lowerCaseName} diagnostics '
            'after applying fix.',
      );
    }
  }

  /// Resolves [source], computes the "Fix all in file" fix matching
  /// [multiFixKind], asserts exact output equals [expected], and verifies zero
  /// remaining diagnostics for [lintCode].
  Future<void> assertHasFixAllInFile(String source, String expected) async {
    final expectedMultiKind = multiFixKind;
    if (expectedMultiKind == null) {
      fail('multiFixKind must be provided to test fix-all-in-file.');
    }
    final unitResult = await _resolveSource(source);
    final matching = _matchingDiagnostics(unitResult);
    expect(
      matching.length,
      greaterThanOrEqualTo(2),
      reason:
          'Fix-all-in-file requires at least 2 diagnostics, got '
          '${matching.length}.',
    );
    final fixes = await _computeFixesFor(unitResult, matching.first, matching);
    final fix = fixes.where((f) => f.kind == expectedMultiKind).firstOrNull;
    expect(
      fix,
      isNotNull,
      reason:
          'Expected multi-fix $expectedMultiKind in '
          '${fixes.map((f) => f.kind).toList()}',
    );
    final fileEdit = fix!.change.getFileEdit(testFile.path);
    expect(fileEdit, isNotNull);
    final actual = SourceEdit.applySequence(source, fileEdit!.edits);
    expect(actual, expected);

    final afterResult = await _resolveSource(actual);
    expect(
      _compileErrors(afterResult),
      isEmpty,
      reason: 'Fixed source must compile cleanly without analyzer errors.',
    );
    expect(_matchingDiagnostics(afterResult), isEmpty);
  }

  /// Resolves [source], locates the [diagnosticIndex]-th matching diagnostic,
  /// and asserts that no fix matching [fixKind] is offered.
  Future<void> assertNoFix(String source, {int diagnosticIndex = 0}) async {
    final unitResult = await _resolveSource(source);
    final matching = _matchingDiagnostics(unitResult);
    expect(matching.length, greaterThan(diagnosticIndex));
    final diagnostic = matching[diagnosticIndex];
    final fixes = await _computeFixesFor(unitResult, diagnostic, matching);
    expect(fixes.where((f) => f.kind == fixKind), isEmpty);
  }

  List<Diagnostic> _compileErrors(ResolvedUnitResult unitResult) => [
    for (final d in unitResult.diagnostics)
      if (d.diagnosticCode.severity == DiagnosticSeverity.ERROR) d,
  ];

  List<Diagnostic> _matchingDiagnostics(ResolvedUnitResult unitResult) => [
    for (final d in unitResult.diagnostics)
      if (d.diagnosticCode.lowerCaseName == lintCode.lowerCaseName) d,
  ];

  Future<List<Fix>> _computeFixesFor(
    ResolvedUnitResult unitResult,
    Diagnostic diagnostic,
    List<Diagnostic> allMatching,
  ) async {
    final session = unitResult.session;
    final libraryResult = await session.getResolvedLibraryByElement(
      unitResult.libraryElement,
    ) as ResolvedLibraryResult;
    final fixContext = DartFixContext(
      instrumentationService: TestInstrumentationService(),
      workspace: DartChangeWorkspace([session]),
      libraryResult: libraryResult,
      unitResult: unitResult,
      error: diagnostic,
    );
    return computeFixes(fixContext, diagnostics: allMatching);
  }
}
