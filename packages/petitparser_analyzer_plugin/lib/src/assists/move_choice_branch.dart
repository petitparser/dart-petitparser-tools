import 'package:analysis_server_plugin/edit/dart/correction_producer.dart';
import 'package:analyzer_plugin/utilities/assist/assist.dart';
import 'package:analyzer_plugin/utilities/change_builder/change_builder_core.dart';
import 'package:analyzer_plugin/utilities/range_factory.dart';
import 'package:petitparser_static_analysis/petitparser_static_analysis.dart';

import '../fixes/choice_ast_helpers.dart';
import 'assist_kinds.dart';

abstract class _MoveChoiceBranchBase extends ResolvedCorrectionProducer {
  _MoveChoiceBranchBase({required super.context});

  /// `-1` to move up (earlier), `+1` to move down (later).
  int get delta;

  @override
  CorrectionApplicability get applicability =>
      CorrectionApplicability.singleLocation;

  @override
  Future<void> compute(ChangeBuilder builder) async {
    if (!PetitParserTypeChecker.usesPetitParser(libraryElement2)) return;

    final choice = ChoiceAstHelpers.findEnclosingChoice(node);
    if (choice == null || choice.branches.length < 2) return;

    final index = ChoiceAstHelpers.branchIndexAtOffset(choice, selectionOffset);
    if (index < 0) return;

    final neighborIndex = index + delta;
    if (neighborIndex < 0 || neighborIndex >= choice.branches.length) return;

    final currentBranch = choice.branches[index];
    final neighborBranch = choice.branches[neighborIndex];
    final currentText = ChoiceAstHelpers.formatBranchForSlot(
      currentBranch,
      utils.getNodeText(currentBranch),
      kind: choice.kind,
      targetSlotIndex: neighborIndex,
    );
    final neighborText = ChoiceAstHelpers.formatBranchForSlot(
      neighborBranch,
      utils.getNodeText(neighborBranch),
      kind: choice.kind,
      targetSlotIndex: index,
    );

    await builder.addDartFileEdit(file, (builder) {
      builder.addSimpleReplacement(range.node(currentBranch), neighborText);
      builder.addSimpleReplacement(range.node(neighborBranch), currentText);
    });
  }
}

/// Quick assist moving the selected choice branch earlier (`index - 1`) in
/// `[...].toChoiceParser()`, `a | b`, or `a.or(b)`.
class MoveChoiceBranchUpAssist extends _MoveChoiceBranchBase {
  MoveChoiceBranchUpAssist({required super.context});

  @override
  int get delta => -1;

  @override
  AssistKind get assistKind => PetitParserAssistKinds.moveChoiceBranchUp;
}

/// Quick assist moving the selected choice branch later (`index + 1`) in
/// `[...].toChoiceParser()`, `a | b`, or `a.or(b)`.
class MoveChoiceBranchDownAssist extends _MoveChoiceBranchBase {
  MoveChoiceBranchDownAssist({required super.context});

  @override
  int get delta => 1;

  @override
  AssistKind get assistKind => PetitParserAssistKinds.moveChoiceBranchDown;
}
