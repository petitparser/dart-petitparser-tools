import 'package:analysis_server_plugin/edit/dart/correction_producer.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer_plugin/utilities/change_builder/change_builder_core.dart';
import 'package:analyzer_plugin/utilities/fixes/fixes.dart';
import 'package:analyzer_plugin/utilities/range_factory.dart';

import '../../static_analysis/static_analysis.dart';
import 'fix_kinds.dart';

/// Quick fix replacing `a | b | c` with `[a, b, c].toChoiceParser()`.
class ReplaceWithChoiceParser extends ResolvedCorrectionProducer {
  ReplaceWithChoiceParser({required super.context});

  @override
  CorrectionApplicability get applicability =>
      CorrectionApplicability.acrossSingleFile;

  @override
  FixKind get fixKind => PetitParserFixKinds.replaceWithChoiceParser;

  @override
  FixKind get multiFixKind => PetitParserFixKinds.replaceWithChoiceParserMulti;

  @override
  Future<void> compute(ChangeBuilder builder) async {
    final binary = _findTopmostPipe(node);
    if (binary == null) return;

    final branches = <Expression>[];
    _collectPipeBranches(binary, branches);
    if (branches.length < 2) return;

    final AstNode replaceNode = binary.parent is ParenthesizedExpression
        ? binary.parent!
        : binary;
    final itemsText = branches.map(utils.getNodeText).join(', ');
    await builder.addDartFileEdit(file, (builder) {
      builder.addSimpleReplacement(
        range.node(replaceNode),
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
