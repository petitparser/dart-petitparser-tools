import 'package:analyzer/error/error.dart';
import 'package:petitparser_static_analysis/petitparser_static_analysis.dart';

import 'graph_rule_base.dart';

/// Detects `seqN(char('a'), string('bc'), ...).flatten(message: '...')` that
/// can collapse into a single `string('abc', message: '...')`.
class MergeStringSequenceRule extends PetitParserGraphRule {
  static const LintCode code = LintCode(
    'merge_string_sequence',
    '{0}',
    correctionMessage: "Collapse the flattened sequence into 'string(...)'.",
  );

  MergeStringSequenceRule()
    : super(
        name: 'merge_string_sequence',
        description:
            'Detects flattened literal character/string sequences that can '
            'collapse into a single string() parser.',
      );

  @override
  LintCode get diagnosticCode => code;

  @override
  GraphIssueKind get issueKind => GraphIssueKind.mergeStringSequence;
}
