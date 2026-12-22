import 'package:analyzer/error/error.dart';
import 'package:petitparser_static_analysis/petitparser_static_analysis.dart';

import 'graph_rule_base.dart';

/// Detects `.and()` over a nullable parser (always succeeds) or `.not()` over
/// a nullable parser (always fails).
class NullableLookaheadRule extends PetitParserGraphRule {
  static const LintCode code = LintCode(
    'nullable_lookahead',
    '{0}',
    correctionMessage:
        'Ensure the lookahead target cannot match empty input, or remove the '
        'redundant lookahead.',
    severity: DiagnosticSeverity.WARNING,
  );

  NullableLookaheadRule()
    : super(
        name: 'nullable_lookahead',
        description:
            'Detects positive lookahead (.and()) or negative lookahead '
            '(.not()) wrapping a nullable parser.',
      );

  @override
  LintCode get diagnosticCode => code;

  @override
  GraphIssueKind get issueKind => GraphIssueKind.nullableLookahead;
}
