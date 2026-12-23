import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/analysis_rule/rule_visitor_registry.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/error/error.dart';

import '../../../static_analysis/static_analysis.dart';
import 'petitparser_rule.dart';

/// Recommends strongly typed `seq2`..`seq9` over `[a, b, ...].toSequenceParser()`
/// and `a & b & ...` chains.
class PreferTypedSequenceRule extends PetitParserAnalysisRule {
  static const LintCode code = LintCode(
    'prefer_typed_sequence',
    "Prefer strongly typed '{0}(...)' over untyped sequence combinators.",
    correctionMessage: "Replace with '{0}(...)'.",
  );

  PreferTypedSequenceRule()
    : super(
        name: 'prefer_typed_sequence',
        description:
            'Prefer typed seq2..seq9 records over untyped list-based '
            ".toSequenceParser() and '&' chains.",
      );

  @override
  LintCode get diagnosticCode => code;

  @override
  void registerPetitParserNodeProcessors(
    RuleVisitorRegistry registry,
    RuleContext context,
  ) {
    final visitor = _Visitor(this);
    registry
      ..addMethodInvocation(this, visitor)
      ..addBinaryExpression(this, visitor);
  }
}

class _Visitor extends SimpleAstVisitor<void> {
  _Visitor(this.rule);

  final PreferTypedSequenceRule rule;

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (!PetitParserTypeChecker.isPetitParserMethod(
      node.methodName.element,
      name: 'toSequenceParser',
      enclosingName: 'SequenceIterableExtension',
    )) {
      return;
    }

    final target = node.realTarget;
    if (target == null) return;
    final list = PetitParserTypeChecker.unwrapParentheses(target);
    if (list is! ListLiteral) return;
    if (!list.elements.every((e) => e is Expression)) return;

    final length = list.elements.length;
    if (length < 2 || length > 9) return;
    rule.reportAtNode(node, arguments: ['seq$length']);
  }

  @override
  void visitBinaryExpression(BinaryExpression node) {
    if (!_isParserAmpersand(node)) return;
    final parent = node.parent;
    if (parent is BinaryExpression && _isParserAmpersand(parent)) return;

    final operands = <Expression>[];
    _collectAmpersandOperands(node, operands);
    if (operands.length < 2 || operands.length > 9) return;
    rule.reportAtNode(node, arguments: ['seq${operands.length}']);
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
