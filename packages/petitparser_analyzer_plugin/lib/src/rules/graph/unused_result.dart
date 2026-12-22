import 'package:analyzer/error/error.dart';
import 'package:petitparser_static_analysis/petitparser_static_analysis.dart';

import 'graph_rule_base.dart';

/// Detects `.flatten()`, `.trim()`, `.skip()`, `.not()`, or `.constant()`
/// discarding inner result-producing parsers (`.map`, `.where`, `.pick`,
/// `.permute`, `.token`, `.cast`, `.flatten`) where `!hasSideEffects`.
class UnusedResultRule extends PetitParserGraphRule {
  static const LintCode code = LintCode(
    'unused_result',
    '{0}',
    correctionMessage:
        'Remove the inner result transformation or avoid discarding its '
        'output.',
  );

  UnusedResultRule()
    : super(
        name: 'unused_result',
        description:
            'Detects discarding parsers (.flatten, .trim, .skip, .not, '
            '.constant) throwing away inner result-producing parsers.',
      );

  @override
  LintCode get diagnosticCode => code;

  @override
  GraphIssueKind get issueKind => GraphIssueKind.unusedResult;
}
