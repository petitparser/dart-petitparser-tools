import 'package:analysis_server_plugin/edit/dart/correction_producer.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer_plugin/utilities/assist/assist.dart';
import 'package:analyzer_plugin/utilities/change_builder/change_builder_core.dart';
import 'package:analyzer_plugin/utilities/range_factory.dart';
import 'package:petitparser_static_analysis/petitparser_static_analysis.dart';

import 'assist_kinds.dart';

/// Base class for assists that wrap a `Parser` expression in a postfix
/// combinator call (such as `.trim()`, `.flatten()`, `.optional()`, etc.).
abstract class _WrapWithCombinatorBase extends ResolvedCorrectionProducer {
  _WrapWithCombinatorBase({required super.context});

  String get combinatorMethod;

  @override
  CorrectionApplicability get applicability =>
      CorrectionApplicability.singleLocation;

  @override
  Future<void> compute(ChangeBuilder builder) async {
    if (!PetitParserTypeChecker.usesPetitParser(libraryElement2)) return;

    final expr = _findTargetParserExpression(node);
    if (expr == null) return;

    // Avoid suggesting `.trim()` when immediately on a `.trim()` call.
    if (expr is MethodInvocation && expr.methodName.name == combinatorMethod) {
      return;
    }

    final needsParens =
        expr is BinaryExpression ||
        expr is ConditionalExpression ||
        expr is CascadeExpression ||
        expr is AssignmentExpression ||
        expr is PrefixExpression ||
        expr is AsExpression ||
        expr is IsExpression;

    await builder.addDartFileEdit(file, (builder) {
      if (needsParens) {
        builder.addSimpleReplacement(
          range.node(expr),
          '(${utils.getNodeText(expr)}).$combinatorMethod()',
        );
      } else {
        builder.addSimpleInsertion(expr.end, '.$combinatorMethod()');
      }
    });
  }

  static Expression? _findTargetParserExpression(AstNode node) {
    AstNode? current = node;
    while (current != null) {
      if (current is Expression &&
          PetitParserTypeChecker.isParserType(current.staticType)) {
        // Avoid offering wrap when the cursor is specifically on an identifier
        // that is the method name of a MethodInvocation (walk up to the call).
        final parent = current.parent;
        if (parent is MethodInvocation && parent.methodName == current) {
          current = parent;
          continue;
        }
        return current;
      }
      if (current is Statement || current is Declaration) break;
      current = current.parent;
    }
    return null;
  }
}

/// Wraps a `Parser` expression with `.trim()`.
class WrapWithTrim extends _WrapWithCombinatorBase {
  WrapWithTrim({required super.context});

  @override
  String get combinatorMethod => 'trim';

  @override
  AssistKind get assistKind => PetitParserAssistKinds.wrapWithTrim;
}

/// Wraps a `Parser` expression with `.flatten()`.
class WrapWithFlatten extends _WrapWithCombinatorBase {
  WrapWithFlatten({required super.context});

  @override
  String get combinatorMethod => 'flatten';

  @override
  AssistKind get assistKind => PetitParserAssistKinds.wrapWithFlatten;
}

/// Wraps a `Parser` expression with `.token()`.
class WrapWithToken extends _WrapWithCombinatorBase {
  WrapWithToken({required super.context});

  @override
  String get combinatorMethod => 'token';

  @override
  AssistKind get assistKind => PetitParserAssistKinds.wrapWithToken;
}

/// Wraps a `Parser` expression with `.optional()`.
class WrapWithOptional extends _WrapWithCombinatorBase {
  WrapWithOptional({required super.context});

  @override
  String get combinatorMethod => 'optional';

  @override
  AssistKind get assistKind => PetitParserAssistKinds.wrapWithOptional;
}

/// Wraps a `Parser` expression with `.star()`.
class WrapWithStar extends _WrapWithCombinatorBase {
  WrapWithStar({required super.context});

  @override
  String get combinatorMethod => 'star';

  @override
  AssistKind get assistKind => PetitParserAssistKinds.wrapWithStar;
}

/// Wraps a `Parser` expression with `.plus()`.
class WrapWithPlus extends _WrapWithCombinatorBase {
  WrapWithPlus({required super.context});

  @override
  String get combinatorMethod => 'plus';

