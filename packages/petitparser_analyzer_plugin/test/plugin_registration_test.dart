// ignore_for_file: implementation_imports

import 'package:analysis_server_plugin/src/correction/assist_generators.dart';
import 'package:analysis_server_plugin/src/correction/fix_generators.dart';
import 'package:analysis_server_plugin/src/registry.dart';
import 'package:analyzer/error/error.dart';
import 'package:checks/checks.dart';
import 'package:petitparser_analyzer_plugin/petitparser_analyzer_plugin.dart';
import 'package:test/test.dart';

void main() {
  tearDown(() {
    registeredFixGenerators.clearLintProducers();
    registeredFixGenerators.clearWarningProducers();
    registeredAssistGenerators.producerGenerators.clear();
  });

  test('PetitParserPlugin registers all Milestone 1 & 2 rules, fixes, and '
      'assists into PluginRegistryImpl', () {
    final registry = PluginRegistryImpl(plugin.name);
    plugin.register(registry);

    check(plugin.name).equals('petitparser_analyzer_plugin');
    check(registry.warningRules).length.equals(15);
    check(registry.lintRules).length.equals(7);
    check(registry.fixKinds).length.equals(7);
    check(registry.assistKinds).length.equals(19);

    // Every registered warning and lint code is present in codeMap and omits
    // the redundant `petitparser_` prefix (analysis_server_plugin namespaces
    // codes under `petitparser_analyzer_plugin/<rule>`).
    check(registry.codeMap).length.equals(22);
    for (final codeName in registry.codeMap.keys) {
      check(codeName.startsWith('petitparser_')).isFalse;
    }

    // Warning rules report WARNING severity; opt-in lint rules report INFO.
    for (final rule in registry.warningRules.values) {
      for (final code in rule.diagnosticCodes) {
        check(code.severity).equals(DiagnosticSeverity.WARNING);
      }
    }
    for (final rule in registry.lintRules.values) {
      for (final code in rule.diagnosticCodes) {
        check(code.severity).equals(DiagnosticSeverity.INFO);
      }
    }
  });
}
