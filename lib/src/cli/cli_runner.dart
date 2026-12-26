import 'dart:convert';
import 'dart:io';

import 'package:args/command_runner.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;

import '../grammar/grammar.dart';
import '../server/grammar_file_loader.dart';
import '../static_analysis/static_analysis.dart';
import 'constants.dart';
import 'doctor.dart';
import 'options_patcher.dart';
import 'pub_dev_client.dart';
import 'root_resolver.dart';
import 'vscode_helper.dart';

/// Function signature for fetching the latest release of a package from pub.dev.
@visibleForTesting
typedef LatestReleaseFetcher = Future<PubPackageRelease> Function(
  String packageName, {
  bool includePrerelease,
});

/// Output sink abstraction for testable CLI execution.
final class CliOutput {
  /// Creates a CLI output sink pair defaulting to [stdout] and [stderr].
  CliOutput({StringSink? out, StringSink? err})
    : out = out ?? stdout,
      err = err ?? stderr;

  /// Standard output sink.
  final StringSink out;

  /// Standard error sink.
  final StringSink err;
}

/// Runs `petitparser_tools` CLI commands
/// (`init`, `configure`, `doctor`, `upgrade`, `remove`, `import`).
Future<int> runPetitParserTools(List<String> args, {CliOutput? output}) =>
    runPetitParserToolsWithOverrides(args, output: output);

/// Runs `petitparser_tools` CLI commands with injectable test overrides.
@visibleForTesting
Future<int> runPetitParserToolsWithOverrides(
  List<String> args, {
  CliOutput? output,
  String? dartVersionOverride,
  String? Function()? readLine,
  LatestReleaseFetcher? latestReleaseFetcher,
}) async {
  final io = output ?? CliOutput();
  final lineReader = readLine ?? stdin.readLineSync;
  final fetcher = latestReleaseFetcher ?? PubDevClient.fetchLatestRelease;
  final runner =
      CommandRunner<int>(
          'petitparser_tools',
          'Frictionless onboarding and lifecycle CLI for PetitParser tooling.',
        )
        ..addCommand(_InitCommand(io, dartVersionOverride: dartVersionOverride))
        ..addCommand(_ConfigureCommand(io, readLine: lineReader))
        ..addCommand(
          _DoctorCommand(io, dartVersionOverride: dartVersionOverride),
        )
        ..addCommand(_UpgradeCommand(io, latestReleaseFetcher: fetcher))
        ..addCommand(_RemoveCommand(io))
        ..addCommand(_ImportCommand(io));

  try {
    return await runner.run(args) ?? 0;
  } on UsageException catch (e) {
    io.err.writeln(e);
    return 64;
  } on FormatException catch (e) {
    io.err.writeln('Error: ${e.message}');
    return 1;
  }
}

class _InitCommand extends Command<int> {
  _InitCommand(this.io, {this.dartVersionOverride}) {
    argParser
      ..addFlag(
        'recommended',
        help:
            'Also enable curated opt-in performance and idiomatic lint rules.',
      )
      ..addFlag(
        'vscode',
        help:
            'Add the PetitParser VS Code extension to .vscode/extensions.json.',
      )
      ..addFlag(
        'install-vscode',
        help: 'Implies --vscode and installs the extension via an editor CLI.',
      )
      ..addFlag(
        'all',
        help:
            'In a non-workspace monorepo, patch every independent package '
            'depending on petitparser.',
      )
      ..addFlag(
        'fix-nested',
        help:
            'Add relative root include: entries to shadowing nested '
            'analysis_options.yaml files.',
      )
      ..addFlag(
        'dry-run',
        help: 'Print planned changes as unified diffs without writing files.',
      )
      ..addOption(
        'path',
        help: 'Target directory (defaults to current working directory).',
      )
      ..addOption(
        'plugin-version',
        defaultsTo: ToolConstants.defaultPluginVersion,
        help: 'Version constraint to write for petitparser_tools.',
      );
  }

  final CliOutput io;
  final String? dartVersionOverride;

  @override
  String get name => 'init';

  @override
  String get description =>
      'Configure petitparser_tools in root analysis_options.yaml.';

