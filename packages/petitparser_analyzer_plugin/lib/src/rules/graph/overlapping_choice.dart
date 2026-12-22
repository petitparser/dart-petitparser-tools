import 'package:analyzer/error/error.dart';
import 'package:petitparser_static_analysis/petitparser_static_analysis.dart';

import 'graph_rule_base.dart';

/// Detects choice branches sharing identical FIRST sets (common-prefix
/// factoring opportunity; opt-in).
class OverlappingChoiceRule extends PetitParserGraphRule {
  static const LintCode code = LintCode(
    'overlapping_choice',
    '{0}',
    correctionMessage:
        'Factor out the common prefix shared by these choice branches.',
  );

  OverlappingChoiceRule()
    : super(
        name: 'overlapping_choice',
        description:
            'Detects choice branches with identical FIRST sets that indicate '
            'a common-prefix factoring opportunity.',
      );

  @override
  LintCode get diagnosticCode => code;

  @override
  GraphIssueKind get issueKind => GraphIssueKind.overlappingChoice;
}
