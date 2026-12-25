import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/analysis_rule/rule_visitor_registry.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/error/error.dart';

import '../../../static_analysis/static_analysis.dart';
import 'petitparser_rule.dart';

/// Detects common `ExpressionBuilder` usage bugs within a function/method
/// body:
/// - a local `ExpressionBuilder` without any `.primitive(...)` call,
/// - a local `ExpressionBuilder` that is never finalized with `.build()`, and
/// - an empty `.group()` call with no operator registrations.
class ExpressionBuilderMisuseRule extends PetitParserAnalysisRule {
  static const LintCode code = LintCode(
    'expression_builder_misuse',
    '{0}',
    correctionMessage:
        'Register at least one primitive, populate operator groups, and '
        'finalize with .build().',
    severity: DiagnosticSeverity.WARNING,
  );

  ExpressionBuilderMisuseRule()
    : super(
        name: 'expression_builder_misuse',
        description:
            'Detects ExpressionBuilder variables missing primitives, never '
            'finalized with .build(), or creating empty operator groups.',
      );

  @override
  LintCode get diagnosticCode => code;

  @override
  void registerPetitParserNodeProcessors(
    RuleVisitorRegistry registry,
    RuleContext context,
  ) {
    registry.addBlockFunctionBody(this, _Visitor(this));
  }
}

class _Visitor extends SimpleAstVisitor<void> {
  _Visitor(this.rule);

  final ExpressionBuilderMisuseRule rule;

  @override
  void visitBlockFunctionBody(BlockFunctionBody node) {
    final collector = _BodyCollector();
    node.block.accept(collector);

    for (final state in collector.builders.values) {
      if (state.escaped) continue;
      if (!state.hasBuild) {
        rule.reportAtToken(
          state.declaration.name,
          arguments: [
            "ExpressionBuilder '${state.declaration.name.lexeme}' is never "
                'finalized with .build().',
          ],
        );
      }
      if (!state.hasPrimitive) {
        rule.reportAtToken(
          state.declaration.name,
          arguments: [
            "ExpressionBuilder '${state.declaration.name.lexeme}' does not "
                'define any .primitive(...) parser.',
          ],
        );
      }
    }

    for (final group in collector.groups) {
      if (!group.escaped && !group.hasOperator) {
        rule.reportAtNode(
          group.reportNode,
          arguments: [
            'Empty ExpressionBuilder group() has no operator registrations '
                'and has no effect.',
          ],
        );
      }
    }
  }
}

final class _BuilderState {
  _BuilderState(this.declaration);

  final VariableDeclaration declaration;
  bool hasPrimitive = false;
  bool hasBuild = false;
  bool escaped = false;
}

final class _GroupState {
  _GroupState(this.reportNode);

  final AstNode reportNode;
  bool hasOperator = false;
  bool escaped = false;
}

class _BodyCollector extends RecursiveAstVisitor<void> {
  static const _groupOperatorMethods = {
    'prefix',
    'postfix',
    'left',
    'right',
    'optional',
    'wrapper',
  };

  final Map<LocalVariableElement, _BuilderState> builders = {};
  final Map<LocalVariableElement, _GroupState> groupVars = {};
  final List<_GroupState> groups = [];

