import 'package:analyzer/error/error.dart';
import 'package:petitparser_static_analysis/petitparser_static_analysis.dart';

import 'graph_rule_base.dart';

/// Detects ordered-choice branches shadowed by an earlier more general or
/// prefix branch (e.g. `string('=') | string('==')`, `letter() | char('a')`).
class ShadowedChoiceRule extends PetitParserGraphRule {
  static const LintCode code = LintCode(
    'shadowed_choice',
    '{0}',
    correctionMessage: 'Place the more specific choice branch first.',
    severity: DiagnosticSeverity.WARNING,
  );

  ShadowedChoiceRule()
    : super(
        name: 'shadowed_choice',
        description:
            'Detects choice branches that are subsumed by an earlier branch '
            'and can never match.',
      );

  @override
  LintCode get diagnosticCode => code;

  @override
  GraphIssueKind get issueKind => GraphIssueKind.shadowedChoice;
}