  @override
  Future<int> run() async {
    final results = argResults!;
    final recommended = results.flag('recommended');
    final installVscode = results.flag('install-vscode');
    final addVscode = results.flag('vscode') || installVscode;
    final all = results.flag('all');
    final fixNested = results.flag('fix-nested');
    final dryRun = results.flag('dry-run');
    final pluginVersion = results.option('plugin-version')!;
    final startDir = Directory(
      results.option('path') ?? Directory.current.path,
    );

    final dartVersion = Doctor.detectDartSdkVersion(
      versionOutput: dartVersionOverride,
    );
    if (dartVersion != null &&
        !Doctor.meetsMinimum(dartVersion, ToolConstants.minDartSdk)) {
      io.err.writeln(
        'Error: Dart SDK ${Doctor.formatVersion(dartVersion)} is below the '
        'minimum ${Doctor.formatVersion(ToolConstants.minDartSdk)} required '
        'for Dart analysis_server_plugin.',
      );
      return 1;
    }

    final targets = RootResolver.resolveTargets(startDir, all: all);
    if (targets.isEmpty) {
      io.err.writeln(
        'Error: No pubspec.yaml found at or above ${startDir.path}.',
      );
      return 1;
    }

    for (final target in targets) {
      final optionsFile = target.analysisOptionsFile;
      final existing = optionsFile.existsSync()
          ? optionsFile.readAsStringSync()
          : null;
      final patch = OptionsPatcher.enablePlugin(
        existing,
        pluginVersion: pluginVersion,
        recommended: recommended,
        baseDir: target.rootDir,
      );

      for (final warning in patch.warnings) {
        io.err.writeln('Warning: $warning');
      }

      if (patch.changed) {
        if (dryRun) {
          io.out.write(patch.toUnifiedDiff(optionsFile.path));
        } else {
          optionsFile.writeAsStringSync(patch.updatedContent);
          io.out.writeln(
            'Configured ${ToolConstants.pluginPackageName} in '
            '${optionsFile.path}.',
          );
        }
      } else {
        io.out.writeln(
          '${ToolConstants.pluginPackageName} is already configured in '
          '${optionsFile.path}.',
        );
      }

      final shadowing = RootResolver.findShadowingNestedOptions(target.rootDir);
      for (final nested in shadowing) {
        final rel = p.relative(nested.file.path, from: target.rootDir.path);
        if (fixNested) {
          final nestedPatch = OptionsPatcher.addIncludeToNested(
            nested.file.readAsStringSync(),
            nested.relativePathToRootOptions,
          );
          if (nestedPatch.changed) {
            if (dryRun) {
              io.out.write(nestedPatch.toUnifiedDiff(nested.file.path));
            } else {
              nested.file.writeAsStringSync(nestedPatch.updatedContent);
              io.out.writeln(
                "Updated nested '$rel' to include "
                "'${nested.relativePathToRootOptions}'.",
              );
            }
          }
        } else {
          io.err.writeln(
            "Warning: Nested '$rel' does not include "
            "'${nested.relativePathToRootOptions}' and will silently shadow "
            'root plugins. Re-run with --fix-nested or add it to include:.',
          );
        }
      }

      if (addVscode) {
        final vscodeResult = VscodeHelper.addRecommendation(
          target.rootDir,
          dryRun: dryRun,
        );
        if (vscodeResult.changed) {
          io.out.writeln(
            dryRun
                ? 'Would update ${vscodeResult.filePath} with '
                      '${ToolConstants.vscodeExtensionId}.'
                : 'Updated ${vscodeResult.filePath} with '
                      '${ToolConstants.vscodeExtensionId}.',
          );
        }
      }
    }

    if (installVscode && !dryRun) {
      final cli = VscodeHelper.findAvailableEditorCli();
      if (cli != null) {
        final ok = VscodeHelper.installExtension(cli);
        if (ok) {
          io.out.writeln(
            "Installed ${ToolConstants.vscodeExtensionId} via '$cli'.",
          );
        } else {
          io.err.writeln(
            "Warning: Failed to install extension via '$cli'. Open "
            '${VscodeHelper.deepLinkUri} manually.',
          );
        }
      } else {
        io.out.writeln(
          'No VS Code-compatible CLI found on PATH. Install manually via: '
          '${VscodeHelper.deepLinkUri}',
        );
      }
    }

    if (!dryRun) {
      io.out.writeln(
        'Restart your IDE Dart Analysis Server (or run `dart analyze`) to '
        'activate the plugin.',
      );
    }
    return 0;
  }
}

