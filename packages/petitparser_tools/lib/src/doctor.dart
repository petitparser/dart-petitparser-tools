import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

import 'constants.dart';
import 'options_patcher.dart';
import 'root_resolver.dart';
import 'vscode_helper.dart';

/// Status of an individual health check performed by `petitparser_tools doctor`.
enum CheckStatus { ok, warning, error }

/// A single diagnostic check emitted by `petitparser_tools doctor`.
final class DoctorCheck {
  const DoctorCheck({
    required this.status,
    required this.title,
    required this.detail,
  });

  final CheckStatus status;
  final String title;
  final String detail;
}

/// Complete report produced by [Doctor.run].
final class DoctorReport {
  const DoctorReport(this.checks);

  final List<DoctorCheck> checks;

  bool get hasErrors => checks.any((c) => c.status == CheckStatus.error);
  bool get hasWarnings => checks.any((c) => c.status == CheckStatus.warning);

  String format() {
    final buffer = StringBuffer();
    for (final check in checks) {
      final icon = switch (check.status) {
        CheckStatus.ok => '[OK]',
        CheckStatus.warning => '[WARN]',
        CheckStatus.error => '[ERR]',
      };
      buffer.writeln('$icon ${check.title}: ${check.detail}');
    }
    return buffer.toString();
  }
}

/// Parsed semantic version triple `(major, minor, patch)`.
typedef SemVer = (int, int, int);

/// Environment health diagnostics for PetitParser analyzer plugin and IDE setup.
abstract final class Doctor {
  /// Parses a semantic version triple from a `dart --version` or
  /// `flutter --version` output string.
  static SemVer? parseVersion(String output) {
    final match = RegExp(r'(\d+)\.(\d+)\.(\d+)').firstMatch(output);
    if (match == null) return null;
    return (
      int.parse(match.group(1)!),
      int.parse(match.group(2)!),
      int.parse(match.group(3)!),
    );
  }

  /// Returns `true` if [actual] is greater than or equal to [minimum].
  static bool meetsMinimum(SemVer actual, SemVer minimum) {
    if (actual.$1 != minimum.$1) return actual.$1 > minimum.$1;
    if (actual.$2 != minimum.$2) return actual.$2 > minimum.$2;
    return actual.$3 >= minimum.$3;
  }

  /// Formats a [SemVer] as `major.minor.patch`.
  static String formatVersion(SemVer v) => '${v.$1}.${v.$2}.${v.$3}';

  /// Detects the active Dart SDK version using `Platform.version` (or an
  /// injected version string for testing).
  static SemVer? detectDartSdkVersion({String? versionOutput}) =>
      parseVersion(versionOutput ?? Platform.version);

  /// Detects the Flutter SDK version on `PATH`, or `null` if Flutter is not
  /// installed.
  static SemVer? detectFlutterSdkVersion({String? versionOutput}) {
    if (versionOutput != null) return parseVersion(versionOutput);
    try {
      final result = Process.runSync('flutter', ['--version']);
      if (result.exitCode != 0) return null;
      return parseVersion('${result.stdout}');
    } on ProcessException {
      return null;
    }
  }

