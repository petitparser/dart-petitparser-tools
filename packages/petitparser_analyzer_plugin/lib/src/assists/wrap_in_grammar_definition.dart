import 'package:analysis_server_plugin/edit/dart/correction_producer.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:analyzer_plugin/utilities/assist/assist.dart';
import 'package:analyzer_plugin/utilities/change_builder/change_builder_core.dart';
import 'package:analyzer_plugin/utilities/range_factory.dart';
import 'package:petitparser_static_analysis/petitparser_static_analysis.dart';

import 'assist_kinds.dart';

/// Quick assist wrapping a standalone top-level `Parser<T> myParser()` function
/// into a `class MyParserGrammarDefinition extends GrammarDefinition<T>`
/// scaffold.
class WrapInGrammarDefinitionAssist extends ResolvedCorrectionProducer {
  WrapInGrammarDefinitionAssist({required super.context});

  String _className = 'GrammarDefinition';

  @override
  CorrectionApplicability get applicability =>
      CorrectionApplicability.singleLocation;

  @override
  AssistKind get assistKind => PetitParserAssistKinds.wrapInGrammarDefinition;

  @override
  List<String> get assistArguments => [_className];

  @override
  Future<void> compute(ChangeBuilder builder) async {
    if (!PetitParserTypeChecker.usesPetitParser(libraryElement2)) return;

    final funcDecl = node.thisOrAncestorOfType<FunctionDeclaration>();
    if (funcDecl == null) return;
    // Must be a top-level function declaration (not a local function or
    // getter/setter).
    if (funcDecl.parent is! CompilationUnit) return;
    if (funcDecl.isGetter || funcDecl.isSetter) return;

    final params = funcDecl.functionExpression.parameters;
    if (params == null || params.parameters.isNotEmpty) return;
    // Skip generic top-level functions (e.g. `Parser<T> foo<T>()`) since `T`
    // would be unbound in `extends GrammarDefinition<T>`.
    if (funcDecl.functionExpression.typeParameters != null) return;

    final element = funcDecl.declaredFragment?.element;
    final returnType = element?.returnType;
    if (!PetitParserTypeChecker.isParserType(returnType)) return;

    // Only offer when the cursor is on the function header (return type, name,
    // or parameter list) so it doesn't clutter assists inside deep expressions.
    final body = funcDecl.functionExpression.body;
    if (selectionOffset >= body.offset) return;

    final rawName = funcDecl.name.lexeme;
    final existingNames = _topLevelNames();
    final className = _uniqueClassName(_toClassName(rawName), existingNames);
    _className = className;

    final prefix = PetitParserTypeChecker.importPrefixFor(
      unitResult.libraryFragment,
      'GrammarDefinition',
    );
    final prefixDot = prefix == null ? '' : '$prefix.';
    final typeArg =
        returnType is InterfaceType && returnType.typeArguments.length == 1
        ? returnType.typeArguments.single
        : null;

    final bodyText = utils.getNodeText(body);
    final headerStart = funcDecl.returnType ?? funcDecl.name;
    final indent = utils.getLinePrefix(headerStart.offset);
    final memberIndent = '$indent  ';

    final String bodySuffix;
    if (body is ExpressionFunctionBody) {
      bodySuffix = bodyText;
    } else {
      bodySuffix = bodyText
          .split('\n')
          .map((line) => line.isEmpty ? '' : '  $line')
          .join('\n')
          .trimLeft();
    }

    // Replace from the return type (or function name) through the end of the
    // declaration so any leading doc comment or metadata annotation is
    // preserved above the generated class.
    await builder.addDartFileEdit(file, (builder) {
      builder.addReplacement(range.startEnd(headerStart, funcDecl), (edit) {
        edit.write('class $className extends ${prefixDot}GrammarDefinition');
        if (typeArg != null) {
          edit.write('<');
          edit.writeType(typeArg);
          edit.write('>');
        }
        edit.write(' {\n$memberIndent@override\n$memberIndent');
        if (returnType != null) {
          edit.writeType(returnType);
        } else {
          edit.write('${prefixDot}Parser');
        }
        edit.write(' start() $bodySuffix\n$indent}');
      });
    });
  }

  Set<String> _topLevelNames() => {
    for (final c in libraryElement2.classes) ?c.name,
    for (final m in libraryElement2.mixins) ?m.name,
    for (final e in libraryElement2.enums) ?e.name,
    for (final t in libraryElement2.typeAliases) ?t.name,
    for (final x in libraryElement2.extensionTypes) ?x.name,
  };

  static String _uniqueClassName(String base, Set<String> existing) {
    if (!existing.contains(base)) return base;
    var n = 2;
    while (existing.contains('$base$n')) {
      n++;
    }
    return '$base$n';
  }

  static String _toClassName(String functionName) {
    var cleaned = functionName.replaceFirst(RegExp(r'^_+'), '');
    if (cleaned.isEmpty) cleaned = 'Custom';
    final capitalized = cleaned[0].toUpperCase() + cleaned.substring(1);
    if (capitalized.endsWith('GrammarDefinition')) return capitalized;
    if (capitalized.endsWith('Definition')) return capitalized;
    if (capitalized.endsWith('Grammar')) return '${capitalized}Definition';
    return '${capitalized}GrammarDefinition';
  }
}
