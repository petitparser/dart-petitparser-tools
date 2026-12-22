import 'package:analyzer/error/error.dart';
import 'package:petitparser_static_analysis/petitparser_static_analysis.dart';

import 'graph_rule_base.dart';

/// Detects dead choice branches appearing after an earlier nullable branch.
class UnreachableChoiceRule extends PetitParserGraphRule {
  static const LintCode code = LintCode(
    'unreachable_choice',
    '{0}',
    correctionMessage:
        'Remove the unreachable branch or move the nullable branch to the end '
        'of the choice.',
    severity: DiagnosticSeverity.WARNING,
  );

  UnreachableChoiceRule()
    : super(
        name: 'unreachable_choice',
        description:
            'Detects choice branches placed after a nullable alternative that '
            'can never be reached.',
      );

  @override
  LintCode get diagnosticCode => code;

  @override
  GraphIssueKind get issueKind => GraphIssueKind.unreachableChoice;
}
