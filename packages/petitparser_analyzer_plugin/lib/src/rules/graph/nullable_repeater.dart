import 'package:analyzer/error/error.dart';
import 'package:petitparser_static_analysis/petitparser_static_analysis.dart';

import 'graph_rule_base.dart';

/// Detects repeating or trimming parsers over nullable delegates that cause an
/// infinite loop when parsing.
class NullableRepeaterRule extends PetitParserGraphRule {
  static const LintCode code = LintCode(
    'nullable_repeater',
    '{0}',
    correctionMessage:
        'Ensure the repeated parser (or separator/trimmer) consumes at least '
        'one character on every match.',
    severity: DiagnosticSeverity.WARNING,
  );

  NullableRepeaterRule()
    : super(
        name: 'nullable_repeater',
        description:
            'Detects repeaters (star/plus/repeat), separated repeaters with '
            'nullable separators, and trimmers that can match empty input and '
            'cause an infinite loop.',
      );

  @override
  LintCode get diagnosticCode => code;

  @override
  GraphIssueKind get issueKind => GraphIssueKind.nullableRepeater;
}
