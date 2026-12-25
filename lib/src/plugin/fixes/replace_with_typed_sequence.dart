import 'package:analysis_server_plugin/edit/dart/correction_producer.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer_plugin/utilities/change_builder/change_builder_core.dart';
import 'package:analyzer_plugin/utilities/fixes/fixes.dart';
import 'package:analyzer_plugin/utilities/range_factory.dart';

import '../../static_analysis/static_analysis.dart';
import '../assists/sequence_map_upgrade.dart';
import 'fix_kinds.dart';

/// Quick fix replacing `[a, b, ...].toSequenceParser()` or `a & b & ...` with
/// `seqN(a, b, ...)`.
class ReplaceWithTypedSequence extends ResolvedCorrectionProducer {
  ReplaceWithTypedSequence({required super.context});

  String _seqName = 'seq2';

  @override
  CorrectionApplicability get applicability =>
      CorrectionApplicability.acrossSingleFile;

  @override
  FixKind get fixKind => PetitParserFixKinds.replaceWithTypedSequence;

  @override
  FixKind get multiFixKind => PetitParserFixKinds.replaceWithTypedSequenceMulti;

  @override
  List<String> get fixArguments => [_seqName];

  @override
  Future<void> compute(ChangeBuilder builder) async {
    Expression? targetExpr;
    List<Expression>? elements;

    final invocation = node is MethodInvocation
        ? node as MethodInvocation
        : node.thisOrAncestorOfType<MethodInvocation>();
    if (invocation != null &&
        PetitParserTypeChecker.isPetitParserMethod(
          invocation.methodName.element,
          name: 'toSequenceParser',
          enclosingName: 'SequenceIterableExtension',
        )) {
      final target = invocation.realTarget;
      if (target != null) {
        final list = PetitParserTypeChecker.unwrapParentheses(target);
        if (list is ListLiteral &&
            list.elements.every((e) => e is Expression)) {
          targetExpr = invocation;
          elements = list.elements.cast<Expression>().toList();
        }
      }
    }

    if (targetExpr == null || elements == null) {
      final binary = _findTopmostAmpersand(node);
      if (binary == null) return;
      final operands = <Expression>[];
      _collectAmpersandOperands(binary, operands);
      targetExpr = binary;
      elements = operands;
    }

    if (elements.length < 2 || elements.length > 9) return;

    _seqName = 'seq${elements.length}';
    final prefix = PetitParserTypeChecker.importPrefixFor(
      unitResult.libraryFragment,
      _seqName,
    );
    final qualifiedSeq = prefix == null ? _seqName : '$prefix.$_seqName';
    final argsText = elements.map(utils.getNodeText).join(', ');
    final mapUpgrade = tryBuildSequenceMapUpgrade(
      sequenceExpression: targetExpr,
      arity: elements.length,
      getNodeText: utils.getNodeText,
    );

    final AstNode replaceNode;
    if (mapUpgrade != null) {
      replaceNode = mapUpgrade.mapInvocation;
    } else if (targetExpr is BinaryExpression &&
        targetExpr.parent is ParenthesizedExpression) {
      replaceNode = targetExpr.parent!;
    } else {
      replaceNode = targetExpr;
    }

    await builder.addDartFileEdit(file, (builder) {
      if (mapUpgrade != null) {
        builder.addSimpleReplacement(
          range.node(replaceNode),
          '$qualifiedSeq($argsText)${mapUpgrade.mapCallSuffix}',
        );
      } else {
        builder.addSimpleReplacement(
          range.node(replaceNode),
          '$qualifiedSeq($argsText)',
        );
      }
    });
  }

  static BinaryExpression? _findTopmostAmpersand(AstNode node) {
    BinaryExpression? found;
    AstNode? current = node;
    while (current != null) {
      if (current is BinaryExpression && _isParserAmpersand(current)) {
        found = current;
      } else if (found != null) {
        break;
      }
      if (current is Statement || current is Declaration) break;
      current = current.parent;
    }
    return found;
  }

  static bool _isParserAmpersand(BinaryExpression expr) =>
      expr.operator.type == TokenType.AMPERSAND &&
      PetitParserTypeChecker.isPetitParserMethod(expr.element, name: '&');

  static void _collectAmpersandOperands(
    Expression expr,
    List<Expression> output,
  ) {
    if (expr is BinaryExpression && _isParserAmpersand(expr)) {
      _collectAmpersandOperands(expr.leftOperand, output);
      _collectAmpersandOperands(expr.rightOperand, output);
    } else {
      output.add(expr);
    }
  }
}
