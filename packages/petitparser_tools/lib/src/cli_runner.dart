import 'dart:io';

import 'package:args/command_runner.dart';
import 'package:path/path.dart' as p;

import 'constants.dart';
import 'doctor.dart';
import 'options_patcher.dart';
import 'root_resolver.dart';
import 'vscode_helper.dart';

/// Output sink abstraction for testable CLI execution.
final class CliOutput {
  CliOutput({StringSink? out, StringSink? err})
    : out = out ?? stdout,
      err = err ?? stderr;

  final StringSink out;
  final StringSink err;
}

/// Runs `petitparser_tools` CLI commands (`init`, `doctor`, `remove`).
Future<int> runPetitParserTools(
  List<String> args, {
  CliOutput? output,
  String? dartVersionOverride,
  String? flutterVersionOverride,
}) async {
  final io = output ?? CliOutput();
  final runner =
      CommandRunner<int>(
          'petitparser_tools',
          'Frictionless onboarding and lifecycle CLI for PetitParser tooling.',
        )
        ..addCommand(_InitCommand(io, dartVersionOverride: dartVersionOverride))
        ..addCommand(
          _DoctorCommand(
            io,
            dartVersionOverride: dartVersionOverride,
            flutterVersionOverride: flutterVersionOverride,
          ),
        )
        ..addCommand(_RemoveCommand(io));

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
        help: 'Version constraint to write for petitparser_analyzer_plugin.',
      );
  }

  final CliOutput io;
  final String? dartVersionOverride;

  @override
  String get name => 'init';

  @override
  String get description =>
      'Configure petitparser_analyzer_plugin in root analysis_options.yaml.';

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

class _DoctorCommand extends Command<int> {
  _DoctorCommand(
    this.io, {
    this.dartVersionOverride,
    this.flutterVersionOverride,
  }) {
    argParser.addOption(
      'path',
      help: 'Target directory (defaults to current working directory).',
    );
  }

  final CliOutput io;
  final String? dartVersionOverride;
  final String? flutterVersionOverride;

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
      flutterVersionOutput: flutterVersionOverride,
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
  String get description =>
      'Remove petitparser_analyzer_plugin configuration cleanly.';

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