  /// Runs all diagnostic checks for [startDir].
  static DoctorReport run(
    Directory startDir, {
    String? dartVersionOutput,
    String? flutterVersionOutput,
    bool checkEditorCli = true,
  }) {
    final checks = <DoctorCheck>[];

    // 1. Dart SDK floor check.
    final dartVersion = detectDartSdkVersion(versionOutput: dartVersionOutput);
    if (dartVersion == null) {
      checks.add(
        const DoctorCheck(
          status: CheckStatus.error,
          title: 'Dart SDK',
          detail: 'Could not determine Dart SDK version.',
        ),
      );
    } else if (meetsMinimum(dartVersion, ToolConstants.minDartSdk)) {
      checks.add(
        DoctorCheck(
          status: CheckStatus.ok,
          title: 'Dart SDK',
          detail:
              '${formatVersion(dartVersion)} (>= ${formatVersion(ToolConstants.minDartSdk)} required)',
        ),
      );
    } else {
      checks.add(
        DoctorCheck(
          status: CheckStatus.error,
          title: 'Dart SDK',
          detail:
              '${formatVersion(dartVersion)} is below the minimum '
              '${formatVersion(ToolConstants.minDartSdk)} required for '
              'analysis_server_plugin.',
        ),
      );
    }

    // 2. Optional Flutter SDK floor check.
    final flutterVersion = detectFlutterSdkVersion(
      versionOutput: flutterVersionOutput,
    );
    if (flutterVersion != null) {
      if (meetsMinimum(flutterVersion, ToolConstants.minFlutterSdk)) {
        checks.add(
          DoctorCheck(
            status: CheckStatus.ok,
            title: 'Flutter SDK',
            detail:
                '${formatVersion(flutterVersion)} (>= ${formatVersion(ToolConstants.minFlutterSdk)} required)',
          ),
        );
      } else {
        checks.add(
          DoctorCheck(
            status: CheckStatus.warning,
            title: 'Flutter SDK',
            detail:
                '${formatVersion(flutterVersion)} is below '
                '${formatVersion(ToolConstants.minFlutterSdk)}; upgrade '
                'Flutter to enable analyzer plugins under flutter analyze.',
          ),
        );
      }
    }

    // 3. Target root discovery.
    final targets = RootResolver.resolveTargets(startDir);
    if (targets.isEmpty) {
      checks.add(
        DoctorCheck(
          status: CheckStatus.error,
          title: 'Package Root',
          detail: 'No pubspec.yaml found above ${startDir.path}.',
        ),
      );
      return DoctorReport(checks);
    }

    final target = targets.single;
    checks.add(
      DoctorCheck(
        status: CheckStatus.ok,
        title: target.isPubWorkspace ? 'Pub Workspace Root' : 'Package Root',
        detail: target.rootDir.path,
      ),
    );

    // 4. PetitParser dependency presence.
    checks.add(
      target.usesPetitParser
          ? const DoctorCheck(
              status: CheckStatus.ok,
              title: 'PetitParser Dependency',
              detail: 'Found petitparser dependency in pubspec.yaml.',
            )
          : const DoctorCheck(
              status: CheckStatus.warning,
              title: 'PetitParser Dependency',
              detail:
                  'No petitparser dependency found in pubspec.yaml (plugin '
                  'early-exits on non-PetitParser files).',
            ),
    );

    // 5. Root analysis_options.yaml inspection.
    final optionsFile = target.analysisOptionsFile;
    if (!optionsFile.existsSync()) {
      checks.add(
        const DoctorCheck(
          status: CheckStatus.error,
          title: 'analysis_options.yaml',
          detail: 'Missing root analysis_options.yaml. Run `petitparser_tools init`.',
        ),
      );
    } else {
      _inspectAnalysisOptions(target, optionsFile, checks);
    }

    // 6. Shadowing nested analysis_options.yaml files (and nested `plugins:`
    // declarations on Dart SDKs < 3.13 where `plugins_in_inner_options` fails).
    final shadowing = RootResolver.findShadowingNestedOptions(target.rootDir);
    if (shadowing.isEmpty) {
      checks.add(
        const DoctorCheck(
          status: CheckStatus.ok,
          title: 'Nested analysis_options.yaml',
          detail: 'No shadowing nested analysis_options.yaml files found.',
        ),
      );
    } else {
      for (final nested in shadowing) {
        final rel = p.relative(nested.file.path, from: target.rootDir.path);
        checks.add(
          DoctorCheck(
            status: CheckStatus.warning,
            title: 'Shadowing Nested Options',
            detail:
                "'$rel' does not include '${nested.relativePathToRootOptions}', "
                'so root plugins are silently disabled for that subtree.',
          ),
        );
      }
    }

    if (dartVersion != null && !meetsMinimum(dartVersion, (3, 13, 0))) {
      final nestedPlugins = RootResolver.findNestedPluginDeclarations(
        target.rootDir,
      );
      for (final nested in nestedPlugins) {
        final rel = p.relative(nested.path, from: target.rootDir.path);
        checks.add(
          DoctorCheck(
            status: CheckStatus.warning,
            title: 'Nested plugins Declaration',
            detail:
                "'$rel' declares top-level 'plugins:', which triggers "
                "'plugins_in_inner_options' on Dart SDKs below 3.13.0; move "
                "plugins to root analysis_options.yaml and use 'include:'.",
          ),
        );
      }
    }

    // 7. VS Code recommendation & CLI.
    final hasRec = VscodeHelper.hasRecommendation(target.rootDir);
    checks.add(
      DoctorCheck(
        status: CheckStatus.ok,
        title: 'VS Code Recommendation',
        detail: hasRec
            ? '.vscode/extensions.json recommends ${ToolConstants.vscodeExtensionId}.'
            : 'Not configured (optional; run `petitparser_tools init --vscode`).',
      ),
    );

    if (checkEditorCli) {
      final cli = VscodeHelper.findAvailableEditorCli();
      checks.add(
        DoctorCheck(
          status: CheckStatus.ok,
          title: 'Editor CLI',
          detail: cli != null
              ? "Detected '$cli' on PATH."
              : 'No VS Code-compatible CLI found on PATH.',
        ),
      );
    }

    return DoctorReport(checks);
  }

