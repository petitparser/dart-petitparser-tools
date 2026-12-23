import 'package:analyzer/error/error.dart';

import '../../../static_analysis/static_analysis.dart';
import 'graph_rule_base.dart';

/// Detects non-private, non-`@override` parser methods in a concrete
/// `GrammarDefinition` that are never reachable from `start()`.
class UnusedParserRule extends PetitParserGraphRule {
  static const LintCode code = LintCode(
    'unused_parser',
    '{0}',
    correctionMessage:
        "Reference this parser from 'start()' or remove the unused method.",
    severity: DiagnosticSeverity.WARNING,
  );

  UnusedParserRule()
    : super(
        name: 'unused_parser',
        description:
            'Detects parser methods in a concrete GrammarDefinition that '
            'are never reachable from start().',
      );

  @override
  LintCode get diagnosticCode => code;

  @override
  GraphIssueKind get issueKind => GraphIssueKind.unusedParser;
}
