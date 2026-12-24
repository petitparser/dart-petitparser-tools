import 'dart:io';

import 'package:analysis_server_plugin/registry.dart';
import 'package:analysis_server_plugin/src/correction/fix_generators.dart';
import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/dart/analysis/analysis_context_collection.dart';
import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/error/error.dart';
import 'package:analyzer/error/listener.dart';
import 'package:analyzer/file_system/physical_file_system.dart';
import 'package:analyzer/source/file_source.dart';
import 'package:analyzer/src/analysis_rule/rule_context.dart';
import 'package:analyzer/src/ignore_comments/ignore_info.dart';
import 'package:analyzer/src/lint/linter_visitor.dart';
import 'package:analyzer/src/lint/registry.dart';
import 'package:checks/checks.dart';
import 'package:path/path.dart' as p;
import 'package:petitparser_tools/src/cli/constants.dart';
import 'package:petitparser_tools/src/plugin/plugin.dart';
import 'package:test/test.dart';
import 'package:yaml/yaml.dart';

final class _CollectingPluginRegistry extends RegistryBase
    with RegistryMixin
    implements PluginRegistry {
  @override
  final Map<String, DiagnosticCode> codeMap = {};

  @override
  final Map<String, AbstractAnalysisRule> lintRules = {};

  @override
  final Map<String, AbstractAnalysisRule> warningRules = {};

  @override
  void registerFixForRule(DiagnosticCode code, ProducerGenerator generator) {}

  @override
  void registerAssist(ProducerGenerator generator) {}
}

void main() {
  test('analysis_options.yaml enables all recommended lint rules', () {
    final doc = loadYaml(File('analysis_options.yaml').readAsStringSync());
    check(doc).isA<YamlMap>();
    final plugins = (doc as YamlMap)['plugins'];
    check(plugins).isA<YamlMap>();
    final pluginConfig = (plugins as YamlMap)['petitparser_tools'];
    check(pluginConfig).isA<YamlMap>();
    final diagnostics = (pluginConfig as YamlMap)['diagnostics'];
    check(diagnostics).isA<YamlMap>();
    final diagMap = diagnostics as YamlMap;

    final knownRuleCodes = {
      for (final rule in ToolConstants.allRules) rule.code,
    };
    final unknownCodes = diagMap.keys
        .cast<String>()
        .where((code) => !knownRuleCodes.contains(code))
        .toList();
    check(
      unknownCodes,
      because: 'analysis_options.yaml must not list unknown or removed rules',
    ).isEmpty;

    for (final rule in ToolConstants.recommendedLintRules) {
      check(
        diagMap[rule],
        because: 'recommended lint rule $rule must be enabled',
      ).equals(true);
    }
  });

  test(
    'repository PetitParser code passes all warning and recommended lint rules',
    () async {
      final registry = _CollectingPluginRegistry();
      PetitParserPlugin().register(registry);

      final recommendedNames = ToolConstants.recommendedLintRules.toSet();
      final missingLintRules = recommendedNames.difference(
        registry.lintRules.keys.toSet(),
      );
      check(
        missingLintRules,
        because: 'all recommended lint rules must be registered in the plugin',
      ).isEmpty;

      final activeRules = <AbstractAnalysisRule>[
        ...registry.warningRules.values,
        for (final name in ToolConstants.recommendedLintRules)
          registry.lintRules[name.toLowerCase()]!,
      ];

      final rootDir = p.normalize(p.absolute(Directory.current.path));
      final targetFiles = <String>[];
      for (final subdir in const ['lib', 'example']) {
        final dir = Directory(p.join(rootDir, subdir));
        if (!dir.existsSync()) continue;
        for (final entity in dir.listSync(recursive: true)) {
          if (entity is! File || !entity.path.endsWith('.dart')) continue;
          final contents = entity.readAsStringSync();
          if (contents.contains('package:petitparser')) {
            targetFiles.add(p.normalize(p.absolute(entity.path)));
          }
        }
      }
      targetFiles.sort();
      check(targetFiles).isNotEmpty;

      final resourceProvider = PhysicalResourceProvider.INSTANCE;
      final collection = AnalysisContextCollection(
        includedPaths: [rootDir],
        resourceProvider: resourceProvider,
      );

      final violations = <String>[];
      try {
        for (final filePath in targetFiles) {
          final context = collection.contextFor(filePath);
          final session = context.currentSession;
          final result = await session.getResolvedUnit(filePath);
          if (result is! ResolvedUnitResult) continue;

          final file = resourceProvider.getFile(filePath);
          final listener = RecordingDiagnosticListener();
          final reporter = DiagnosticReporter(listener, FileSource(file));
          final unit = RuleContextUnit(
            file: file,
            content: result.content,
            diagnosticReporter: reporter,
            unit: result.unit,
          );
          final workspacePackage = context.contextRoot.workspace.findPackageFor(
            filePath,
          );
          final ruleContext = RuleContextWithResolvedResults(
            [unit],
            unit,
            result.typeProvider,
            result.typeSystem,
            workspacePackage,
          )..currentUnit = unit;

          final visitorRegistry = RuleVisitorRegistryImpl(enableTiming: false);
          for (final rule in activeRules) {
            rule.reporter = reporter;
            rule.registerNodeProcessors(visitorRegistry, ruleContext);
          }

          final visitor = AnalysisRuleVisitor(
            visitorRegistry,
            shouldPropagateExceptions: true,
          );
          result.unit.accept(visitor);
          visitor.afterLibrary();

          final ignoreInfo = IgnoreInfo.forDart(result.unit, result.content);
          final relativePath = p.relative(filePath, from: rootDir);
          for (final diagnostic in listener.diagnostics) {
            if (ignoreInfo.ignored(diagnostic)) continue;
            final location = result.lineInfo.getLocation(diagnostic.offset);
            violations.add(
              '$relativePath:${location.lineNumber}:${location.columnNumber} '
              '• ${diagnostic.message} '
              '• ${diagnostic.diagnosticCode.lowerCaseName}',
            );
          }
        }
      } finally {
        await collection.dispose();
      }

      if (violations.isNotEmpty) {
        violations.sort();
        fail(
          'Found ${violations.length} PetitParser lint violation(s):\n'
          '${violations.join('\n')}',
        );
      }
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
