import 'package:analysis_server_plugin/edit/dart/correction_producer.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer_plugin/utilities/change_builder/change_builder_core.dart';
import 'package:analyzer_plugin/utilities/fixes/fixes.dart';
import 'package:analyzer_plugin/utilities/range_factory.dart';
import 'package:petitparser_static_analysis/petitparser_static_analysis.dart';

import 'choice_ast_helpers.dart';
import 'fix_kinds.dart';

/// Quick fix merging adjacent `char(...)` / `anyOf(...)` alternatives into a
/// single `anyOf('...')` parser.
///
/// Only offered when every branch in the run is a constant BMP `char(...)` or
/// `anyOf(...)` call with no custom `message:`, `ignoreCase: true`, or
/// `unicode: true` so semantics and custom messages are never silently altered.
class MergeCharacterChoiceBranches extends ResolvedCorrectionProducer {
  MergeCharacterChoiceBranches({required super.context});

  @override
  CorrectionApplicability get applicability =>
      CorrectionApplicability.singleLocation;

  @override
  FixKind get fixKind => PetitParserFixKinds.mergeCharacterChoiceBranches;

  @override
  Future<void> compute(ChangeBuilder builder) async {
    final diag = diagnostic;
    if (diag == null) return;
    final choice = ChoiceAstHelpers.findChoiceAtOrEnclosing(node);
    if (choice == null) return;

    final diagStart = diag.offset;
    final diagEnd = diag.offset + diag.length;

    // Identify the contiguous slice of branches overlapping the diagnostic.
    final indices = <int>[];
    for (var i = 0; i < choice.branches.length; i++) {
      final b = choice.branches[i];
      if (b.end > diagStart && b.offset < diagEnd) {
        indices.add(i);
      }
    }
    if (indices.length < 2) return;

    final startIdx = indices.first;
    final endIdx = indices.last;
    final chars = StringBuffer();
    final seen = <int>{};
    for (var i = startIdx; i <= endIdx; i++) {
      final extracted = _extractSimpleChars(choice.branches[i]);
      if (extracted == null) return;
      for (final unit in extracted.codeUnits) {
        if (seen.add(unit)) {
          chars.writeCharCode(unit);
        }
      }
    }
    if (chars.isEmpty) return;

    final prefix = PetitParserTypeChecker.importPrefixFor(
      unitResult.libraryFragment,
      'anyOf',
    );
    final prefixDot = prefix == null ? '' : '$prefix.';
    final mergedCall =
        "${prefixDot}anyOf('${ChoiceAstHelpers.escapeSingleQuoted(chars.toString())}')";

    final replacesEntireChoice =
        startIdx == 0 && endIdx == choice.branches.length - 1;

    await builder.addDartFileEdit(file, (builder) {
      if (replacesEntireChoice) {
        builder.addSimpleReplacement(
          range.node(choice.rootExpression),
          mergedCall,
        );
      } else {
        switch (choice.kind) {
          case ChoiceSyntaxKind.listChoice:
            builder.addSimpleReplacement(
              range.startEnd(
                choice.branches[startIdx],
                choice.branches[endIdx],
              ),
              mergedCall,
            );
          case ChoiceSyntaxKind.pipeChain:
            final parts = <String>[
              for (var i = 0; i < startIdx; i++)
                utils.getNodeText(choice.branches[i]),
              mergedCall,
              for (var i = endIdx + 1; i < choice.branches.length; i++)
                utils.getNodeText(choice.branches[i]),
            ];
            builder.addSimpleReplacement(
              range.node(choice.rootExpression),
              parts.join(' | '),
            );
          case ChoiceSyntaxKind.orChain:
            final parts = <String>[
              for (var i = 0; i < startIdx; i++)
                utils.getNodeText(choice.branches[i]),
              mergedCall,
              for (var i = endIdx + 1; i < choice.branches.length; i++)
                utils.getNodeText(choice.branches[i]),
            ];
            builder.addSimpleReplacement(
              range.node(choice.rootExpression),
              parts.reduce((a, b) => '$a.or($b)'),
            );
        }
      }
    });
  }

  /// Extracts literal characters from a simple `char('x')` or `anyOf('xy')`
  /// call without custom `message:`, `ignoreCase: true`, or `unicode: true`.
  String? _extractSimpleChars(Expression expr) {
    final unwrapped = PetitParserTypeChecker.unwrapParentheses(expr);
    if (unwrapped is! MethodInvocation) return null;
    final isChar = PetitParserTypeChecker.isTopLevelCall(unwrapped, 'char');
    final isAnyOf = PetitParserTypeChecker.isTopLevelCall(unwrapped, 'anyOf');
    if (!isChar && !isAnyOf) return null;

    if (PetitParserTypeChecker.namedArgument(
          unwrapped.argumentList,
          'message',
        ) !=
        null) {
      return null;
    }
    final ignoreCaseArg = PetitParserTypeChecker.namedArgument(
      unwrapped.argumentList,
      'ignoreCase',
    );
    if (ignoreCaseArg != null &&
        ConstantEval.evalBool(ignoreCaseArg.argumentExpression) != false) {
      return null;
    }
    final unicodeArg = PetitParserTypeChecker.namedArgument(
      unwrapped.argumentList,
      'unicode',
    );
    if (unicodeArg != null &&
        ConstantEval.evalBool(unicodeArg.argumentExpression) != false) {
      return null;
    }

    final positional = PetitParserTypeChecker.positionalArguments(
      unwrapped.argumentList,
    );
    if (positional.length != 1) return null;
    final value = ConstantEval.evalString(positional.single);
    if (value == null) return null;
    if (isChar && value.length != 1) return null;
    return value;
  }
}
