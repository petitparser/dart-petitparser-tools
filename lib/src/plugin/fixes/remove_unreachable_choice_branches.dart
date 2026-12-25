import 'package:analysis_server_plugin/edit/dart/correction_producer.dart';
import 'package:analyzer_plugin/utilities/change_builder/change_builder_core.dart';
import 'package:analyzer_plugin/utilities/fixes/fixes.dart';
import 'package:analyzer_plugin/utilities/range_factory.dart';

import 'choice_ast_helpers.dart';
import 'fix_kinds.dart';

/// Quick fix removing dead choice branches after an earlier nullable branch.
class RemoveUnreachableChoiceBranches extends ResolvedCorrectionProducer {
  RemoveUnreachableChoiceBranches({required super.context});

  @override
  CorrectionApplicability get applicability =>
      CorrectionApplicability.acrossSingleFile;

  @override
  FixKind get fixKind => PetitParserFixKinds.removeUnreachableChoiceBranches;

  @override
  FixKind get multiFixKind =>
      PetitParserFixKinds.removeUnreachableChoiceBranchesMulti;

  @override
  Future<void> compute(ChangeBuilder builder) async {
    final diag = diagnostic;
    if (diag == null) return;
    final choice = ChoiceAstHelpers.findEnclosingChoice(node);
    if (choice == null || choice.branches.length < 2) return;

    // Locate the earlier nullable branch `i` from contextMessages, falling back
    // to the branch immediately before the reported dead branch.
    final deadIndex = ChoiceAstHelpers.branchIndexForSpan(
      choice,
      diag.offset,
      diag.length,
    );
    var nullableIndex = -1;
    for (final msg in diag.contextMessages) {
      if (msg.filePath != file) continue;
      final idx = ChoiceAstHelpers.branchIndexForSpan(
        choice,
        msg.offset,
        msg.length,
      );
      if (idx >= 0 && (deadIndex < 0 || idx < deadIndex)) {
        nullableIndex = idx;
        break;
      }
    }
    if (nullableIndex < 0) {
      if (deadIndex <= 0) return;
      nullableIndex = deadIndex - 1;
    }
    if (nullableIndex >= choice.branches.length - 1) return;

    final kept = choice.branches.sublist(0, nullableIndex + 1);
    switch (choice.kind) {
      case ChoiceSyntaxKind.listChoice:
        if (kept.length == 1) {
          final survivorText = ChoiceAstHelpers.parenthesizeIfNeededForParent(
            kept.single,
            utils.getNodeText(kept.single),
            choice.rootExpression.parent,
          );
          await builder.addDartFileEdit(file, (builder) {
            builder.addSimpleReplacement(
              range.node(choice.rootExpression),
              survivorText,
            );
          });
        } else {
          final lastKept = kept.last;
          final lastDead = choice.branches.last;
          await builder.addDartFileEdit(file, (builder) {
            builder.addDeletion(range.endEnd(lastKept, lastDead));
          });
        }
      case ChoiceSyntaxKind.pipeChain:
        final lastKept = kept.last;
        await builder.addDartFileEdit(file, (builder) {
          builder.addDeletion(range.endEnd(lastKept, choice.rootExpression));
        });
      case ChoiceSyntaxKind.orChain:
        final lastKept = kept.last;
        final keepEndNode = kept.length == 1
            ? lastKept
            : (lastKept.parent?.parent ?? lastKept);
        await builder.addDartFileEdit(file, (builder) {
          builder.addDeletion(range.endEnd(keepEndNode, choice.rootExpression));
        });
    }
  }
}
