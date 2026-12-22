import 'package:analysis_server_plugin/edit/dart/correction_producer.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer_plugin/utilities/change_builder/change_builder_core.dart';
import 'package:analyzer_plugin/utilities/fixes/fixes.dart';
import 'package:analyzer_plugin/utilities/range_factory.dart';
import 'package:petitparser_static_analysis/petitparser_static_analysis.dart';

import '../assists/sequence_map_upgrade.dart';
import 'fix_kinds.dart';

/// Quick fix replacing `[a, b, ...].toSequenceParser()` with `seqN(a, b, ...)`.
class ReplaceWithTypedSequence extends ResolvedCorrectionProducer {
  ReplaceWithTypedSequence({required super.context});

  String _seqName = 'seq2';

  @override
  CorrectionApplicability get applicability =>
      CorrectionApplicability.singleLocation;

  @override
  FixKind get fixKind => PetitParserFixKinds.replaceWithTypedSequence;

  @override
  List<String> get fixArguments => [_seqName];

  @override
  Future<void> compute(ChangeBuilder builder) async {
    final invocation = node is MethodInvocation
        ? node as MethodInvocation
        : node.thisOrAncestorOfType<MethodInvocation>();
    if (invocation == null) return;
    if (!PetitParserTypeChecker.isPetitParserMethod(
      invocation.methodName.element,
      name: 'toSequenceParser',
      enclosingName: 'SequenceIterableExtension',
    )) {
      return;
    }

    final target = invocation.realTarget;
    if (target == null) return;
    final list = PetitParserTypeChecker.unwrapParentheses(target);
    if (list is! ListLiteral) return;
    if (!list.elements.every((e) => e is Expression)) return;

    final elements = list.elements.cast<Expression>().toList();
    if (elements.length < 2 || elements.length > 9) return;

    _seqName = 'seq${elements.length}';
    final prefix = PetitParserTypeChecker.importPrefixFor(
      unitResult.libraryFragment,
      _seqName,
    );
    final qualifiedSeq = prefix == null ? _seqName : '$prefix.$_seqName';
    final argsText = elements.map(utils.getNodeText).join(', ');
    final mapUpgrade = tryBuildSequenceMapUpgrade(
      sequenceExpression: invocation,
      arity: elements.length,
      getNodeText: utils.getNodeText,
    );

    await builder.addDartFileEdit(file, (builder) {
      if (mapUpgrade != null) {
        builder.addSimpleReplacement(
          range.node(mapUpgrade.mapInvocation),
          '$qualifiedSeq($argsText)${mapUpgrade.mapCallSuffix}',
        );
      } else {
        builder.addSimpleReplacement(
          range.node(invocation),
          '$qualifiedSeq($argsText)',
        );
      }
    });
  }
}
