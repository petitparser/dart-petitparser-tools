import 'package:analysis_server_plugin/edit/dart/correction_producer.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer_plugin/utilities/change_builder/change_builder_core.dart';
import 'package:analyzer_plugin/utilities/fixes/fixes.dart';
import 'package:analyzer_plugin/utilities/range_factory.dart';

import '../../static_analysis/static_analysis.dart';
import 'choice_ast_helpers.dart';
import 'fix_kinds.dart';

/// Quick fix collapsing `seqN(char('a'), string('bc')).flatten(message: '...')`
/// (or equivalent list/`&` literal sequences) into `string('abc', message: '...')`.
class CollapseStringSequence extends ResolvedCorrectionProducer {
  CollapseStringSequence({required super.context});

  @override
  CorrectionApplicability get applicability =>
      CorrectionApplicability.acrossSingleFile;

  @override
  FixKind get fixKind => PetitParserFixKinds.collapseStringSequence;

  @override
  FixKind get multiFixKind => PetitParserFixKinds.collapseStringSequenceMulti;

  @override
  Future<void> compute(ChangeBuilder builder) async {
    final flattenCall = _findFlattenInvocation(node);
    if (flattenCall == null) return;
    final messageArg = PetitParserTypeChecker.namedArgument(
      flattenCall.argumentList,
      'message',
    );
    if (messageArg == null) return;
    final target = flattenCall.realTarget;
    if (target == null) return;

    final elements = _extractSequenceElements(target);
    if (elements == null || elements.length < 2) return;

    final buffer = StringBuffer();
    for (final elem in elements) {
      final literal = _extractExactLiteral(elem);
      if (literal == null) return;
      buffer.write(literal);
    }

    final prefix = PetitParserTypeChecker.importPrefixFor(
      unitResult.libraryFragment,
      'string',
    );
    final prefixDot = prefix == null ? '' : '$prefix.';
    final escaped = ChoiceAstHelpers.escapeSingleQuoted(buffer.toString());
    final messageText = utils.getNodeText(messageArg.argumentExpression);
    final replacement = "${prefixDot}string('$escaped', message: $messageText)";

    await builder.addDartFileEdit(file, (builder) {
      builder.addSimpleReplacement(range.node(flattenCall), replacement);
    });
  }

  MethodInvocation? _findFlattenInvocation(AstNode start) {
    AstNode? current = start;
    while (current != null) {
      if (current is MethodInvocation &&
          current.methodName.name == 'flatten' &&
          current.realTarget != null &&
          PetitParserTypeChecker.isParserType(current.realTarget!.staticType)) {
        return current;
      }
      current = current.parent;
    }
    return null;
  }

  List<Expression>? _extractSequenceElements(Expression expr) {
    final unwrapped = PetitParserTypeChecker.unwrapParentheses(expr);
    if (unwrapped is MethodInvocation) {
      if (PetitParserTypeChecker.isTopLevelCallIn(
        unwrapped,
        PetitParserTypeChecker.typedSequenceFunctions,
      )) {
        return PetitParserTypeChecker.positionalArguments(
          unwrapped.argumentList,
        );
      }
      if (unwrapped.methodName.name == 'toSequenceParser') {
        final listTarget = unwrapped.realTarget;
        if (listTarget != null) {
          final listUnwrapped = PetitParserTypeChecker.unwrapParentheses(
            listTarget,
          );
          if (listUnwrapped is ListLiteral) {
            final result = <Expression>[];
            for (final elem in listUnwrapped.elements) {
              if (elem is! Expression) return null;
              result.add(elem);
            }
            return result;
          }
        }
      }
      if (unwrapped.methodName.name == 'seq' &&
          unwrapped.realTarget != null &&
          PetitParserTypeChecker.isParserType(
            unwrapped.realTarget!.staticType,
          )) {
        final result = <Expression>[];
        if (_collectSeqElements(unwrapped, result)) {
          return result;
        }
      }
    }
    if (unwrapped is BinaryExpression &&
        unwrapped.operator.type == TokenType.AMPERSAND &&
        PetitParserTypeChecker.isParserType(unwrapped.staticType)) {
      final result = <Expression>[];
      _collectAmpersandElements(unwrapped, result);
      return result;
    }
    return null;
  }

  bool _collectSeqElements(MethodInvocation call, List<Expression> out) {
    final target = call.realTarget;
    final positional = PetitParserTypeChecker.positionalArguments(
      call.argumentList,
    );
    if (target == null || positional.length != 1) return false;
    final unwrappedTarget = PetitParserTypeChecker.unwrapParentheses(target);
    if (unwrappedTarget is MethodInvocation &&
        unwrappedTarget.methodName.name == 'seq' &&
        unwrappedTarget.realTarget != null &&
        PetitParserTypeChecker.isParserType(
          unwrappedTarget.realTarget!.staticType,
        )) {
      if (!_collectSeqElements(unwrappedTarget, out)) return false;
    } else {
      out.add(target);
    }
    out.add(positional.single);
    return true;
  }

  void _collectAmpersandElements(BinaryExpression expr, List<Expression> out) {
    final left = expr.leftOperand;
    if (left is BinaryExpression &&
        left.operator.type == TokenType.AMPERSAND &&
        PetitParserTypeChecker.isParserType(left.staticType)) {
      _collectAmpersandElements(left, out);
    } else {
      out.add(left);
    }
    out.add(expr.rightOperand);
  }

  String? _extractExactLiteral(Expression expr) {
    final unwrapped = PetitParserTypeChecker.unwrapParentheses(expr);
    if (unwrapped is! MethodInvocation) return null;
    final isChar = PetitParserTypeChecker.isTopLevelCall(unwrapped, 'char');
    final isString = PetitParserTypeChecker.isTopLevelCall(unwrapped, 'string');
    if (!isChar && !isString) return null;

    final ignoreCaseArg = PetitParserTypeChecker.namedArgument(
      unwrapped.argumentList,
      'ignoreCase',
    );
    if (ignoreCaseArg != null &&
        ConstantEval.evalBool(ignoreCaseArg.argumentExpression) != false) {
      return null;
    }
    final unicodeArg = PetitParserTypeChecker.namedArgument(
      unwrapped.argumentList,
      'unicode',
    );
    if (unicodeArg != null &&
        ConstantEval.evalBool(unicodeArg.argumentExpression) != false) {
      return null;
    }

    final positional = PetitParserTypeChecker.positionalArguments(
      unwrapped.argumentList,
    );
    if (positional.length != 1) return null;
    final value = ConstantEval.evalString(positional.single);
    if (value == null) return null;
    if (isChar && value.length != 1) return null;
    return value;
  }
}
