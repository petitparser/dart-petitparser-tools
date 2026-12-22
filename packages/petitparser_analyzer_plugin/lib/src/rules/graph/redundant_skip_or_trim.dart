import 'package:analyzer/error/error.dart';
import 'package:petitparser_static_analysis/petitparser_static_analysis.dart';

import 'graph_rule_base.dart';

/// Detects `.skip()` with both `before` and `after` omitted/epsilon, or
/// doubly-nested `.trim()` with identical trimmers.
class RedundantSkipOrTrimRule extends PetitParserGraphRule {
  static const LintCode code = LintCode(
    'redundant_skip_or_trim',
    '{0}',
    correctionMessage: "Remove the redundant '.skip()' or outer '.trim()'.",
  );

  RedundantSkipOrTrimRule()
    : super(
        name: 'redundant_skip_or_trim',
        description:
            'Detects no-op .skip() calls and doubly-nested .trim() calls with '
            'identical trimmers.',
      );

  @override
  LintCode get diagnosticCode => code;

  @override
  GraphIssueKind get issueKind => GraphIssueKind.redundantSkipOrTrim;
}
