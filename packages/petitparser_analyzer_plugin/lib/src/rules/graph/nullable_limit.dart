import 'package:analyzer/error/error.dart';
import 'package:petitparser_static_analysis/petitparser_static_analysis.dart';

import 'graph_rule_base.dart';

/// Detects `starLazy`/`plusLazy`/`repeatLazy`/`starGreedy`/`plusGreedy`/
/// `repeatGreedy` calls whose `limit` parser can match empty input.
class NullableLimitRule extends PetitParserGraphRule {
  static const LintCode code = LintCode(
    'nullable_limit',
    '{0}',
    correctionMessage:
        'Use a non-nullable limit parser that consumes at least one character '
        'or matches a specific terminator (such as `endOfInput()`).',
    severity: DiagnosticSeverity.WARNING,
  );

  NullableLimitRule()
    : super(
        name: 'nullable_limit',
        description:
            'Detects lazy or greedy limited repeaters whose limit parser is '
            'nullable and matches immediately.',
      );

  @override
  LintCode get diagnosticCode => code;

  @override
  GraphIssueKind get issueKind => GraphIssueKind.nullableLimit;
}
