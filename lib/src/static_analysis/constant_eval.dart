import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/constant/value.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:meta/meta.dart';

/// Pure-Dart constant evaluation helpers over resolved analyzer AST nodes.
///
/// Uses only public `package:analyzer/dart/...` APIs (AST literal/operator
/// folding plus [VariableElement.computeConstantValue]), avoiding internal
/// analyzer implementation imports.
@internal
abstract final class ConstantEval {
  /// Evaluates [expression] to a constant [String], or `null` if unknown.
  static String? evalString(Expression? expression) {
    if (expression == null) return null;
    return switch (expression) {
      ParenthesizedExpression(:final expression) => evalString(expression),
      SimpleStringLiteral(:final value) => value,
      AdjacentStrings(:final strings) => _evalAdjacentStrings(strings),
      StringInterpolation(:final elements) => _evalInterpolation(elements),
      BinaryExpression(
        operator: Token(type: TokenType.PLUS),
        :final leftOperand,
        :final rightOperand,
      ) =>
        switch ((evalString(leftOperand), evalString(rightOperand))) {
          (final String l, final String r) => l + r,
          _ => null,
        },
      SimpleIdentifier(:final element) => _computeVariableConstant(
        element,
      )?.toStringValue(),
      PrefixedIdentifier(:final element) => _computeVariableConstant(
        element,
      )?.toStringValue(),
      PropertyAccess(:final propertyName) => _computeVariableConstant(
        propertyName.element,
      )?.toStringValue(),
      _ => null,
    };
  }

  /// Evaluates [expression] to a constant [int], or `null` if unknown.
  static int? evalInt(Expression? expression) {
    if (expression == null) return null;
    return switch (expression) {
      ParenthesizedExpression(:final expression) => evalInt(expression),
      IntegerLiteral(:final value) => value,
      PrefixExpression(
        operator: Token(type: TokenType.MINUS),
        :final operand,
      ) =>
        switch (evalInt(operand)) {
          final int v => -v,
          null => null,
        },
      PrefixExpression(operator: Token(type: TokenType.PLUS), :final operand) =>
        evalInt(operand),
      BinaryExpression(
        :final operator,
        :final leftOperand,
        :final rightOperand,
      ) =>
        _evalIntBinary(operator.type, leftOperand, rightOperand),
      SimpleIdentifier(:final element) => _computeVariableConstant(
        element,
      )?.toIntValue(),
      PrefixedIdentifier(:final element) => _computeVariableConstant(
        element,
      )?.toIntValue(),
      PropertyAccess(:final propertyName) => _computeVariableConstant(
        propertyName.element,
      )?.toIntValue(),
      _ => null,
    };
  }

  /// Evaluates [expression] to a constant [bool], or `null` if unknown.
  static bool? evalBool(Expression? expression) {
    if (expression == null) return null;
    return switch (expression) {
      ParenthesizedExpression(:final expression) => evalBool(expression),
      BooleanLiteral(:final value) => value,
      PrefixExpression(operator: Token(type: TokenType.BANG), :final operand) =>
        switch (evalBool(operand)) {
          final bool v => !v,
          null => null,
        },
      SimpleIdentifier(:final element) => _computeVariableConstant(
        element,
      )?.toBoolValue(),
      PrefixedIdentifier(:final element) => _computeVariableConstant(
        element,
      )?.toBoolValue(),
      PropertyAccess(:final propertyName) => _computeVariableConstant(
        propertyName.element,
      )?.toBoolValue(),
      _ => null,
    };
  }

  /// Returns `true` if [expression] statically evaluates to `null`.
  static bool isNullConstant(Expression? expression) {
    if (expression == null) return false;
    return switch (expression) {
      ParenthesizedExpression(:final expression) => isNullConstant(expression),
      NullLiteral() => true,
      SimpleIdentifier(:final element) =>
        _computeVariableConstant(element)?.isNull ?? false,
      PrefixedIdentifier(:final element) =>
        _computeVariableConstant(element)?.isNull ?? false,
      PropertyAccess(:final propertyName) =>
        _computeVariableConstant(propertyName.element)?.isNull ?? false,
      _ => false,
    };
  }

