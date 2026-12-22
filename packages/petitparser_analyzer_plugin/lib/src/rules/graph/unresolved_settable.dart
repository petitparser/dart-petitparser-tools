import 'package:analyzer/error/error.dart';
import 'package:petitparser_static_analysis/petitparser_static_analysis.dart';

import 'graph_rule_base.dart';

/// Detects `undefined()` parsers whose `.set(...)` was never called.
class UnresolvedSettableRule extends PetitParserGraphRule {
  static const LintCode code = LintCode(
    'unresolved_settable',
    '{0}',
    correctionMessage:
        'Call `.set(...)` on the `undefined()` parser before using or '
        'resolving it.',
    severity: DiagnosticSeverity.WARNING,
  );

  UnresolvedSettableRule()
    : super(
        name: 'unresolved_settable',
        description:
            'Detects undefined() placeholders whose set() method was never '
            'called and therefore always fail at runtime.',
      );

  @override
  LintCode get diagnosticCode => code;

  @override
  GraphIssueKind get issueKind => GraphIssueKind.unresolvedSettable;
}
