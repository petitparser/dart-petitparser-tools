import 'package:analysis_server_plugin/edit/dart/correction_producer.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer_plugin/utilities/change_builder/change_builder_core.dart';
import 'package:analyzer_plugin/utilities/fixes/fixes.dart';
import 'package:analyzer_plugin/utilities/range_factory.dart';
import 'package:petitparser_static_analysis/petitparser_static_analysis.dart';

import 'fix_kinds.dart';

/// Quick fix unwrapping a redundant `.optional()` around an already-nullable
/// parser (not offered for `.optionalWith(...)`, which supplies a default
/// value).
class RemoveUnreachableOptional extends ResolvedCorrectionProducer {
  RemoveUnreachableOptional({required super.context});

  @override
  CorrectionApplicability get applicability =>
      CorrectionApplicability.acrossSingleFile;

  @override
  FixKind get fixKind => PetitParserFixKinds.removeUnreachableOptional;

  @override
  FixKind get multiFixKind =>
      PetitParserFixKinds.removeUnreachableOptionalMulti;

  @override
  Future<void> compute(ChangeBuilder builder) async {
    final invocation = _findOptionalInvocation(node);
    if (invocation == null) return;
    final target = invocation.realTarget;
    if (target == null) return;

    await builder.addDartFileEdit(file, (builder) {
      builder.addDeletion(range.endEnd(target, invocation));
    });
  }

  MethodInvocation? _findOptionalInvocation(AstNode start) {
    AstNode? current = start;
    while (current != null) {
      if (current is MethodInvocation &&
          current.methodName.name == 'optional' &&
          current.argumentList.arguments.isEmpty &&
          current.realTarget != null &&
          PetitParserTypeChecker.isParserType(current.realTarget!.staticType)) {
        return current;
      }
      current = current.parent;
    }
    return null;
  }
}
