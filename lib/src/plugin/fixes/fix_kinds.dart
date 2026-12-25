import 'package:analysis_server_plugin/edit/dart/dart_fix_kind_priority.dart';
import 'package:analyzer_plugin/utilities/fixes/fixes.dart';

/// Centralized [FixKind] definitions for `petitparser_tools`.
abstract final class PetitParserFixKinds {
  static const replaceWithStringRepeater = FixKind(
    'petitparser.fix.replaceWithStringRepeater',
    DartFixKindPriority.standard,
    "Replace with '.{0}(...)'",
  );
  static const replaceWithStringRepeaterMulti = FixKind(
    'petitparser.fix.replaceWithStringRepeater.multi',
    DartFixKindPriority.inFile,
    'Replace flattened character repeaters with string repeaters everywhere in file',
  );

  static const addFlattenMessage = FixKind(
    'petitparser.fix.addFlattenMessage',
    DartFixKindPriority.standard,
    "Add 'message:' argument to '.flatten()'",
  );

  static const wrapWithRef = FixKind(
    'petitparser.fix.wrapWithRef',
    DartFixKindPriority.standard,
    "Wrap parser call with '{0}'",
  );
  static const wrapWithRefMulti = FixKind(
    'petitparser.fix.wrapWithRef.multi',
    DartFixKindPriority.inFile,
    'Wrap direct parser calls with refN everywhere in file',
  );

  static const replaceRefWithTypedRef = FixKind(
    'petitparser.fix.replaceRefWithTypedRef',
    DartFixKindPriority.standard,
    "Replace 'ref' with '{0}'",
  );
  static const replaceRefWithTypedRefMulti = FixKind(
    'petitparser.fix.replaceRefWithTypedRef.multi',
    DartFixKindPriority.inFile,
    "Replace untyped 'ref' with typed refN everywhere in file",
  );

  static const replaceWithTypedSequence = FixKind(
    'petitparser.fix.replaceWithTypedSequence',
    DartFixKindPriority.standard,
    "Replace with '{0}(...)'",
  );
  static const replaceWithTypedSequenceMulti = FixKind(
    'petitparser.fix.replaceWithTypedSequence.multi',
    DartFixKindPriority.inFile,
    'Replace untyped sequences with seqN(...) everywhere in file',
  );

  static const replaceMapWithTypedMap = FixKind(
    'petitparser.fix.replaceMapWithTypedMap',
    DartFixKindPriority.standard,
    "Replace with '.{0}(...)'",
  );
  static const replaceMapWithTypedMapMulti = FixKind(
    'petitparser.fix.replaceMapWithTypedMap.multi',
    DartFixKindPriority.inFile,
    "Replace '.map(...)' with '.mapN(...)' everywhere in file",
  );

  static const replaceWithChoiceParser = FixKind(
    'petitparser.fix.replaceWithChoiceParser',
    DartFixKindPriority.standard,
    "Replace with '[...].toChoiceParser()'",
  );
  static const replaceWithChoiceParserMulti = FixKind(
    'petitparser.fix.replaceWithChoiceParser.multi',
    DartFixKindPriority.inFile,
    "Replace '|' chains with '[...].toChoiceParser()' everywhere in file",
  );

  static const replaceStringWithChar = FixKind(
    'petitparser.fix.replaceStringWithChar',
    DartFixKindPriority.standard,
    "Replace 'string' with 'char'",
  );
  static const replaceStringWithCharMulti = FixKind(
    'petitparser.fix.replaceStringWithChar.multi',
    DartFixKindPriority.inFile,
    "Replace single-character 'string' calls with 'char' everywhere in file",
  );

  static const removeUnnecessaryFlatten = FixKind(
    'petitparser.fix.removeUnnecessaryFlatten',
    DartFixKindPriority.standard,
    "Remove redundant '.flatten()'",
  );
  static const removeUnnecessaryFlattenMulti = FixKind(
    'petitparser.fix.removeUnnecessaryFlatten.multi',
    DartFixKindPriority.inFile,
    "Remove redundant '.flatten()' calls everywhere in file",
  );

