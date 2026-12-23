import 'package:analysis_server_plugin/edit/dart/correction_producer.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer_plugin/utilities/assist/assist.dart';
import 'package:analyzer_plugin/utilities/change_builder/change_builder_core.dart';
import 'package:analyzer_plugin/utilities/range_factory.dart';

import '../../static_analysis/static_analysis.dart';
import 'assist_kinds.dart';
import 'sequence_map_upgrade.dart';

/// Assist converting `[a, b, ...].toSequenceParser()` to `seqN(a, b, ...)`.
class ConvertListSequenceToTypedSequence extends ResolvedCorrectionProducer {
  ConvertListSequenceToTypedSequence({required super.context});

  String _seqName = 'seq2';

  @override
  CorrectionApplicability get applicability =>
      CorrectionApplicability.singleLocation;

  @override
  AssistKind get assistKind =>
      PetitParserAssistKinds.convertListToTypedSequence;

  @override
  List<String> get assistArguments => [_seqName];

  @override
  Future<void> compute(ChangeBuilder builder) async {
    if (!PetitParserTypeChecker.usesPetitParser(libraryElement2)) return;

    final invocation = _findToSequenceParser(node);
    if (invocation == null) return;

    final target = invocation.realTarget;
    if (target == null) return;
    final list = PetitParserTypeChecker.unwrapParentheses(target);
    if (list is! ListLiteral) return;
    if (!list.elements.every((e) => e is Expression)) return;

    final elements = list.elements.cast<Expression>().toList();
    if (elements.length < 2 || elements.length > 9) return;

    _seqName = 'seq${elements.length}';
    final prefix = PetitParserTypeChecker.importPrefixFor(
      unitResult.libraryFragment,
      _seqName,
    );
    final qualified = prefix == null ? _seqName : '$prefix.$_seqName';
    final args = elements.map(utils.getNodeText).join(', ');
    final mapUpgrade = tryBuildSequenceMapUpgrade(
      sequenceExpression: invocation,
      arity: elements.length,
      getNodeText: utils.getNodeText,
    );

    await builder.addDartFileEdit(file, (builder) {
      if (mapUpgrade != null) {
        builder.addSimpleReplacement(
          range.node(mapUpgrade.mapInvocation),
          '$qualified($args)${mapUpgrade.mapCallSuffix}',
        );
      } else {
        builder.addSimpleReplacement(
          range.node(invocation),
          '$qualified($args)',
        );
      }
    });
  }

  static MethodInvocation? _findToSequenceParser(AstNode node) {
    AstNode? current = node;
    while (current != null) {
      if (current is MethodInvocation &&
          PetitParserTypeChecker.isPetitParserMethod(
            current.methodName.element,
            name: 'toSequenceParser',
            enclosingName: 'SequenceIterableExtension',
          )) {
        return current;
      }
      if (current is Statement || current is Declaration) break;
      current = current.parent;
    }
    return null;
  }
}

/// Assist converting `seqN(a, b, ...)` to `[a, b, ...].toSequenceParser()`.
class ConvertTypedSequenceToListSequence extends ResolvedCorrectionProducer {
  ConvertTypedSequenceToListSequence({required super.context});

  @override
  CorrectionApplicability get applicability =>
      CorrectionApplicability.singleLocation;

  @override
  AssistKind get assistKind =>
      PetitParserAssistKinds.convertTypedSequenceToList;

  @override
  Future<void> compute(ChangeBuilder builder) async {
    if (!PetitParserTypeChecker.usesPetitParser(libraryElement2)) return;

    final invocation = _findTypedSeq(node);
    if (invocation == null) return;

    final args = PetitParserTypeChecker.positionalArguments(
      invocation.argumentList,
    );
    if (args.length < 2) return;

    final elementsText = args.map(utils.getNodeText).join(', ');
    await builder.addDartFileEdit(file, (builder) {
      builder.addSimpleReplacement(
        range.node(invocation),
        '[$elementsText].toSequenceParser()',
      );
    });
  }
}

/// Assist converting `a & b` (and chains `a & b & c`) to `seqN(a, b, ...)`.
class ConvertAmpersandToTypedSequence extends ResolvedCorrectionProducer {
  ConvertAmpersandToTypedSequence({required super.context});

  String _seqName = 'seq2';

  @override
  CorrectionApplicability get applicability =>
      CorrectionApplicability.singleLocation;

  @override
  AssistKind get assistKind =>
      PetitParserAssistKinds.convertAmpersandToTypedSequence;

  @override
  List<String> get assistArguments => [_seqName];

  @override
  Future<void> compute(ChangeBuilder builder) async {
    if (!PetitParserTypeChecker.usesPetitParser(libraryElement2)) return;

    final binary = _findTopmostAmpersand(node);
    if (binary == null) return;

    final operands = <Expression>[];
    _collectAmpersandOperands(binary, operands);
    if (operands.length < 2 || operands.length > 9) return;

    _seqName = 'seq${operands.length}';
    final prefix = PetitParserTypeChecker.importPrefixFor(
      unitResult.libraryFragment,
      _seqName,
    );
    final qualified = prefix == null ? _seqName : '$prefix.$_seqName';
    final argsText = operands.map(utils.getNodeText).join(', ');
    final mapUpgrade = tryBuildSequenceMapUpgrade(
      sequenceExpression: binary,
      arity: operands.length,
      getNodeText: utils.getNodeText,
    );

    await builder.addDartFileEdit(file, (builder) {
      if (mapUpgrade != null) {
        builder.addSimpleReplacement(
          range.node(mapUpgrade.mapInvocation),
          '$qualified($argsText)${mapUpgrade.mapCallSuffix}',
        );
      } else {
        builder.addSimpleReplacement(
          range.node(binary),
          '$qualified($argsText)',
        );
      }
    });
  }

