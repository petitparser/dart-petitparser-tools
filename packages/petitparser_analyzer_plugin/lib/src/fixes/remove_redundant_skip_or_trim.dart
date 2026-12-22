import 'package:analysis_server_plugin/edit/dart/correction_producer.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer_plugin/utilities/change_builder/change_builder_core.dart';
import 'package:analyzer_plugin/utilities/fixes/fixes.dart';
import 'package:analyzer_plugin/utilities/range_factory.dart';
import 'package:petitparser_static_analysis/petitparser_static_analysis.dart';

import 'fix_kinds.dart';

/// Quick fix removing a no-op `.skip()` or redundant outer `.trim()` wrapper.
class RemoveRedundantSkipOrTrim extends ResolvedCorrectionProducer {
  RemoveRedundantSkipOrTrim({required super.context});

  String _methodName = 'skip';

  @override
  CorrectionApplicability get applicability =>
      CorrectionApplicability.acrossSingleFile;

  @override
  FixKind get fixKind => PetitParserFixKinds.removeRedundantSkipOrTrim;

  @override
  FixKind get multiFixKind =>
      PetitParserFixKinds.removeRedundantSkipOrTrimMulti;

  @override
  List<String> get fixArguments => [_methodName];

  @override
  Future<void> compute(ChangeBuilder builder) async {
    final invocation = _findSkipOrTrimInvocation(node);
    if (invocation == null) return;
    final target = invocation.realTarget;
    if (target == null) return;
    _methodName = invocation.methodName.name;

    await builder.addDartFileEdit(file, (builder) {
      builder.addDeletion(range.endEnd(target, invocation));
    });
  }

  MethodInvocation? _findSkipOrTrimInvocation(AstNode start) {
    AstNode? current = start;
    while (current != null) {
      if (current is MethodInvocation &&
          (current.methodName.name == 'skip' ||
              current.methodName.name == 'trim') &&
          current.realTarget != null &&
          PetitParserTypeChecker.isParserType(current.realTarget!.staticType)) {
        return current;
      }
      current = current.parent;
    }
    return null;
  }
}
