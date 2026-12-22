import 'dart:io';

import 'package:yaml/yaml.dart';
import 'package:yaml_edit/yaml_edit.dart';

import 'constants.dart';
import 'root_resolver.dart';

/// Result of patching or removing PetitParser configuration in an
/// `analysis_options.yaml` file.
final class OptionsPatchResult {
  const OptionsPatchResult({
    required this.changed,
    required this.alreadyConfigured,
    required this.originalContent,
    required this.updatedContent,
    required this.warnings,
  });

  final bool changed;
  final bool alreadyConfigured;
  final String originalContent;
  final String updatedContent;
  final List<String> warnings;

  /// Generates a simple unified diff between [originalContent] and
  /// [updatedContent].
  String toUnifiedDiff(String filePath) {
    if (!changed) return '';
    List<String> splitLines(String s) {
      if (s.isEmpty) return const <String>[];
      final trimmed = s.endsWith('\n') ? s.substring(0, s.length - 1) : s;
      return trimmed.split('\n');
    }

    final oldLines = splitLines(originalContent);
    final newLines = splitLines(updatedContent);
    final buffer = StringBuffer()
      ..writeln('--- a/$filePath')
      ..writeln('+++ b/$filePath')
      ..writeln('@@ -1,${oldLines.length} +1,${newLines.length} @@');
    for (final line in oldLines) {
      buffer.writeln('-$line');
    }
    for (final line in newLines) {
      buffer.writeln('+$line');
    }
    return buffer.toString();
  }
}

/// Comment- and formatting-preserving patcher for `analysis_options.yaml`.
abstract final class OptionsPatcher {
  /// Returns `true` when [entry] declares a valid pub source for a plugin
  /// (`version` shorthand string, or a map with `version:`, `path:`, or `git:`).
  ///
  /// Source-less map entries (e.g. only `diagnostics:` without a source key)
  /// are silently ignored by `package:analyzer`'s `_parsePluginSource`.
  static bool hasValidPluginSource(Object? entry) {
    if (entry is String) return entry.trim().isNotEmpty;
    if (entry is YamlMap) {
      return entry.containsKey('version') ||
          entry.containsKey('path') ||
          entry.containsKey('git');
    }
    return false;
  }

