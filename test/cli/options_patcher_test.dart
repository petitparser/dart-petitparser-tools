import 'dart:io';

import 'package:checks/checks.dart';
import 'package:path/path.dart' as p;
import 'package:petitparser_tools/petitparser_tools.dart';
import 'package:petitparser_tools/src/cli/options_patcher.dart';
import 'package:test/test.dart';
import 'package:yaml/yaml.dart';

void main() {
  group('OptionsPatcher.enablePlugin', () {
    test('creates minimal file when missing or empty', () {
      final result = OptionsPatcher.enablePlugin(null);
      check(result.changed).isTrue;
      check(result.alreadyConfigured).isFalse;
      check(result.warnings).isEmpty;
      check(result.updatedContent)
          .equals('plugins:\n  petitparser_tools: ^0.1.0\n');
    });

    test('preserves comments, scalar include, and linter rules verbatim', () {
      const original = '''
# Project analysis options
include: package:flutter_lints/flutter.yaml

# Custom linter rules
linter:
  rules:
    - prefer_single_quotes
''';
      final result = OptionsPatcher.enablePlugin(original);
      check(result.changed).isTrue;
      check(result.updatedContent).contains('# Project analysis options');
      check(result.updatedContent).contains('# Custom linter rules');
      check(result.updatedContent)
          .contains('include: package:flutter_lints/flutter.yaml');
      final doc = loadYaml(result.updatedContent) as YamlMap;
      check((doc['plugins'] as YamlMap)['petitparser_tools']).equals('^0.1.0');
    });

    test('preserves Dart 3.6+ list-form include', () {
      const original = '''
include:
  - package:lints/recommended.yaml
  - other_options.yaml
''';
      final result = OptionsPatcher.enablePlugin(original);
      check(result.changed).isTrue;
      final doc = loadYaml(result.updatedContent) as YamlMap;
      check(doc['include']).isA<YamlList>().length.equals(2);
      check((doc['plugins'] as YamlMap)['petitparser_tools']).equals('^0.1.0');
    });

    test(
      'replaces bare empty plugins: null scalar without duplicating key',
      () {
        const original = '''
include: package:lints/recommended.yaml

# Plugins section
plugins:
''';
        final result = OptionsPatcher.enablePlugin(original);
        check(result.changed).isTrue;
        final doc = loadYaml(result.updatedContent) as YamlMap;
        check((doc['plugins'] as YamlMap)['petitparser_tools'])
            .equals('^0.1.0');
        check(
          RegExp(
            r'^plugins:',
            multiLine: true,
          ).allMatches(result.updatedContent).length,
        ).equals(1);
      },
    );

    test('inserts alongside sibling plugins and dependency_overrides', () {
      const original = '''
plugins:
  other_plugin: ^1.0.0
  dependency_overrides:
    meta: ^1.16.0
''';
      final result = OptionsPatcher.enablePlugin(original);
      check(result.changed).isTrue;
      final doc = loadYaml(result.updatedContent) as YamlMap;
      final plugins = doc['plugins'] as YamlMap;
      check(plugins['other_plugin']).equals('^1.0.0');
      check(plugins['petitparser_tools']).equals('^0.1.0');
      check(plugins['dependency_overrides']).isA<YamlMap>();
    });

    test(
      'warns on legacy analyzer: plugins: and still adds top-level plugins:',
      () {
        const original = '''
analyzer:
  plugins:
    - legacy_plugin
''';
        final result = OptionsPatcher.enablePlugin(original);
        check(result.changed).isTrue;
        check(result.warnings).length.equals(1);
        check(result.warnings.first).contains('analyzer: plugins:');
        final doc = loadYaml(result.updatedContent) as YamlMap;
        check((doc['plugins'] as YamlMap)['petitparser_tools'])
            .equals('^0.1.0');
      },
    );

    test('warns when an included local file already declares the plugin', () {
      final tempDir = Directory.systemTemp.createTempSync('pp_include_test_');
      try {
        File(p.join(tempDir.path, 'shared.yaml')).writeAsStringSync('''
plugins:
  petitparser_tools: ^0.1.0
''');
        const rootOptions = 'include: shared.yaml\n';
        final result = OptionsPatcher.enablePlugin(
          rootOptions,
          baseDir: tempDir,
        );
        check(result.warnings).length.equals(1);
        check(result.warnings.first).contains('shared.yaml');
      } finally {
        tempDir.deleteSync(recursive: true);
      }
    });

    test('is idempotent when already configured and supports --recommended upgrade', () {
      final first = OptionsPatcher.enablePlugin(null);
      final second = OptionsPatcher.enablePlugin(first.updatedContent);
      check(second.changed).isFalse;
      check(second.alreadyConfigured).isTrue;

      final upgraded = OptionsPatcher.enablePlugin(
        first.updatedContent,
        recommended: true,
      );
      check(upgraded.changed).isTrue;
      final doc = loadYaml(upgraded.updatedContent) as YamlMap;
      final pluginMap =
          (doc['plugins'] as YamlMap)['petitparser_tools'] as YamlMap;
      check(pluginMap['version']).equals('^0.1.0');
      final diagnostics = pluginMap['diagnostics'] as YamlMap;
      final expectedSorted = [...ToolConstants.recommendedLintRules]..sort();
      check(ToolConstants.recommendedLintRules).deepEquals(expectedSorted);
      check(ToolConstants.recommendedLintRules).deepEquals(
        ToolConstants.lintRules
            .where((r) => r.recommended)
            .map((r) => r.code)
            .toList(),
      );
      check(diagnostics.keys.cast<String>().toList())
          .deepEquals(expectedSorted);
      for (final rule in ToolConstants.recommendedLintRules) {
        check(diagnostics[rule]).equals(true);
      }
      final warningCodes = ToolConstants.warningRules
          .map((r) => r.code)
          .toList();
      check(warningCodes).deepEquals([...warningCodes]..sort());
      final lintCodes = ToolConstants.lintRules.map((r) => r.code).toList();
      check(lintCodes).deepEquals([...lintCodes]..sort());
      check(ToolConstants.criticalWarningRules)
          .deepEquals([...ToolConstants.criticalWarningRules]..sort());

      final merged = OptionsPatcher.configureDiagnostics(
        'plugins:\n  petitparser_tools:\n    version: ^0.1.0\n    diagnostics:\n      unused_result: true\n      character_repeater: true\n',
        {'prefer_typed_map': true, 'avoid_dynamic_parser_type': true},
      );
      final mergedDoc = loadYaml(merged.updatedContent) as YamlMap;
      final mergedDiag =
          ((mergedDoc['plugins'] as YamlMap)['petitparser_tools']
                  as YamlMap)['diagnostics']
              as YamlMap;
      check(mergedDiag.keys.cast<String>().toList()).deepEquals([
        'avoid_dynamic_parser_type',
        'character_repeater',
        'prefer_typed_map',
        'unused_result',
      ]);

      final freshRecommended = OptionsPatcher.enablePlugin(
        null,
        recommended: true,
      );
      final freshDoc = loadYaml(freshRecommended.updatedContent) as YamlMap;
      final freshDiag =
          ((freshDoc['plugins'] as YamlMap)['petitparser_tools']
                  as YamlMap)['diagnostics']
              as YamlMap;
      check(freshDiag.keys.cast<String>().toList()).deepEquals(expectedSorted);
      for (final added in const [
        'prefer_typed_map',
        'prefer_to_choice_parser',
        'merge_string_sequence',
        'avoid_dynamic_parser_type',
        'unnecessary_flatten',
        'nested_choice',
        'unmerged_character_choice',
        'unused_result',
        'redundant_skip_or_trim',
      ]) {
        check(diagnostics[added]).equals(true);
      }
      for (final optInOnly in const [
        'unoptimized_flatten',
        'duplicate_parser',
        'overlapping_choice',
      ]) {
        check(diagnostics.containsKey(optInOnly)).isFalse;
      }
    });

    test('warns on existing source-less plugin override block', () {
      const original = '''
plugins:
  petitparser_tools:
    diagnostics:
      character_repeater: true
''';
      final result = OptionsPatcher.enablePlugin(original);
      check(result.changed).isFalse;
      check(result.alreadyConfigured).isTrue;
      check(result.warnings).length.equals(1);
      check(result.warnings.first).contains('missing a source');
    });
  });

  group('OptionsPatcher.removePlugin', () {
    test(
      'deletes entire plugins: key when sole entry (no bare null scalar)',
      () {
        const original = '''
include: package:lints/recommended.yaml

plugins:
  petitparser_tools: ^0.1.0
''';
        final result = OptionsPatcher.removePlugin(original);
        check(result.changed).isTrue;
        check(result.updatedContent.contains('plugins:')).isFalse;
        final doc = loadYaml(result.updatedContent) as YamlMap;
        check(doc.containsKey('plugins')).isFalse;
        check(doc['include']).equals('package:lints/recommended.yaml');
      },
    );

    test(
      'preserves sibling plugins and dependency_overrides when removing',
      () {
        const original = '''
plugins:
  other_plugin: ^1.0.0
  petitparser_tools: ^0.1.0
  dependency_overrides:
    meta: ^1.16.0
''';
        final result = OptionsPatcher.removePlugin(original);
        check(result.changed).isTrue;
        final doc = loadYaml(result.updatedContent) as YamlMap;
        final plugins = doc['plugins'] as YamlMap;
        check(plugins.containsKey('petitparser_tools')).isFalse;
        check(plugins['other_plugin']).equals('^1.0.0');
        check(plugins['dependency_overrides']).isA<YamlMap>();
      },
    );

    test('returns empty string when plugins was the only top-level key', () {
      const original = 'plugins:\n  petitparser_tools: ^0.1.0\n';
      final result = OptionsPatcher.removePlugin(original);
      check(result.changed).isTrue;
      check(result.updatedContent).equals('');
    });
  });

  group('OptionsPatcher.addIncludeToNested', () {
    test('upgrades scalar include to list syntax preserving comments', () {
      const original = '''
# Member options
include: package:flutter_lints/flutter.yaml
''';
      final result = OptionsPatcher.addIncludeToNested(
        original,
        '../../analysis_options.yaml',
      );
      check(result.changed).isTrue;
      check(result.updatedContent).contains('# Member options');
      final doc = loadYaml(result.updatedContent) as YamlMap;
      check((doc['include'] as YamlList).cast<String>()).deepEquals([
        '../../analysis_options.yaml',
        'package:flutter_lints/flutter.yaml',
      ]);

      // Idempotent second call.
      final again = OptionsPatcher.addIncludeToNested(
        result.updatedContent,
        '../../analysis_options.yaml',
      );
      check(again.changed).isFalse;
    });

    test('preserves comments in comment-only nested analysis_options.yaml', () {
      const original = '# Custom test options\n';
      final result = OptionsPatcher.addIncludeToNested(
        original,
        '../../analysis_options.yaml',
      );
      check(result.changed).isTrue;
      check(result.updatedContent).contains('# Custom test options');
      final doc = loadYaml(result.updatedContent) as YamlMap;
      check(doc['include']).equals('../../analysis_options.yaml');
    });
  });
}
