import 'package:analysis_server_plugin/edit/dart/correction_producer.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer_plugin/utilities/change_builder/change_builder_core.dart';
import 'package:analyzer_plugin/utilities/fixes/fixes.dart';
import 'package:analyzer_plugin/utilities/range_factory.dart';
import 'package:petitparser_static_analysis/petitparser_static_analysis.dart';

import 'fix_kinds.dart';

/// Quick fix wrapping a direct production call `foo(a, b)` inside a
/// `GrammarDefinition` with `ref2(foo, a, b)`.
class WrapWithRef extends ResolvedCorrectionProducer {
  WrapWithRef({required super.context});

  String _refName = 'ref0';

  @override
  CorrectionApplicability get applicability =>
      CorrectionApplicability.acrossSingleFile;

  @override
  FixKind get fixKind => PetitParserFixKinds.wrapWithRef;

  @override
  List<String> get fixArguments => [_refName];

  @override
  FixKind get multiFixKind => PetitParserFixKinds.wrapWithRefMulti;

  @override
  Future<void> compute(ChangeBuilder builder) async {
    final invocation = node is MethodInvocation
        ? node as MethodInvocation
        : node.thisOrAncestorOfType<MethodInvocation>();
    if (invocation == null) return;
    final target = invocation.target;
    if (target != null && target is! ThisExpression) return;
    if (invocation.argumentList.arguments.any((a) => a is NamedArgument)) {
      return;
    }

    final args = PetitParserTypeChecker.positionalArguments(
      invocation.argumentList,
    );
    if (args.length > 9) return;

    _refName = 'ref${args.length}';
    final prefix = PetitParserTypeChecker.importPrefixFor(
      unitResult.libraryFragment,
      _refName,
    );
    final qualifiedRef = prefix == null ? _refName : '$prefix.$_refName';
    final methodName = invocation.methodName.name;
    final needsThis =
        target is ThisExpression &&
        _isNameShadowedLocally(invocation, methodName);
    final typeArgs = invocation.typeArguments;
    final tearOff =
        '${needsThis ? 'this.' : ''}$methodName'
        '${typeArgs == null ? '' : utils.getNodeText(typeArgs)}';
    final callArgs = [tearOff, for (final arg in args) utils.getNodeText(arg)];

    await builder.addDartFileEdit(file, (builder) {
      builder.addSimpleReplacement(
        range.node(invocation),
        '$qualifiedRef(${callArgs.join(', ')})',
      );
    });
  }

  static bool _isNameShadowedLocally(MethodInvocation node, String name) {
    AstNode? current = node.parent;
    while (current != null) {
      if (current is Block) {
        for (final statement in current.statements) {
          if (statement.offset >= node.offset) break;
          if (statement is VariableDeclarationStatement) {
            for (final v in statement.variables.variables) {
              if (v.name.lexeme == name) return true;
            }
          } else if (statement is FunctionDeclarationStatement) {
            if (statement.functionDeclaration.name.lexeme == name) return true;
          }
        }
      } else if (current is FunctionExpression) {
        final params = current.parameters?.parameters;
        if (params != null && params.any((p) => p.name?.lexeme == name)) {
          return true;
        }
      } else if (current is MethodDeclaration) {
        final params = current.parameters?.parameters;
        if (params != null && params.any((p) => p.name?.lexeme == name)) {
          return true;
        }
        break;
      }
      current = current.parent;
    }
    return false;
  }
}