  static void _inspectAnalysisOptions(
    TargetRoot target,
    File optionsFile,
    List<DoctorCheck> checks,
  ) {
    final Object? parsed;
    try {
      parsed = loadYaml(optionsFile.readAsStringSync());
    } on YamlException catch (e) {
      checks.add(
        DoctorCheck(
          status: CheckStatus.error,
          title: 'analysis_options.yaml',
          detail: 'Invalid YAML: ${e.message}',
        ),
      );
      return;
    }

    if (parsed is! YamlMap) {
      checks.add(
        const DoctorCheck(
          status: CheckStatus.error,
          title: 'analysis_options.yaml',
          detail:
              'Root analysis_options.yaml is empty or not a YAML map. Run '
              '`petitparser_tools init`.',
        ),
      );
      return;
    }

    final analyzerSection = parsed['analyzer'];
    if (analyzerSection is YamlMap && analyzerSection.containsKey('plugins')) {
      checks.add(
        const DoctorCheck(
          status: CheckStatus.warning,
          title: 'Legacy Plugin Key',
          detail:
              "Found legacy 'analyzer: plugins:' section; Dart 3.10+ plugins "
              "must be configured under top-level 'plugins:'.",
        ),
      );
    }

    final collision = RootResolver.findIncludedPluginCollision(
      target.rootDir,
      parsed,
    );
    if (collision != null) {
      checks.add(
        DoctorCheck(
          status: CheckStatus.warning,
          title: 'Included Plugin Collision',
          detail:
              "Included file '${p.relative(collision.path, from: target.rootDir.path)}' "
              "also declares '${ToolConstants.pluginPackageName}'.",
        ),
      );
    }

    if (parsed.containsKey('plugins') && parsed['plugins'] == null) {
      checks.add(
        const DoctorCheck(
          status: CheckStatus.error,
          title: 'Empty plugins Key',
          detail:
              "Bare empty 'plugins:' key disables all inherited plugins. "
              'Run `petitparser_tools init` or remove the empty key.',
        ),
      );
      return;
    }

    final plugins = parsed['plugins'];
    if (plugins is YamlMap &&
        plugins.containsKey(ToolConstants.pluginPackageName)) {
      final entry = plugins[ToolConstants.pluginPackageName];
      if (!OptionsPatcher.hasValidPluginSource(entry)) {
        checks.add(
          const DoctorCheck(
            status: CheckStatus.error,
            title: 'Analyzer Plugin',
            detail:
                '${ToolConstants.pluginPackageName} is missing a source '
                "('version:', 'path:', or 'git:') and is silently ignored by "
                'the Dart analyzer.',
          ),
        );
      } else {
        checks.add(
          const DoctorCheck(
            status: CheckStatus.ok,
            title: 'Analyzer Plugin',
            detail:
                '${ToolConstants.pluginPackageName} is configured in root '
                'analysis_options.yaml.',
          ),
        );
      }
    } else {
      checks.add(
        const DoctorCheck(
          status: CheckStatus.error,
          title: 'Analyzer Plugin',
          detail:
              '${ToolConstants.pluginPackageName} is not configured. Run '
              '`petitparser_tools init`.',
        ),
      );
    }
  }
}