  @override
  AssistKind get assistKind => PetitParserAssistKinds.wrapWithPlus;
}

/// Wraps a `Parser` expression with `.end()`.
class WrapWithEnd extends _WrapWithCombinatorBase {
  WrapWithEnd({required super.context});

  @override
  String get combinatorMethod => 'end';

  @override
  AssistKind get assistKind => PetitParserAssistKinds.wrapWithEnd;
}

/// Wraps a `Parser` expression with `.and()`.
class WrapWithAnd extends _WrapWithCombinatorBase {
  WrapWithAnd({required super.context});

  @override
  String get combinatorMethod => 'and';

  @override
  AssistKind get assistKind => PetitParserAssistKinds.wrapWithAnd;
}

/// Wraps a `Parser` expression with `.not()`.
class WrapWithNot extends _WrapWithCombinatorBase {
  WrapWithNot({required super.context});

  @override
  String get combinatorMethod => 'not';

  @override
  AssistKind get assistKind => PetitParserAssistKinds.wrapWithNot;
}

/// Wraps a `Parser` expression with `.skip()`.
class WrapWithSkip extends _WrapWithCombinatorBase {
  WrapWithSkip({required super.context});

  @override
  String get combinatorMethod => 'skip';

  @override
  AssistKind get assistKind => PetitParserAssistKinds.wrapWithSkip;
}

/// Unwraps a postfix PetitParser combinator (`.trim()`, `.flatten()`,
/// `.token()`, `.optional()`, `.star()`, `.plus()`, `.end()`, `.skip(...)`,
/// `.and()`, `.not()`) back to its receiver expression.
class UnwrapCombinator extends ResolvedCorrectionProducer {
  UnwrapCombinator({required super.context});

  static const Set<String> _unwrappableCombinators = {
    'trim',
    'flatten',
    'token',
    'optional',
    'star',
    'plus',
    'end',
    'skip',
    'and',
    'not',
  };

  String _combinatorName = 'trim';

  @override
  CorrectionApplicability get applicability =>
      CorrectionApplicability.singleLocation;

  @override
  AssistKind get assistKind => PetitParserAssistKinds.unwrapCombinator;

  @override
  List<String> get assistArguments => [_combinatorName];

  @override
  Future<void> compute(ChangeBuilder builder) async {
    if (!PetitParserTypeChecker.usesPetitParser(libraryElement2)) return;

    final invocation = _findCombinatorCall(node);
    if (invocation == null) return;
    final target = invocation.realTarget;
    if (target == null) return;

    _combinatorName = invocation.methodName.name;
    final unwrapped = PetitParserTypeChecker.unwrapParentheses(target);
    final keepParens = _needsOuterParens(unwrapped, invocation.parent);
    final unwrappedText = utils.getNodeText(unwrapped);

    await builder.addDartFileEdit(file, (builder) {
      builder.addSimpleReplacement(
        range.node(invocation),
        keepParens ? '($unwrappedText)' : unwrappedText,
      );
    });
  }

  static bool _needsOuterParens(Expression unwrapped, AstNode? parent) {
    final isCompound =
        unwrapped is BinaryExpression ||
        unwrapped is ConditionalExpression ||
        unwrapped is CascadeExpression ||
        unwrapped is AssignmentExpression ||
        unwrapped is PrefixExpression ||
        unwrapped is AsExpression ||
        unwrapped is IsExpression;
    if (!isCompound || parent == null) return false;
    if (parent is MethodInvocation ||
        parent is PropertyAccess ||
        parent is IndexExpression ||
        parent is PostfixExpression ||
        parent is PrefixExpression ||
        parent is AwaitExpression ||
        parent is BinaryExpression ||
        parent is AsExpression ||
        parent is IsExpression) {
      return true;
    }
    return false;
  }

  static MethodInvocation? _findCombinatorCall(AstNode node) {
    AstNode? current = node;
    while (current != null) {
      if (current is MethodInvocation &&
          current.realTarget != null &&
          _unwrappableCombinators.contains(current.methodName.name) &&
          PetitParserTypeChecker.isPetitParserMethod(
            current.methodName.element,
            name: current.methodName.name,
          )) {
        return current;
      }
      if (current is Statement || current is Declaration) break;
      current = current.parent;
    }
    return null;
  }
}
