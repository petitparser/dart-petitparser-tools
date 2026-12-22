import 'package:analysis_server_plugin/edit/dart/correction_producer.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer_plugin/utilities/change_builder/change_builder_core.dart';
import 'package:analyzer_plugin/utilities/fixes/fixes.dart';
import 'package:analyzer_plugin/utilities/range_factory.dart';

import 'choice_ast_helpers.dart';
import 'fix_kinds.dart';

/// Quick fix flattening an inner nested choice (`[b, c].toChoiceParser()` or
/// `(b | c)`) into its compatible enclosing choice.
class FlattenNestedChoice extends ResolvedCorrectionProducer {
  FlattenNestedChoice({required super.context});

  @override
  CorrectionApplicability get applicability =>
      CorrectionApplicability.acrossSingleFile;

  @override
  FixKind get fixKind => PetitParserFixKinds.flattenNestedChoice;

  @override
  FixKind get multiFixKind => PetitParserFixKinds.flattenNestedChoiceMulti;

  @override
  Future<void> compute(ChangeBuilder builder) async {
    final diag = diagnostic;
    if (diag == null) return;

    // Locate the inner choice at the diagnostic span and lift through any
    // wrapping parentheses so we replace the exact branch node in the parent
    // choice (preventing invalid `(a, b)` records in lists or no-op fixes).
    final rawInner = _findInnerChoiceExpression(node, diag.offset, diag.length);
    if (rawInner == null) return;
    final innerChoice = ChoiceAstHelpers.parseChoice(rawInner);
    if (innerChoice == null) return;
    final innerBranch = ChoiceAstHelpers.liftOutOfParentheses(rawInner);

    // Find the enclosing parent choice (must strictly enclose `innerBranch`).
    final outerChoice = ChoiceAstHelpers.findStrictParentChoice(innerBranch);
    if (outerChoice == null) return;
    if (!outerChoice.branches.contains(innerBranch)) return;

    // Verify compatible failureJoiner texts (already verified by the rule,
    // double-checked defensively here).
    final outerJoiner = outerChoice.failureJoinerArg == null
        ? null
        : utils.getNodeText(outerChoice.failureJoinerArg!);
    final innerJoiner = innerChoice.failureJoinerArg == null
        ? null
        : utils.getNodeText(innerChoice.failureJoinerArg!);
    if (outerJoiner != innerJoiner) return;

    final innerBranchTexts = [
      for (final b in innerChoice.branches) utils.getNodeText(b),
    ];

    switch (outerChoice.kind) {
      case ChoiceSyntaxKind.listChoice:
        await builder.addDartFileEdit(file, (builder) {
          builder.addSimpleReplacement(
            range.node(innerBranch),
            innerBranchTexts.join(', '),
          );
        });
      case ChoiceSyntaxKind.pipeChain:
        final formatted = [
          for (var i = 0; i < innerChoice.branches.length; i++)
            ChoiceAstHelpers.formatBranchForSlot(
              innerChoice.branches[i],
              innerBranchTexts[i],
              kind: ChoiceSyntaxKind.pipeChain,
              targetSlotIndex: i,
            ),
        ];
        await builder.addDartFileEdit(file, (builder) {
          builder.addSimpleReplacement(
            range.node(innerBranch),
            formatted.join(' | '),
          );
        });
      case ChoiceSyntaxKind.orChain:
        final joinerSuffix = outerJoiner == null
            ? ''
            : ', failureJoiner: $outerJoiner';
        final parentCall = innerBranch.parent?.parent;
        if (parentCall is MethodInvocation &&
            parentCall.methodName.name == 'or' &&
            parentCall.realTarget != innerBranch) {
          // Edit only this `.or(innerBranch)` call so multiple nested choices
          // in the same `.or(...)` chain never produce overlapping edits under
          // `acrossSingleFile`.
          final rest = innerBranchTexts
              .skip(1)
              .map((b) => '.or($b$joinerSuffix)')
              .join();
          await builder.addDartFileEdit(file, (builder) {
            builder.addSimpleReplacement(
              range.startEnd(innerBranch, parentCall),
              '${innerBranchTexts.first}$joinerSuffix)$rest',
            );
          });
        } else {
          // `innerBranch` is the receiver at slot 0 of the `.or(...)` chain.
          final firstFormatted = ChoiceAstHelpers.formatBranchForSlot(
            innerChoice.branches.first,
            innerBranchTexts.first,
            kind: ChoiceSyntaxKind.orChain,
            targetSlotIndex: 0,
          );
          final rest = innerBranchTexts
              .skip(1)
              .map((b) => '.or($b$joinerSuffix)')
              .join();
          await builder.addDartFileEdit(file, (builder) {
            builder.addSimpleReplacement(
              range.node(innerBranch),
              '$firstFormatted$rest',
            );
          });
        }
    }
  }

  Expression? _findInnerChoiceExpression(
    AstNode start,
    int offset,
    int length,
  ) {
    final end = offset + length;
    AstNode? current = start;
    Expression? best;
    while (current != null) {
      if (current is Expression) {
        if (current.offset == offset &&
            current.end == end &&
            ChoiceAstHelpers.parseChoice(current) != null) {
          return current;
        }
        if (best == null &&
            current.offset >= offset &&
            current.end <= end &&
            ChoiceAstHelpers.parseChoice(current) != null) {
          best = current;
        }
      }
      current = current.parent;
    }
    return best;
  }
}
