import 'package:analysis_server_plugin/edit/dart/correction_producer.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer_plugin/utilities/change_builder/change_builder_core.dart';
import 'package:analyzer_plugin/utilities/change_builder/change_builder_dart.dart';
import 'package:analyzer_plugin/utilities/fixes/fixes.dart';
import 'package:analyzer_plugin/utilities/range_factory.dart';

import '../rules/ast/character_repeater.dart';
import 'fix_kinds.dart';

/// Quick fix replacing `<char>.star().flatten(...)` (and `plus`/`times`/`repeat`
/// variants) with `.starString(...)` / `.plusString(...)` / `.timesString(...)`
/// / `.repeatString(...)`.
class ReplaceWithStringRepeater extends ResolvedCorrectionProducer {
  ReplaceWithStringRepeater({required super.context});

  String _replacementName = 'plusString';

  @override
  CorrectionApplicability get applicability =>
      CorrectionApplicability.acrossSingleFile;

  @override
  FixKind get fixKind => PetitParserFixKinds.replaceWithStringRepeater;

  @override
  List<String> get fixArguments => [_replacementName];

  @override
  FixKind get multiFixKind =>
      PetitParserFixKinds.replaceWithStringRepeaterMulti;

  @override
  Future<void> compute(ChangeBuilder builder) async {
    final target = node is MethodInvocation
        ? node as MethodInvocation
        : node.thisOrAncestorOfType<MethodInvocation>();
    if (target == null) return;

    final match = CharacterRepeaterRule.match(target);
    if (match == null) return;

    _replacementName = match.replacementName;
    await builder.addDartFileEdit(file, (builder) {
      applyStringRepeaterEdit(
        builder: builder,
        match: match,
        getText: utils.getNodeText,
      );
    });
  }

  /// Applies the replacement edit for [match], preserving syntax even when the
  /// repeater call was parenthesized (e.g. `(digit().plus()).flatten()`).
  static void applyStringRepeaterEdit({
    required DartFileEditBuilder builder,
    required CharacterRepeaterMatch match,
    required String Function(AstNode) getText,
  }) {
    final replacement = buildStringRepeaterCall(match: match, getText: getText);
    if (match.flattenCall.realTarget is ParenthesizedExpression) {
      builder.addSimpleReplacement(
        range.node(match.flattenCall),
        '${getText(match.charTarget)}.$replacement',
      );
    } else {
      builder.addSimpleReplacement(
        range.startEnd(match.repeaterCall.methodName, match.flattenCall),
        replacement,
      );
    }
  }

  /// Formats `<replacementName>(...)` preserving positional bounds and optional
  /// `message:` argument.
  static String buildStringRepeaterCall({
    required CharacterRepeaterMatch match,
    required String Function(AstNode) getText,
  }) {
    final args = <String>[
      for (final arg in match.replacementPositionalArgs) getText(arg),
      if (match.messageArgument != null) getText(match.messageArgument!),
    ];
    return '${match.replacementName}(${args.join(', ')})';
  }
}
