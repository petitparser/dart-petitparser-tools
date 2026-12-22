import 'package:analyzer/error/error.dart';
import 'package:petitparser_static_analysis/petitparser_static_analysis.dart';

import 'graph_rule_base.dart';

/// Detects duplicate identical branches inside the same ordered choice.
class RepeatedChoiceRule extends PetitParserGraphRule {
  static const LintCode code = LintCode(
    'repeated_choice',
    '{0}',
    correctionMessage: 'Remove the duplicate choice branch.',
    severity: DiagnosticSeverity.WARNING,
  );

  RepeatedChoiceRule()
    : super(
        name: 'repeated_choice',
        description:
            'Detects identical branches inside the same ChoiceParser where '
            'the later branch can never succeed.',
      );

  @override
  LintCode get diagnosticCode => code;

  @override
  GraphIssueKind get issueKind => GraphIssueKind.repeatedChoice;
}
