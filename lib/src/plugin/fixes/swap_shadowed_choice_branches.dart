import 'package:analysis_server_plugin/edit/dart/correction_producer.dart';
import 'package:analyzer_plugin/utilities/change_builder/change_builder_core.dart';
import 'package:analyzer_plugin/utilities/fixes/fixes.dart';
import 'package:analyzer_plugin/utilities/range_factory.dart';

import 'choice_ast_helpers.dart';
import 'fix_kinds.dart';

/// Quick fix swapping a shadowed choice branch `j` with the earlier shadowing
/// branch `i`.
class SwapShadowedChoiceBranches extends ResolvedCorrectionProducer {
  SwapShadowedChoiceBranches({required super.context});

  @override
  CorrectionApplicability get applicability =>
      CorrectionApplicability.acrossSingleFile;

  @override
  FixKind get fixKind => PetitParserFixKinds.swapShadowedChoiceBranches;

  @override
  FixKind get multiFixKind =>
      PetitParserFixKinds.swapShadowedChoiceBranchesMulti;

  @override
  Future<void> compute(ChangeBuilder builder) async {
    final diag = diagnostic;
    if (diag == null) return;
    final choice = ChoiceAstHelpers.findEnclosingChoice(node);
    if (choice == null) return;

    final shadowedIndex = ChoiceAstHelpers.branchIndexForSpan(
      choice,
      diag.offset,
      diag.length,
    );
    if (shadowedIndex <= 0) return;

    // Locate the earlier shadowing branch `i` from the diagnostic's context
    // message (pointing directly at branch `i`).
    var shadowingIndex = -1;
    for (final msg in diag.contextMessages) {
      if (msg.filePath != file) continue;
      final idx = ChoiceAstHelpers.branchIndexForSpan(
        choice,
        msg.offset,
        msg.length,
      );
      if (idx >= 0 && idx < shadowedIndex) {
        shadowingIndex = idx;
        break;
      }
    }
    if (shadowingIndex < 0) return;

    final earlier = choice.branches[shadowingIndex];
    final later = choice.branches[shadowedIndex];
    final earlierText = ChoiceAstHelpers.formatBranchForSlot(
      earlier,
      utils.getNodeText(earlier),
      kind: choice.kind,
      targetSlotIndex: shadowedIndex,
    );
    final laterText = ChoiceAstHelpers.formatBranchForSlot(
      later,
      utils.getNodeText(later),
      kind: choice.kind,
      targetSlotIndex: shadowingIndex,
    );

    await builder.addDartFileEdit(file, (builder) {
      builder.addSimpleReplacement(range.node(earlier), laterText);
      builder.addSimpleReplacement(range.node(later), earlierText);
    });
  }
}
