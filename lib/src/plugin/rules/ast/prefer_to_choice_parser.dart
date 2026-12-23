import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/analysis_rule/rule_visitor_registry.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/error/error.dart';

import '../../../static_analysis/static_analysis.dart';
import 'petitparser_rule.dart';

/// Recommends `[p1, p2, ...].toChoiceParser()` over chained `|` operators.
class PreferToChoiceParserRule extends PetitParserAnalysisRule {
  static const LintCode code = LintCode(
    'prefer_to_choice_parser',
    "Prefer '[...].toChoiceParser()' over chained '|' operators.",
    correctionMessage: "Replace with '[...].toChoiceParser()'.",
  );

  PreferToChoiceParserRule()
    : super(
        name: 'prefer_to_choice_parser',
        description:
            "Prefer '[p1, p2, ...].toChoiceParser()' over chained '|' "
            'operators.',
      );

  @override
  LintCode get diagnosticCode => code;

  @override
  void registerPetitParserNodeProcessors(
    RuleVisitorRegistry registry,
    RuleContext context,
  ) {
    registry.addBinaryExpression(this, _Visitor(this));
  }
}

class _Visitor extends SimpleAstVisitor<void> {
  _Visitor(this.rule);

  final PreferToChoiceParserRule rule;

  @override
  void visitBinaryExpression(BinaryExpression node) {
    if (!_isParserPipe(node)) return;
    final parent = node.parent;
    if (parent is BinaryExpression && _isParserPipe(parent)) return;
    rule.reportAtNode(node);
  }

  static bool _isParserPipe(BinaryExpression expr) =>
      expr.operator.type == TokenType.BAR &&
      PetitParserTypeChecker.isPetitParserMethod(expr.element, name: '|');
}
