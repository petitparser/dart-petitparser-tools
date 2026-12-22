import 'package:analyzer/error/error.dart';
import 'package:petitparser_static_analysis/petitparser_static_analysis.dart';

import 'graph_rule_base.dart';

/// Detects `.flatten()` without a custom `message:` wrapping a parser that
/// already returns the matched `String`.
class UnnecessaryFlattenRule extends PetitParserGraphRule {
  static const LintCode code = LintCode(
    'unnecessary_flatten',
    '{0}',
    correctionMessage: "Remove the redundant '.flatten()' call.",
  );

  UnnecessaryFlattenRule()
    : super(
        name: 'unnecessary_flatten',
        description:
            'Detects .flatten() without a custom message wrapping a parser '
            'that already returns the accepted input string.',
      );

  @override
  LintCode get diagnosticCode => code;

  @override
  GraphIssueKind get issueKind => GraphIssueKind.unnecessaryFlatten;
}
