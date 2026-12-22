import 'package:analysis_server_plugin/edit/dart/correction_producer.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer_plugin/utilities/assist/assist.dart';
import 'package:analyzer_plugin/utilities/change_builder/change_builder_core.dart';
import 'package:analyzer_plugin/utilities/range_factory.dart';
import 'package:petitparser_static_analysis/petitparser_static_analysis.dart';

import 'assist_kinds.dart';

/// Assist converting `a | b | c` to `[a, b, c].toChoiceParser()`.
class ConvertPipeChoiceToListChoice extends ResolvedCorrectionProducer {
  ConvertPipeChoiceToListChoice({required super.context});

  @override
  CorrectionApplicability get applicability =>
      CorrectionApplicability.singleLocation;

  @override
  AssistKind get assistKind => PetitParserAssistKinds.convertPipeToListChoice;

  @override
  Future<void> compute(ChangeBuilder builder) async {
    if (!PetitParserTypeChecker.usesPetitParser(libraryElement2)) return;

    final binary = _findTopmostPipe(node);
    if (binary == null) return;

    final branches = <Expression>[];
    _collectPipeBranches(binary, branches);
    if (branches.length < 2) return;

    final itemsText = branches.map(utils.getNodeText).join(', ');
    await builder.addDartFileEdit(file, (builder) {
      builder.addSimpleReplacement(
        range.node(binary),
        '[$itemsText].toChoiceParser()',
      );
    });
  }

  static BinaryExpression? _findTopmostPipe(AstNode node) {
    BinaryExpression? found;
    AstNode? current = node;
    while (current != null) {
      if (current is BinaryExpression && _isParserPipe(current)) {
        found = current;
      } else if (found != null) {
        break;
      }
      if (current is Statement || current is Declaration) break;
      current = current.parent;
    }
    return found;
  }

  static bool _isParserPipe(BinaryExpression expr) =>
      expr.operator.type == TokenType.BAR &&
      PetitParserTypeChecker.isPetitParserMethod(expr.element, name: '|');

  static void _collectPipeBranches(Expression expr, List<Expression> output) {
    if (expr is BinaryExpression && _isParserPipe(expr)) {
      _collectPipeBranches(expr.leftOperand, output);
      _collectPipeBranches(expr.rightOperand, output);
    } else {
      output.add(expr);
    }
  }
}

/// Assist converting `[a, b, c].toChoiceParser()` to `a | b | c` when no
/// custom `failureJoiner:` is specified.
class ConvertListChoiceToPipeChoice extends ResolvedCorrectionProducer {
  ConvertListChoiceToPipeChoice({required super.context});

  @override
  CorrectionApplicability get applicability =>
      CorrectionApplicability.singleLocation;

  @override
  AssistKind get assistKind => PetitParserAssistKinds.convertListToPipeChoice;

  @override
  Future<void> compute(ChangeBuilder builder) async {
    if (!PetitParserTypeChecker.usesPetitParser(libraryElement2)) return;

    final invocation = _findToChoiceParser(node);
    if (invocation == null) return;

    // Do not drop an explicit `failureJoiner:` argument.
    final joiner = PetitParserTypeChecker.namedArgument(
      invocation.argumentList,
      'failureJoiner',
    );
    if (joiner != null &&
        !ConstantEval.isNullConstant(joiner.argumentExpression)) {
      return;
    }

    final target = invocation.realTarget;
    if (target == null) return;
    final list = PetitParserTypeChecker.unwrapParentheses(target);
    if (list is! ListLiteral) return;
    if (!list.elements.every((e) => e is Expression)) return;

    final elements = list.elements.cast<Expression>().toList();
    if (elements.length < 2) return;

    final parts = elements.map((arg) {
      final text = utils.getNodeText(arg);
      return _needsParensInPipe(arg) ? '($text)' : text;
    });

    final replacement = parts.join(' | ');
    final needsOuterParens = _needsOuterParensForPipe(invocation);

    await builder.addDartFileEdit(file, (builder) {
      builder.addSimpleReplacement(
        range.node(invocation),
        needsOuterParens ? '($replacement)' : replacement,
      );
    });
  }

  static bool _needsOuterParensForPipe(Expression expr) {
    final parent = expr.parent;
    if (parent is MethodInvocation && parent.target == expr) return true;
    if (parent is PropertyAccess && parent.target == expr) return true;
    if (parent is IndexExpression && parent.target == expr) return true;
    if (parent is PostfixExpression ||
        parent is PrefixExpression ||
        parent is AwaitExpression) {
      return true;
    }
    if (parent is BinaryExpression &&
        parent.operator.type.precedence > TokenType.BAR.precedence) {
      return true;
    }
    return false;
  }

  static MethodInvocation? _findToChoiceParser(AstNode node) {
    AstNode? current = node;
    while (current != null) {
      if (current is MethodInvocation &&
          PetitParserTypeChecker.isPetitParserMethod(
            current.methodName.element,
            name: 'toChoiceParser',
            enclosingName: 'ChoiceIterableExtension',
          )) {
        return current;
      }
      if (current is Statement || current is Declaration) break;
      current = current.parent;
    }
    return null;
  }

  static bool _needsParensInPipe(Expression expr) =>
      expr is ConditionalExpression || expr is CascadeExpression;
}
