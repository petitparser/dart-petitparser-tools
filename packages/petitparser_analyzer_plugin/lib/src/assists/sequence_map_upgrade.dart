import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:petitparser_static_analysis/petitparser_static_analysis.dart';

/// Describes a chained `.map((v) => ...)` invocation that can be upgraded to
/// `.mapN((v0, v1, ...) => ...)` when converting a list sequence to `seqN`.
final class SequenceMapUpgrade {
  const SequenceMapUpgrade({
    required this.mapInvocation,
    required this.mapCallSuffix,
  });

  /// The outer `.map(...)` [MethodInvocation] to include in the replacement
  /// range.
  final MethodInvocation mapInvocation;

  /// The replacement suffix starting with `.mapN(...)`.
  final String mapCallSuffix;
}

/// Inspects whether [sequenceExpression] is immediately followed by a
/// PetitParser `.map((v) => ...)` call whose callback only accesses constant
/// element indices `v[0]..v[arity - 1]` (or ignores its parameter), returning
/// a [SequenceMapUpgrade] for `.map<arity>(...)` when safe.
SequenceMapUpgrade? tryBuildSequenceMapUpgrade({
  required Expression sequenceExpression,
  required int arity,
  required String Function(AstNode) getNodeText,
}) {
  if (arity < 2 || arity > 9) return null;

  // Walk past any outer parentheses directly wrapping the sequence, e.g.
  // `(char('a') & char('b')).map((v) => ...)`.
  AstNode target = sequenceExpression;
  while (target.parent is ParenthesizedExpression) {
    target = target.parent!;
  }

  final parent = target.parent;
  if (parent is! MethodInvocation || parent.realTarget != target) return null;
  if (!PetitParserTypeChecker.isPetitParserMethod(
    parent.methodName.element,
    name: 'map',
  )) {
    return null;
  }

  final positional = PetitParserTypeChecker.positionalArguments(
    parent.argumentList,
  );
  if (positional.length != 1) return null;

  final callback = PetitParserTypeChecker.unwrapParentheses(positional.first);
  if (callback is! FunctionExpression) return null;
  if (callback.typeParameters != null) return null;
  final body = callback.body;
  if (body.keyword != null) return null; // Reject async / sync* / async*.
  if (body is! ExpressionFunctionBody && body is! BlockFunctionBody) {
    return null;
  }

  final params = callback.parameters?.parameters;
  if (params == null || params.length != 1) return null;
  final param = params.single;
  if (param is! RegularFormalParameter || param.isNamed || param.isOptional) {
    return null;
  }

  final paramName = param.name?.lexeme;
  final paramElement = param.declaredFragment?.element;

  final collector = _IndexAccessCollector(
    paramElement: paramElement,
    arity: arity,
  );
  body.accept(collector);
  if (collector.hasUnsupportedUse) return null;

  // Allocate collision-free parameter names for each used index, using `_`
  // wildcards (Dart 3.7+) for unused slots.
  final baseName = (paramName == null || paramName.isEmpty || paramName == '_')
      ? 'v'
      : paramName;
  final usedNames = <String>{...collector.bodyIdentifiers};
  final generatedParams = List<String>.filled(arity, '_');

  for (var i = 0; i < arity; i++) {
    if (!collector.usedIndices.contains(i)) continue;
    var candidate = '$baseName$i';
    while (usedNames.contains(candidate)) {
      candidate = '${candidate}_';
    }
    usedNames.add(candidate);
    generatedParams[i] = candidate;
  }

  // Rewrite `v[i]` index expressions inside the callback body text from right
  // to left so offsets stay valid.
  final bodyText = getNodeText(body);
  final bodyOffset = body.offset;
  final replacements = [...collector.replacements]
    ..sort((a, b) => b.expression.offset.compareTo(a.expression.offset));

  var rewrittenBody = bodyText;
  for (final replacement in replacements) {
    final start = replacement.expression.offset - bodyOffset;
    final end = replacement.expression.end - bodyOffset;
    rewrittenBody = rewrittenBody.replaceRange(
      start,
      end,
      generatedParams[replacement.index],
    );
  }

  final typeArgsText = parent.typeArguments == null
      ? ''
      : getNodeText(parent.typeArguments!);
  final namedArgs = [
    for (final arg in parent.argumentList.arguments)
      if (arg is NamedArgument) getNodeText(arg),
  ];
  final extraNamed = namedArgs.isEmpty ? '' : ', ${namedArgs.join(', ')}';
  final paramsText = generatedParams.join(', ');

  return SequenceMapUpgrade(
    mapInvocation: parent,
    mapCallSuffix:
        '.map$arity$typeArgsText(($paramsText) $rewrittenBody$extraNamed)',
  );
}

final class _IndexReplacement {
  const _IndexReplacement(this.expression, this.index);

  final IndexExpression expression;
  final int index;
}

final class _IndexAccessCollector extends RecursiveAstVisitor<void> {
  _IndexAccessCollector({required this.paramElement, required this.arity});

  final Element? paramElement;
  final int arity;

  bool hasUnsupportedUse = false;
  final Set<int> usedIndices = {};
  final List<_IndexReplacement> replacements = [];
  final Set<String> bodyIdentifiers = {};

  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    bodyIdentifiers.add(node.name.lexeme);
    super.visitVariableDeclaration(node);
  }

  @override
  void visitRegularFormalParameter(RegularFormalParameter node) {
    final name = node.name?.lexeme;
    if (name != null) bodyIdentifiers.add(name);
    super.visitRegularFormalParameter(node);
  }

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    bodyIdentifiers.add(node.name);
    if (paramElement == null || node.element != paramElement) {
      super.visitSimpleIdentifier(node);
      return;
    }

    final parent = node.parent;
    if (parent is IndexExpression &&
        parent.target == node &&
        parent.question == null &&
        !_isMutated(parent)) {
      final index = ConstantEval.evalInt(parent.index);
      if (index != null && index >= 0 && index < arity) {
        usedIndices.add(index);
        replacements.add(_IndexReplacement(parent, index));
        return;
      }
    }

    hasUnsupportedUse = true;
  }

  static bool _isMutated(IndexExpression node) {
    final parent = node.parent;
    if (parent is AssignmentExpression && parent.leftHandSide == node) {
      return true;
    }
    if (parent is PrefixExpression &&
        (parent.operator.lexeme == '++' || parent.operator.lexeme == '--')) {
      return true;
    }
    if (parent is PostfixExpression &&
        (parent.operator.lexeme == '++' || parent.operator.lexeme == '--')) {
      return true;
    }
    return false;
  }
}
