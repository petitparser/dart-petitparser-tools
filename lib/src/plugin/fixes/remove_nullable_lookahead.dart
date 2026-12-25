import 'package:analysis_server_plugin/edit/dart/correction_producer.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer_plugin/utilities/change_builder/change_builder_core.dart';
import 'package:analyzer_plugin/utilities/fixes/fixes.dart';
import 'package:analyzer_plugin/utilities/range_factory.dart';

import '../../static_analysis/static_analysis.dart';
import 'choice_ast_helpers.dart';
import 'fix_kinds.dart';

/// Quick fix removing an always-succeeding `.and()` lookahead over a nullable
/// parser.
///
/// Only offered for `.and()` (not `.not()`, since `.not()` on a nullable
/// parser always fails and cannot simply be deleted).
class RemoveNullableLookahead extends ResolvedCorrectionProducer {
  RemoveNullableLookahead({required super.context});

  @override
  CorrectionApplicability get applicability =>
      CorrectionApplicability.acrossSingleFile;

  @override
  FixKind get fixKind => PetitParserFixKinds.removeNullableLookahead;

  @override
  FixKind get multiFixKind => PetitParserFixKinds.removeNullableLookaheadMulti;

  @override
  Future<void> compute(ChangeBuilder builder) async {
    final invocation = _findAndInvocation(node);
    if (invocation == null) return;

    // 1. Inside `a & b.and()` or `b.and() & a` -> keep the other operand unless
    //    the sequence's list result is consumed by `.pick`/`.permute`/
    //    `.castList`/`.map` (where dropping an element breaks types or indices).
    final parent = invocation.parent;
    if (parent is BinaryExpression &&
        parent.operator.type == TokenType.AMPERSAND &&
        PetitParserTypeChecker.isParserType(parent.staticType) &&
        !_sequenceResultConsumed(parent)) {
      final other = parent.leftOperand == invocation
          ? parent.rightOperand
          : parent.leftOperand;
      final otherText = ChoiceAstHelpers.parenthesizeIfNeededForParent(
        other,
        utils.getNodeText(other),
        parent.parent,
      );
      await builder.addDartFileEdit(file, (builder) {
        builder.addSimpleReplacement(range.node(parent), otherText);
      });
      return;
    }

    // 2. Inside `[a, b.and()].toSequenceParser()` with >= 2 elements -> remove
    //    the element cleanly unless the sequence's list result is consumed.
    if (parent is ListLiteral &&
        parent.elements.length >= 2 &&
        parent.parent is MethodInvocation &&
        (parent.parent as MethodInvocation).methodName.name ==
            'toSequenceParser' &&
        !_sequenceResultConsumed(parent.parent as MethodInvocation)) {
      await builder.addDartFileEdit(file, (builder) {
        builder.addDeletion(range.nodeInList(parent.elements, invocation));
      });
      return;
    }

    // 3. Standalone / return / choice branch / index-sensitive sequence ->
    //    replace with `epsilon()`.
    final prefix = PetitParserTypeChecker.importPrefixFor(
      unitResult.libraryFragment,
      'epsilon',
    );
    final prefixDot = prefix == null ? '' : '$prefix.';
    await builder.addDartFileEdit(file, (builder) {
      builder.addSimpleReplacement(
        range.node(invocation),
        '${prefixDot}epsilon()',
      );
    });
  }

  /// Returns `true` if [seqExpr]'s enclosing consumer depends on the element
  /// count or `List` result type of [seqExpr] (e.g. `.pick(0)`, `.permute(...)`,
  /// `.castList()`, `.map(...)`).
  static bool _sequenceResultConsumed(Expression seqExpr) {
    final lifted = ChoiceAstHelpers.liftOutOfParentheses(seqExpr);
    final consumer = lifted.parent;
    if (consumer is MethodInvocation && consumer.realTarget == lifted) {
      const listConsumers = {'pick', 'permute', 'castList', 'map', 'where'};
      if (listConsumers.contains(consumer.methodName.name)) {
        return true;
      }
    }
    return false;
  }

  MethodInvocation? _findAndInvocation(AstNode start) {
    AstNode? current = start;
    while (current != null) {
      if (current is MethodInvocation &&
          current.methodName.name == 'and' &&
          current.argumentList.arguments.isEmpty &&
          current.realTarget != null &&
          PetitParserTypeChecker.isParserType(current.realTarget!.staticType)) {
        return current;
      }
      current = current.parent;
    }
    return null;
  }
}