  /// Enables `petitparser_analyzer_plugin` under top-level `plugins:` while
  /// preserving comments, `include:` directives, sibling plugins, and
  /// `dependency_overrides:`.
  static OptionsPatchResult enablePlugin(
    String? existingContent, {
    String pluginVersion = ToolConstants.defaultPluginVersion,
    bool recommended = false,
    Directory? baseDir,
  }) {
    final original = existingContent ?? '';
    final warnings = <String>[];

    if (original.trim().isEmpty) {
      final created = _buildMinimalDocument(
        pluginVersion: pluginVersion,
        recommended: recommended,
      );
      return OptionsPatchResult(
        changed: true,
        alreadyConfigured: false,
        originalContent: original,
        updatedContent: created,
        warnings: warnings,
      );
    }

    final parsed = loadYaml(original);
    if (parsed != null && parsed is! YamlMap) {
      throw const FormatException(
        'analysis_options.yaml root must be a YAML mapping.',
      );
    }
    final rootMap = parsed as YamlMap?;

    if (rootMap != null) {
      // Warn if legacy `analyzer: plugins:` is present.
      final analyzerSection = rootMap['analyzer'];
      if (analyzerSection is YamlMap &&
          analyzerSection.containsKey('plugins')) {
        warnings.add(
          "Found legacy 'analyzer: plugins:' section. Dart 3.10+ analyzer "
          "plugins use top-level 'plugins:' instead; leaving legacy section "
          'untouched.',
        );
      }

      // Warn if an included local file already declares this plugin.
      if (baseDir != null) {
        final collision = RootResolver.findIncludedPluginCollision(
          baseDir,
          rootMap,
        );
        if (collision != null) {
          warnings.add(
            "Included file '${collision.path}' already declares "
            "'${ToolConstants.pluginPackageName}'. Declaring it again in the "
            'root file replaces the included plugin configuration wholesale '
            'rather than deep-merging diagnostics.',
          );
        }
      }

      final existingPlugins = rootMap['plugins'];
      if (existingPlugins is YamlMap &&
          existingPlugins.containsKey(ToolConstants.pluginPackageName)) {
        final existingEntry = existingPlugins[ToolConstants.pluginPackageName];
        if (!hasValidPluginSource(existingEntry)) {
          warnings.add(
            "Existing '${ToolConstants.pluginPackageName}' entry is missing a "
            "source ('version:', 'path:', or 'git:') and is silently ignored "
            'by the Dart analyzer.',
          );
        }
        if (!recommended) {
          return OptionsPatchResult(
            changed: false,
            alreadyConfigured: true,
            originalContent: original,
            updatedContent: original,
            warnings: warnings,
          );
        }
        // When --recommended is passed on an existing entry, ensure the
        // curated lint rules are enabled under diagnostics:.
        final updated = _applyRecommendedDiagnostics(
          original,
          existingEntry,
          pluginVersion: pluginVersion,
        );
        return OptionsPatchResult(
          changed: updated != original,
          alreadyConfigured: true,
          originalContent: original,
          updatedContent: updated,
          warnings: warnings,
        );
      }
    }

    final pluginValue = _pluginEntryValue(
      pluginVersion: pluginVersion,
      recommended: recommended,
    );

    if (rootMap == null || !rootMap.containsKey('plugins')) {
      final appended = _appendPluginsSection(
        original,
        pluginVersion: pluginVersion,
        recommended: recommended,
      );
      return OptionsPatchResult(
        changed: true,
        alreadyConfigured: false,
        originalContent: original,
        updatedContent: appended,
        warnings: warnings,
      );
    }

    final editor = YamlEditor(original);
    final existingPlugins = rootMap['plugins'];
    if (existingPlugins == null) {
      // Replace bare empty `plugins:` null scalar cleanly without duplicating key.
      editor.update(
        ['plugins'],
        {ToolConstants.pluginPackageName: pluginValue},
      );
    } else if (existingPlugins is YamlMap) {
      editor.update(['plugins', ToolConstants.pluginPackageName], pluginValue);
    } else {
      throw const FormatException(
        "Top-level 'plugins:' in analysis_options.yaml must be a YAML mapping.",
      );
    }

    return OptionsPatchResult(
      changed: true,
      alreadyConfigured: false,
      originalContent: original,
      updatedContent: _ensureTrailingNewline(editor.toString()),
      warnings: warnings,
    );
  }

  /// Removes `petitparser_analyzer_plugin` from `analysis_options.yaml`.
  ///
  /// Preserves sibling plugins and `dependency_overrides:` if present. When
  /// `petitparser_analyzer_plugin` was the sole key under `plugins:`, deletes
  /// the entire `plugins:` key so it is never left as a bare null scalar
  /// (which triggers `clearsExisting: true` in `package:analyzer`).
  static OptionsPatchResult removePlugin(String existingContent) {
    if (existingContent.trim().isEmpty) {
      return OptionsPatchResult(
        changed: false,
        alreadyConfigured: false,
        originalContent: existingContent,
        updatedContent: existingContent,
        warnings: const [],
      );
    }

    final parsed = loadYaml(existingContent);
    if (parsed is! YamlMap) {
      return OptionsPatchResult(
        changed: false,
        alreadyConfigured: false,
        originalContent: existingContent,
        updatedContent: existingContent,
        warnings: const [],
      );
    }

    final plugins = parsed['plugins'];
    if (plugins is! YamlMap ||
        !plugins.containsKey(ToolConstants.pluginPackageName)) {
      return OptionsPatchResult(
        changed: false,
        alreadyConfigured: false,
        originalContent: existingContent,
        updatedContent: existingContent,
        warnings: const [],
      );
    }

    final editor = YamlEditor(existingContent);
    if (plugins.length == 1) {
      // Delete the entire `plugins:` key so no bare null `plugins:` remains.
      editor.remove(['plugins']);
    } else {
      editor.remove(['plugins', ToolConstants.pluginPackageName]);
    }

    var updated = editor.toString();
    // Clean up empty `{}` left by YamlEditor when removing the only top-level key.
    if (updated.trim() == '{}') {
      updated = '';
    } else if (updated.isNotEmpty) {
      updated = _ensureTrailingNewline(updated);
    }

    return OptionsPatchResult(
      changed: true,
      alreadyConfigured: true,
      originalContent: existingContent,
      updatedContent: updated,
      warnings: const [],
    );
  }

