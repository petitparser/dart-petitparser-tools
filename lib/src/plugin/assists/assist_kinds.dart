import 'package:analyzer_plugin/utilities/assist/assist.dart';

/// Centralized [AssistKind] definitions for `petitparser_tools`.
abstract final class PetitParserAssistKinds {
  static const int _priority = 30;

  static const convertListToTypedSequence = AssistKind(
    'petitparser.assist.convertListToTypedSequence',
    _priority,
    "Convert to '{0}(...)'",
  );

  static const convertTypedSequenceToList = AssistKind(
    'petitparser.assist.convertTypedSequenceToList',
    _priority,
    "Convert to '[...].toSequenceParser()'",
  );

  static const convertMapToTypedMap = AssistKind(
    'petitparser.assist.convertMapToTypedMap',
    _priority,
    "Convert to '.{0}(...)'",
  );

  static const convertAmpersandToTypedSequence = AssistKind(
    'petitparser.assist.convertAmpersandToTypedSequence',
    _priority,
    "Convert '&' sequence to '{0}(...)'",
  );

  static const convertTypedSequenceToAmpersand = AssistKind(
    'petitparser.assist.convertTypedSequenceToAmpersand',
    _priority,
    "Convert to '&' sequence",
  );

  static const convertPipeToListChoice = AssistKind(
    'petitparser.assist.convertPipeToListChoice',
    _priority,
    "Convert '|' choice to '[...].toChoiceParser()'",
  );

  static const convertListToPipeChoice = AssistKind(
    'petitparser.assist.convertListToPipeChoice',
    _priority,
    "Convert to '|' choice",
  );

  static const convertRepeaterToStringRepeater = AssistKind(
    'petitparser.assist.convertRepeaterToStringRepeater',
    _priority,
    "Convert to '.{0}(...)'",
  );

  static const convertStringRepeaterToFlatten = AssistKind(
    'petitparser.assist.convertStringRepeaterToFlatten',
    _priority,
    "Convert to '.{0}(...).flatten(...)'",
  );

  static const wrapWithTrim = AssistKind(
    'petitparser.assist.wrapWithTrim',
    _priority - 1,
    "Wrap with '.trim()'",
  );

  static const wrapWithFlatten = AssistKind(
    'petitparser.assist.wrapWithFlatten',
    _priority - 1,
    "Wrap with '.flatten()'",
  );

  static const wrapWithToken = AssistKind(
    'petitparser.assist.wrapWithToken',
    _priority - 1,
    "Wrap with '.token()'",
  );

  static const wrapWithOptional = AssistKind(
    'petitparser.assist.wrapWithOptional',
    _priority - 1,
    "Wrap with '.optional()'",
  );

  static const wrapWithStar = AssistKind(
    'petitparser.assist.wrapWithStar',
    _priority - 1,
    "Wrap with '.star()'",
  );

  static const wrapWithPlus = AssistKind(
    'petitparser.assist.wrapWithPlus',
    _priority - 1,
    "Wrap with '.plus()'",
  );

  static const wrapWithEnd = AssistKind(
    'petitparser.assist.wrapWithEnd',
    _priority - 1,
    "Wrap with '.end()'",
  );

  static const wrapWithAnd = AssistKind(
    'petitparser.assist.wrapWithAnd',
    _priority - 1,
    "Wrap with '.and()'",
  );

  static const wrapWithNot = AssistKind(
    'petitparser.assist.wrapWithNot',
    _priority - 1,
    "Wrap with '.not()'",
  );

  static const wrapWithSkip = AssistKind(
    'petitparser.assist.wrapWithSkip',
    _priority - 1,
    "Wrap with '.skip()'",
  );

  static const unwrapCombinator = AssistKind(
    'petitparser.assist.unwrapCombinator',
    _priority,
    "Unwrap '.{0}(...)'",
  );

  static const extractParser = AssistKind(
    'petitparser.assist.extractParser',
    _priority,
    "Extract expression to GrammarDefinition parser '{0}'",
  );

  static const inlineParser = AssistKind(
    'petitparser.assist.inlineParser',
    _priority,
    "Inline non-recursive parser '{0}'",
  );

  static const moveChoiceBranchUp = AssistKind(
    'petitparser.assist.moveChoiceBranchUp',
    _priority,
    'Move choice branch up',
  );

  static const moveChoiceBranchDown = AssistKind(
    'petitparser.assist.moveChoiceBranchDown',
    _priority,
    'Move choice branch down',
  );

  static const wrapInGrammarDefinition = AssistKind(
    'petitparser.assist.wrapInGrammarDefinition',
    _priority,
    "Wrap in 'GrammarDefinition' class '{0}'",
  );
}