  static const swapShadowedChoiceBranches = FixKind(
    'petitparser.fix.swapShadowedChoiceBranches',
    DartFixKindPriority.standard,
    'Swap shadowed choice branches',
  );
  static const swapShadowedChoiceBranchesMulti = FixKind(
    'petitparser.fix.swapShadowedChoiceBranches.multi',
    DartFixKindPriority.inFile,
    'Swap shadowed choice branches everywhere in file',
  );

  static const removeRepeatedChoiceBranch = FixKind(
    'petitparser.fix.removeRepeatedChoiceBranch',
    DartFixKindPriority.standard,
    'Remove duplicate choice branch',
  );
  static const removeRepeatedChoiceBranchMulti = FixKind(
    'petitparser.fix.removeRepeatedChoiceBranch.multi',
    DartFixKindPriority.inFile,
    'Remove duplicate choice branches everywhere in file',
  );

  static const removeUnreachableChoiceBranches = FixKind(
    'petitparser.fix.removeUnreachableChoiceBranches',
    DartFixKindPriority.standard,
    'Remove unreachable choice branches',
  );
  static const removeUnreachableChoiceBranchesMulti = FixKind(
    'petitparser.fix.removeUnreachableChoiceBranches.multi',
    DartFixKindPriority.inFile,
    'Remove unreachable choice branches everywhere in file',
  );

  static const removeUnreachableOptional = FixKind(
    'petitparser.fix.removeUnreachableOptional',
    DartFixKindPriority.standard,
    "Remove redundant '.optional()'",
  );
  static const removeUnreachableOptionalMulti = FixKind(
    'petitparser.fix.removeUnreachableOptional.multi',
    DartFixKindPriority.inFile,
    "Remove redundant '.optional()' calls everywhere in file",
  );

  static const flattenNestedChoice = FixKind(
    'petitparser.fix.flattenNestedChoice',
    DartFixKindPriority.standard,
    'Flatten nested choice into parent choice',
  );
  static const flattenNestedChoiceMulti = FixKind(
    'petitparser.fix.flattenNestedChoice.multi',
    DartFixKindPriority.inFile,
    'Flatten nested choices everywhere in file',
  );

  static const mergeCharacterChoiceBranches = FixKind(
    'petitparser.fix.mergeCharacterChoiceBranches',
    DartFixKindPriority.standard,
    "Merge adjacent character alternatives into '{0}'",
  );
  static const mergeCharacterChoiceBranchesMulti = FixKind(
    'petitparser.fix.mergeCharacterChoiceBranches.multi',
    DartFixKindPriority.inFile,
    'Merge adjacent character alternatives everywhere in file',
  );

  static const deleteUnusedParser = FixKind(
    'petitparser.fix.deleteUnusedParser',
    DartFixKindPriority.standard,
    "Delete unused parser '{0}'",
  );
  static const deleteUnusedParserMulti = FixKind(
    'petitparser.fix.deleteUnusedParser.multi',
    DartFixKindPriority.inFile,
    'Delete unused parsers everywhere in file',
  );

  static const removeNullableLookahead = FixKind(
    'petitparser.fix.removeNullableLookahead',
    DartFixKindPriority.standard,
    "Remove always-succeeding '.and()'",
  );
  static const removeNullableLookaheadMulti = FixKind(
    'petitparser.fix.removeNullableLookahead.multi',
    DartFixKindPriority.inFile,
    "Remove always-succeeding '.and()' calls everywhere in file",
  );

  static const collapseStringSequence = FixKind(
    'petitparser.fix.collapseStringSequence',
    DartFixKindPriority.standard,
    "Collapse sequence into 'string(...)'",
  );
  static const collapseStringSequenceMulti = FixKind(
    'petitparser.fix.collapseStringSequence.multi',
    DartFixKindPriority.inFile,
    "Collapse literal string sequences into 'string(...)' everywhere in file",
  );

  static const removeRedundantSkipOrTrim = FixKind(
    'petitparser.fix.removeRedundantSkipOrTrim',
    DartFixKindPriority.standard,
    "Remove redundant '.{0}()'",
  );
  static const removeRedundantSkipOrTrimMulti = FixKind(
    'petitparser.fix.removeRedundantSkipOrTrim.multi',
    DartFixKindPriority.inFile,
    "Remove redundant '.skip()' and nested '.trim()' calls everywhere in file",
  );
}
