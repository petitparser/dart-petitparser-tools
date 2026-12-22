import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/analysis_rule/rule_visitor_registry.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/error/error.dart';
import 'package:petitparser_static_analysis/petitparser_static_analysis.dart';

import 'petitparser_rule.dart';

/// Flags concrete `GrammarDefinition` subclasses whose `start()` production
/// does not anchor end-of-input via `.end()` or `endOfInput()`.
class MissingEndOnStartRule extends PetitParserAnalysisRule {
  static const LintCode code = LintCode(
    'missing_end_on_start',
    "'start()' does not end with '.end()' and may silently ignore trailing "
        'input.',
    correctionMessage: "Append '.end()' to the returned parser in 'start()'.",
  );

  MissingEndOnStartRule()
    : super(
        name: 'missing_end_on_start',
        description:
            'Detects concrete GrammarDefinition.start() methods that do not '
            'anchor the end of input with .end() or endOfInput().',
      );

  @override
  LintCode get diagnosticCode => code;

  @override
  void registerPetitParserNodeProcessors(
    RuleVisitorRegistry registry,
    RuleContext context,
  ) {
    registry.addClassDeclaration(this, _Visitor(this));
  }

  /// Collects all direct `return <expr>;` expressions inside [block], skipping
  /// nested function expressions.
  static List<Expression> collectReturns(Block block) {
    final collector = _ReturnCollector();
    block.accept(collector);
    return collector.returns;
  }

  /// Returns `true` when [expr] statically anchors end-of-input via `.end()`,
  /// `endOfInput()`, or delegation to `super.start()`.
  static bool anchorsEndOfInput(Expression expr) {
    final unwrapped = PetitParserTypeChecker.unwrapParentheses(expr);

    if (unwrapped is ConditionalExpression) {
      return anchorsEndOfInput(unwrapped.thenExpression) &&
          anchorsEndOfInput(unwrapped.elseExpression);
    }

    if (unwrapped is MethodInvocation) {
      // Delegating to super.start() inherits its anchoring contract.
      if (unwrapped.target is SuperExpression &&
          unwrapped.methodName.name == 'start') {
        return true;
      }
      if (PetitParserTypeChecker.isPetitParserMethod(
        unwrapped.methodName.element,
        name: 'end',
      )) {
        return true;
      }
      if (PetitParserTypeChecker.isTopLevelCall(unwrapped, 'endOfInput')) {
        return true;
      }
      if (PetitParserTypeChecker.isTopLevelCallIn(
        unwrapped,
        PetitParserTypeChecker.typedSequenceFunctions,
      )) {
        final args = PetitParserTypeChecker.positionalArguments(
          unwrapped.argumentList,
        );
        if (args.isNotEmpty && anchorsEndOfInput(args.last)) return true;
      }
      if ((PetitParserTypeChecker.isPetitParserMethod(
                unwrapped.methodName.element,
                name: 'then',
              ) ||
              PetitParserTypeChecker.isPetitParserMethod(
                unwrapped.methodName.element,
                name: 'seq',
              )) &&
          unwrapped.realTarget != null) {
        final args = PetitParserTypeChecker.positionalArguments(
          unwrapped.argumentList,
        );
        if (args.isNotEmpty && anchorsEndOfInput(args.last)) return true;
      }
      if (PetitParserTypeChecker.isPetitParserMethod(
            unwrapped.methodName.element,
            name: 'toSequenceParser',
          ) &&
          unwrapped.realTarget != null) {
        final target = PetitParserTypeChecker.unwrapParentheses(
          unwrapped.realTarget!,
        );
        if (target is ListLiteral && target.elements.isNotEmpty) {
          final last = target.elements.last;
          if (last is Expression && anchorsEndOfInput(last)) return true;
        } else if (target is RecordLiteral && target.fields.isNotEmpty) {
          final last = target.fields.last;
          if (last is Expression && anchorsEndOfInput(last)) return true;
        }
      }
      // Check inner target through outer combinator wrappers (e.g.
      // `ref0(expr).end().map(...)` or `ref0(expr).skip(after: endOfInput())`).
      if (PetitParserTypeChecker.isPetitParserMethod(
        unwrapped.methodName.element,
        name: 'skip',
      )) {
        final after = PetitParserTypeChecker.namedArgument(
          unwrapped.argumentList,
          'after',
        );
        if (after != null && anchorsEndOfInput(after.argumentExpression)) {
          return true;
        }
      }
      if (unwrapped.realTarget != null &&
          PetitParserTypeChecker.isPetitParserMethod(
            unwrapped.methodName.element,
          )) {
        const transparentWrappers = {
          'map',
          'map2',
          'map3',
          'map4',
          'map5',
          'map6',
          'map7',
          'map8',
          'map9',
          'cast',
          'castList',
          'labeled',
          'where',
          'pick',
          'permute',
          'flatten',
          'token',
          'constant',
          'trim',
          'skip',
        };
        if (transparentWrappers.contains(unwrapped.methodName.name)) {
          return anchorsEndOfInput(unwrapped.realTarget!);
        }
      }
    }

    if (unwrapped is BinaryExpression &&
        unwrapped.operator.type == TokenType.AMPERSAND &&
        PetitParserTypeChecker.isPetitParserMethod(
          unwrapped.element,
          name: '&',
        )) {
      return anchorsEndOfInput(unwrapped.rightOperand);
    }

    return false;
  }
}

class _Visitor extends SimpleAstVisitor<void> {
  _Visitor(this.rule);

  final MissingEndOnStartRule rule;

  @override
  void visitClassDeclaration(ClassDeclaration node) {
    // Only check concrete classes (not abstract bases or mixins).
    if (node.abstractKeyword != null) return;
    final classElement = node.declaredFragment?.element;
    if (classElement == null) return;
    if (!PetitParserTypeChecker.isGrammarDefinitionSubtype(classElement)) {
      return;
    }

    for (final member in node.body.members) {
      if (member is MethodDeclaration &&
          !member.isStatic &&
          member.body is! EmptyFunctionBody &&
          member.name.lexeme == 'start' &&
          (member.parameters?.parameters.isEmpty ?? true)) {
        _checkStartMethod(member);
      }
    }
  }

  void _checkStartMethod(MethodDeclaration method) {
    final body = method.body;
    if (body is ExpressionFunctionBody) {
      if (!MissingEndOnStartRule.anchorsEndOfInput(body.expression)) {
        rule.reportAtToken(method.name);
      }
    } else if (body is BlockFunctionBody) {
      final returns = MissingEndOnStartRule.collectReturns(body.block);
      if (returns.isNotEmpty &&
          returns.any(
            (expr) => !MissingEndOnStartRule.anchorsEndOfInput(expr),
          )) {
        rule.reportAtToken(method.name);
      }
    }
  }
}

class _ReturnCollector extends RecursiveAstVisitor<void> {
  final List<Expression> returns = [];

  @override
  void visitFunctionExpression(FunctionExpression node) {
    // Do not descend into nested closures.
  }

  @override
  void visitReturnStatement(ReturnStatement node) {
    final expr = node.expression;
    if (expr != null) returns.add(expr);
  }
}