class _ConfigureCommand extends Command<int> {
  _ConfigureCommand(this.io, {required this.readLine}) {
    argParser
      ..addOption(
        'preset',
        allowed: ['recommended', 'strict', 'minimal'],
        allowedHelp: {
          'recommended': 'Enable curated performance & idiomatic lint rules.',
          'strict': 'Enable recommended lints and promote critical warnings to error.',
          'minimal': 'Reset custom diagnostics overrides back to default warnings only.',
        },
        help: 'Apply a named diagnostics preset.',
      )
      ..addMultiOption(
        'enable',
        help: 'Enable one or more lint/warning rules (sets rule: true).',
        valueHelp: 'rule',
      )
      ..addMultiOption(
        'disable',
        help: 'Disable one or more rules (sets rule: false).',
        valueHelp: 'rule',
      )
      ..addMultiOption(
        'severity',
        help: 'Set custom severity (<rule>=<error|warning|info|ignore|true|false|default>).',
        valueHelp: 'rule=level',
      )
      ..addFlag(
        'list',
        negatable: false,
        help: 'List all PetitParser warning and lint rules and their status.',
      )
      ..addFlag(
        'all',
        help:
            'In a non-workspace monorepo, configure all independent '
            'PetitParser packages.',
      )
      ..addFlag(
        'dry-run',
        help: 'Print planned changes as unified diffs without writing files.',
      )
      ..addOption(
        'path',
        help: 'Target directory (defaults to current working directory).',
      )
      ..addOption(
        'plugin-version',
        defaultsTo: ToolConstants.defaultPluginVersion,
        help:
            'Version constraint to write if petitparser_tools is '
            'not yet configured.',
      );
  }

  final CliOutput io;
  final String? Function() readLine;

  @override
  String get name => 'configure';

  @override
  String get description =>
      'Configure opt-in lint presets, individual rules, and severity overrides.';

  @override
  Future<int> run() async {
    final results = argResults!;
    final preset = results.option('preset');
    final enables = results.multiOption('enable');
    final disables = results.multiOption('disable');
    final severities = results.multiOption('severity');
    final listOnly = results.flag('list');
    final all = results.flag('all');
    final dryRun = results.flag('dry-run');
    final pluginVersion = results.option('plugin-version')!;
    final startDir = Directory(
      results.option('path') ?? Directory.current.path,
    );

    final targets = RootResolver.resolveTargets(startDir, all: all);
    if (targets.isEmpty) {
      io.err.writeln(
        'Error: No pubspec.yaml found at or above ${startDir.path}.',
      );
      return 1;
    }

    if (listOnly) {
      for (final target in targets) {
        final existing = target.analysisOptionsFile.existsSync()
            ? target.analysisOptionsFile.readAsStringSync()
            : null;
        _printRuleTable(
          target.analysisOptionsFile.path,
          OptionsPatcher.inspectPlugin(existing),
        );
      }
      return 0;
    }

    final hasDirectFlags =
        preset != null ||
        enables.isNotEmpty ||
        disables.isNotEmpty ||
        severities.isNotEmpty;

    final updates = <String, Object?>{};
    var clearAll = false;

    if (hasDirectFlags) {
      if (preset == 'recommended') {
        for (final rule in ToolConstants.recommendedLintRules) {
          updates[rule] = true;
        }
      } else if (preset == 'strict') {
        for (final rule in ToolConstants.recommendedLintRules) {
          updates[rule] = true;
        }
        for (final rule in ToolConstants.criticalWarningRules) {
          updates[rule] = 'error';
        }
      } else if (preset == 'minimal') {
        clearAll = true;
      }

      for (final rule in enables) {
        _validateRuleCode(rule);
        updates[rule] = true;
      }
      for (final rule in disables) {
        _validateRuleCode(rule);
        updates[rule] = false;
      }
      for (final spec in severities) {
        final parsed = _parseSeveritySpec(spec);
        updates[parsed.$1] = parsed.$2;
      }
    } else {
      // Interactive mode over the primary target's current configuration.
      final primary = targets.first;
      final existing = primary.analysisOptionsFile.existsSync()
          ? primary.analysisOptionsFile.readAsStringSync()
          : null;
      final inspection = OptionsPatcher.inspectPlugin(existing);
      final choice = _promptInteractive(inspection);
      if (choice == null) {
        io.out.writeln('Cancelled; no changes made.');
        return 0;
      }
      clearAll = choice.clearAll;
      updates.addAll(choice.updates);
    }

    var anyWritten = false;
    for (final target in targets) {
      final optionsFile = target.analysisOptionsFile;
      final existing = optionsFile.existsSync()
          ? optionsFile.readAsStringSync()
          : null;
      final patch = OptionsPatcher.configureDiagnostics(
        existing,
        updates,
        pluginVersion: pluginVersion,
        baseDir: target.rootDir,
        clearAll: clearAll,
      );

      for (final warning in patch.warnings) {
        io.err.writeln('Warning: $warning');
      }

      if (patch.changed) {
        if (dryRun) {
          io.out.write(patch.toUnifiedDiff(optionsFile.path));
        } else {
          optionsFile.writeAsStringSync(patch.updatedContent);
          io.out.writeln(
            'Updated ${ToolConstants.pluginPackageName} diagnostics in '
            '${optionsFile.path}.',
          );
          anyWritten = true;
        }
      } else {
        io.out.writeln('No diagnostic changes needed in ${optionsFile.path}.');
      }
    }

    if (anyWritten && !dryRun) {
      io.out.writeln(
        'Restart your IDE Dart Analysis Server (or run `dart analyze`) to '
        'apply the updated diagnostics.',
      );
    }
    return 0;
  }

