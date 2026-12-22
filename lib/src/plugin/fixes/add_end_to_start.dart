import 'package:analysis_server_plugin/edit/dart/correction_producer.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer_plugin/utilities/change_builder/change_builder_core.dart';
import 'package:analyzer_plugin/utilities/fixes/fixes.dart';
import 'package:analyzer_plugin/utilities/range_factory.dart';

import '../rules/ast/missing_end_on_start.dart';
import 'fix_kinds.dart';

/// Quick fix appending `.end()` to every unanchored returned parser in
/// `start()`.
class AddEndToStart extends ResolvedCorrectionProducer {
  AddEndToStart({required super.context});

  @override
  CorrectionApplicability get applicability =>
      CorrectionApplicability.singleLocation;

  @override
  FixKind get fixKind => PetitParserFixKinds.addEndToStart;

  @override
  Future<void> compute(ChangeBuilder builder) async {
    final method = node.thisOrAncestorOfType<MethodDeclaration>();
    if (method == null || method.name.lexeme != 'start') return;

    final targets = <Expression>[];
    final body = method.body;
    if (body is ExpressionFunctionBody) {
      if (!MissingEndOnStartRule.anchorsEndOfInput(body.expression)) {
        targets.add(body.expression);
      }
    } else if (body is BlockFunctionBody) {
      for (final expr in MissingEndOnStartRule.collectReturns(body.block)) {
        if (!MissingEndOnStartRule.anchorsEndOfInput(expr)) {
          targets.add(expr);
        }
      }
    }
    if (targets.isEmpty) return;

    await builder.addDartFileEdit(file, (builder) {
      for (final expr in targets) {
        if (_needsParenthesesForPostfix(expr)) {
          builder.addSimpleReplacement(
            range.node(expr),
            '(${utils.getNodeText(expr)}).end()',
          );
        } else {
          builder.addSimpleInsertion(expr.end, '.end()');
        }
      }
    });
  }

  static bool _needsParenthesesForPostfix(Expression expr) =>
      expr is BinaryExpression ||
      expr is ConditionalExpression ||
      expr is CascadeExpression ||
      expr is AssignmentExpression ||
      expr is PrefixExpression ||
      expr is AsExpression ||
      expr is IsExpression;
}
