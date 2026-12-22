import 'package:analyzer/error/error.dart';
import 'package:petitparser_static_analysis/petitparser_static_analysis.dart';

import 'graph_rule_base.dart';

/// Detects a `ChoiceParser` directly containing another `ChoiceParser` with a
/// compatible `failureJoiner`.
class NestedChoiceRule extends PetitParserGraphRule {
  static const LintCode code = LintCode(
    'nested_choice',
    '{0}',
    correctionMessage:
        'Flatten the inner choice alternatives into the enclosing choice.',
  );

  NestedChoiceRule()
    : super(
        name: 'nested_choice',
        description:
            'Detects nested ChoiceParsers with compatible failureJoiners that '
            'add avoidable dispatch overhead.',
      );

  @override
  LintCode get diagnosticCode => code;

  @override
  GraphIssueKind get issueKind => GraphIssueKind.nestedChoice;
}