  @override
  void visitFunctionExpression(FunctionExpression node) {
    // Do not collect builders/groups declared inside nested functions (they
    // are analyzed by their own BlockFunctionBody visitor). Still mark any
    // outer tracked builder/group referenced inside the closure as escaped.
    node.body.accept(_CaptureScanner(builders, groupVars));
  }

  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    final element = node.declaredFragment?.element;
    final initializer = node.initializer;
    if (element is LocalVariableElement && initializer != null) {
      if (_isExpressionBuilderCreation(initializer)) {
        final state = _BuilderState(node);
        builders[element] = state;
        _inspectBuilderChain(initializer, state);
      } else if (_isGroupCreation(initializer)) {
        final state = _GroupState(node);
        groupVars[element] = state;
        groups.add(state);
        _inspectGroupChain(initializer, state);
      }
    }
    super.visitVariableDeclaration(node);
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    final element = node.methodName.element;
    if (PetitParserTypeChecker.isPetitParserMethod(element)) {
      final methodName = node.methodName.name;
      final builderState = _builderForTarget(node.realTarget);
      if (builderState != null) {
        if (methodName == 'primitive') builderState.hasPrimitive = true;
        if (methodName == 'build') builderState.hasBuild = true;
      }

      final groupState = _groupForTarget(node.realTarget);
      if (groupState != null && _groupOperatorMethods.contains(methodName)) {
        groupState.hasOperator = true;
      }

      // Detect standalone `builder.group()` (not assigned to a tracked variable
      // and not the target of an operator call or cascade).
      if (methodName == 'group' &&
          PetitParserTypeChecker.isExpressionGroupType(node.staticType)) {
        _checkStandaloneGroupCall(node);
      }
    }
    super.visitMethodInvocation(node);
  }

  @override
  void visitPrefixedIdentifier(PrefixedIdentifier node) {
    _recordBuilderMemberAccess(
      node.prefix,
      node.identifier.element,
      node.identifier.name,
    );
    super.visitPrefixedIdentifier(node);
  }

  @override
  void visitPropertyAccess(PropertyAccess node) {
    _recordBuilderMemberAccess(
      node.realTarget,
      node.propertyName.element,
      node.propertyName.name,
    );
    super.visitPropertyAccess(node);
  }

  void _recordBuilderMemberAccess(
    Expression? target,
    Element? element,
    String name,
  ) {
    if (!PetitParserTypeChecker.isPetitParserMethod(element)) return;
    final builderState = _builderForTarget(target);
    if (builderState == null) return;
    if (name == 'primitive') builderState.hasPrimitive = true;
    if (name == 'build') builderState.hasBuild = true;
  }

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    final element = node.element;
    if (element is LocalVariableElement) {
      final builder = builders[element];
      if (builder != null && _escapesScope(node)) {
        builder.escaped = true;
      }
      final group = groupVars[element];
      if (group != null && _escapesScope(node)) {
        group.escaped = true;
      }
    }
    super.visitSimpleIdentifier(node);
  }

  void _checkStandaloneGroupCall(MethodInvocation node) {
    AstNode current = node;
    while (current.parent is ParenthesizedExpression) {
      current = current.parent!;
    }
    final parent = current.parent;
    // Assigned to a tracked local variable (handled in visitVariableDeclaration).
    if (parent is VariableDeclaration && parent.initializer == current) return;
    if (parent is CascadeExpression && parent.target == current) {
      AstNode cascadeTop = parent;
      while (cascadeTop.parent is ParenthesizedExpression) {
        cascadeTop = cascadeTop.parent!;
      }
      if (cascadeTop.parent is VariableDeclaration) return;
      final state = _GroupState(node);
      groups.add(state);
      _inspectGroupChain(parent, state);
      return;
    }
    if (parent is MethodInvocation && parent.target == current) {
      // Chained call like `builder.group().left(...)`.
      final parentName = parent.methodName.name;
      if (_groupOperatorMethods.contains(parentName)) return;
    }
    if (parent is ReturnStatement ||
        parent is ExpressionFunctionBody ||
        parent is ArgumentList ||
        parent is NamedArgument ||
        parent is AssignmentExpression) {
      return;
    }
    // Otherwise it's a standalone statement like `builder.group();`.
    groups.add(_GroupState(node));
  }

  void _inspectBuilderChain(Expression initializer, _BuilderState state) {
    final unwrapped = PetitParserTypeChecker.unwrapParentheses(initializer);
    if (unwrapped is CascadeExpression) {
      for (final section in unwrapped.cascadeSections) {
        if (section is MethodInvocation) {
          final name = section.methodName.name;
          if (name == 'primitive') state.hasPrimitive = true;
          if (name == 'build') state.hasBuild = true;
        }
      }
    }
  }

  void _inspectGroupChain(Expression expr, _GroupState state) {
    final unwrapped = PetitParserTypeChecker.unwrapParentheses(expr);
    if (unwrapped is CascadeExpression) {
      for (final section in unwrapped.cascadeSections) {
        if (section is MethodInvocation &&
            _groupOperatorMethods.contains(section.methodName.name)) {
          state.hasOperator = true;
        }
      }
    }
  }

  bool _isExpressionBuilderCreation(Expression expr) {
    final unwrapped = PetitParserTypeChecker.unwrapParentheses(expr);
    final rawTarget = unwrapped is CascadeExpression
        ? unwrapped.target
        : unwrapped;
    final target = PetitParserTypeChecker.unwrapParentheses(rawTarget);
    return target is InstanceCreationExpression &&
        PetitParserTypeChecker.isExpressionBuilderType(target.staticType);
  }

  bool _isGroupCreation(Expression expr) {
    final unwrapped = PetitParserTypeChecker.unwrapParentheses(expr);
    final rawTarget = unwrapped is CascadeExpression
        ? unwrapped.target
        : unwrapped;
    final target = PetitParserTypeChecker.unwrapParentheses(rawTarget);
    return target is MethodInvocation &&
        target.methodName.name == 'group' &&
        PetitParserTypeChecker.isPetitParserMethod(target.methodName.element) &&
        PetitParserTypeChecker.isExpressionGroupType(target.staticType);
  }

  _BuilderState? _builderForTarget(Expression? target) {
    if (target == null) return null;
    final unwrapped = PetitParserTypeChecker.unwrapParentheses(target);
    if (unwrapped is SimpleIdentifier) {
      final element = unwrapped.element;
      if (element is LocalVariableElement) return builders[element];
    }
    return null;
  }

  _GroupState? _groupForTarget(Expression? target) {
    if (target == null) return null;
    final unwrapped = PetitParserTypeChecker.unwrapParentheses(target);
    if (unwrapped is SimpleIdentifier) {
      final element = unwrapped.element;
      if (element is LocalVariableElement) return groupVars[element];
    }
    return null;
  }

  bool _escapesScope(SimpleIdentifier node) {
    AstNode current = node;
    while (current.parent is ParenthesizedExpression) {
      current = current.parent!;
    }
    final parent = current.parent;
    if (parent is MethodInvocation && parent.target == current) return false;
    if (parent is PropertyAccess && parent.target == current) return false;
    if (parent is PrefixedIdentifier && parent.prefix == current) return false;
    if (parent is CascadeExpression && parent.target == current) return false;
    if (parent is ReturnStatement ||
        parent is ExpressionFunctionBody ||
        parent is ArgumentList ||
        parent is NamedArgument ||
        parent is AssignmentExpression ||
        parent is VariableDeclaration ||
        parent is ConditionalExpression ||
        parent is BinaryExpression ||
        parent is SwitchExpressionCase ||
        parent is ListLiteral ||
        parent is SetOrMapLiteral ||
        parent is RecordLiteral) {
      return true;
    }
    return false;
  }
}

class _CaptureScanner extends RecursiveAstVisitor<void> {
  _CaptureScanner(this.builders, this.groupVars);

  final Map<LocalVariableElement, _BuilderState> builders;
  final Map<LocalVariableElement, _GroupState> groupVars;

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    final element = node.element;
    if (element is LocalVariableElement) {
      builders[element]?.escaped = true;
      groupVars[element]?.escaped = true;
    }
    super.visitSimpleIdentifier(node);
  }
}
