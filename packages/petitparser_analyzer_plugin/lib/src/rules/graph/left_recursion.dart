import 'package:analyzer/error/error.dart';
import 'package:petitparser_static_analysis/petitparser_static_analysis.dart';

import 'graph_rule_base.dart';

/// Detects direct or indirect left-recursive parser cycles that consume no
/// input (guaranteed stack overflow at runtime).
class LeftRecursionRule extends PetitParserGraphRule {
  static const LintCode code = LintCode(
    'left_recursion',
    '{0}',
    correctionMessage:
        'Eliminate left recursion by factoring out the common prefix or using '
        'iteration / ExpressionBuilder.',
    severity: DiagnosticSeverity.WARNING,
  );

  LeftRecursionRule()
    : super(
        name: 'left_recursion',
        description:
            'Detects direct or indirect left recursion cycles that consume no '
            'input and cause a stack overflow at runtime.',
      );

  @override
  LintCode get diagnosticCode => code;

  @override
  GraphIssueKind get issueKind => GraphIssueKind.leftRecursion;
}