  /// Adds [relativeRootPath] to a nested `analysis_options.yaml`'s `include:`
  /// directive (upgrading scalar `include:` to Dart 3.6+ list syntax when
  /// necessary) while preserving comments and other keys.
  static OptionsPatchResult addIncludeToNested(
    String existingContent,
    String relativeRootPath,
  ) {
    final parsed = loadYaml(existingContent);
    if (parsed is! YamlMap) {
      final trimmed = existingContent.trimRight();
      final updated = trimmed.isEmpty
          ? 'include: $relativeRootPath\n'
          : '$trimmed\n\ninclude: $relativeRootPath\n';
      return OptionsPatchResult(
        changed: true,
        alreadyConfigured: false,
        originalContent: existingContent,
        updatedContent: updated,
        warnings: const [],
      );
    }

    final includes = RootResolver.extractIncludes(parsed);
    if (includes.contains(relativeRootPath)) {
      return OptionsPatchResult(
        changed: false,
        alreadyConfigured: true,
        originalContent: existingContent,
        updatedContent: existingContent,
        warnings: const [],
      );
    }

    final editor = YamlEditor(existingContent);
    if (!parsed.containsKey('include') || parsed['include'] == null) {
      editor.update(['include'], relativeRootPath);
    } else {
      editor.update(['include'], [relativeRootPath, ...includes]);
    }

    return OptionsPatchResult(
      changed: true,
      alreadyConfigured: false,
      originalContent: existingContent,
      updatedContent: _ensureTrailingNewline(editor.toString()),
      warnings: const [],
    );
  }

  static String _applyRecommendedDiagnostics(
    String original,
    Object? currentEntry, {
    required String pluginVersion,
  }) {
    final editor = YamlEditor(original);
    final diagnostics = <String, Object>{
      for (final rule in ToolConstants.recommendedLintRules) rule: true,
    };

    if (currentEntry is String) {
      editor.update(
        ['plugins', ToolConstants.pluginPackageName],
        {'version': currentEntry, 'diagnostics': diagnostics},
      );
      return _ensureTrailingNewline(editor.toString());
    }

    if (currentEntry is YamlMap) {
      final existingDiag = currentEntry['diagnostics'];
      if (existingDiag is YamlMap) {
        var modified = false;
        for (final rule in ToolConstants.recommendedLintRules) {
          if (!existingDiag.containsKey(rule)) {
            editor.update([
              'plugins',
              ToolConstants.pluginPackageName,
              'diagnostics',
              rule,
            ], true);
            modified = true;
          }
        }
        return modified ? _ensureTrailingNewline(editor.toString()) : original;
      }
      editor.update([
        'plugins',
        ToolConstants.pluginPackageName,
        'diagnostics',
      ], diagnostics);
      return _ensureTrailingNewline(editor.toString());
    }

    editor.update(
      ['plugins', ToolConstants.pluginPackageName],
      {'version': pluginVersion, 'diagnostics': diagnostics},
    );
    return _ensureTrailingNewline(editor.toString());
  }

  static Object _pluginEntryValue({
    required String pluginVersion,
    required bool recommended,
  }) {
    if (!recommended) return pluginVersion;
    return <String, Object>{
      'version': pluginVersion,
      'diagnostics': <String, Object>{
        for (final rule in ToolConstants.recommendedLintRules) rule: true,
      },
    };
  }

  static String _buildMinimalDocument({
    required String pluginVersion,
    required bool recommended,
  }) {
    final buffer = StringBuffer('plugins:\n');
    if (!recommended) {
      buffer.writeln('  ${ToolConstants.pluginPackageName}: $pluginVersion');
    } else {
      buffer
        ..writeln('  ${ToolConstants.pluginPackageName}:')
        ..writeln('    version: $pluginVersion')
        ..writeln('    diagnostics:');
      for (final rule in ToolConstants.recommendedLintRules) {
        buffer.writeln('      $rule: true');
      }
    }
    return buffer.toString();
  }

  static String _appendPluginsSection(
    String original, {
    required String pluginVersion,
    required bool recommended,
  }) {
    final trimmedEnd = original.trimRight();
    final block = _buildMinimalDocument(
      pluginVersion: pluginVersion,
      recommended: recommended,
    );
    return '$trimmedEnd\n\n$block';
  }

  static String _ensureTrailingNewline(String content) =>
      content.endsWith('\n') ? content : '$content\n';
}
