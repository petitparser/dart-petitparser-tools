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
  /// Maximum string length produced by bounded pure string evaluation helpers.
  static const int maxStringLength = 65536;

  /// Maximum repetition count for string `*` evaluation.
  static const int maxStringRepeat = 1024;

  /// Evaluates `value * count` within safe length and repeat limits.
  static String? evalStringRepeat(String value, int count) {
    if (count < 0 || count > maxStringRepeat) return null;
    if (value.isEmpty || count == 0) return '';
    if (value.length > maxStringLength ~/ count) return null;
    return value * count;
  }

  /// Evaluates `String.fromCharCode(code)` for valid Unicode scalar values.
  static String? evalStringFromCharCode(int code) {
    if (code < 0 || code > 0x10FFFF) return null;
    return String.fromCharCode(code);
  }

  /// Evaluates `String.fromCharCodes(codes)` within safe bounds.
  static String? evalStringFromCharCodes(List<int> codes) {
    if (codes.length > 4096) return null;
    for (final code in codes) {
      if (code < 0 || code > 0x10FFFF) return null;
    }
    return String.fromCharCodes(codes);
  }

  /// Evaluates a pure `dart:core` [String] method on [target] within safe
  /// bounds, returning `null` for unsupported methods or invalid arguments.
  static String? evalStringMethod(
    String target,
    String methodName, {
    String? str0,
    String? str1,
    int? int0,
    int? int1,
    int? int2,
  }) {
    switch (methodName) {
      case 'replaceFirst':
        if (str0 == null || str1 == null) return null;
        final start = int0 ?? 0;
        if (start < 0 || start > target.length) return null;
        final result = target.replaceFirst(str0, str1, start);
        return result.length <= maxStringLength ? result : null;
      case 'replaceAll':
        if (str0 == null || str1 == null) return null;
        if (str0.isEmpty &&
            target.length * (str1.length + 1) > maxStringLength) {
          return null;
        }
        final result = target.replaceAll(str0, str1);
        return result.length <= maxStringLength ? result : null;
      case 'substring':
        if (int0 == null || int0 < 0 || int0 > target.length) return null;
        if (int1 != null && (int1 < int0 || int1 > target.length)) return null;
        return target.substring(int0, int1);
      case 'toLowerCase':
        return target.toLowerCase();
      case 'toUpperCase':
        return target.toUpperCase();
      case 'trim':
        return target.trim();
      case 'trimLeft':
        return target.trimLeft();
      case 'trimRight':
        return target.trimRight();
      default:
        return null;
    }
  }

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
          (final String l, final String r) =>
            l.length + r.length <= maxStringLength ? l + r : null,
          _ => null,
        },
      BinaryExpression(
        operator: Token(type: TokenType.STAR),
        :final leftOperand,
        :final rightOperand,
      ) =>
        switch ((evalString(leftOperand), evalInt(rightOperand))) {
          (final String l, final int r) => evalStringRepeat(l, r),
          _ => null,
        },
      ConditionalExpression(
        :final condition,
        :final thenExpression,
        :final elseExpression,
      ) =>
        switch (evalBool(condition)) {
          true => evalString(thenExpression),
          false => evalString(elseExpression),
          null => null,
        },
      InstanceCreationExpression() => _evalStringConstructor(expression),
      MethodInvocation() => _evalStringMethodInvocation(expression),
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

  static String? _evalStringConstructor(InstanceCreationExpression expr) {
    final ctor = expr.constructorName.element;
    if (ctor == null || !ctor.library.isDartCore) return null;
    if (ctor.enclosingElement.name != 'String') return null;
    final args = [
      for (final a in expr.argumentList.arguments)
        if (a is Expression) a,
    ];
    if (ctor.name == 'fromCharCode' && args.length == 1) {
      final code = evalInt(args[0]);
      return code == null ? null : evalStringFromCharCode(code);
    }
    if (ctor.name == 'fromCharCodes' && args.length == 1) {
      final codes = evalIntList(args[0]);
      return codes == null ? null : evalStringFromCharCodes(codes);
    }
    return null;
  }

  static String? _evalStringMethodInvocation(MethodInvocation call) {
    final element = call.methodName.element;
    if (element == null || !(element.library?.isDartCore ?? false)) {
      return null;
    }
    final target = call.realTarget;
    if (target == null) return null;
    final methodName = call.methodName.name;
    final positional = [
      for (final a in call.argumentList.arguments)
        if (a is Expression) a,
    ];
    if (target.staticType?.isDartCoreString ?? false) {
      final targetValue = evalString(target);
      if (targetValue == null) return null;
      return switch (methodName) {
        'replaceFirst' when positional.length >= 2 && positional.length <= 3 =>
          evalStringMethod(
            targetValue,
            methodName,
            str0: evalString(positional[0]),
            str1: evalString(positional[1]),
            int0: positional.length == 3 ? evalInt(positional[2]) : null,
          ),
        'replaceAll' when positional.length == 2 => evalStringMethod(
          targetValue,
          methodName,
          str0: evalString(positional[0]),
          str1: evalString(positional[1]),
        ),
        'substring' when positional.isNotEmpty && positional.length <= 2 =>
          evalStringMethod(
            targetValue,
            methodName,
            int0: evalInt(positional[0]),
            int1: positional.length == 2 ? evalInt(positional[1]) : null,
          ),
        'toLowerCase' || 'toUpperCase' || 'trim' || 'trimLeft' || 'trimRight'
            when positional.isEmpty =>
          evalStringMethod(targetValue, methodName),
        _ => null,
      };
    }
    if (methodName == 'join' && positional.length <= 1) {
      final list = evalStringList(target);
      if (list == null) return null;
      final sep = positional.isEmpty ? '' : evalString(positional[0]);
      if (sep == null) return null;
      var totalLen = list.length > 1 ? (list.length - 1) * sep.length : 0;
      for (final item in list) {
        totalLen += item.length;
        if (totalLen > maxStringLength) return null;
      }
      return list.join(sep);
    }
    return null;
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
      ConditionalExpression(
        :final condition,
        :final thenExpression,
        :final elseExpression,
      ) =>
        switch (evalBool(condition)) {
          true => evalInt(thenExpression),
          false => evalInt(elseExpression),
          null => null,
        },
      SimpleIdentifier(:final element) => _computeVariableConstant(
        element,
      )?.toIntValue(),
      PrefixedIdentifier(:final prefix, :final identifier) =>
        (identifier.name == 'length' &&
                (prefix.staticType?.isDartCoreString ?? false))
            ? evalString(prefix)?.length
            : _computeVariableConstant(identifier.element)?.toIntValue(),
      PropertyAccess(:final realTarget, :final propertyName) =>
        (propertyName.name == 'length' &&
                (realTarget.staticType?.isDartCoreString ?? false))
            ? evalString(realTarget)?.length
            : _computeVariableConstant(propertyName.element)?.toIntValue(),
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
