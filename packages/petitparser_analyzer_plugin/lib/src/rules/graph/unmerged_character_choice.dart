import 'package:analyzer/error/error.dart';
import 'package:petitparser_static_analysis/petitparser_static_analysis.dart';

import 'graph_rule_base.dart';

/// Detects two or more adjacent `SingleCharacterParser` alternatives in a
/// choice that can be merged into a single character predicate (`anyOf` /
/// `pattern`).
class UnmergedCharacterChoiceRule extends PetitParserGraphRule {
  static const LintCode code = LintCode(
    'unmerged_character_choice',
    '{0}',
    correctionMessage:
        "Merge adjacent character alternatives into 'anyOf(...)' or "
        "'pattern(...)'.",
  );

  UnmergedCharacterChoiceRule()
    : super(
        name: 'unmerged_character_choice',
        description:
            'Detects adjacent SingleCharacterParser alternatives in a choice '
            'that can be combined into a single character predicate.',
      );

  @override
  LintCode get diagnosticCode => code;

  @override
  GraphIssueKind get issueKind => GraphIssueKind.unmergedCharacterChoice;
}
