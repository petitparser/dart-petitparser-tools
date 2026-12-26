import 'dart:convert';
import 'dart:io';

import 'package:checks/checks.dart';
import 'package:path/path.dart' as p;
import 'package:petitparser_tools/petitparser_tools.dart';
import 'package:petitparser_tools/src/cli/cli_runner.dart'
    show runPetitParserToolsWithOverrides;
import 'package:petitparser_tools/src/cli/doctor.dart';
import 'package:petitparser_tools/src/cli/root_resolver.dart';
import 'package:petitparser_tools/src/cli/vscode_helper.dart';
import 'package:test/test.dart';
import 'package:yaml/yaml.dart';

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('pp_tools_cli_test_');
  });

  tearDown(() {
    tempDir.deleteSync(recursive: true);
  });

  test('Pub Workspace upward walk, nested shadowing detection, --fix-nested, and doctor', () async {
    // Workspace root with two member packages and a shadowing nested options file.
    File(p.join(tempDir.path, 'pubspec.yaml')).writeAsStringSync('''
name: my_ws
publish_to: none
environment:
  sdk: ^3.10.0
workspace:
  - packages/app
  - packages/other
''');
    final appDir = Directory(p.join(tempDir.path, 'packages', 'app'))
      ..createSync(recursive: true);
    File(p.join(appDir.path, 'pubspec.yaml')).writeAsStringSync('''
name: app
resolution: workspace
environment:
  sdk: ^3.10.0
dependencies:
  petitparser: ^7.3.0
''');
    File(p.join(appDir.path, 'analysis_options.yaml')).writeAsStringSync('''
include: package:lints/recommended.yaml
''');

    final testSubDir = Directory(p.join(appDir.path, 'test'))..createSync();
    File(p.join(testSubDir.path, 'analysis_options.yaml')).writeAsStringSync('''
linter:
  rules:
    - avoid_print
''');

    final out = StringBuffer();
    final err = StringBuffer();

    // Run init from inside the member package — should target workspace root!
    final exit = await runPetitParserToolsWithOverrides(
      ['init', '--path', appDir.path],
      output: CliOutput(out: out, err: err),
      dartVersionOverride: '3.14.3',
    );
    check(exit).equals(0);
    check(File(p.join(tempDir.path, 'analysis_options.yaml')).existsSync())
        .isTrue;
    check(err.toString()).contains('packages/app/analysis_options.yaml');
    check(err.toString()).contains('packages/app/test/analysis_options.yaml');

    // Doctor reports warnings for the two shadowing nested files.
    final reportBefore = Doctor.run(
      appDir,
      dartVersionOutput: '3.14.3',
      checkEditorCli: false,
    );
    check(reportBefore.hasErrors).isFalse;
    check(reportBefore.hasWarnings).isTrue;

    // Run init --fix-nested to wire relative includes into nested files.
    final outFix = StringBuffer();
    final errFix = StringBuffer();
    final fixExit = await runPetitParserToolsWithOverrides(
      ['init', '--fix-nested', '--path', appDir.path],
      output: CliOutput(out: outFix, err: errFix),
      dartVersionOverride: '3.14.3',
    );
    check(fixExit).equals(0);

    final reportAfter = Doctor.run(
      appDir,
      dartVersionOutput: '3.14.3',
      checkEditorCli: false,
    );
    check(reportAfter.hasErrors).isFalse;
    check(reportAfter.hasWarnings).isFalse;
  });

  test(
    'non-workspace monorepo --all patches only packages using petitparser',
    () async {
      final pkgA = Directory(p.join(tempDir.path, 'pkg_a'))..createSync();
      final pkgB = Directory(p.join(tempDir.path, 'pkg_b'))..createSync();
      File(p.join(pkgA.path, 'pubspec.yaml')).writeAsStringSync('''
name: pkg_a
dependencies:
  petitparser: ^7.3.0
''');
      File(p.join(pkgB.path, 'pubspec.yaml')).writeAsStringSync('''
name: pkg_b
dependencies:
  path: ^1.9.0
''');

      final out = StringBuffer();
      final err = StringBuffer();
      final exit = await runPetitParserToolsWithOverrides(
        ['init', '--all', '--path', tempDir.path],
        output: CliOutput(out: out, err: err),
        dartVersionOverride: '3.14.3',
      );
      check(exit).equals(0);
      check(File(p.join(pkgA.path, 'analysis_options.yaml')).existsSync())
          .isTrue;
      check(File(p.join(pkgB.path, 'analysis_options.yaml')).existsSync())
          .isFalse;
    },
  );

  test('dry-run prints diff without writing files', () async {
    File(p.join(tempDir.path, 'pubspec.yaml')).writeAsStringSync('''
name: sample
dependencies:
  petitparser: ^7.3.0
''');

    final out = StringBuffer();
    final err = StringBuffer();
    final exit = await runPetitParserToolsWithOverrides(
      ['init', '--dry-run', '--vscode', '--path', tempDir.path],
      output: CliOutput(out: out, err: err),
      dartVersionOverride: '3.14.3',
    );
    check(exit).equals(0);
    check(out.toString()).contains('+  petitparser_tools: ^0.1.0');
    check(File(p.join(tempDir.path, 'analysis_options.yaml')).existsSync())
        .isFalse;
    check(File(p.join(tempDir.path, '.vscode', 'extensions.json')).existsSync())
        .isFalse;
  });

  test('SDK floor check rejects Dart < 3.14 and accepts >= 3.14', () async {
    File(p.join(tempDir.path, 'pubspec.yaml')).writeAsStringSync('''
name: sample
dependencies:
  petitparser: ^7.3.0
''');

    final out = StringBuffer();
    final err = StringBuffer();
    final exit = await runPetitParserToolsWithOverrides(
      ['init', '--path', tempDir.path],
      output: CliOutput(out: out, err: err),
      dartVersionOverride: '3.13.2',
    );
    check(exit).equals(1);
    check(err.toString()).contains('3.14.0');

    final failingReport = Doctor.run(
      tempDir,
      dartVersionOutput: '3.13.2',
      checkEditorCli: false,
    );
    check(failingReport.checks.first.title).equals('Dart SDK');
    check(failingReport.checks.first.status).equals(CheckStatus.error);
    check(failingReport.checks.first.detail).contains('3.14.0');

    final passingReport = Doctor.run(
      tempDir,
      dartVersionOutput: '3.14.0',
      checkEditorCli: false,
    );
    check(passingReport.checks.first.title).equals('Dart SDK');
    check(passingReport.checks.first.status).equals(CheckStatus.ok);
    check(passingReport.format()).contains('Dart SDK: 3.14.0');
    check(passingReport.format().contains('Flutter SDK')).isFalse;
  });

  test(
    'vscode extensions.json merge/prune and clean remove including runner dir',
    () async {
      File(p.join(tempDir.path, 'pubspec.yaml')).writeAsStringSync('''
name: sample
dependencies:
  petitparser: ^7.3.0
''');
      final vscodeFile =
          File(p.join(tempDir.path, '.vscode', 'extensions.json'))
            ..createSync(recursive: true)
            ..writeAsStringSync(
              '{"recommendations": ["Dart-Code.dart-code"]}\n',
            );
      final runnerDir = Directory(
        p.join(tempDir.path, '.dart_tool', 'petitparser_ide'),
      )..createSync(recursive: true);

      final out = StringBuffer();
      final err = StringBuffer();
      check(
        await runPetitParserToolsWithOverrides(
          ['init', '--vscode', '--path', tempDir.path],
          output: CliOutput(out: out, err: err),
          dartVersionOverride: '3.14.3',
        ),
      ).equals(0);

      final addedJson =
          jsonDecode(vscodeFile.readAsStringSync()) as Map<String, Object?>;
      check((addedJson['recommendations']! as List<Object?>).cast<String>())
          .deepEquals(['Dart-Code.dart-code', ToolConstants.vscodeExtensionId]);

      // Remove with --vscode preserves Dart-Code.dart-code and removes runner dir.
      check(
        await runPetitParserTools([
          'remove',
          '--vscode',
          '--path',
          tempDir.path,
        ], output: CliOutput(out: out, err: err)),
      ).equals(0);
      check(runnerDir.existsSync()).isFalse;
      final afterJson =
          jsonDecode(vscodeFile.readAsStringSync()) as Map<String, Object?>;
      check((afterJson['recommendations']! as List<Object?>).cast<String>())
          .deepEquals(['Dart-Code.dart-code']);

      // When petitparser is the only recommendation, remove deletes extensions.json.
      vscodeFile.writeAsStringSync(
        '{"recommendations": ["${ToolConstants.vscodeExtensionId}"]}\n',
      );
      VscodeHelper.removeRecommendation(tempDir);
      check(vscodeFile.existsSync()).isFalse;

      // Verify analysis_options.yaml has no bare `plugins:` key.
      final optionsContent = File(p.join(tempDir.path, 'analysis_options.yaml'))
          .readAsStringSync();
      check(optionsContent).equals('');
      check(loadYaml(optionsContent)).isNull;
    },
  );

  test('detects source-less plugin, bare nested plugins:, nested plugins on <3.13, and remove --dry-run wording', () async {
    File(p.join(tempDir.path, 'pubspec.yaml')).writeAsStringSync('''
name: sample
dependencies:
  petitparser: ^7.3.0
''');
    // 1. Source-less plugin entry in root analysis_options.yaml must fail doctor.
    File(p.join(tempDir.path, 'analysis_options.yaml')).writeAsStringSync('''
plugins:
  petitparser_tools:
    diagnostics:
      character_repeater: true
''');
    final sourcelessReport = Doctor.run(
      tempDir,
      dartVersionOutput: '3.14.3',
      checkEditorCli: false,
    );
    check(sourcelessReport.hasErrors).isTrue;
    check(sourcelessReport.format()).contains('missing a source');

    // 2. Valid root + nested file that includes root BUT has bare `plugins:`
    // (which sets clearsExisting: true) must be flagged as shadowing.
    File(p.join(tempDir.path, 'analysis_options.yaml')).writeAsStringSync('''
plugins:
  petitparser_tools: ^0.1.0
''');
    final subDir = Directory(p.join(tempDir.path, 'test'))..createSync();
    File(p.join(subDir.path, 'analysis_options.yaml')).writeAsStringSync('''
include: ../analysis_options.yaml
plugins:
''');
    final shadowing = RootResolver.findShadowingNestedOptions(tempDir);
    check(shadowing).length.equals(1);

    // 3. Nested `plugins:` triggers doctor warning on Dart < 3.13, not on 3.14.3.
    File(p.join(subDir.path, 'analysis_options.yaml')).writeAsStringSync('''
plugins:
  petitparser_tools: ^0.1.0
''');
    final oldSdkReport = Doctor.run(
      tempDir,
      dartVersionOutput: '3.12.0',
      checkEditorCli: false,
    );
    check(oldSdkReport.hasWarnings).isTrue;
    check(oldSdkReport.format()).contains('plugins_in_inner_options');

    final newSdkReport = Doctor.run(
      tempDir,
      dartVersionOutput: '3.14.3',
      checkEditorCli: false,
    );
    check(newSdkReport.hasWarnings).isFalse;

    // 4. remove --dry-run --vscode uses future tense and does not delete file.
    final vscodeFile = File(p.join(tempDir.path, '.vscode', 'extensions.json'))
      ..createSync(recursive: true)
      ..writeAsStringSync(
        '{"recommendations": ["${ToolConstants.vscodeExtensionId}"]}\n',
      );
    final out = StringBuffer();
    final err = StringBuffer();
    final exit = await runPetitParserTools([
      'remove',
      '--dry-run',
      '--vscode',
      '--path',
      tempDir.path,
    ], output: CliOutput(out: out, err: err));
    check(exit).equals(0);
    check(out.toString()).contains('Would delete empty');
    check(vscodeFile.existsSync()).isTrue;
  });
}