  static BinaryExpression? _findTopmostAmpersand(AstNode node) {
    BinaryExpression? found;
    AstNode? current = node;
    while (current != null) {
      if (current is BinaryExpression && _isParserAmpersand(current)) {
        found = current;
      } else if (found != null) {
        break;
      }
      if (current is Statement || current is Declaration) break;
      current = current.parent;
    }
    return found;
  }

  static bool _isParserAmpersand(BinaryExpression expr) =>
      expr.operator.type == TokenType.AMPERSAND &&
      PetitParserTypeChecker.isPetitParserMethod(expr.element, name: '&');

  static void _collectAmpersandOperands(
    Expression expr,
    List<Expression> output,
  ) {
    if (expr is BinaryExpression && _isParserAmpersand(expr)) {
      _collectAmpersandOperands(expr.leftOperand, output);
      _collectAmpersandOperands(expr.rightOperand, output);
    } else {
      output.add(expr);
    }
  }
}

/// Assist converting `seqN(a, b, ...)` to `a & b & ...`.
class ConvertTypedSequenceToAmpersand extends ResolvedCorrectionProducer {
  ConvertTypedSequenceToAmpersand({required super.context});

  @override
  CorrectionApplicability get applicability =>
      CorrectionApplicability.singleLocation;

  @override
  AssistKind get assistKind =>
      PetitParserAssistKinds.convertTypedSequenceToAmpersand;

  @override
  Future<void> compute(ChangeBuilder builder) async {
    if (!PetitParserTypeChecker.usesPetitParser(libraryElement2)) return;

    final invocation = _findTypedSeq(node);
    if (invocation == null) return;

    final args = PetitParserTypeChecker.positionalArguments(
      invocation.argumentList,
    );
    if (args.length < 2) return;

    final parts = args.map((arg) {
      final text = utils.getNodeText(arg);
      return _needsParensInAmpersand(arg) ? '($text)' : text;
    });

    final replacement = parts.join(' & ');
    final needsOuterParens = _needsOuterParensForAmpersand(invocation);

    await builder.addDartFileEdit(file, (builder) {
      builder.addSimpleReplacement(
        range.node(invocation),
        needsOuterParens ? '($replacement)' : replacement,
      );
    });
  }

  static bool _needsOuterParensForAmpersand(Expression expr) {
    final parent = expr.parent;
    if (parent is MethodInvocation && parent.target == expr) return true;
    if (parent is PropertyAccess && parent.target == expr) return true;
    if (parent is IndexExpression && parent.target == expr) return true;
    if (parent is PostfixExpression ||
        parent is PrefixExpression ||
        parent is AwaitExpression) {
      return true;
    }
    if (parent is BinaryExpression) {
      if (parent.operator.type.precedence > TokenType.AMPERSAND.precedence) {
        return true;
      }
      if (parent.operator.type == TokenType.AMPERSAND &&
          parent.rightOperand == expr) {
        return true;
      }
    }
    return false;
  }

  static bool _needsParensInAmpersand(Expression expr) =>
      (expr is BinaryExpression &&
          expr.operator.type.precedence <= TokenType.AMPERSAND.precedence &&
          expr.operator.type != TokenType.AMPERSAND) ||
      expr is ConditionalExpression ||
      expr is CascadeExpression ||
      expr is AssignmentExpression;
}

MethodInvocation? _findTypedSeq(AstNode node) {
  AstNode? current = node;
  while (current != null) {
    if (current is MethodInvocation &&
        PetitParserTypeChecker.isTopLevelCallIn(
          current,
          PetitParserTypeChecker.typedSequenceFunctions,
        )) {
      return current;
    }
    if (current is Statement || current is Declaration) break;
    current = current.parent;
  }
  return null;
}

/// Assist converting `.map((x) => ...)` on a positional record parser to
/// `.mapN((x1, x2, ...) => ...)`.
class ConvertMapToTypedMap extends ResolvedCorrectionProducer {
  ConvertMapToTypedMap({required super.context});

  String _mapName = 'map2';

  @override
  CorrectionApplicability get applicability =>
      CorrectionApplicability.singleLocation;

  @override
  AssistKind get assistKind => PetitParserAssistKinds.convertMapToTypedMap;

  @override
  List<String> get assistArguments => [_mapName];

  @override
  Future<void> compute(ChangeBuilder builder) async {
    if (!PetitParserTypeChecker.usesPetitParser(libraryElement2)) return;

    final invocation = _findMapInvocation(node);
    if (invocation == null) return;

    final upgrade = tryBuildRecordMapUpgrade(
      mapInvocation: invocation,
      getNodeText: utils.getNodeText,
    );
    if (upgrade == null) return;

    _mapName = 'map${upgrade.arity}';
    await builder.addDartFileEdit(file, (builder) {
      builder.addSimpleReplacement(
        range.startEnd(invocation.methodName, invocation),
        upgrade.methodReplacement,
      );
    });
  }

  static MethodInvocation? _findMapInvocation(AstNode node) {
    AstNode? current = node;
    while (current != null) {
      if (current is MethodInvocation &&
          PetitParserTypeChecker.isPetitParserMethod(
            current.methodName.element,
            name: 'map',
          )) {
        return current;
      }
      if (current is Statement || current is Declaration) break;
      current = current.parent;
    }
    return null;
  }
}
