import 'package:analysis_server_plugin/edit/dart/correction_producer.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer_plugin/utilities/change_builder/change_builder_core.dart';
import 'package:analyzer_plugin/utilities/fixes/fixes.dart';
import 'package:analyzer_plugin/utilities/range_factory.dart';
import 'package:petitparser_static_analysis/petitparser_static_analysis.dart';

import 'fix_kinds.dart';

/// Quick fix removing a redundant `.flatten()` (without `message:`) on a
/// parser that already returns the matched `String`.
class RemoveUnnecessaryFlatten extends ResolvedCorrectionProducer {
  RemoveUnnecessaryFlatten({required super.context});

  @override
  CorrectionApplicability get applicability =>
      CorrectionApplicability.acrossSingleFile;

  @override
  FixKind get fixKind => PetitParserFixKinds.removeUnnecessaryFlatten;

  @override
  FixKind get multiFixKind => PetitParserFixKinds.removeUnnecessaryFlattenMulti;

  @override
  Future<void> compute(ChangeBuilder builder) async {
    final invocation = _findFlattenInvocation(node);
    if (invocation == null) return;
    if (PetitParserTypeChecker.namedArgument(
          invocation.argumentList,
          'message',
        ) !=
        null) {
      return;
    }
    final target = invocation.realTarget;
    if (target == null) return;

    await builder.addDartFileEdit(file, (builder) {
      builder.addDeletion(range.endEnd(target, invocation));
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
}
