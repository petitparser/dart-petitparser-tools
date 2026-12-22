import 'package:analysis_server_plugin/edit/dart/correction_producer.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer_plugin/utilities/assist/assist.dart';
import 'package:analyzer_plugin/utilities/change_builder/change_builder_core.dart';
import 'package:analyzer_plugin/utilities/range_factory.dart';
import 'package:petitparser_static_analysis/petitparser_static_analysis.dart';

import '../fixes/choice_ast_helpers.dart';
import 'assist_kinds.dart';

/// Quick assist inlining a non-recursive `ref0(helper)` production call site
/// with the target production's body expression.
class InlineProductionAssist extends ResolvedCorrectionProducer {
  InlineProductionAssist({required super.context});

  String _targetName = '';

  @override
  CorrectionApplicability get applicability =>
      CorrectionApplicability.singleLocation;

  @override
  AssistKind get assistKind => PetitParserAssistKinds.inlineProduction;

  @override
  List<String> get assistArguments => [_targetName];

  @override
  Future<void> compute(ChangeBuilder builder) async {
    if (!PetitParserTypeChecker.usesPetitParser(libraryElement2)) return;

    final refCall = _findRef0Call(node);
    if (refCall == null) return;
    final positional = PetitParserTypeChecker.positionalArguments(
      refCall.argumentList,
    );
    if (positional.length != 1) return;

    final targetArg = PetitParserTypeChecker.unwrapParentheses(
      positional.single,
    );
    if (targetArg is! SimpleIdentifier) return;
    final targetElement = targetArg.element;
    if (targetElement is! MethodElement) return;
    if (targetElement.formalParameters.isNotEmpty) return;

    final methodsByElement = _enclosingGrammarMethods(refCall);
    if (methodsByElement == null) return;
    final targetDecl = methodsByElement[targetElement];
    if (targetDecl == null) return;

    final bodyExpr = _extractSingleReturnExpression(targetDecl.body);
    if (bodyExpr == null) return;

    // Ensure `targetElement` is NOT recursive (neither directly nor indirectly).
    if (_reachesTarget(targetElement, targetElement, methodsByElement)) return;

    _targetName = targetDecl.name.lexeme;
    final replacement = ChoiceAstHelpers.parenthesizeIfNeededForParent(
      bodyExpr,
      utils.getNodeText(bodyExpr),
      refCall.parent,
    );

    await builder.addDartFileEdit(file, (builder) {
      builder.addSimpleReplacement(range.node(refCall), replacement);
    });
  }

  MethodInvocation? _findRef0Call(AstNode start) {
    AstNode? current = start;
    while (current != null) {
      if (current is MethodInvocation &&
          PetitParserTypeChecker.isTopLevelCall(current, 'ref0')) {
        return current;
      }
      if (current is Statement || current is Declaration) break;
      current = current.parent;
    }
    return null;
  }

  Map<MethodElement, MethodDeclaration>? _enclosingGrammarMethods(
    AstNode node,
  ) {
    final classDecl = node.thisOrAncestorOfType<ClassDeclaration>();
    if (classDecl != null) {
      final el = classDecl.declaredFragment?.element;
      if (el == null ||
          !PetitParserTypeChecker.isGrammarDefinitionSubtype(el)) {
        return null;
      }
      final body = classDecl.body;
      if (body is! BlockClassBody) return null;
      return {
        for (final member in body.members)
          if (member is MethodDeclaration &&
              member.declaredFragment?.element is MethodElement)
            member.declaredFragment!.element as MethodElement: member,
      };
    }

    final mixinDecl = node.thisOrAncestorOfType<MixinDeclaration>();
    if (mixinDecl != null) {
      final el = mixinDecl.declaredFragment?.element;
      if (el == null ||
          !PetitParserTypeChecker.isGrammarDefinitionSubtype(el)) {
        return null;
      }
      return {
        for (final member in mixinDecl.body.members)
          if (member is MethodDeclaration &&
              member.declaredFragment?.element is MethodElement)
            member.declaredFragment!.element as MethodElement: member,
      };
    }

    return null;
  }

  static Expression? _extractSingleReturnExpression(FunctionBody body) {
    if (body is ExpressionFunctionBody) return body.expression;
    if (body is BlockFunctionBody) {
      final statements = body.block.statements;
      if (statements.length == 1 && statements.single is ReturnStatement) {
        return (statements.single as ReturnStatement).expression;
      }
    }
    return null;
  }

  static bool _reachesTarget(
    MethodElement start,
    MethodElement goal,
    Map<MethodElement, MethodDeclaration> methods,
  ) {
    final visited = <MethodElement>{};
    final stack = <MethodElement>[start];
    while (stack.isNotEmpty) {
      final current = stack.removeLast();
      final decl = methods[current];
      if (decl == null) continue;
      final callees = <MethodElement>{};
      decl.body.accept(_MethodRefCollector(callees));
      for (final callee in callees) {
        if (callee == goal) return true;
        if (visited.add(callee)) {
          stack.add(callee);
        }
      }
    }
    return false;
  }
}

final class _MethodRefCollector extends RecursiveAstVisitor<void> {
  _MethodRefCollector(this.callees);

  final Set<MethodElement> callees;

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    final el = node.element;
    if (el is MethodElement) {
      callees.add(el);
    }
  }
}
