import 'package:analysis_server_plugin/edit/dart/correction_producer.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer_plugin/utilities/change_builder/change_builder_core.dart';
import 'package:analyzer_plugin/utilities/fixes/fixes.dart';
import 'package:analyzer_plugin/utilities/range_factory.dart';

import '../assists/sequence_map_upgrade.dart';
import 'fix_kinds.dart';

/// Quick fix replacing `.map((x) => ...)` on a positional record parser with
/// `.mapN((x1, x2, ...) => ...)`.
class ReplaceMapWithTypedMap extends ResolvedCorrectionProducer {
  ReplaceMapWithTypedMap({required super.context});

  String _mapName = 'map2';

  @override
  CorrectionApplicability get applicability =>
      CorrectionApplicability.acrossSingleFile;

  @override
  FixKind get fixKind => PetitParserFixKinds.replaceMapWithTypedMap;

  @override
  FixKind get multiFixKind => PetitParserFixKinds.replaceMapWithTypedMapMulti;

  @override
  List<String> get fixArguments => [_mapName];

  @override
  Future<void> compute(ChangeBuilder builder) async {
    final invocation = node is MethodInvocation
        ? node as MethodInvocation
        : node.thisOrAncestorOfType<MethodInvocation>();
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
}
