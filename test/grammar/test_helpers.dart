import 'dart:io';

import 'package:analyzer/dart/analysis/analysis_context_collection.dart';
import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/diagnostic/diagnostic.dart';
import 'package:path/path.dart' as p;

/// Analyzes generated [dartCode] using the repository's `.dart_tool/package_config.json`
/// and `package:lints/recommended.yaml`, returning all formatted diagnostic
/// messages (empty when code compiles with zero errors, warnings, and infos).
Future<List<String>> analyzeGeneratedDart(String dartCode) async {
  final repoRoot = Directory.current.path;
  final tempDir = Directory.systemTemp.createTempSync('pp_grammar_analyze_');
  try {
    final pkgConfig = File(
      p.join(repoRoot, '.dart_tool', 'package_config.json'),
    );
    if (!pkgConfig.existsSync()) {
      throw StateError('Missing .dart_tool/package_config.json in $repoRoot.');
    }
    final tempDartTool = Directory(p.join(tempDir.path, '.dart_tool'))
      ..createSync(recursive: true);
    pkgConfig.copySync(p.join(tempDartTool.path, 'package_config.json'));
    File(p.join(tempDir.path, 'analysis_options.yaml')).writeAsStringSync(
      'include: package:lints/recommended.yaml\n'
      'analyzer:\n'
      '  language:\n'
      '    strict-casts: true\n'
      '    strict-inference: true\n'
      '    strict-raw-types: true\n',
    );
    final filePath = p.normalize(
      p.join(tempDir.path, 'generated_grammar.dart'),
    );
    File(filePath).writeAsStringSync(dartCode);

    final collection = AnalysisContextCollection(includedPaths: [tempDir.path]);
    try {
      final context = collection.contextFor(filePath);
      final result = await context.currentSession.getResolvedUnit(filePath);
      if (result is! ResolvedUnitResult) {
        return ['Failed to resolve generated Dart unit: $result'];
      }
      final messages = <String>[];
      for (final Diagnostic diag in result.diagnostics) {
        final codeName = diag.diagnosticCode.lowerCaseName;
        // Skip unrelated unused_local_variable? No — report everything so
        // generated code stays spotless.
        messages.add('${diag.severity.name} [$codeName]: ${diag.message}');
      }
      return messages;
    } finally {
      await collection.dispose();
    }
  } finally {
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  }
}
