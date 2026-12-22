import 'package:analyzer/error/error.dart';
import 'package:petitparser_static_analysis/petitparser_static_analysis.dart';

import 'graph_rule_base.dart';

/// Detects `ResolvableParser` / `undefined()` placeholders left un-resolved in
/// standalone parser graphs outside `GrammarDefinition.build()`.
class UnnecessaryResolvableRule extends PetitParserGraphRule {
  static const LintCode code = LintCode(
    'unnecessary_resolvable',
    '{0}',
    correctionMessage:
        'Wrap the built parser with `resolve(...)` to eliminate runtime '
        'indirection.',
    severity: DiagnosticSeverity.WARNING,
  );

  UnnecessaryResolvableRule()
    : super(
        name: 'unnecessary_resolvable',
        description:
            'Detects resolvable parsers (undefined()/settable()/refN) left '
            'unresolved in standalone parser graphs.',
      );

  @override
  LintCode get diagnosticCode => code;

  @override
  GraphIssueKind get issueKind => GraphIssueKind.unnecessaryResolvable;
}