  void _printRuleTable(String optionsPath, PluginConfigInspection inspection) {
    io.out.writeln('Diagnostics in $optionsPath:');
    io.out.writeln(
      'Plugin status: ${inspection.isConfigured ? 'configured (${inspection.versionConstraint ?? inspection.sourceKind.name})' : 'not configured'}',
    );
    io.out.writeln('');
    io.out.writeln('Warning rules (enabled by default):');
    for (final rule in ToolConstants.warningRules) {
      final override = inspection.diagnostics[rule.code];
      final status = override == null ? 'default (warning)' : '$override';
      io.out.writeln('  ${rule.code.padRight(30)} [$status] ${rule.summary}');
    }
    io.out.writeln('');
    io.out.writeln('Opt-in lint rules:');
    for (final rule in ToolConstants.lintRules) {
      final override = inspection.diagnostics[rule.code];
      final status = override == null ? 'off' : '$override';
      final tags = [
        if (rule.recommended) 'recommended',
        if (rule.expensive) 'opt-in',
      ];
      final tagSuffix = tags.isEmpty ? '' : ' (${tags.join(', ')})';
      io.out.writeln(
        '  ${rule.code.padRight(30)} [$status] ${rule.summary}$tagSuffix',
      );
    }
  }

  _InteractiveSelection? _promptInteractive(PluginConfigInspection inspection) {
    io.out
      ..writeln('Configure ${ToolConstants.pluginPackageName} diagnostics:')
      ..writeln(
        '  1) Apply recommended lint preset (${ToolConstants.recommendedLintRules.length} rules)',
      )
      ..writeln(
        '  2) Strict CI preset (recommended lints + promote ${ToolConstants.criticalWarningRules.length} critical warnings to error)',
      )
      ..writeln('  3) Toggle individual opt-in lint rules')
      ..writeln(
        '  4) Set custom rule severity (<rule>=<error|warning|info|ignore|true|false|default>)',
      )
      ..writeln('  5) Reset diagnostics to defaults (warnings only)')
      ..writeln('  6) Cancel')
      ..write('Select an option [1-6]: ');

    final selection = readLine()?.trim();
    switch (selection) {
      case '1':
        return _InteractiveSelection(
          updates: {
            for (final r in ToolConstants.recommendedLintRules) r: true,
          },
        );
      case '2':
        return _InteractiveSelection(
          updates: {
            for (final r in ToolConstants.recommendedLintRules) r: true,
            for (final r in ToolConstants.criticalWarningRules) r: 'error',
          },
        );
      case '3':
        io.out.writeln('');
        for (var i = 0; i < ToolConstants.lintRules.length; i++) {
          final rule = ToolConstants.lintRules[i];
          final current = inspection.diagnostics[rule.code];
          final enabled =
              current == true ||
              current == 'error' ||
              current == 'warning' ||
              current == 'info';
          final mark = enabled ? 'x' : ' ';
          io.out.writeln(
            '  ${(i + 1).toString().padLeft(2)}) [$mark] ${rule.code} — ${rule.summary}',
          );
        }
        io.out.write(
          'Enter comma-separated numbers or rule names to toggle (blank to cancel): ',
        );
        final raw = readLine()?.trim();
        if (raw == null || raw.isEmpty) return null;
        final updates = <String, Object?>{};
        for (final token in raw.split(',')) {
          final trimmed = token.trim();
          if (trimmed.isEmpty) continue;
          final idx = int.tryParse(trimmed);
          final String code;
          if (idx != null) {
            if (idx < 1 || idx > ToolConstants.lintRules.length) {
              throw FormatException(
                'Rule number $idx is out of range (1..${ToolConstants.lintRules.length}).',
              );
            }
            code = ToolConstants.lintRules[idx - 1].code;
          } else {
            _validateRuleCode(trimmed);
            code = trimmed;
          }
          final rule = ToolConstants.ruleByCode(code)!;
          final current = inspection.diagnostics[code];
          if (rule.kind == AnalyzerRuleKind.warning) {
            final isCurrentlyDisabled = current == false || current == 'ignore';
            updates[code] = isCurrentlyDisabled ? null : false;
          } else {
            final isCurrentlyEnabled =
                current == true ||
                current == 'error' ||
                current == 'warning' ||
                current == 'info';
            updates[code] = isCurrentlyEnabled ? null : true;
          }
        }
        return updates.isEmpty ? null : _InteractiveSelection(updates: updates);
      case '4':
        io.out.write(
          'Enter comma-separated overrides (<rule>=<error|warning|info|ignore|true|false|default>): ',
        );
        final raw = readLine()?.trim();
        if (raw == null || raw.isEmpty) return null;
        final updates = <String, Object?>{};
        for (final token in raw.split(',')) {
          final trimmed = token.trim();
          if (trimmed.isEmpty) continue;
          final parsed = _parseSeveritySpec(trimmed);
          updates[parsed.$1] = parsed.$2;
        }
        return updates.isEmpty ? null : _InteractiveSelection(updates: updates);
      case '5':
        return const _InteractiveSelection(updates: {}, clearAll: true);
      case '6':
      case null:
      case '':
        return null;
      default:
        throw FormatException(
          "Unknown menu choice '$selection'. Expected 1-6.",
        );
    }
  }