  /// Evaluates [expression] to a constant `List<int>`, or `null` if any element
  /// is non-constant or the list uses control flow / spreads.
  static List<int>? evalIntList(Expression? expression) {
    if (expression == null) return null;
    if (expression is ParenthesizedExpression) {
      return evalIntList(expression.expression);
    }
    if (expression is ListLiteral) {
      final result = <int>[];
      for (final element in expression.elements) {
        if (element is! Expression) return null;
        final value = evalInt(element);
        if (value == null) return null;
        result.add(value);
      }
      return result;
    }
    final constant = switch (expression) {
      SimpleIdentifier(:final element) => _computeVariableConstant(element),
      PrefixedIdentifier(:final element) => _computeVariableConstant(element),
      PropertyAccess(:final propertyName) => _computeVariableConstant(
        propertyName.element,
      ),
      _ => null,
    };
    final list = constant?.toListValue();
    if (list == null) return null;
    final result = <int>[];
    for (final item in list) {
      final value = item.toIntValue();
      if (value == null) return null;
      result.add(value);
    }
    return result;
  }

  /// Evaluates [expression] to a constant `List<String>`, or `null` if any
  /// element is non-constant or the list uses control flow / spreads.
  static List<String>? evalStringList(Expression? expression) {
    if (expression == null) return null;
    if (expression is ParenthesizedExpression) {
      return evalStringList(expression.expression);
    }
    if (expression is ListLiteral) {
      final result = <String>[];
      for (final element in expression.elements) {
        if (element is! Expression) return null;
        final value = evalString(element);
        if (value == null) return null;
        result.add(value);
      }
      return result;
    }
    final constant = switch (expression) {
      SimpleIdentifier(:final element) => _computeVariableConstant(element),
      PrefixedIdentifier(:final element) => _computeVariableConstant(element),
      PropertyAccess(:final propertyName) => _computeVariableConstant(
        propertyName.element,
      ),
      _ => null,
    };
    final list = constant?.toListValue();
    if (list == null) return null;
    final result = <String>[];
    for (final item in list) {
      final value = item.toStringValue();
      if (value == null) return null;
      result.add(value);
    }
    return result;
  }

  /// Evaluates [expression] to a constant [double], or `null` if unknown.
  static double? evalDouble(Expression? expression) {
    if (expression == null) return null;
    return switch (expression) {
      ParenthesizedExpression(:final expression) => evalDouble(expression),
      DoubleLiteral(:final value) => value,
      PrefixExpression(
        operator: Token(type: TokenType.MINUS),
        :final operand,
      ) =>
        switch (evalDouble(operand)) {
          final double v => -v,
          null => null,
        },
      PrefixExpression(operator: Token(type: TokenType.PLUS), :final operand) =>
        evalDouble(operand),
      SimpleIdentifier(:final element) => _computeVariableConstant(
        element,
      )?.toDoubleValue(),
      PrefixedIdentifier(:final element) => _computeVariableConstant(
        element,
      )?.toDoubleValue(),
      PropertyAccess(:final propertyName) => _computeVariableConstant(
        propertyName.element,
      )?.toDoubleValue(),
      _ => null,
    };
  }

  static String? _evalAdjacentStrings(NodeList<StringLiteral> strings) {
    final buffer = StringBuffer();
    for (final part in strings) {
      final value = evalString(part);
      if (value == null) return null;
      buffer.write(value);
    }
    return buffer.toString();
  }

  static String? _evalInterpolation(NodeList<InterpolationElement> elements) {
    final buffer = StringBuffer();
    for (final element in elements) {
      switch (element) {
        case InterpolationString(:final value):
          buffer.write(value);
        case InterpolationExpression(:final expression):
          final str = evalString(expression);
          if (str != null) {
            buffer.write(str);
          } else {
            final numVal = evalInt(expression);
            if (numVal != null) {
              buffer.write(numVal);
            } else {
              final boolVal = evalBool(expression);
              if (boolVal != null) {
                buffer.write(boolVal);
              } else {
                return null;
              }
            }
          }
      }
    }
    return buffer.toString();
  }

  static int? _evalIntBinary(
    TokenType operator,
    Expression left,
    Expression right,
  ) {
    final l = evalInt(left);
    final r = evalInt(right);
    if (l == null || r == null) return null;
    return switch (operator) {
      TokenType.PLUS => l + r,
      TokenType.MINUS => l - r,
      TokenType.STAR => l * r,
      TokenType.TILDE_SLASH when r != 0 => l ~/ r,
      TokenType.PERCENT when r != 0 => l % r,
      _ => null,
    };
  }

  static DartObject? _computeVariableConstant(Element? element) {
    if (element is PropertyAccessorElement) {
      final variable = element.variable;
      if (variable.isConst) return variable.computeConstantValue();
      return null;
    }
    if (element is VariableElement && element.isConst) {
      return element.computeConstantValue();
    }
    return null;
  }
}
