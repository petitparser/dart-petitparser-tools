import 'package:analyzer/error/error.dart';
import 'package:petitparser_static_analysis/petitparser_static_analysis.dart';

import 'graph_rule_base.dart';

/// Detects non-private, non-`@override` production methods in a concrete
/// `GrammarDefinition` that are never reachable from `start()`.
class UnusedProductionRule extends PetitParserGraphRule {
  static const LintCode code = LintCode(
    'unused_production',
    '{0}',
    correctionMessage:
        "Reference this production from 'start()' or remove the unused method.",
    severity: DiagnosticSeverity.WARNING,
  );

  UnusedProductionRule()
    : super(
        name: 'unused_production',
        description:
            'Detects production methods in a concrete GrammarDefinition that '
            'are never reachable from start().',
      );

  @override
  LintCode get diagnosticCode => code;

  @override
  GraphIssueKind get issueKind => GraphIssueKind.unusedProduction;
}
