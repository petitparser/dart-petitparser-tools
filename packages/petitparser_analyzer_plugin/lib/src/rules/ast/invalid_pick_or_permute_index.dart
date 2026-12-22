import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/analysis_rule/rule_visitor_registry.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:analyzer/error/error.dart';
import 'package:petitparser_static_analysis/petitparser_static_analysis.dart';

import 'petitparser_rule.dart';

/// Detects out-of-bounds indices in `.pick(index)` and `.permute([...])`
/// relative to a statically known sequence or fixed-count repeater length.
class InvalidPickOrPermuteIndexRule extends PetitParserAnalysisRule {
  static const LintCode code = LintCode(
    'invalid_pick_or_permute_index',
    '{0}',
    correctionMessage: 'Use an index within the valid range for this parser.',
    severity: DiagnosticSeverity.WARNING,
  );

  InvalidPickOrPermuteIndexRule()
    : super(
        name: 'invalid_pick_or_permute_index',
        description:
            'Detects statically out-of-bounds indices passed to .pick() or '
            '.permute() on fixed-length sequence or repeating parsers.',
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

  final InvalidPickOrPermuteIndexRule rule;

  @override
  void visitMethodInvocation(MethodInvocation node) {
    final element = node.methodName.element;
    final isPick = PetitParserTypeChecker.isPetitParserMethod(
      element,
      name: 'pick',
      enclosingName: 'PickParserExtension',
    );
    final isPermute = PetitParserTypeChecker.isPetitParserMethod(
      element,
      name: 'permute',
      enclosingName: 'PermuteParserExtension',
    );
    if (!isPick && !isPermute) return;

    final target = node.realTarget;
    if (target == null) return;
    final maxLength = _staticMaxListLength(target);
    if (maxLength == null) return;

    final args = PetitParserTypeChecker.positionalArguments(node.argumentList);
    if (args.isEmpty) return;

    if (isPick) {
      final index = ConstantEval.evalInt(args.first);
      if (index == null) return;
      if (!_isValidIndex(index, maxLength)) {
        rule.reportAtNode(
          args.first,
          arguments: [_outOfBoundsMessage(index, maxLength, 'pick')],
        );
      }
    } else {
      final listExpr = args.first;
      if (listExpr is ListLiteral) {
        for (final element in listExpr.elements) {
          if (element is! Expression) continue;
          final index = ConstantEval.evalInt(element);
          if (index == null) continue;
          if (!_isValidIndex(index, maxLength)) {
            rule.reportAtNode(
              element,
              arguments: [_outOfBoundsMessage(index, maxLength, 'permute')],
            );
          }
        }
      } else {
        final indices = ConstantEval.evalIntList(listExpr);
        if (indices == null) return;
        for (final index in indices) {
          if (!_isValidIndex(index, maxLength)) {
            rule.reportAtNode(
              listExpr,
              arguments: [_outOfBoundsMessage(index, maxLength, 'permute')],
            );
            return;
          }
        }
      }
    }
  }

  static bool _isValidIndex(int index, int maxLength) =>
      maxLength > 0 && index >= -maxLength && index < maxLength;

  static String _outOfBoundsMessage(int index, int maxLength, String method) {
    if (maxLength == 0) {
      return "Index '$index' in '.$method(...)' is out of bounds for an empty "
          'parser list.';
    }
    return "Index '$index' in '.$method(...)' is out of bounds for length "
        '$maxLength (valid range: -$maxLength..${maxLength - 1}).';
  }

  /// Returns an upper bound on the parsed `List` length produced by [expr], or
  /// `null` if unknown or unbounded.
  static int? _staticMaxListLength(Expression expr) {
    final unwrapped = PetitParserTypeChecker.unwrapParentheses(expr);

    if (unwrapped is BinaryExpression &&
        unwrapped.operator.type == TokenType.AMPERSAND &&
        PetitParserTypeChecker.isPetitParserMethod(
          unwrapped.element,
          name: '&',
        )) {
      return _countSequenceChain(unwrapped);
    }

    if (unwrapped is MethodInvocation) {
      final element = unwrapped.methodName.element;
      if (!PetitParserTypeChecker.isPetitParserMethod(element)) return null;

      final methodName = unwrapped.methodName.name;
      final target = unwrapped.realTarget;
      final args = PetitParserTypeChecker.positionalArguments(
        unwrapped.argumentList,
      );

      switch (methodName) {
        case 'toSequenceParser'
            when PetitParserTypeChecker.isPetitParserMethod(
              element,
              enclosingName: 'SequenceIterableExtension',
            ):
          if (target == null) return null;
          final listTarget = PetitParserTypeChecker.unwrapParentheses(target);
          if (listTarget is ListLiteral &&
              listTarget.elements.every((e) => e is Expression)) {
            return listTarget.elements.length;
          }
          return null;
        case 'seq':
          return _countSequenceChain(unwrapped);
        case 'times':
          if (args.length == 1) {
            final count = ConstantEval.evalInt(args.first);
            return count != null && count >= 0 ? count : null;
          }
          return null;
        case 'repeat':
          if (args.length == 1) {
            final count = ConstantEval.evalInt(args.first);
            return count != null && count >= 0 ? count : null;
          } else if (args.length == 2) {
            if (ConstantEval.isNullConstant(args[1])) {
              final count = ConstantEval.evalInt(args[0]);
              return count != null && count >= 0 ? count : null;
            }
            final max = ConstantEval.evalInt(args[1]);
            return max != null && max >= 0 ? max : null;
          }
          return null;
        case 'repeatLazy' || 'repeatGreedy':
          if (args.length == 3) {
            final max = ConstantEval.evalInt(args[2]);
            return max != null && max >= 0 ? max : null;
          }
          return null;
        case 'trim' || 'labeled' || 'where' || 'castList' || 'skip' || 'end':
          return target == null ? null : _staticMaxListLength(target);
        case 'permute':
          if (args.length == 1) {
            final indices = ConstantEval.evalIntList(args.first);
            return indices?.length;
          }
          return null;
      }
    }

    return null;
  }

  /// Counts the exact flattened element count of a `SequenceParser` chain built
  /// with `&`, `.seq()`, and `[...].toSequenceParser()`.
  ///
  /// Because `SequenceParserExtension.seq` / `operator &` flattens `this` when
  /// `this` is already a `SequenceParser` (whose result type is `List<R>`), an
  /// opaque left operand whose static result type could be a `List` returns
  /// `null` (unknown) rather than falsely assuming length `1`.
  static int? _countSequenceChain(Expression expr) {
    final unwrapped = PetitParserTypeChecker.unwrapParentheses(expr);
    if (unwrapped is BinaryExpression &&
        unwrapped.operator.type == TokenType.AMPERSAND &&
        PetitParserTypeChecker.isPetitParserMethod(
          unwrapped.element,
          name: '&',
        )) {
      final left = _countSequenceChain(unwrapped.leftOperand);
      return left == null ? null : left + 1;
    }
    if (unwrapped is MethodInvocation) {
      final element = unwrapped.methodName.element;
      if (PetitParserTypeChecker.isPetitParserMethod(element, name: 'seq') &&
          unwrapped.realTarget != null) {
        final left = _countSequenceChain(unwrapped.realTarget!);
        return left == null ? null : left + 1;
      }
      if (PetitParserTypeChecker.isPetitParserMethod(
            element,
            name: 'toSequenceParser',
            enclosingName: 'SequenceIterableExtension',
          ) &&
          unwrapped.realTarget != null) {
        final listTarget = PetitParserTypeChecker.unwrapParentheses(
          unwrapped.realTarget!,
        );
        if (listTarget is ListLiteral &&
            listTarget.elements.every((e) => e is Expression)) {
          return listTarget.elements.length;
        }
        return null;
      }
    }
    return _cannotBeSequenceParser(unwrapped.staticType) ? 1 : null;
  }

  /// Returns `true` when a `Parser` expression of [type] provably cannot hold a
  /// `SequenceParser<R>` (`Parser<List<R>>`) at runtime.
  static bool _cannotBeSequenceParser(DartType? type) {
    final resultType = PetitParserTypeChecker.parserResultType(type);
    if (resultType == null) return false;
    if (resultType is VoidType ||
        resultType is RecordType ||
        resultType is FunctionType) {
      return true;
    }
    if (resultType is InterfaceType) {
      if (resultType.isDartCoreObject ||
          resultType.isDartCoreList ||
          resultType.isDartCoreIterable) {
        return false;
      }
      return true;
    }
    return false;
  }
}