  static void _validateRuleCode(String code) {
    if (ToolConstants.ruleByCode(code) == null) {
      throw FormatException(
        "Unknown rule '$code'. Run `petitparser_tools configure --list` to "
        'see valid diagnostic codes.',
      );
    }
  }

  static (String, Object?) _parseSeveritySpec(String spec) {
    final idx = spec.indexOf('=');
    if (idx <= 0 || idx == spec.length - 1) {
      throw FormatException(
        "Invalid --severity value '$spec'. Expected <rule>=<level> "
        '(e.g. left_recursion=error).',
      );
    }
    final rule = spec.substring(0, idx).trim();
    final level = spec.substring(idx + 1).trim().toLowerCase();
    _validateRuleCode(rule);

    return switch (level) {
      'true' || 'on' => (rule, true),
      'false' || 'off' => (rule, false),
      'default' || 'reset' => (rule, null),
      final s when ToolConstants.validSeverityStrings.contains(s) => (rule, s),
      _ => throw FormatException(
        "Invalid severity '$level' for rule '$rule'. Expected one of: "
        'error, warning, info, ignore, true, false, default.',
      ),
    };
  }
}

final class _InteractiveSelection {
  const _InteractiveSelection({required this.updates, this.clearAll = false});

  final Map<String, Object?> updates;
  final bool clearAll;
}

class _UpgradeCommand extends Command<int> {
  _UpgradeCommand(this.io, {required this.latestReleaseFetcher}) {
    argParser
      ..addOption(
        'to',
        help:
            'Explicit version or constraint to upgrade to (e.g. 0.2.0 or '
            '^0.2.0) instead of querying pub.dev.',
        valueHelp: 'version',
      )
      ..addFlag(
        'prerelease',
        help: 'Include prerelease versions when querying pub.dev.',
      )
      ..addFlag(
        'all',
        help:
            'In a non-workspace monorepo, upgrade all independent '
            'PetitParser packages.',
      )
      ..addFlag(
        'dry-run',
        help: 'Print planned changes as unified diffs without writing files.',
      )
      ..addOption(
        'path',
        help: 'Target directory (defaults to current working directory).',
      );
  }

