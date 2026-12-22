import 'package:analysis_server_plugin/edit/dart/dart_fix_kind_priority.dart';
import 'package:analyzer_plugin/utilities/fixes/fixes.dart';

/// Centralized [FixKind] definitions for `petitparser_analyzer_plugin`.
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
    "Wrap production call with '{0}'",
  );
  static const wrapWithRefMulti = FixKind(
    'petitparser.fix.wrapWithRef.multi',
    DartFixKindPriority.inFile,
    'Wrap direct production calls with refN everywhere in file',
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

  static const addEndToStart = FixKind(
    'petitparser.fix.addEndToStart',
    DartFixKindPriority.standard,
    "Append '.end()' to 'start()'",
  );
}
