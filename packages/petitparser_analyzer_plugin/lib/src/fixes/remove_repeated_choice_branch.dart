import 'package:analysis_server_plugin/edit/dart/correction_producer.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer_plugin/utilities/change_builder/change_builder_core.dart';
import 'package:analyzer_plugin/utilities/fixes/fixes.dart';
import 'package:analyzer_plugin/utilities/range_factory.dart';

import 'choice_ast_helpers.dart';
import 'fix_kinds.dart';

/// Quick fix removing a duplicate choice branch `j` (skipped when
/// `failureJoiner == selectFarthestJoined` since duplicate branches can still
/// contribute error messages there).
class RemoveRepeatedChoiceBranch extends ResolvedCorrectionProducer {
  RemoveRepeatedChoiceBranch({required super.context});

  @override
  CorrectionApplicability get applicability =>
      CorrectionApplicability.acrossSingleFile;

  @override
  FixKind get fixKind => PetitParserFixKinds.removeRepeatedChoiceBranch;

  @override
  FixKind get multiFixKind =>
      PetitParserFixKinds.removeRepeatedChoiceBranchMulti;

  @override
  Future<void> compute(ChangeBuilder builder) async {
    final diag = diagnostic;
    if (diag == null) return;
    final choice = ChoiceAstHelpers.findEnclosingChoice(node);
    if (choice == null || choice.usesSelectFarthestJoined) return;

    final dupIndex = ChoiceAstHelpers.branchIndexForSpan(
      choice,
      diag.offset,
      diag.length,
    );
    if (dupIndex < 0 || choice.branches.length < 2) return;

    switch (choice.kind) {
      case ChoiceSyntaxKind.listChoice:
        final list = choice.listLiteral!;
        final element = choice.branches[dupIndex];
        if (choice.branches.length == 2) {
          final survivor = choice.branches[dupIndex == 0 ? 1 : 0];
          final survivorText = ChoiceAstHelpers.parenthesizeIfNeededForParent(
            survivor,
            utils.getNodeText(survivor),
            choice.rootExpression.parent,
          );
          await builder.addDartFileEdit(file, (builder) {
            builder.addSimpleReplacement(
              range.node(choice.rootExpression),
              survivorText,
            );
          });
        } else {
          await builder.addDartFileEdit(file, (builder) {
            builder.addDeletion(range.nodeInList(list.elements, element));
          });
        }
      case ChoiceSyntaxKind.pipeChain:
        final dupExpr = choice.branches[dupIndex];
        final binary = dupExpr.parent;
        if (binary is BinaryExpression) {
          // Delete only the `| dupExpr` (or `dupExpr | `) slice so multiple
          // duplicates in the same chain never produce overlapping edits under
          // `acrossSingleFile`.
          final deletionRange = binary.rightOperand == dupExpr
              ? range.endEnd(binary.leftOperand, dupExpr)
              : range.startStart(dupExpr, binary.rightOperand);
          await builder.addDartFileEdit(file, (builder) {
            builder.addDeletion(deletionRange);
          });
        }
      case ChoiceSyntaxKind.orChain:
        final dupExpr = choice.branches[dupIndex];
        final call = dupExpr.parent?.parent;
        if (dupIndex > 0 &&
            call is MethodInvocation &&
            call.methodName.name == 'or' &&
            call.realTarget != null) {
          // Delete only `.or(dupExpr)` so multiple duplicates in the same
          // `.or(...)` chain never overlap under `acrossSingleFile`.
          await builder.addDartFileEdit(file, (builder) {
            builder.addDeletion(range.endEnd(call.realTarget!, call));
          });
        } else {
          final remaining = [
            for (var i = 0; i < choice.branches.length; i++)
              if (i != dupIndex) choice.branches[i],
          ];
          final replacement = remaining.length == 1
              ? ChoiceAstHelpers.parenthesizeIfNeededForParent(
                  remaining.single,
                  utils.getNodeText(remaining.single),
                  choice.rootExpression.parent,
                )
              : [
                  for (var i = 0; i < remaining.length; i++)
                    ChoiceAstHelpers.formatBranchForSlot(
                      remaining[i],
                      utils.getNodeText(remaining[i]),
                      kind: ChoiceSyntaxKind.orChain,
                      targetSlotIndex: i,
                    ),
                ].reduce((a, b) => '$a.or($b)');
          await builder.addDartFileEdit(file, (builder) {
            builder.addSimpleReplacement(
              range.node(choice.rootExpression),
              replacement,
            );
          });
        }
    }
  }
}