  final CliOutput io;
  final LatestReleaseFetcher latestReleaseFetcher;

  @override
  String get name => 'upgrade';

  @override
  String get description =>
      'Check pub.dev for the latest petitparser_tools release and '
      'update analysis_options.yaml.';

  @override
  Future<int> run() async {
    final results = argResults!;
    final explicitTo = results.option('to');
    final includePrerelease = results.flag('prerelease');
    final all = results.flag('all');
    final dryRun = results.flag('dry-run');
    final startDir = Directory(
      results.option('path') ?? Directory.current.path,
    );

    final targets = RootResolver.resolveTargets(startDir, all: all);
    if (targets.isEmpty) {
      io.err.writeln(
        'Error: No pubspec.yaml found at or above ${startDir.path}.',
      );
      return 1;
    }

    final String targetConstraint;
    String? releaseSdkConstraint;
    if (explicitTo != null) {
      targetConstraint = PubDevClient.normalizeTargetConstraint(explicitTo);
    } else {
      try {
        final release = await latestReleaseFetcher(
          ToolConstants.pluginPackageName,
          includePrerelease: includePrerelease,
        );
        targetConstraint = release.caretConstraint;
        releaseSdkConstraint = release.sdkConstraint;
        io.out.writeln(
          'Latest ${ToolConstants.pluginPackageName} on pub.dev: '
          '${release.version} (constraint $targetConstraint).',
        );
      } on PubDevLookupException catch (e) {
        io.err.writeln('Error: ${e.message}');
        return 1;
      }
    }

    if (releaseSdkConstraint != null) {
      io.out.writeln('Release SDK constraint: $releaseSdkConstraint.');
    }

    var anyWritten = false;
    for (final target in targets) {
      final optionsFile = target.analysisOptionsFile;
      if (!optionsFile.existsSync()) {
        io.err.writeln(
          'Warning: ${optionsFile.path} does not exist. Run '
          '`petitparser_tools init` first.',
        );
        continue;
      }

      final existing = optionsFile.readAsStringSync();
      final inspection = OptionsPatcher.inspectPlugin(existing);
      final patch = OptionsPatcher.updatePluginVersion(
        existing,
        targetConstraint,
      );

      for (final warning in patch.warnings) {
        io.err.writeln('Warning: $warning');
      }

      if (patch.changed) {
        if (dryRun) {
          io.out.write(patch.toUnifiedDiff(optionsFile.path));
        } else {
          optionsFile.writeAsStringSync(patch.updatedContent);
          io.out.writeln(
            'Upgraded ${ToolConstants.pluginPackageName} in '
            '${optionsFile.path} (${inspection.versionConstraint ?? 'none'} '
            '-> $targetConstraint).',
          );
          anyWritten = true;
        }
      } else if (patch.warnings.isEmpty) {
        io.out.writeln(
          '${ToolConstants.pluginPackageName} in ${optionsFile.path} is '
          'already at $targetConstraint.',
        );
      }
    }

    if (anyWritten && !dryRun) {
      io.out.writeln(
        'Restart your IDE Dart Analysis Server (or run `dart analyze`) to '
        'resolve the upgraded plugin version.',
      );
    }
    return 0;
  }
}

class _DoctorCommand extends Command<int> {
  _DoctorCommand(this.io, {this.dartVersionOverride}) {
    argParser.addOption(
      'path',
      help: 'Target directory (defaults to current working directory).',
    );
  }

  final CliOutput io;
  final String? dartVersionOverride;

  @override
  String get name => 'doctor';

  @override
  String get description =>
      'Verify SDK version, analysis_options.yaml placement, and IDE setup.';

  @override
  Future<int> run() async {
    final startDir = Directory(
      argResults!.option('path') ?? Directory.current.path,
    );
    final report = Doctor.run(
      startDir,
      dartVersionOutput: dartVersionOverride,
      checkEditorCli: dartVersionOverride == null,
    );
    io.out.write(report.format());
    return report.hasErrors ? 1 : 0;
  }
}

