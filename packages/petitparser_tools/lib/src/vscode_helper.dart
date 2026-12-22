import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'constants.dart';

/// Result of updating `.vscode/extensions.json`.
final class VscodeUpdateResult {
  const VscodeUpdateResult({
    required this.changed,
    required this.filePath,
    required this.deleted,
  });

  final bool changed;
  final String filePath;
  final bool deleted;
}

/// Manages `.vscode/extensions.json` recommendations and optional VS Code CLI
/// extension installation.
abstract final class VscodeHelper {
  /// Adds [ToolConstants.vscodeExtensionId] to `<rootDir>/.vscode/extensions.json`.
  static VscodeUpdateResult addRecommendation(
    Directory rootDir, {
    bool dryRun = false,
  }) {
    final file = File(p.join(rootDir.path, '.vscode', 'extensions.json'));
    final Map<String, Object?> jsonMap;
    if (file.existsSync()) {
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is! Map<String, Object?>) {
        throw FormatException(
          '${file.path} must contain a top-level JSON object.',
        );
      }
      jsonMap = Map<String, Object?>.of(decoded);
    } else {
      jsonMap = <String, Object?>{};
    }

    final existing =
        (jsonMap['recommendations'] as List<Object?>?)
            ?.whereType<String>()
            .toList() ??
        <String>[];
    if (existing.contains(ToolConstants.vscodeExtensionId)) {
      return VscodeUpdateResult(
        changed: false,
        filePath: file.path,
        deleted: false,
      );
    }

    existing.add(ToolConstants.vscodeExtensionId);
    jsonMap['recommendations'] = existing;

    if (!dryRun) {
      file.parent.createSync(recursive: true);
      const encoder = JsonEncoder.withIndent('  ');
      file.writeAsStringSync('${encoder.convert(jsonMap)}\n');
    }

    return VscodeUpdateResult(
      changed: true,
      filePath: file.path,
      deleted: false,
    );
  }

  /// Removes [ToolConstants.vscodeExtensionId] from
  /// `<rootDir>/.vscode/extensions.json`, deleting the file if it becomes empty.
  static VscodeUpdateResult removeRecommendation(
    Directory rootDir, {
    bool dryRun = false,
  }) {
    final file = File(p.join(rootDir.path, '.vscode', 'extensions.json'));
    if (!file.existsSync()) {
      return VscodeUpdateResult(
        changed: false,
        filePath: file.path,
        deleted: false,
      );
    }

    final decoded = jsonDecode(file.readAsStringSync());
    if (decoded is! Map<String, Object?>) {
      return VscodeUpdateResult(
        changed: false,
        filePath: file.path,
        deleted: false,
      );
    }

    final jsonMap = Map<String, Object?>.of(decoded);
    final existing = (jsonMap['recommendations'] as List<Object?>?)
        ?.whereType<String>()
        .toList();
    if (existing == null || !existing.remove(ToolConstants.vscodeExtensionId)) {
      return VscodeUpdateResult(
        changed: false,
        filePath: file.path,
        deleted: false,
      );
    }

    if (existing.isEmpty) {
      jsonMap.remove('recommendations');
    } else {
      jsonMap['recommendations'] = existing;
    }

    final shouldDelete = jsonMap.isEmpty;
    if (!dryRun) {
      if (shouldDelete) {
        file.deleteSync();
      } else {
        const encoder = JsonEncoder.withIndent('  ');
        file.writeAsStringSync('${encoder.convert(jsonMap)}\n');
      }
    }

    return VscodeUpdateResult(
      changed: true,
      filePath: file.path,
      deleted: shouldDelete,
    );
  }

  /// Returns `true` if `<rootDir>/.vscode/extensions.json` recommends
  /// [ToolConstants.vscodeExtensionId].
  static bool hasRecommendation(Directory rootDir) {
    final file = File(p.join(rootDir.path, '.vscode', 'extensions.json'));
    if (!file.existsSync()) return false;
    try {
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is! Map<String, Object?>) return false;
      final recs = decoded['recommendations'];
      return recs is List && recs.contains(ToolConstants.vscodeExtensionId);
    } on Object {
      return false;
    }
  }

  /// Finds the first available VS Code-compatible editor CLI on `PATH`.
  static String? findAvailableEditorCli() {
    final locator = Platform.isWindows ? 'where' : 'which';
    for (final cli in ToolConstants.editorClis) {
      try {
        final result = Process.runSync(locator, [cli]);
        if (result.exitCode == 0) return cli;
      } on ProcessException {
        continue;
      }
    }
    return null;
  }

  /// Installs the PetitParser VS Code extension using [editorCli], returning
  /// `true` on success.
  static bool installExtension(String editorCli) {
    try {
      final result = Process.runSync(editorCli, [
        '--install-extension',
        ToolConstants.vscodeExtensionId,
      ]);
      return result.exitCode == 0;
    } on ProcessException {
      return false;
    }
  }

  /// Deep-link URI for installing the extension in VS Code when no CLI is on
  /// `PATH`.
  static String get deepLinkUri =>
      'vscode:extension/${ToolConstants.vscodeExtensionId}';
}
