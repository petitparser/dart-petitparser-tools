import 'dart:io';

import 'package:yaml/yaml.dart';
import 'package:yaml_edit/yaml_edit.dart';

import 'constants.dart';
import 'root_resolver.dart';

/// How `petitparser_tools` is sourced inside `analysis_options.yaml`.
enum PluginSourceKind { none, version, path, git, invalid }

/// Snapshot of the current `petitparser_tools` entry in an
/// `analysis_options.yaml` file.
final class PluginConfigInspection {
  const PluginConfigInspection({
    required this.isConfigured,
    required this.hasValidSource,
    required this.sourceKind,
    required this.diagnostics,
    this.versionConstraint,
  });

  final bool isConfigured;
  final bool hasValidSource;
  final PluginSourceKind sourceKind;
  final String? versionConstraint;
  final Map<String, Object> diagnostics;
}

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

  /// Inspects [existingContent] and returns the current plugin source,
  /// version constraint (if pub-versioned), and configured `diagnostics:`.
  static PluginConfigInspection inspectPlugin(String? existingContent) {
    if (existingContent == null || existingContent.trim().isEmpty) {
      return const PluginConfigInspection(
        isConfigured: false,
        hasValidSource: false,
        sourceKind: PluginSourceKind.none,
        diagnostics: <String, Object>{},
      );
    }

    final Object? parsed;
    try {
      parsed = loadYaml(existingContent);
    } on YamlException {
      return const PluginConfigInspection(
        isConfigured: false,
        hasValidSource: false,
        sourceKind: PluginSourceKind.none,
        diagnostics: <String, Object>{},
      );
    }
    if (parsed is! YamlMap) {
      return const PluginConfigInspection(
        isConfigured: false,
        hasValidSource: false,
        sourceKind: PluginSourceKind.none,
        diagnostics: <String, Object>{},
      );
    }

    final plugins = parsed['plugins'];
    if (plugins is! YamlMap ||
        !plugins.containsKey(ToolConstants.pluginPackageName)) {
      return const PluginConfigInspection(
        isConfigured: false,
        hasValidSource: false,
        sourceKind: PluginSourceKind.none,
        diagnostics: <String, Object>{},
      );
    }

    final entry = plugins[ToolConstants.pluginPackageName];
    if (entry is String) {
      final trimmed = entry.trim();
      return PluginConfigInspection(
        isConfigured: true,
        hasValidSource: trimmed.isNotEmpty,
        sourceKind: trimmed.isNotEmpty
            ? PluginSourceKind.version
            : PluginSourceKind.invalid,
        versionConstraint: trimmed.isNotEmpty ? trimmed : null,
        diagnostics: const <String, Object>{},
      );
    }

    if (entry is YamlMap) {
      final PluginSourceKind kind;
      String? versionConstraint;
      if (entry.containsKey('path')) {
        kind = PluginSourceKind.path;
      } else if (entry.containsKey('git')) {
        kind = PluginSourceKind.git;
      } else if (entry['version'] is String &&
          (entry['version'] as String).trim().isNotEmpty) {
        kind = PluginSourceKind.version;
        versionConstraint = (entry['version'] as String).trim();
      } else {
        kind = PluginSourceKind.invalid;
      }

      final diagnostics = <String, Object>{};
      final rawDiag = entry['diagnostics'];
      if (rawDiag is YamlMap) {
        for (final kv in rawDiag.entries) {
          final Object? key = kv.key;
          final Object? val = kv.value;
          if (key is String && val != null && (val is bool || val is String)) {
            diagnostics[key] = val;
          }
        }
      }

      return PluginConfigInspection(
        isConfigured: true,
        hasValidSource: kind != PluginSourceKind.invalid,
        sourceKind: kind,
        versionConstraint: versionConstraint,
        diagnostics: Map<String, Object>.unmodifiable(diagnostics),
      );
    }

    return const PluginConfigInspection(
      isConfigured: true,
      hasValidSource: false,
      sourceKind: PluginSourceKind.invalid,
      diagnostics: <String, Object>{},
    );
  }

  /// Updates `diagnostics:` entries under `plugins.petitparser_tools`
  /// while preserving comments, sibling plugins, `dependency_overrides:`, and
  /// custom `path:`/`git:` sources.
  ///
  /// Each value in [updates] must be `bool` (`true`/`false`), one of
  /// [ToolConstants.validSeverityStrings] (`'error'`, `'warning'`, `'info'`,
  /// `'ignore'`), or `null` to remove the override and revert to the rule's
  /// default behavior. When [clearAll] is `true`, all existing `diagnostics:`
  /// entries are cleared before applying any [updates].
  static OptionsPatchResult configureDiagnostics(
    String? existingContent,
    Map<String, Object?> updates, {
    String pluginVersion = ToolConstants.defaultPluginVersion,
    Directory? baseDir,
    bool clearAll = false,
  }) {
    for (final entry in updates.entries) {
      final val = entry.value;
      if (val == null || val is bool) continue;
      if (val is String && ToolConstants.validSeverityStrings.contains(val)) {
        continue;
      }
      throw FormatException(
        "Invalid diagnostic value '$val' for rule '${entry.key}'. "
        'Expected true, false, error, warning, info, ignore, or null.',
      );
    }

    final original = existingContent ?? '';
    final warnings = <String>[];

    // Ensure the plugin itself is present first (if missing, initialize it).
    final inspection = inspectPlugin(original);
    var working = original;
    final alreadyConfigured = inspection.isConfigured;

    if (!inspection.isConfigured) {
      final nonNullEntries = <String, Object>{
        for (final e in updates.entries)
          if (e.value != null) e.key: e.value!,
      };
      if (nonNullEntries.isEmpty && clearAll) {
        final initResult = enablePlugin(
          original,
          pluginVersion: pluginVersion,
          baseDir: baseDir,
        );
        return initResult;
      }
      final initResult = enablePlugin(
        original,
        pluginVersion: pluginVersion,
        baseDir: baseDir,
      );
      warnings.addAll(initResult.warnings);
      working = initResult.updatedContent;
    } else if (!inspection.hasValidSource) {
      warnings.add(
        "Existing '${ToolConstants.pluginPackageName}' entry is missing a "
        "source ('version:', 'path:', or 'git:') and is silently ignored "
        'by the Dart analyzer.',
      );
    }

    final parsed = loadYaml(working);
    if (parsed is! YamlMap) {
      throw const FormatException(
        'analysis_options.yaml root must be a YAML mapping.',
      );
    }
    final plugins = parsed['plugins'] as YamlMap;
    final currentEntry = plugins[ToolConstants.pluginPackageName];
    final editor = YamlEditor(working);

    if (clearAll) {
      final nonNullEntries = _sortedDiagnostics({
        for (final e in updates.entries)
          if (e.value != null) e.key: e.value!,
      });
      if (currentEntry is String) {
        if (nonNullEntries.isNotEmpty) {
          editor.update(
            ['plugins', ToolConstants.pluginPackageName],
            {'version': currentEntry, 'diagnostics': nonNullEntries},
          );
        }
      } else if (currentEntry is YamlMap) {
        if (nonNullEntries.isEmpty) {
          if (currentEntry.containsKey('diagnostics')) {
            if (currentEntry.length == 2 &&
                currentEntry['version'] is String &&
                (currentEntry['version'] as String).trim().isNotEmpty) {
              // Collapse `{version: ^0.1.0, diagnostics: ...}` back to clean shorthand.
              editor.update([
                'plugins',
                ToolConstants.pluginPackageName,
              ], currentEntry['version']);
            } else {
              editor.remove([
                'plugins',
                ToolConstants.pluginPackageName,
                'diagnostics',
              ]);
            }
          }
        } else {
          editor.update([
            'plugins',
            ToolConstants.pluginPackageName,
            'diagnostics',
          ], nonNullEntries);
        }
      }
      final updated = _ensureTrailingNewline(editor.toString());
      return OptionsPatchResult(
        changed: updated != original,
        alreadyConfigured: alreadyConfigured,
        originalContent: original,
        updatedContent: updated,
        warnings: warnings,
      );
    }

    if (updates.isEmpty) {
      return OptionsPatchResult(
        changed: working != original,
        alreadyConfigured: alreadyConfigured,
        originalContent: original,
        updatedContent: working,
        warnings: warnings,
      );
    }

    if (currentEntry is String) {
      final nonNullEntries = _sortedDiagnostics({
        for (final e in updates.entries)
          if (e.value != null) e.key: e.value!,
      });
      if (nonNullEntries.isNotEmpty) {
        editor.update(
          ['plugins', ToolConstants.pluginPackageName],
          {'version': currentEntry, 'diagnostics': nonNullEntries},
        );
      }
    } else if (currentEntry is YamlMap) {
      final existingDiag = currentEntry['diagnostics'];
      if (existingDiag is YamlMap) {
        final merged = <String, Object>{
          for (final entry in existingDiag.entries)
            if (entry.key is String && entry.value != null)
              entry.key as String: entry.value as Object,
        };
        var modified = false;
        for (final entry in updates.entries) {
          if (entry.value == null) {
            if (merged.remove(entry.key) != null) {
              modified = true;
            }
          } else if (merged[entry.key] != entry.value) {
            merged[entry.key] = entry.value!;
            modified = true;
          }
        }
        if (merged.isEmpty) {
          if (currentEntry.length == 2 &&
              currentEntry['version'] is String &&
              (currentEntry['version'] as String).trim().isNotEmpty) {
            editor.update([
              'plugins',
              ToolConstants.pluginPackageName,
            ], currentEntry['version']);
          } else {
            editor.remove([
              'plugins',
              ToolConstants.pluginPackageName,
              'diagnostics',
            ]);
          }
          final updated = _ensureTrailingNewline(editor.toString());
          return OptionsPatchResult(
            changed: updated != original,
            alreadyConfigured: alreadyConfigured,
            originalContent: original,
            updatedContent: updated,
            warnings: warnings,
          );
        }
        if (modified) {
          if (_hasInnerDiagnosticsComment(
            working,
            currentEntry,
            existingDiag,
          )) {
            final sortedKeys = updates.keys.toList()..sort();
            for (final key in sortedKeys) {
              final value = updates[key];
              if (value == null) {
                if (existingDiag.containsKey(key)) {
                  editor.remove([
                    'plugins',
                    ToolConstants.pluginPackageName,
                    'diagnostics',
                    key,
                  ]);
                }
              } else {
                editor.update([
                  'plugins',
                  ToolConstants.pluginPackageName,
                  'diagnostics',
                  key,
                ], value);
              }
            }
          } else {
            editor.update([
              'plugins',
              ToolConstants.pluginPackageName,
              'diagnostics',
            ], _sortedDiagnostics(merged));
          }
        }
      } else {
        final nonNullEntries = _sortedDiagnostics({
          for (final e in updates.entries)
            if (e.value != null) e.key: e.value!,
        });
        if (nonNullEntries.isNotEmpty) {
          editor.update([
            'plugins',
            ToolConstants.pluginPackageName,
            'diagnostics',
          ], nonNullEntries);
        }
      }
    } else {
      final nonNullEntries = _sortedDiagnostics({
        for (final e in updates.entries)
          if (e.value != null) e.key: e.value!,
      });
      editor.update(
        ['plugins', ToolConstants.pluginPackageName],
        nonNullEntries.isEmpty
            ? pluginVersion
            : {'version': pluginVersion, 'diagnostics': nonNullEntries},
      );
    }

    final updated = _ensureTrailingNewline(editor.toString());
    return OptionsPatchResult(
      changed: updated != original,
      alreadyConfigured: alreadyConfigured,
      originalContent: original,
      updatedContent: updated,
      warnings: warnings,
    );
  }

  /// Updates the pub version constraint of `petitparser_tools` in
  /// [existingContent] while preserving comments, `diagnostics:`, and sibling
  /// plugins.
  static OptionsPatchResult updatePluginVersion(
    String existingContent,
    String newVersionConstraint,
  ) {
    final inspection = inspectPlugin(existingContent);
    if (!inspection.isConfigured) {
      return OptionsPatchResult(
        changed: false,
        alreadyConfigured: false,
        originalContent: existingContent,
        updatedContent: existingContent,
        warnings: const [
          '${ToolConstants.pluginPackageName} is not configured in '
              'analysis_options.yaml. Run `petitparser_tools init` first.',
        ],
      );
    }

    if (inspection.sourceKind == PluginSourceKind.path ||
        inspection.sourceKind == PluginSourceKind.git) {
      return OptionsPatchResult(
        changed: false,
        alreadyConfigured: true,
        originalContent: existingContent,
        updatedContent: existingContent,
        warnings: [
          '${ToolConstants.pluginPackageName} uses a '
              "'${inspection.sourceKind.name}:' source; skipping pub.dev "
              'version constraint update.',
        ],
      );
    }

    if (inspection.versionConstraint == newVersionConstraint) {
      return OptionsPatchResult(
        changed: false,
        alreadyConfigured: true,
        originalContent: existingContent,
        updatedContent: existingContent,
        warnings: const [],
      );
    }

    final parsed = loadYaml(existingContent) as YamlMap;
    final plugins = parsed['plugins'] as YamlMap;
    final currentEntry = plugins[ToolConstants.pluginPackageName];
    final editor = YamlEditor(existingContent);

    if (currentEntry is String) {
      editor.update([
        'plugins',
        ToolConstants.pluginPackageName,
      ], newVersionConstraint);
    } else if (currentEntry is YamlMap) {
      editor.update([
        'plugins',
        ToolConstants.pluginPackageName,
        'version',
      ], newVersionConstraint);
    } else {
      editor.update([
        'plugins',
        ToolConstants.pluginPackageName,
      ], newVersionConstraint);
    }

    final updated = _ensureTrailingNewline(editor.toString());
    return OptionsPatchResult(
      changed: updated != existingContent,
      alreadyConfigured: true,
      originalContent: existingContent,
      updatedContent: updated,
      warnings: const [],
    );
  }

  /// Enables `petitparser_tools` under top-level `plugins:` while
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

  /// Removes `petitparser_tools` from `analysis_options.yaml`.
  ///
  /// Preserves sibling plugins and `dependency_overrides:` if present. When
  /// `petitparser_tools` was the sole key under `plugins:`, deletes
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
        final merged = <String, Object>{
          for (final entry in existingDiag.entries)
            if (entry.key is String && entry.value != null)
              entry.key as String: entry.value as Object,
        };
        var modified = false;
        for (final rule in ToolConstants.recommendedLintRules) {
          if (!merged.containsKey(rule)) {
            merged[rule] = true;
            modified = true;
          }
        }
        if (!modified) return original;
        if (_hasInnerDiagnosticsComment(original, currentEntry, existingDiag)) {
          for (final rule in ToolConstants.recommendedLintRules) {
            if (!existingDiag.containsKey(rule)) {
              editor.update([
                'plugins',
                ToolConstants.pluginPackageName,
                'diagnostics',
                rule,
              ], true);
            }
          }
        } else {
          editor.update([
            'plugins',
            ToolConstants.pluginPackageName,
            'diagnostics',
          ], _sortedDiagnostics(merged));
        }
        return _ensureTrailingNewline(editor.toString());
      }
      editor.update([
        'plugins',
        ToolConstants.pluginPackageName,
        'diagnostics',
      ], _sortedDiagnostics(diagnostics));
      return _ensureTrailingNewline(editor.toString());
    }

    editor.update(
      ['plugins', ToolConstants.pluginPackageName],
      {'version': pluginVersion, 'diagnostics': diagnostics},
    );
    return _ensureTrailingNewline(editor.toString());
  }

  static bool _hasInnerDiagnosticsComment(
    String source,
    YamlMap parentEntry,
    YamlMap diagMap,
  ) {
    if (diagMap.style == CollectionStyle.FLOW) return false;
    var start = diagMap.span.start.offset;
    for (final keyNode in parentEntry.nodes.keys) {
      if (keyNode is YamlScalar && keyNode.value == 'diagnostics') {
        start = keyNode.span.end.offset;
        break;
      }
    }
    return source.substring(start, diagMap.span.end.offset).contains('#');
  }

  static Map<String, Object> _sortedDiagnostics(Map<String, Object> map) {
    final keys = map.keys.toList()..sort();
    return {for (final key in keys) key: map[key]!};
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
