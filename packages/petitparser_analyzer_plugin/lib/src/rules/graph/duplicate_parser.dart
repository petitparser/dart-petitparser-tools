import 'package:analyzer/error/error.dart';
import 'package:petitparser_static_analysis/petitparser_static_analysis.dart';

import 'graph_rule_base.dart';

/// Detects structurally identical parser instances built multiple times in the
/// same grammar (accelerated via bucketed `O(N)` grouping; opt-in).
class DuplicateParserRule extends PetitParserGraphRule {
  static const LintCode code = LintCode(
    'duplicate_parser',
    '{0}',
    correctionMessage:
        'Extract and reuse a shared production or parser instance.',
  );

  DuplicateParserRule()
    : super(
        name: 'duplicate_parser',
        description:
            'Detects structurally identical parser instances built multiple '
            'times in the same grammar.',
      );

  @override
  LintCode get diagnosticCode => code;

  @override
  GraphIssueKind get issueKind => GraphIssueKind.duplicateParser;
}