class _RemoveCommand extends Command<int> {
  _RemoveCommand(this.io) {
    argParser
      ..addFlag(
        'vscode',
        help: 'Also remove the recommendation from .vscode/extensions.json.',
      )
      ..addFlag(
        'all',
        help:
            'In a non-workspace monorepo, remove from all independent '
            'PetitParser packages.',
      )
      ..addFlag(
        'dry-run',
        help: 'Print planned changes as unified diffs without writing files.',
      )
      ..addOption(
        'path',
        help: 'Target directory (defaults to current working directory).',
      );
  }

  final CliOutput io;

  @override
  String get name => 'remove';

  @override
  String get description => 'Remove petitparser_tools configuration cleanly.';

  @override
  Future<int> run() async {
    final results = argResults!;
    final removeVscode = results.flag('vscode');
    final all = results.flag('all');
    final dryRun = results.flag('dry-run');
    final startDir = Directory(
      results.option('path') ?? Directory.current.path,
    );

    final targets = RootResolver.resolveTargets(startDir, all: all);
    if (targets.isEmpty) {
      io.err.writeln(
        'Error: No pubspec.yaml found at or above ${startDir.path}.',
      );
      return 1;
    }

    for (final target in targets) {
      final optionsFile = target.analysisOptionsFile;
      if (optionsFile.existsSync()) {
        final patch = OptionsPatcher.removePlugin(
          optionsFile.readAsStringSync(),
        );
        if (patch.changed) {
          if (dryRun) {
            io.out.write(patch.toUnifiedDiff(optionsFile.path));
          } else {
            optionsFile.writeAsStringSync(patch.updatedContent);
            io.out.writeln(
              'Removed ${ToolConstants.pluginPackageName} from '
              '${optionsFile.path}.',
            );
          }
        } else {
          io.out.writeln(
            '${ToolConstants.pluginPackageName} is not configured in '
            '${optionsFile.path}.',
          );
        }
      }

      // Clean ephemeral `.dart_tool/petitparser_ide/` runner artifacts if any.
      final ideRunnerDir = Directory(
        p.join(target.rootDir.path, '.dart_tool', 'petitparser_ide'),
      );
      if (ideRunnerDir.existsSync() && !dryRun) {
        ideRunnerDir.deleteSync(recursive: true);
      }

      if (removeVscode) {
        final vscodeResult = VscodeHelper.removeRecommendation(
          target.rootDir,
          dryRun: dryRun,
        );
        if (vscodeResult.changed) {
          io.out.writeln(
            vscodeResult.deleted
                ? (dryRun
                      ? 'Would delete empty ${vscodeResult.filePath}.'
                      : 'Deleted empty ${vscodeResult.filePath}.')
                : (dryRun
                      ? 'Would remove ${ToolConstants.vscodeExtensionId} from '
                            '${vscodeResult.filePath}.'
                      : 'Removed ${ToolConstants.vscodeExtensionId} from '
                            '${vscodeResult.filePath}.'),
          );
        }
      }
    }

    return 0;
  }
}

class _ImportCommand extends Command<int> {
  _ImportCommand(this.io) {
    argParser
      ..addOption(
        'format',
        defaultsTo: 'auto',
        allowed: const [
          'auto',
          'antlr',
          'abnf',
          'yacc',
          'tree-sitter',
          'tree-sitter-json',
        ],
        help: 'Input grammar format.',
      )
      ..addOption(
        'output',
        abbr: 'o',
        help: 'Write output to this file instead of stdout.',
      )
      ..addOption(
        'class-name',
        help: 'Override the generated GrammarDefinition class name.',
      )
      ..addOption('start-rule', help: 'Override the entry-point rule name.')
      ..addMultiOption(
        'include-dir',
        abbr: 'I',
        help: 'Additional search directory for split ANTLR4 dependencies.',
      )
      ..addOption(
        'trivia',
        defaultsTo: 'trim',
        allowed: const ['trim', 'preserve'],
        help: 'How to handle skipped/hidden trivia rules.',
      )
      ..addOption(
        'naming',
        defaultsTo: 'camel',
        allowed: const ['camel', 'preserve'],
        help: 'Dart method naming convention.',
      )
      ..addFlag(
        'eliminate-left-recursion',
        defaultsTo: true,
        help: 'Eliminate direct left recursion during import.',
      )
      ..addFlag(
        'end-on-start',
        defaultsTo: true,
        help: 'Append .end() to the effective start() rule.',
      )
      ..addFlag('json', help: 'Emit GrammarModel JSON IR instead of Dart code.')
      ..addFlag(
        'analyze',
        help: 'Run static graph analysis and report issues to stderr.',
      )
      ..addFlag(
        'dry-run',
        help: 'Validate and print diagnostics without writing --output.',
      );
  }

