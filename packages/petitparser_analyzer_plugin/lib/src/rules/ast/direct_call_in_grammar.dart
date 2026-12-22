import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/analysis_rule/rule_visitor_registry.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/error/error.dart';
import 'package:petitparser_static_analysis/petitparser_static_analysis.dart';

import 'petitparser_rule.dart';

/// Detects direct calls to another production method inside a
/// `GrammarDefinition` subclass or `mixin ... on GrammarDefinition` instead of
/// using `ref0(...)`..`ref9(...)`.
class DirectCallInGrammarRule extends PetitParserAnalysisRule {
  static const LintCode code = LintCode(
    'direct_call_in_grammar',
    "Avoid calling production '{0}' directly inside a GrammarDefinition; "
        "use '{1}' instead.",
    correctionMessage: "Wrap the production call with '{1}'.",
    severity: DiagnosticSeverity.WARNING,
  );

  DirectCallInGrammarRule()
    : super(
        name: 'direct_call_in_grammar',
        description:
            'Detects direct calls to production methods inside '
            'GrammarDefinition subclasses or mixins instead of ref0..ref9.',
      );

  @override
  LintCode get diagnosticCode => code;

  @override
  void registerPetitParserNodeProcessors(
    RuleVisitorRegistry registry,
    RuleContext context,
  ) {
    registry.addMethodInvocation(this, _Visitor(this));
  }
}

class _Visitor extends SimpleAstVisitor<void> {
  _Visitor(this.rule);

  final DirectCallInGrammarRule rule;

  @override
  void visitMethodInvocation(MethodInvocation node) {
    // Allow explicit `super.foo()` overrides and calls on external receivers.
    final target = node.target;
    if (target != null && target is! ThisExpression) return;

    final calledElement = node.methodName.element;
    if (calledElement is! MethodElement) return;
    if (calledElement.isStatic) return;
    if (!PetitParserTypeChecker.isParserType(calledElement.returnType)) return;

    // Exclude GrammarDefinition's own build/buildFrom methods.
    final calledEnclosing = calledElement.enclosingElement;
    if (calledEnclosing is! InterfaceElement) return;
    if (PetitParserTypeChecker.isGrammarDefinitionClass(calledEnclosing) &&
        (calledElement.name == 'build' || calledElement.name == 'buildFrom')) {
      return;
    }
    if (!PetitParserTypeChecker.isGrammarDefinitionSubtype(calledEnclosing)) {
      return;
    }

    // `ref0`..`ref9` only support up to 9 positional arguments (no named args).
    final hasNamedParams = calledElement.formalParameters.any((p) => p.isNamed);
    if (hasNamedParams) return;
    final argCount = node.argumentList.arguments.length;
    if (argCount > 9) return;
    if (node.argumentList.arguments.any((a) => a is NamedArgument)) return;

    // Must be inside an instance production method of a GrammarDefinition or
    // `mixin ... on GrammarDefinition` (not build/buildFrom or static helpers).
    final enclosingMethod = node.thisOrAncestorOfType<MethodDeclaration>();
    if (enclosingMethod == null || enclosingMethod.isStatic) return;
    final enclosingMethodElement = enclosingMethod.declaredFragment?.element;
    if (enclosingMethodElement == null) return;
    if (enclosingMethodElement.name == 'build' ||
        enclosingMethodElement.name == 'buildFrom') {
      return;
    }
    if (!PetitParserTypeChecker.isParserType(
      enclosingMethodElement.returnType,
    )) {
      return;
    }

    final enclosingInterface = enclosingMethodElement.enclosingElement;
    if (enclosingInterface is! InterfaceElement) return;
    if (!PetitParserTypeChecker.isGrammarDefinitionSubtype(
      enclosingInterface,
    )) {
      return;
    }

    final refName = 'ref$argCount';
    final methodName = calledElement.name ?? node.methodName.name;
    final suggestion = argCount == 0
        ? '$refName($methodName)'
        : '$refName($methodName, ...)';
    rule.reportAtNode(node, arguments: [methodName, suggestion]);
  }
}
