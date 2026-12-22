import 'package:analyzer/error/error.dart';
import 'package:petitparser_static_analysis/petitparser_static_analysis.dart';

import 'graph_rule_base.dart';

/// Detects `.optional()` or `.optionalWith(...)` wrapping an already-nullable
/// parser.
class UnreachableOptionalRule extends PetitParserGraphRule {
  static const LintCode code = LintCode(
    'unreachable_optional',
    '{0}',
    correctionMessage:
        'Remove the redundant `.optional()` / `.optionalWith(...)` wrapper.',
    severity: DiagnosticSeverity.WARNING,
  );

  UnreachableOptionalRule()
    : super(
        name: 'unreachable_optional',
        description:
            'Detects .optional() or .optionalWith() wrapping an '
            'already-nullable parser.',
      );

  @override
  LintCode get diagnosticCode => code;

  @override
  GraphIssueKind get issueKind => GraphIssueKind.unreachableOptional;
}
