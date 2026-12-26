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
    // RepeatedChoiceLinterRule always emits `i < j` with `primarySpan` at `j >= 1`.
    if (dupIndex < 1 || choice.branches.length < 2) return;

    switch (choice.kind) {
      case ChoiceSyntaxKind.listChoice:
        final list = choice.listLiteral!;
        final element = choice.branches[dupIndex];
        if (choice.branches.length == 2) {
          final survivor = choice.branches.first;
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
        if (binary is BinaryExpression && binary.rightOperand == dupExpr) {
          // Delete only `| dupExpr` so multiple duplicates in the same chain
          // never produce overlapping edits under `acrossSingleFile`.
          await builder.addDartFileEdit(file, (builder) {
            builder.addDeletion(range.endEnd(binary.leftOperand, dupExpr));
          });
        }
      case ChoiceSyntaxKind.orChain:
        final dupExpr = choice.branches[dupIndex];
        final call = dupExpr.parent?.parent;
        if (call is MethodInvocation &&
            call.methodName.name == 'or' &&
            call.realTarget != null) {
          // Delete only `.or(dupExpr)` so multiple duplicates in the same
          // `.or(...)` chain never overlap under `acrossSingleFile`.
          await builder.addDartFileEdit(file, (builder) {
            builder.addDeletion(range.endEnd(call.realTarget!, call));
          });
        }
    }
  }
}
