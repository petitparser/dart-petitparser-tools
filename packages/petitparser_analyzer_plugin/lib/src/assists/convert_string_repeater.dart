import 'package:analysis_server_plugin/edit/dart/correction_producer.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer_plugin/utilities/assist/assist.dart';
import 'package:analyzer_plugin/utilities/change_builder/change_builder_core.dart';
import 'package:analyzer_plugin/utilities/range_factory.dart';
import 'package:petitparser_static_analysis/petitparser_static_analysis.dart';

import '../fixes/replace_with_string_repeater.dart';
import '../rules/ast/character_repeater.dart';
import 'assist_kinds.dart';

/// Assist converting `<char>.plus().flatten(...)` (and `star`/`times`/`repeat`
/// variants) to `.plusString(...)`.
class ConvertCharacterRepeaterToString extends ResolvedCorrectionProducer {
  ConvertCharacterRepeaterToString({required super.context});

  String _replacementName = 'plusString';

  @override
  CorrectionApplicability get applicability =>
      CorrectionApplicability.singleLocation;

  @override
  AssistKind get assistKind =>
      PetitParserAssistKinds.convertRepeaterToStringRepeater;

  @override
  List<String> get assistArguments => [_replacementName];

  @override
  Future<void> compute(ChangeBuilder builder) async {
    if (!PetitParserTypeChecker.usesPetitParser(libraryElement2)) return;

    final match = _findMatch(node);
    if (match == null) return;

    _replacementName = match.replacementName;
    await builder.addDartFileEdit(file, (builder) {
      ReplaceWithStringRepeater.applyStringRepeaterEdit(
        builder: builder,
        match: match,
        getText: utils.getNodeText,
      );
    });
  }

  static CharacterRepeaterMatch? _findMatch(AstNode node) {
    AstNode? current = node;
    while (current != null) {
      if (current is MethodInvocation) {
        final match = CharacterRepeaterRule.match(current);
        if (match != null) return match;
      }
      if (current is Statement || current is Declaration) break;
      current = current.parent;
    }
    return null;
  }
}

/// Assist converting `.plusString(...)` (and `starString`/`timesString`/
/// `repeatString`) back to `.plus().flatten(...)`.
class ConvertStringRepeaterToFlatten extends ResolvedCorrectionProducer {
  ConvertStringRepeaterToFlatten({required super.context});

  static const _reverseNames = {
    'starString': 'star',
    'plusString': 'plus',
    'timesString': 'times',
    'repeatString': 'repeat',
  };

  String _repeaterName = 'plus';

  @override
  CorrectionApplicability get applicability =>
      CorrectionApplicability.singleLocation;

  @override
  AssistKind get assistKind =>
      PetitParserAssistKinds.convertStringRepeaterToFlatten;

  @override
  List<String> get assistArguments => [_repeaterName];

  @override
  Future<void> compute(ChangeBuilder builder) async {
    if (!PetitParserTypeChecker.usesPetitParser(libraryElement2)) return;

    final invocation = _findStringRepeater(node);
    if (invocation == null) return;

    final name = invocation.methodName.name;
    final repeaterName = _reverseNames[name];
    if (repeaterName == null) return;
    _repeaterName = repeaterName;

    final positional = PetitParserTypeChecker.positionalArguments(
      invocation.argumentList,
    );
    final messageArg = PetitParserTypeChecker.namedArgument(
      invocation.argumentList,
      'message',
    );

    final repeaterArgs = positional.map(utils.getNodeText).join(', ');
    final flattenArgs = messageArg == null ? '' : utils.getNodeText(messageArg);

    await builder.addDartFileEdit(file, (builder) {
      builder.addSimpleReplacement(
        range.startEnd(invocation.methodName, invocation),
        '$repeaterName($repeaterArgs).flatten($flattenArgs)',
      );
    });
  }

  static MethodInvocation? _findStringRepeater(AstNode node) {
    AstNode? current = node;
    while (current != null) {
      if (current is MethodInvocation &&
          PetitParserTypeChecker.isPetitParserMethod(
            current.methodName.element,
            enclosingName: 'RepeatingCharacterParserExtension',
          ) &&
          _reverseNames.containsKey(current.methodName.name)) {
        return current;
      }
      if (current is Statement || current is Declaration) break;
      current = current.parent;
    }
    return null;
  }
}