  final CliOutput io;

  @override
  String get name => 'import';

  @override
  String get description =>
      'Import an external grammar (ANTLR4, ABNF, Yacc/Bison, Tree-sitter) '
      'into a Dart 3 GrammarDefinition or GrammarModel JSON IR.';

  @override
  String get invocation =>
      '${runner?.executableName ?? 'petitparser_tools'} import <files...> [options]';

  @override
  Future<int> run() async {
    final args = argResults!;
    final rest = args.rest;
    if (rest.isEmpty) {
      throw UsageException(
        'Provide at least one grammar file path (or "-" for stdin).',
        usage,
      );
    }

    final formatRaw = args.option('format') ?? 'auto';
    final format = switch (formatRaw) {
      'auto' => null,
      'antlr' => GrammarFormat.antlr,
      'abnf' => GrammarFormat.abnf,
      'yacc' => GrammarFormat.yacc,
      'tree-sitter' => GrammarFormat.treeSitter,
      'tree-sitter-json' => GrammarFormat.treeSitterJson,
      _ => null,
    };

    final sources = <GrammarImportSource>[];
    if (rest.length == 1 && rest.first == '-') {
      if (format == null) {
        throw UsageException(
          'Specify --format when reading grammar source from stdin ("-").',
          usage,
        );
      }
      final content = await stdin.transform(utf8.decoder).join();
      sources.add(GrammarImportSource(content: content, name: 'Imported'));
    } else {
      final loaded = loadGrammarSourcesFromPaths(rest);
      for (final err in loaded.errors) {
        io.err.writeln(err);
      }
      if (loaded.errors.isNotEmpty) return 1;
      sources.addAll(loaded.sources);
    }

    final includeDirs = args.multiOption('include-dir');
    final trivia = args.option('trivia') == 'preserve'
        ? TriviaStrategy.preserve
        : TriviaStrategy.trim;
    final naming = args.option('naming') == 'preserve'
        ? DartNamingConvention.preserve
        : DartNamingConvention.lowerCamelCase;

    final model = importGrammar(
      sources,
      format: format,
      resolver: createFileSystemGrammarSourceResolver(searchDirs: includeDirs),
      options: GrammarImportOptions(
        startRule: args.option('start-rule'),
        triviaStrategy: trivia,
        eliminateLeftRecursion: args.flag('eliminate-left-recursion'),
      ),
    );

    for (final diag in model.diagnostics) {
      io.err.writeln(diag);
    }

    if (args.flag('analyze')) {
      final compiled = compileGrammar(model);
      final evaluated = compileGrammarToEvaluatedGrammar(compiled);
      final issues = GraphCorrectnessLinter.lint(evaluated);
      io.err.writeln(
        'Static analysis: ${issues.length} issue(s) across '
        '${model.rules.length} rule(s).',
      );
      for (final issue in issues) {
        io.err.writeln('  [${issue.kind.ruleName}] ${issue.message}');
      }
    }

    final outputText = args.flag('json')
        ? encodeGrammarJson(model)
        : exportDartGrammar(
            model,
            options: DartExportOptions(
              className: args.option('class-name'),
              naming: naming,
              emitEndOnStart: args.flag('end-on-start'),
            ),
          );

    final outPath = args.option('output');
    if (args.flag('dry-run')) {
      io.err.writeln(
        'Dry run complete: ${model.rules.length} rule(s)'
        '${outPath != null ? ' (would write $outPath)' : ''}.',
      );
      return model.diagnostics.any(
            (d) => d.severity == GrammarDiagnosticSeverity.error,
          )
          ? 1
          : 0;
    }

    if (outPath != null && outPath.isNotEmpty) {
      final outFile = File(outPath);
      outFile.parent.createSync(recursive: true);
      outFile.writeAsStringSync(outputText);
      io.err.writeln('Wrote ${outFile.path} (${model.rules.length} rules).');
    } else {
      io.out.write(outputText);
    }

    return model.diagnostics.any(
          (d) => d.severity == GrammarDiagnosticSeverity.error,
        )
        ? 1
        : 0;
  }
}
