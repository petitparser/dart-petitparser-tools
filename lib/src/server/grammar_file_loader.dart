import 'dart:io';

import 'package:path/path.dart' as p;

import '../grammar/grammar_model.dart';
import '../grammar/importers/grammar_importer.dart';

/// Reads grammar source files from disk, returning loaded sources and any
/// structured I/O error diagnostics.
({List<GrammarImportSource> sources, List<GrammarDiagnostic> errors})
loadGrammarSourcesFromPaths(List<String> filePaths) {
  final sources = <GrammarImportSource>[];
  final errors = <GrammarDiagnostic>[];

  for (final rawPath in filePaths) {
    final normalized = p.normalize(rawPath);
    final file = File(normalized);
    if (!file.existsSync()) {
      errors.add(
        GrammarDiagnostic(
          severity: GrammarDiagnosticSeverity.error,
          message: 'Grammar file not found: $normalized',
        ),
      );
      continue;
    }
    try {
      sources.add(
        GrammarImportSource(
          content: file.readAsStringSync(),
          name: p.basenameWithoutExtension(normalized),
          path: normalized,
        ),
      );
    } on FileSystemException catch (e) {
      errors.add(
        GrammarDiagnostic(
          severity: GrammarDiagnosticSeverity.error,
          message: 'Failed to read "$normalized": ${e.message}',
        ),
      );
    }
  }

  return (sources: sources, errors: errors);
}

/// Filesystem-backed [GrammarSourceResolver] searching `fromPath`'s directory
/// and optional extra [searchDirs] for split ANTLR4 `.g4` dependencies.
GrammarSourceResolver createFileSystemGrammarSourceResolver({
  List<String> searchDirs = const [],
  List<String> extensions = const ['.g4'],
}) {
  return (String grammarName, {String? fromPath}) {
    final dirs = <String>[
      if (fromPath != null && fromPath.isNotEmpty) p.dirname(fromPath),
      ...searchDirs,
    ];
    for (final dirPath in dirs) {
      final dir = Directory(dirPath);
      if (!dir.existsSync()) continue;
      for (final ext in extensions) {
        final exact = File(p.join(dirPath, '$grammarName$ext'));
        if (exact.existsSync()) {
          return GrammarImportSource(
            content: exact.readAsStringSync(),
            name: grammarName,
            path: p.normalize(exact.path),
          );
        }
      }
      // Case-insensitive fallback (for filesystems like Linux).
      final wanted = {
        for (final ext in extensions) '$grammarName$ext'.toLowerCase(),
      };
      try {
        for (final entry in dir.listSync(followLinks: false)) {
          if (entry is File &&
              wanted.contains(p.basename(entry.path).toLowerCase())) {
            return GrammarImportSource(
              content: entry.readAsStringSync(),
              name: grammarName,
              path: p.normalize(entry.path),
            );
          }
        }
      } on FileSystemException {
        continue;
      }
    }
    return null;
  };
}
