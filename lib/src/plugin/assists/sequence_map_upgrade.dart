import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';

import '../../static_analysis/static_analysis.dart';

/// Describes a `.map((x) => ...)` invocation on a positional record parser that
/// can be upgraded to `.mapN((x1, x2, ...) => ...)`.
final class RecordMapUpgrade {
  const RecordMapUpgrade({
    required this.mapInvocation,
    required this.arity,
    required this.methodReplacement,
  });

  /// The `.map(...)` [MethodInvocation] being upgraded.
  final MethodInvocation mapInvocation;

  /// Positional record arity (`2..9`).
  final int arity;

  /// Replacement text for `range.startEnd(mapInvocation.methodName, mapInvocation)`.
  final String methodReplacement;
}

/// Returns the positional record arity (`2..9`) of [mapInvocation]'s target
/// parser, or `null` if the target is not a `Parser<(T1, ..., TN)>` with no
/// named fields.
int? recordMapArity(MethodInvocation mapInvocation) {
  final target = mapInvocation.realTarget;
  if (target == null) return null;
  final parserType = PetitParserTypeChecker.asParserType(target.staticType);
  if (parserType == null || parserType.typeArguments.length != 1) return null;
  final valueType = parserType.typeArguments.single;
  if (valueType is! RecordType || valueType.namedFields.isNotEmpty) return null;
  final arity = valueType.positionalFields.length;
  if (arity < 2 || arity > 9) return null;
  return arity;
}

/// Inspects whether [mapInvocation] is a PetitParser `.map((x) => ...)` call on
/// a positional record parser (`Parser<(T1, ..., TN)>`, `2 <= N <= 9`) whose
/// callback only accesses positional fields `x.$1..x.$N` (and uses at least one
/// field), returning the positional arity when upgradeable to `.mapN(...)`.
///
/// Unlike [tryBuildRecordMapUpgrade], this performs no source-text rewriting.
int? matchRecordMapArity(MethodInvocation mapInvocation) =>
    _analyzeRecordMap(mapInvocation)?.arity;

/// Inspects whether [mapInvocation] is a PetitParser `.map((x) => ...)` call on
/// a positional record parser (`Parser<(T1, ..., TN)>`, `2 <= N <= 9`) whose
/// callback only accesses positional fields `x.$1..x.$N` (and uses at least one
/// field), returning a [RecordMapUpgrade] for `.map<N>(...)` when safe.
RecordMapUpgrade? tryBuildRecordMapUpgrade({
  required MethodInvocation mapInvocation,
  required String Function(AstNode) getNodeText,
}) {
  final analysis = _analyzeRecordMap(mapInvocation);
  if (analysis == null) return null;

  final arity = analysis.arity;
  final paramName = analysis.paramName;
  final body = analysis.body;
  final collector = analysis.collector;

  // Allocate collision-free 1-based parameter names matching `.$1..$arity`,
  // using `_` wildcards (Dart 3.7+) for unused slots.
  final baseName = (paramName == null || paramName.isEmpty || paramName == '_')
      ? 'x'
      : paramName;
  final usedNames = <String>{...collector.bodyIdentifiers};
  final generatedParams = List<String>.filled(arity, '_');

  for (var i = 0; i < arity; i++) {
    final slot = i + 1;
    if (!collector.usedSlots.contains(slot)) continue;
    var candidate = '$baseName$slot';
    while (usedNames.contains(candidate)) {
      candidate = '${candidate}_';
    }
    usedNames.add(candidate);
    generatedParams[i] = candidate;
  }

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
      generatedParams[replacement.slot - 1],
    );
  }

  final typeArgsText = mapInvocation.typeArguments == null
      ? ''
      : getNodeText(mapInvocation.typeArguments!);
  final namedArgs = [
    for (final arg in mapInvocation.argumentList.arguments)
      if (arg is NamedArgument) getNodeText(arg),
  ];
  final extraNamed = namedArgs.isEmpty ? '' : ', ${namedArgs.join(', ')}';
  final paramsText = generatedParams.join(', ');

  return RecordMapUpgrade(
    mapInvocation: mapInvocation,
    arity: arity,
    methodReplacement:
        'map$arity$typeArgsText(($paramsText) $rewrittenBody$extraNamed)',
  );
}

final class _RecordMapAnalysis {
  const _RecordMapAnalysis({
    required this.arity,
    required this.paramName,
    required this.body,
    required this.collector,
  });

  final int arity;
  final String? paramName;
  final FunctionBody body;
  final _RecordFieldAccessCollector collector;
}

_RecordMapAnalysis? _analyzeRecordMap(MethodInvocation mapInvocation) {
  if (!PetitParserTypeChecker.isPetitParserMethod(
    mapInvocation.methodName.element,
    name: 'map',
  )) {
    return null;
  }

  final arity = recordMapArity(mapInvocation);
  if (arity == null) return null;

  final positional = PetitParserTypeChecker.positionalArguments(
    mapInvocation.argumentList,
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

  final collector = _RecordFieldAccessCollector(
    paramElement: paramElement,
    arity: arity,
  );
  body.accept(collector);
  if (collector.hasUnsupportedUse || collector.usedSlots.isEmpty) return null;

  return _RecordMapAnalysis(
    arity: arity,
    paramName: paramName,
    body: body,
    collector: collector,
  );
}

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
/// element indices `v[0]..v[arity - 1]` (and uses at least one index),
/// returning a [SequenceMapUpgrade] for `.map<arity>(...)` when safe.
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
  if (collector.hasUnsupportedUse || collector.usedIndices.isEmpty) return null;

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

final class _RecordFieldReplacement {
  const _RecordFieldReplacement(this.expression, this.slot);

  final Expression expression;
  final int slot;
}

final class _RecordFieldAccessCollector extends RecursiveAstVisitor<void> {
  _RecordFieldAccessCollector({
    required this.paramElement,
    required this.arity,
  });

  static final RegExp _positionalFieldPattern = RegExp(r'^\$([1-9])$');

  final Element? paramElement;
  final int arity;

  bool hasUnsupportedUse = false;
  final Set<int> usedSlots = {};
  final List<_RecordFieldReplacement> replacements = [];
  final Set<String> bodyIdentifiers = {};

  int? _parseSlot(String fieldName) {
    final match = _positionalFieldPattern.firstMatch(fieldName);
    if (match == null) return null;
    final slot = int.tryParse(match.group(1)!);
    if (slot == null || slot < 1 || slot > arity) return null;
    return slot;
  }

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
  void visitPrefixedIdentifier(PrefixedIdentifier node) {
    if (paramElement != null && node.prefix.element == paramElement) {
      final slot = _parseSlot(node.identifier.name);
      if (slot != null) {
        usedSlots.add(slot);
        replacements.add(_RecordFieldReplacement(node, slot));
        return;
      }
      hasUnsupportedUse = true;
      return;
    }
    super.visitPrefixedIdentifier(node);
  }

  @override
  void visitPropertyAccess(PropertyAccess node) {
    if (!node.isNullAware && !node.isCascaded && paramElement != null) {
      final target = PetitParserTypeChecker.unwrapParentheses(node.realTarget);
      if (target is SimpleIdentifier && target.element == paramElement) {
        final slot = _parseSlot(node.propertyName.name);
        if (slot != null) {
          usedSlots.add(slot);
          replacements.add(_RecordFieldReplacement(node, slot));
          return;
        }
        hasUnsupportedUse = true;
        return;
      }
    }
    super.visitPropertyAccess(node);
  }

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    bodyIdentifiers.add(node.name);
    if (paramElement != null && node.element == paramElement) {
      hasUnsupportedUse = true;
    }
  }
}
