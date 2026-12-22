import 'package:analysis_server_plugin/edit/dart/correction_producer.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer_plugin/utilities/change_builder/change_builder_core.dart';
import 'package:analyzer_plugin/utilities/fixes/fixes.dart';
import 'package:analyzer_plugin/utilities/range_factory.dart';
import 'package:petitparser_static_analysis/petitparser_static_analysis.dart';

import 'fix_kinds.dart';

/// Quick fix adding a `message:` named argument to `.flatten()`.
class AddFlattenMessage extends ResolvedCorrectionProducer {
  AddFlattenMessage({required super.context});

  @override
  CorrectionApplicability get applicability =>
      CorrectionApplicability.singleLocation;

  @override
  FixKind get fixKind => PetitParserFixKinds.addFlattenMessage;

  @override
  Future<void> compute(ChangeBuilder builder) async {
    final invocation = node is MethodInvocation
        ? node as MethodInvocation
        : node.thisOrAncestorOfType<MethodInvocation>();
    if (invocation == null) return;
    if (!PetitParserTypeChecker.isPetitParserMethod(
      invocation.methodName.element,
      name: 'flatten',
      enclosingName: 'FlattenParserExtension',
    )) {
      return;
    }

    final existingMessage = PetitParserTypeChecker.namedArgument(
      invocation.argumentList,
      'message',
    );
    if (existingMessage != null) {
      if (!ConstantEval.isNullConstant(existingMessage.argumentExpression)) {
        return;
      }
      await builder.addDartFileEdit(file, (builder) {
        builder.addSimpleReplacement(
          range.node(existingMessage.argumentExpression),
          "'expected'",
        );
      });
      return;
    }

    final args = invocation.argumentList;
    await builder.addDartFileEdit(file, (builder) {
      if (args.arguments.isEmpty) {
        builder.addSimpleReplacement(range.node(args), "(message: 'expected')");
      } else {
        builder.addSimpleInsertion(
          args.rightParenthesis.offset,
          ", message: 'expected'",
        );
      }
    });
  }
}
