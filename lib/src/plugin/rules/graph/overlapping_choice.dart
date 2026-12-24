import 'package:analyzer/error/error.dart';

import '../../../static_analysis/static_analysis.dart';
import 'graph_rule_base.dart';

/// Detects inline `SequentialParser` choice branches sharing an identical
/// leading prefix (common-prefix factoring opportunity; opt-in).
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
            'Detects inline SequentialParser choice branches sharing an '
            'identical leading prefix.',
      );

  @override
  LintCode get diagnosticCode => code;

  @override
  GraphIssueKind get issueKind => GraphIssueKind.overlappingChoice;
}
