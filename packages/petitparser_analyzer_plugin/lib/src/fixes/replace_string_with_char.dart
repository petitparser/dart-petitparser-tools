import 'package:analysis_server_plugin/edit/dart/correction_producer.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer_plugin/utilities/change_builder/change_builder_core.dart';
import 'package:analyzer_plugin/utilities/fixes/fixes.dart';
import 'package:analyzer_plugin/utilities/range_factory.dart';
import 'package:petitparser_static_analysis/petitparser_static_analysis.dart';

import 'fix_kinds.dart';

/// Quick fix replacing single-character `string('a')` with `char('a')`
/// (adding `unicode: true` when converting a single astral Unicode rune).
class ReplaceStringWithChar extends ResolvedCorrectionProducer {
  ReplaceStringWithChar({required super.context});

  @override
  CorrectionApplicability get applicability =>
      CorrectionApplicability.acrossSingleFile;

  @override
  FixKind get fixKind => PetitParserFixKinds.replaceStringWithChar;

  @override
  FixKind get multiFixKind => PetitParserFixKinds.replaceStringWithCharMulti;

  @override
  Future<void> compute(ChangeBuilder builder) async {
    final invocation = node is MethodInvocation
        ? node as MethodInvocation
        : node.thisOrAncestorOfType<MethodInvocation>();
    if (invocation == null) return;
    if (!PetitParserTypeChecker.isTopLevelCall(invocation, 'string')) return;

    final positional = PetitParserTypeChecker.positionalArguments(
      invocation.argumentList,
    );
    if (positional.isEmpty) return;
    final value = ConstantEval.evalString(positional.first);
    if (value == null) return;

    final isSingleCodeUnit = value.length == 1;
    final isSingleAstralRune = value.length == 2 && value.runes.length == 1;
    if (!isSingleCodeUnit && !isSingleAstralRune) return;

    await builder.addDartFileEdit(file, (builder) {
      builder.addSimpleReplacement(range.node(invocation.methodName), 'char');
      if (isSingleAstralRune) {
        final args = invocation.argumentList;
        final hasTrailingComma =
            args.arguments.isNotEmpty &&
            args.arguments.last.endToken.next?.lexeme == ',';
        if (hasTrailingComma) {
          builder.addSimpleInsertion(
            args.rightParenthesis.offset,
            ' unicode: true,',
          );
        } else {
          builder.addSimpleInsertion(
            args.rightParenthesis.offset,
            ', unicode: true',
          );
        }
      }
    });
  }
}
