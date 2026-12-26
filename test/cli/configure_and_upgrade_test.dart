import 'dart:convert';
import 'dart:io';

import 'package:checks/checks.dart';
import 'package:path/path.dart' as p;
import 'package:petitparser_tools/petitparser_tools.dart';
import 'package:petitparser_tools/src/cli/cli_runner.dart'
    show runPetitParserToolsWithOverrides;
import 'package:petitparser_tools/src/cli/options_patcher.dart';
import 'package:petitparser_tools/src/cli/pub_dev_client.dart';
import 'package:test/test.dart';
import 'package:yaml/yaml.dart';

void main() {
  group('OptionsPatcher.configureDiagnostics & updatePluginVersion', () {
    test('configures diagnostics from shorthand while preserving comments', () {
      const original = '''
# Keep this comment
include: package:lints/recommended.yaml

plugins:
  other_plugin: ^1.0.0
  petitparser_tools: ^0.1.0
''';
      final result = OptionsPatcher.configureDiagnostics(original, {
        'character_repeater': true,
        'left_recursion': 'error',
      });
      check(result.changed).isTrue;
      check(result.updatedContent).contains('# Keep this comment');
      final doc = loadYaml(result.updatedContent) as YamlMap;
      final plugins = doc['plugins'] as YamlMap;
      check(plugins['other_plugin']).equals('^1.0.0');
      final pp = plugins['petitparser_tools'] as YamlMap;
      check(pp['version']).equals('^0.1.0');
      final diag = pp['diagnostics'] as YamlMap;
      check(diag['character_repeater']).equals(true);
      check(diag['left_recursion']).equals('error');
    });

    test('preserves path: source when updating and clearing diagnostics', () {
      const original = '''
plugins:
  petitparser_tools:
    path: ../petitparser_tools
    diagnostics:
      character_repeater: true
''';
      final updated = OptionsPatcher.configureDiagnostics(original, {
        'duplicate_parser': 'info',
      });
      check(updated.changed).isTrue;
      final doc = loadYaml(updated.updatedContent) as YamlMap;
      final pp = (doc['plugins'] as YamlMap)['petitparser_tools'] as YamlMap;
      check(pp['path']).equals('../petitparser_tools');
      check((pp['diagnostics'] as YamlMap)['character_repeater']).equals(true);
      check((pp['diagnostics'] as YamlMap)['duplicate_parser']).equals('info');

      // Clearing all diagnostics keeps path: source intact and removes diagnostics key.
      final cleared = OptionsPatcher.configureDiagnostics(
        updated.updatedContent,
        const {},
        clearAll: true,
      );
      check(cleared.changed).isTrue;
      final clearedDoc = loadYaml(cleared.updatedContent) as YamlMap;
      final clearedPp =
          (clearedDoc['plugins'] as YamlMap)['petitparser_tools'] as YamlMap;
      check(clearedPp['path']).equals('../petitparser_tools');
      check(clearedPp.containsKey('diagnostics')).isFalse;
    });

    test('removing the last diagnostic collapses version-only map back to shorthand', () {
      const original = '''
plugins:
  petitparser_tools:
    version: ^0.1.0
    diagnostics:
      character_repeater: true
''';
      final result = OptionsPatcher.configureDiagnostics(original, {
        'character_repeater': null,
      });
      check(result.changed).isTrue;
      final doc = loadYaml(result.updatedContent) as YamlMap;
      check((doc['plugins'] as YamlMap)['petitparser_tools']).equals('^0.1.0');
    });

    test('rejects invalid diagnostic severity values', () {
      check(
        () => OptionsPatcher.configureDiagnostics('', {
          'left_recursion': 'fatal',
        }),
      ).throws<FormatException>();
    });

    test(
      'handles inline flow diagnostics maps and inner diagnostics comments',
      () {
        const flowDoc = '''
plugins:
  petitparser_tools:
    version: ^0.1.0
    diagnostics: {left_recursion: error}
''';
        final added = OptionsPatcher.configureDiagnostics(flowDoc, {
          'character_repeater': true,
        });
        check(added.changed).isTrue;
        final addedInsp = OptionsPatcher.inspectPlugin(added.updatedContent);
        check(addedInsp.diagnostics['left_recursion']).equals('error');
        check(addedInsp.diagnostics['character_repeater']).equals(true);

        final collapsed = OptionsPatcher.configureDiagnostics(flowDoc, {
          'left_recursion': null,
        });
        check(collapsed.changed).isTrue;
        check(
          ((loadYaml(collapsed.updatedContent) as YamlMap)['plugins']
              as YamlMap)['petitparser_tools'],
        ).equals('^0.1.0');

        const commentedDiag = '''
plugins:
  petitparser_tools:
    version: ^0.1.0
    diagnostics:
      # Critical check
      left_recursion: error
''';
        final updatedCommented = OptionsPatcher.configureDiagnostics(
          commentedDiag,
          {'character_repeater': true},
        );
        check(updatedCommented.changed).isTrue;
        check(updatedCommented.updatedContent).contains('# Critical check');
        final commentedInsp = OptionsPatcher.inspectPlugin(
          updatedCommented.updatedContent,
        );
        check(commentedInsp.diagnostics['left_recursion']).equals('error');
        check(commentedInsp.diagnostics['character_repeater']).equals(true);
      },
    );

    test('updatePluginVersion updates shorthand and map form preserving diagnostics', () {
      const shorthand = '''
# Root options
plugins:
  petitparser_tools: ^0.1.0
''';
      final upShort = OptionsPatcher.updatePluginVersion(shorthand, '^0.2.0');
      check(upShort.changed).isTrue;
      check(upShort.updatedContent).contains('# Root options');
      check(
        ((loadYaml(upShort.updatedContent) as YamlMap)['plugins']
            as YamlMap)['petitparser_tools'],
      ).equals('^0.2.0');

      const mapForm = '''
# Keep diagnostics intact
plugins:
  petitparser_tools:
    version: ^0.1.0
    diagnostics:
      left_recursion: error
      character_repeater: true
''';
      final upMap = OptionsPatcher.updatePluginVersion(mapForm, '^0.3.0');
      check(upMap.changed).isTrue;
      check(upMap.updatedContent).contains('# Keep diagnostics intact');
      final doc = loadYaml(upMap.updatedContent) as YamlMap;
      final pp = (doc['plugins'] as YamlMap)['petitparser_tools'] as YamlMap;
      check(pp['version']).equals('^0.3.0');
      check((pp['diagnostics'] as YamlMap)['left_recursion']).equals('error');
      check((pp['diagnostics'] as YamlMap)['character_repeater']).equals(true);

      // Idempotent when already at target constraint.
      final noop = OptionsPatcher.updatePluginVersion(
        upMap.updatedContent,
        '^0.3.0',
      );
      check(noop.changed).isFalse;
      check(noop.warnings).isEmpty;
    });

    test(
      'updatePluginVersion warns and skips path:, git:, and missing plugin',
      () {
        const pathSrc = '''
plugins:
  petitparser_tools:
    path: ../local_plugin
''';
        final pathResult = OptionsPatcher.updatePluginVersion(
          pathSrc,
          '^0.2.0',
        );
        check(pathResult.changed).isFalse;
        check(pathResult.warnings).length.equals(1);
        check(pathResult.warnings.first).contains('path:');

        const gitSrc = '''
plugins:
  petitparser_tools:
    git:
      url: https://github.com/petitparser/dart-petitparser-tools.git
''';
        final gitResult = OptionsPatcher.updatePluginVersion(gitSrc, '^0.2.0');
        check(gitResult.changed).isFalse;
        check(gitResult.warnings).length.equals(1);
        check(gitResult.warnings.first).contains('git:');

        final missingResult = OptionsPatcher.updatePluginVersion(
          'include: package:lints/recommended.yaml\n',
          '^0.2.0',
        );
        check(missingResult.changed).isFalse;
        check(missingResult.warnings).length.equals(1);
        check(missingResult.warnings.first).contains('not configured');
      },
    );
  });

  group('petitparser_tools configure CLI', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('pp_tools_cfg_test_');
      File(p.join(tempDir.path, 'pubspec.yaml')).writeAsStringSync('''
name: sample_pkg
dependencies:
  petitparser: ^7.3.0
''');
      File(p.join(tempDir.path, 'analysis_options.yaml')).writeAsStringSync('''
# Header comment
plugins:
  petitparser_tools: ^0.1.0
''');
    });

    tearDown(() {
      tempDir.deleteSync(recursive: true);
    });

    test(
      '--list displays warning and lint rules with current status',
      () async {
        final out = StringBuffer();
        final err = StringBuffer();
        final code = await runPetitParserTools([
          'configure',
          '--list',
          '--path',
          tempDir.path,
        ], output: CliOutput(out: out, err: err));
        check(code).equals(0);
        check(out.toString()).contains('left_recursion');
        check(out.toString()).contains('character_repeater');
        check(out.toString()).contains('duplicate_parser');
      },
    );

    test(
      '--preset strict, --enable, --disable, --severity, and --preset minimal',
      () async {
        final out = StringBuffer();
        final err = StringBuffer();

        // 1. Strict preset + explicit severity override.
        check(
          await runPetitParserTools([
            'configure',
            '--preset',
            'strict',
            '--enable',
            'duplicate_parser',
            '--disable',
            'unused_parser',
            '--severity',
            'shadowed_choice=info',
            '--path',
            tempDir.path,
          ], output: CliOutput(out: out, err: err)),
        ).equals(0);

        final optionsFile = File(p.join(tempDir.path, 'analysis_options.yaml'));
        final content = optionsFile.readAsStringSync();
        check(content).contains('# Header comment');
        final inspection = OptionsPatcher.inspectPlugin(content);
        check(inspection.diagnostics['character_repeater']).equals(true);
        check(inspection.diagnostics['left_recursion']).equals('error');
        check(inspection.diagnostics['duplicate_parser']).equals(true);
        check(inspection.diagnostics['unused_parser']).equals(false);
        check(inspection.diagnostics['shadowed_choice']).equals('info');

        // 2. Reset a single rule via --severity <rule>=default.
        check(
          await runPetitParserTools([
            'configure',
            '--severity',
            'shadowed_choice=default',
            '--path',
            tempDir.path,
          ], output: CliOutput(out: out, err: err)),
        ).equals(0);
        final afterReset = OptionsPatcher.inspectPlugin(
          optionsFile.readAsStringSync(),
        );
        check(afterReset.diagnostics.containsKey('shadowed_choice')).isFalse;
        check(afterReset.diagnostics['left_recursion']).equals('error');

        // 3. Minimal preset clears all diagnostics cleanly.
        check(
          await runPetitParserTools([
            'configure',
            '--preset',
            'minimal',
            '--path',
            tempDir.path,
          ], output: CliOutput(out: out, err: err)),
        ).equals(0);
        final afterMinimal = OptionsPatcher.inspectPlugin(
          optionsFile.readAsStringSync(),
        );
        check(afterMinimal.diagnostics).isEmpty;
        check(afterMinimal.versionConstraint).equals('^0.1.0');
      },
    );

    test('rejects unknown rule names and malformed severity specs', () async {
      final out = StringBuffer();
      final err = StringBuffer();
      final badRule = await runPetitParserTools([
        'configure',
        '--enable',
        'no_such_rule',
        '--path',
        tempDir.path,
      ], output: CliOutput(out: out, err: err));
      check(badRule).equals(1);
      check(err.toString()).contains('no_such_rule');

      final badSev = await runPetitParserTools([
        'configure',
        '--severity',
        'left_recursion',
        '--path',
        tempDir.path,
      ], output: CliOutput(out: out, err: err));
      check(badSev).equals(1);
    });

    test('supports interactive menu choices (preset, individual toggle, custom severity, cancel)', () async {
      final optionsFile = File(p.join(tempDir.path, 'analysis_options.yaml'));

      // 1. Choose option 1 (recommended preset).
      final answers1 = ['1'].iterator;
      check(
        await runPetitParserToolsWithOverrides(
          ['configure', '--path', tempDir.path],
          output: CliOutput(out: StringBuffer(), err: StringBuffer()),
          readLine: () => answers1.moveNext() ? answers1.current : null,
        ),
      ).equals(0);
      var insp = OptionsPatcher.inspectPlugin(optionsFile.readAsStringSync());
      check(insp.diagnostics['character_repeater']).equals(true);

      // 2. Choose option 3 (toggle #1 avoid_dynamic_parser_type off, and duplicate_parser on).
      final answers2 = ['3', '1, duplicate_parser'].iterator;
      check(
        await runPetitParserToolsWithOverrides(
          ['configure', '--path', tempDir.path],
          output: CliOutput(out: StringBuffer(), err: StringBuffer()),
          readLine: () => answers2.moveNext() ? answers2.current : null,
        ),
      ).equals(0);
      insp = OptionsPatcher.inspectPlugin(optionsFile.readAsStringSync());
      check(insp.diagnostics.containsKey('avoid_dynamic_parser_type')).isFalse;
      check(insp.diagnostics['duplicate_parser']).equals(true);

      // 3. Choose option 4 (custom severity).
      final answers3 = ['4', 'left_recursion=error'].iterator;
      check(
        await runPetitParserToolsWithOverrides(
          ['configure', '--path', tempDir.path],
          output: CliOutput(out: StringBuffer(), err: StringBuffer()),
          readLine: () => answers3.moveNext() ? answers3.current : null,
        ),
      ).equals(0);
      insp = OptionsPatcher.inspectPlugin(optionsFile.readAsStringSync());
      check(insp.diagnostics['left_recursion']).equals('error');

      // 3b. Option 3 on a default-on warning rule toggles it off (false), then
      // toggling again resets it back to default (removed).
      final answersWarnOff = ['3', 'unused_parser'].iterator;
      check(
        await runPetitParserToolsWithOverrides(
          ['configure', '--path', tempDir.path],
          output: CliOutput(out: StringBuffer(), err: StringBuffer()),
          readLine: () =>
              answersWarnOff.moveNext() ? answersWarnOff.current : null,
        ),
      ).equals(0);
      insp = OptionsPatcher.inspectPlugin(optionsFile.readAsStringSync());
      check(insp.diagnostics['unused_parser']).equals(false);

      final answersWarnOn = ['3', 'unused_parser'].iterator;
      check(
        await runPetitParserToolsWithOverrides(
          ['configure', '--path', tempDir.path],
          output: CliOutput(out: StringBuffer(), err: StringBuffer()),
          readLine: () =>
              answersWarnOn.moveNext() ? answersWarnOn.current : null,
        ),
      ).equals(0);
      insp = OptionsPatcher.inspectPlugin(optionsFile.readAsStringSync());
      check(insp.diagnostics.containsKey('unused_parser')).isFalse;

      // 4. Choose option 6 (cancel) makes no edits.
      final beforeCancel = optionsFile.readAsStringSync();
      final answers4 = ['6'].iterator;
      final cancelOut = StringBuffer();
      check(
        await runPetitParserToolsWithOverrides(
          ['configure', '--path', tempDir.path],
          output: CliOutput(out: cancelOut, err: StringBuffer()),
          readLine: () => answers4.moveNext() ? answers4.current : null,
        ),
      ).equals(0);
      check(cancelOut.toString()).contains('Cancelled');
      check(optionsFile.readAsStringSync()).equals(beforeCancel);
    });
  });

  group('petitparser_tools upgrade CLI & PubDevClient', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('pp_tools_up_test_');
      File(p.join(tempDir.path, 'pubspec.yaml')).writeAsStringSync('''
name: sample_pkg
dependencies:
  petitparser: ^7.3.0
''');
      File(p.join(tempDir.path, 'analysis_options.yaml')).writeAsStringSync('''
# Keep comment
plugins:
  petitparser_tools:
    version: ^0.1.0
    diagnostics:
      left_recursion: error
''');
    });

    tearDown(() {
      tempDir.deleteSync(recursive: true);
    });

    test('upgrades version constraint from fetcher while preserving comments & diagnostics', () async {
      final out = StringBuffer();
      final err = StringBuffer();

      // Dry-run prints diff without mutating file.
      final dryCode = await runPetitParserToolsWithOverrides(
        ['upgrade', '--dry-run', '--path', tempDir.path],
        output: CliOutput(out: out, err: err),
        latestReleaseFetcher: (pkg, {includePrerelease = false}) async =>
            PubPackageRelease(
              packageName: pkg,
              version: '0.2.3',
              sdkConstraint: '^3.14.0',
            ),
      );
      check(dryCode).equals(0);
      check(out.toString()).contains('+    version: ^0.2.3');
      final optionsFile = File(p.join(tempDir.path, 'analysis_options.yaml'));
      check(optionsFile.readAsStringSync()).contains('version: ^0.1.0');

      // Actual upgrade writes updated constraint and keeps diagnostics.
      final out2 = StringBuffer();
      final code = await runPetitParserToolsWithOverrides(
        ['upgrade', '--path', tempDir.path],
        output: CliOutput(out: out2, err: err),
        latestReleaseFetcher: (pkg, {includePrerelease = false}) async =>
            PubPackageRelease(
              packageName: pkg,
              version: '0.2.3',
              sdkConstraint: '^3.14.0',
            ),
      );
      check(code).equals(0);
      check(out2.toString()).contains('^0.1.0 -> ^0.2.3');
      final updated = optionsFile.readAsStringSync();
      check(updated).contains('# Keep comment');
      final insp = OptionsPatcher.inspectPlugin(updated);
      check(insp.versionConstraint).equals('^0.2.3');
      check(insp.diagnostics['left_recursion']).equals('error');
    });

    test(
      'supports --to offline override and handles lookup failure cleanly',
      () async {
        final out = StringBuffer();
        final err = StringBuffer();
        check(
          await runPetitParserTools([
            'upgrade',
            '--to',
            '0.4.0',
            '--path',
            tempDir.path,
          ], output: CliOutput(out: out, err: err)),
        ).equals(0);
        final insp = OptionsPatcher.inspectPlugin(
          File(p.join(tempDir.path, 'analysis_options.yaml'))
              .readAsStringSync(),
        );
        check(insp.versionConstraint).equals('^0.4.0');

        // Simulated pub.dev 404 returns exit code 1 with actionable message.
        final err404 = StringBuffer();
        final failCode = await runPetitParserToolsWithOverrides(
          ['upgrade', '--path', tempDir.path],
          output: CliOutput(out: StringBuffer(), err: err404),
          latestReleaseFetcher: (pkg, {includePrerelease = false}) async =>
              throw const PubDevLookupException(
                "Package 'petitparser_tools' was not found (HTTP 404).",
                statusCode: 404,
              ),
        );
        check(failCode).equals(1);
        check(err404.toString()).contains('404');
      },
    );

    test('PubDevClient queries HTTP server, skips retracted & prerelease by default', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);

      server.listen((request) {
        if (request.uri.path == '/api/packages/petitparser_tools') {
          request.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            ..write(
              jsonEncode({
                'name': 'petitparser_tools',
                'latest': {'version': '0.2.0'},
                'versions': [
                  {
                    'version': '0.1.0',
                    'pubspec': {
                      'environment': {'sdk': '^3.14.0'},
                    },
                  },
                  {
                    'version': '0.2.0',
                    'pubspec': {
                      'environment': {'sdk': '^3.14.0'},
                    },
                  },
                  {
                    'version': '0.2.1',
                    'retracted': true,
                    'pubspec': {
                      'environment': {'sdk': '^3.14.0'},
                    },
                  },
                  {
                    'version': '0.3.0-dev.1',
                    'pubspec': {
                      'environment': {'sdk': '^3.14.0'},
                    },
                  },
                ],
              }),
            );
        } else {
          request.response.statusCode = HttpStatus.notFound;
        }
        request.response.close();
      });

      final baseUri = Uri.parse('http://127.0.0.1:${server.port}/api/packages');
      final stable = await PubDevClient.fetchLatestRelease(
        'petitparser_tools',
        apiBaseUri: baseUri,
      );
      check(stable.version).equals('0.2.0');
      check(stable.caretConstraint).equals('^0.2.0');
      check(stable.sdkConstraint).equals('^3.14.0');

      final pre = await PubDevClient.fetchLatestRelease(
        'petitparser_tools',
        apiBaseUri: baseUri,
        includePrerelease: true,
      );
      check(pre.version).equals('0.3.0-dev.1');

      await check(
        PubDevClient.fetchLatestRelease('missing_pkg', apiBaseUri: baseUri),
      ).throws<PubDevLookupException>();
    });

    test('PubDevClient.parsePackageResponse follows SemVer 2.0.0 prerelease, '
        'build-metadata, and retraction rules', () {
      // Chronological pub.dev ordering: stable 0.2.0 must beat 0.2.0-dev.*,
      // and numeric prerelease 0.2.0-dev.10 must beat 0.2.0-dev.2 and .1.
      final mixedStableAndPre = jsonEncode({
        'name': 'petitparser_tools',
        'latest': {'version': '0.2.0'},
        'versions': [
          {'version': '0.1.0'},
          {'version': '0.2.0-dev.1'},
          {'version': '0.2.0-dev.2'},
          {'version': '0.2.0-dev.10'},
          {'version': '0.2.0'},
        ],
      });
      check(
        PubDevClient.parsePackageResponse(
          'petitparser_tools',
          mixedStableAndPre,
          includePrerelease: true,
        ).version,
      ).equals('0.2.0');

      final prereleaseOnly = jsonEncode({
        'name': 'petitparser_tools',
        'latest': {'version': '0.2.0-dev.10'},
        'versions': [
          {'version': '0.2.0-dev.1'},
          {'version': '0.2.0-dev.2'},
          {'version': '0.2.0-dev.10'},
        ],
      });
      check(
        PubDevClient.parsePackageResponse(
          'petitparser_tools',
          prereleaseOnly,
          includePrerelease: true,
        ).version,
      ).equals('0.2.0-dev.10');

      // Without --prerelease, prerelease-only package must NOT leak `latest`.
      check(
            () => PubDevClient.parsePackageResponse(
              'petitparser_tools',
              prereleaseOnly,
            ),
          )
          .throws<PubDevLookupException>()
          .has('message', (e) => e.message)
          .contains('--prerelease');

      // All-retracted package must NOT leak retracted `latest`.
      final allRetracted = jsonEncode({
        'name': 'petitparser_tools',
        'latest': {'version': '0.1.0', 'retracted': true},
        'versions': [
          {'version': '0.1.0', 'retracted': true},
        ],
      });
      check(
        () => PubDevClient.parsePackageResponse(
          'petitparser_tools',
          allRetracted,
        ),
      ).throws<PubDevLookupException>();

      // Stable version with hyphenated +build metadata is NOT a prerelease.
      final buildMeta = jsonEncode({
        'name': 'petitparser_tools',
        'versions': [
          {'version': '1.0.0+build-1'},
        ],
      });
      check(
        PubDevClient.parsePackageResponse(
          'petitparser_tools',
          buildMeta,
        ).version,
      ).equals('1.0.0+build-1');

      // Malformed JSON and unexpected top-level shape throw cleanly.
      check(
        () => PubDevClient.parsePackageResponse('petitparser_tools', '{bad'),
      ).throws<PubDevLookupException>();
      check(() => PubDevClient.parsePackageResponse('petitparser_tools', '[]'))
          .throws<PubDevLookupException>();
      check(() => PubDevClient.parsePackageResponse('petitparser_tools', '{}'))
          .throws<PubDevLookupException>();

      // Fallback to `latest` when `versions` is absent (stable and prerelease).
      check(
        PubDevClient.parsePackageResponse(
          'petitparser_tools',
          jsonEncode({
            'latest': {'version': '1.2.3'},
          }),
        ).version,
      ).equals('1.2.3');
      check(
            () => PubDevClient.parsePackageResponse(
              'petitparser_tools',
              jsonEncode({
                'latest': {'version': '1.2.3-beta.1'},
              }),
            ),
          )
          .throws<PubDevLookupException>()
          .has('message', (e) => e.message)
          .contains('--prerelease');

      // normalizeTargetConstraint wraps plain SemVer and preserves ranges.
      check(PubDevClient.normalizeTargetConstraint('0.2.0')).equals('^0.2.0');
      check(PubDevClient.normalizeTargetConstraint('>=0.2.0 <1.0.0'))
          .equals('>=0.2.0 <1.0.0');
      check(() => PubDevClient.normalizeTargetConstraint('   '))
          .throws<FormatException>();
    });

    test('PubDevClient handles HTTP 500 error cleanly', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      server.listen((request) {
        request.response
          ..statusCode = HttpStatus.internalServerError
          ..close();
      });

      final baseUri = Uri.parse('http://127.0.0.1:${server.port}/api/packages');
      await check(
        PubDevClient.fetchLatestRelease(
          'petitparser_tools',
          apiBaseUri: baseUri,
        ),
      ).throws<PubDevLookupException>();
    });

    test('OptionsPatcher handles recommended preset and clearAll across '
        'existing map/comment configurations', () {
      // 1. enablePlugin(recommended: true) on an existing path-sourced plugin
      // without diagnostics adds all recommended lint rules.
      const pathOnly = '''
plugins:
  petitparser_tools:
    path: ../petitparser_tools
''';
      final recFromPath = OptionsPatcher.enablePlugin(
        pathOnly,
        recommended: true,
      );
      check(recFromPath.changed).isTrue;
      check(recFromPath.updatedContent).contains('diagnostics:');
      check(recFromPath.updatedContent)
          .contains('avoid_single_char_string: true');

      // 2. enablePlugin(recommended: true) on an existing map with inner
      // comments preserves comments while appending missing recommended rules.
      const mapWithComments = '''
plugins:
  petitparser_tools:
    version: ^0.1.0
    diagnostics:
      # keep this comment
      duplicate_parser: true
''';
      final recWithComments = OptionsPatcher.enablePlugin(
        mapWithComments,
        recommended: true,
      );
      check(recWithComments.changed).isTrue;
      check(recWithComments.updatedContent).contains('# keep this comment');
      check(recWithComments.updatedContent).contains('duplicate_parser: true');
      check(recWithComments.updatedContent)
          .contains('prefer_typed_sequence: true');

      // Re-running recommended when all rules are already present is a no-op.
      final recIdempotent = OptionsPatcher.enablePlugin(
        recWithComments.updatedContent,
        recommended: true,
      );
      check(recIdempotent.changed).isFalse;

      // 3. configureDiagnostics(clearAll: true) on unconfigured file enables
      // plugin; on map with path source removes diagnostics cleanly.
      final initOnClear = OptionsPatcher.configureDiagnostics(
        '',
        const {},
        clearAll: true,
      );
      check(initOnClear.changed).isTrue;
      check(initOnClear.updatedContent).contains('petitparser_tools: ^0.2.0');

      final clearedPath = OptionsPatcher.configureDiagnostics(
        recFromPath.updatedContent,
        const {},
        clearAll: true,
      );
      check(clearedPath.changed).isTrue;
      check(clearedPath.updatedContent.contains('diagnostics:')).isFalse;

      // 4. configureDiagnostics with inner comments removes a key without
      // dropping sibling comments.
      final removedCommented = OptionsPatcher.configureDiagnostics(
        mapWithComments,
        {'duplicate_parser': null, 'nested_choice': true},
      );
      check(removedCommented.changed).isTrue;
      check(removedCommented.updatedContent).contains('# keep this comment');
      check(removedCommented.updatedContent).contains('nested_choice: true');
      check(removedCommented.updatedContent.contains('duplicate_parser:'))
          .isFalse;

      // 5. configureDiagnostics with empty updates on an already-configured
      // file is a no-op.
      final noOp = OptionsPatcher.configureDiagnostics(
        'plugins:\n  petitparser_tools: ^0.1.0\n',
        const {},
      );
      check(noOp.changed).isFalse;
    });
  });
}
