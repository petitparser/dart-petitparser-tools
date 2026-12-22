import 'package:analysis_server_plugin/edit/dart/correction_producer.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer_plugin/utilities/change_builder/change_builder_core.dart';
import 'package:analyzer_plugin/utilities/fixes/fixes.dart';
import 'package:analyzer_plugin/utilities/range_factory.dart';
import 'package:petitparser_static_analysis/petitparser_static_analysis.dart';

import 'fix_kinds.dart';

/// Quick fix replacing untyped `ref(fn, a, b)` with `ref2(fn, a, b)`.
class ReplaceRefWithTypedRef extends ResolvedCorrectionProducer {
  ReplaceRefWithTypedRef({required super.context});

  String _refName = 'ref0';

  @override
  CorrectionApplicability get applicability =>
      CorrectionApplicability.acrossSingleFile;

  @override
  FixKind get fixKind => PetitParserFixKinds.replaceRefWithTypedRef;

  @override
  List<String> get fixArguments => [_refName];

  @override
  FixKind get multiFixKind => PetitParserFixKinds.replaceRefWithTypedRefMulti;

  @override
  Future<void> compute(ChangeBuilder builder) async {
    final invocation = node is MethodInvocation
        ? node as MethodInvocation
        : node.thisOrAncestorOfType<MethodInvocation>();
    if (invocation == null) return;
    if (!PetitParserTypeChecker.isTopLevelCall(invocation, 'ref')) return;

    final args = PetitParserTypeChecker.positionalArguments(
      invocation.argumentList,
    );
    if (args.isEmpty) return;
    final paramCount = args.length - 1;
    if (paramCount > 9) return;

    _refName = 'ref$paramCount';

    await builder.addDartFileEdit(file, (builder) {
      builder.addSimpleReplacement(range.node(invocation.methodName), _refName);
      // `ref<R>` had 1 type parameter, while `ref1<R, A1>`..`ref9` take
      // `paramCount + 1` type parameters; drop an incompatible 1-arg type
      // argument list when `paramCount > 0` so type inference fills all params.
      final typeArgs = invocation.typeArguments;
      if (typeArgs != null &&
          paramCount > 0 &&
          typeArgs.arguments.length == 1) {
        builder.addDeletion(range.node(typeArgs));
      }
    });
  }
}
