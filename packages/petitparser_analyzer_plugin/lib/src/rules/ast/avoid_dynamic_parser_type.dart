import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/analysis_rule/rule_visitor_registry.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:analyzer/error/error.dart';
import 'package:petitparser_static_analysis/petitparser_static_analysis.dart';

import 'petitparser_rule.dart';

/// Flags raw `Parser` or `Parser<dynamic>` return types on `GrammarDefinition`
/// production methods where a concrete type improves static safety.
class AvoidDynamicParserTypeRule extends PetitParserAnalysisRule {
  static const LintCode code = LintCode(
    'avoid_dynamic_parser_type',
    "Avoid raw 'Parser' or 'Parser<dynamic>' return types on grammar "
        'productions.',
    correctionMessage:
        'Specify a concrete Parser<T> type argument (such as Parser<String> or '
        'Parser<Object?>).',
  );

  AvoidDynamicParserTypeRule()
    : super(
        name: 'avoid_dynamic_parser_type',
        description:
            'Flags raw Parser or Parser<dynamic> return types on '
            'GrammarDefinition and mixin production methods.',
      );

  @override
  LintCode get diagnosticCode => code;

  @override
  void registerPetitParserNodeProcessors(
    RuleVisitorRegistry registry,
    RuleContext context,
  ) {
    registry.addMethodDeclaration(this, _Visitor(this));
  }
}

class _Visitor extends SimpleAstVisitor<void> {
  _Visitor(this.rule);

  final AvoidDynamicParserTypeRule rule;

  @override
  void visitMethodDeclaration(MethodDeclaration node) {
    if (node.isStatic || node.isGetter || node.isSetter || node.isOperator) {
      return;
    }
    final methodElement = node.declaredFragment?.element;
    if (methodElement == null) return;
    if (methodElement.name == 'build' || methodElement.name == 'buildFrom') {
      return;
    }

    final enclosing = methodElement.enclosingElement;
    if (enclosing is! InterfaceElement) return;
    if (!PetitParserTypeChecker.isGrammarDefinitionSubtype(enclosing)) return;

    final resultType = PetitParserTypeChecker.parserResultType(
      methodElement.returnType,
    );
    if (resultType is! DynamicType) return;

    final returnTypeNode = node.returnType;
    if (returnTypeNode != null) {
      rule.reportAtNode(returnTypeNode);
    } else {
      rule.reportAtToken(node.name);
    }
  }
}
