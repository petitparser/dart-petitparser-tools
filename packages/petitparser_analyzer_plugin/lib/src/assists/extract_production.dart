import 'package:analysis_server_plugin/edit/dart/correction_producer.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:analyzer_plugin/utilities/assist/assist.dart';
import 'package:analyzer_plugin/utilities/change_builder/change_builder_core.dart';
import 'package:analyzer_plugin/utilities/range_factory.dart';
import 'package:petitparser_static_analysis/petitparser_static_analysis.dart';

import 'assist_kinds.dart';

/// Quick assist extracting a selected `Parser<T>` expression inside a
/// `GrammarDefinition` or `mixin ... on GrammarDefinition` into a sibling
/// production method and replacing the expression with `ref0`..`ref9`.
class ExtractProductionAssist extends ResolvedCorrectionProducer {
  ExtractProductionAssist({required super.context});

  String _newRuleName = 'newRule';

  @override
  CorrectionApplicability get applicability =>
      CorrectionApplicability.singleLocation;

  @override
  AssistKind get assistKind => PetitParserAssistKinds.extractProduction;

  @override
  List<String> get assistArguments => [_newRuleName];

  @override
  Future<void> compute(ChangeBuilder builder) async {
    if (!PetitParserTypeChecker.usesPetitParser(libraryElement2)) return;

    final enclosingMethod = node.thisOrAncestorOfType<MethodDeclaration>();
    if (enclosingMethod == null || enclosingMethod.isStatic) return;

    final (existingNames, isGrammarHost) = _enclosingGrammarInfo(
      enclosingMethod,
    );
    if (!isGrammarHost) return;

    final expr = _findExtractableExpression(enclosingMethod);
    if (expr == null) return;

    // Collect local variables / formal parameters declared outside `expr` that
    // are referenced inside `expr` so they become parameters of the extracted
    // production and arguments to `ref1`..`ref9`.
    final captured = _collectCapturedVariables(expr);
    if (captured.length > 9) return;

    final newName = _chooseUniqueName(existingNames);
    _newRuleName = newName;

    final refName = 'ref${captured.length}';
    final prefix = PetitParserTypeChecker.importPrefixFor(
      unitResult.libraryFragment,
      refName,
    );
    final prefixDot = prefix == null ? '' : '$prefix.';

    final refArgs = [newName, for (final v in captured) v.name].join(', ');
    final refCall = '$prefixDot$refName($refArgs)';

    final indent = utils.getLinePrefix(enclosingMethod.offset);
    final exprText = utils.getNodeText(expr);
    final exprType = expr.staticType;

    await builder.addDartFileEdit(file, (builder) {
      builder.addSimpleReplacement(range.node(expr), refCall);
      builder.addInsertion(enclosingMethod.end, (edit) {
        edit.write('\n\n$indent');
        if (exprType != null && PetitParserTypeChecker.isParserType(exprType)) {
          edit.writeType(exprType);
        } else {
          edit.write('${prefixDot}Parser');
        }
        edit.write(' $newName(');
        for (var i = 0; i < captured.length; i++) {
          if (i > 0) edit.write(', ');
          edit.writeType(captured[i].type);
          edit.write(' ${captured[i].name}');
        }
        edit.write(') => $exprText;');
      });
    });
  }

  (Set<String>, bool) _enclosingGrammarInfo(MethodDeclaration method) {
    final classDecl = method.thisOrAncestorOfType<ClassDeclaration>();
    if (classDecl != null) {
      final el = classDecl.declaredFragment?.element;
      if (el == null ||
          !PetitParserTypeChecker.isGrammarDefinitionSubtype(el)) {
        return (const {}, false);
      }
      final names = _collectHierarchyMemberNames(el);
      return (names, true);
    }

    final mixinDecl = method.thisOrAncestorOfType<MixinDeclaration>();
    if (mixinDecl != null) {
      final el = mixinDecl.declaredFragment?.element;
      if (el == null ||
          !PetitParserTypeChecker.isGrammarDefinitionSubtype(el)) {
        return (const {}, false);
      }
      final names = _collectHierarchyMemberNames(el);
      return (names, true);
    }

    return (const {}, false);
  }

  static Set<String> _collectHierarchyMemberNames(InterfaceElement el) {
    final names = <String>{};
    void addFrom(InterfaceElement iface) {
      for (final m in iface.methods) {
        if (m.name != null) names.add(m.name!);
      }
      for (final g in iface.getters) {
        if (g.name != null) names.add(g.name!);
      }
      for (final f in iface.fields) {
        if (f.name != null) names.add(f.name!);
      }
    }

    addFrom(el);
    for (final supertype in el.allSupertypes) {
      addFrom(supertype.element);
    }
    return names;
  }

  Expression? _findExtractableExpression(MethodDeclaration enclosingMethod) {
    final selStart = selectionOffset;
    final selEnd = selectionOffset + selectionLength;

    // When the user made a non-empty selection, prefer the smallest `Parser`
    // expression covering the selection.
    AstNode? current = node;
    while (current != null && current != enclosingMethod) {
      if (current is Expression &&
          PetitParserTypeChecker.isParserType(current.staticType)) {
        final parent = current.parent;
        if (parent is MethodInvocation && parent.methodName == current) {
          current = parent;
          continue;
        }
        if (selectionLength > 0 &&
            (current.offset > selStart || current.end < selEnd)) {
          current = current.parent;
          continue;
        }
        // Avoid extracting an existing bare `ref0(...)` call or identifier
        // unless the user explicitly selected it.
        if (selectionLength == 0 &&
            (current is SimpleIdentifier ||
                (current is MethodInvocation &&
                    PetitParserTypeChecker.isTopLevelCallIn(
                      current,
                      PetitParserTypeChecker.typedRefFunctions,
                    )))) {
          current = current.parent;
          continue;
        }
        return current;
      }
      if (current is Statement || current is Declaration) break;
      current = current.parent;
    }
    return null;
  }

  List<_CapturedVar> _collectCapturedVariables(Expression expr) {
    final localDeclared = <Element>{};
    expr.accept(_LocalDeclCollector(localDeclared));

    final captured = <_CapturedVar>[];
    final seen = <Element>{};
    expr.accept(
      _CapturedVarCollector(
        localDeclared: localDeclared,
        seen: seen,
        output: captured,
      ),
    );
    return captured;
  }

  static String _chooseUniqueName(Set<String> existing) {
    if (!existing.contains('newRule')) return 'newRule';
    var n = 2;
    while (existing.contains('newRule$n')) {
      n++;
    }
    return 'newRule$n';
  }
}

final class _CapturedVar {
  const _CapturedVar({required this.name, required this.type});

  final String name;
  final DartType type;
}

final class _LocalDeclCollector extends RecursiveAstVisitor<void> {
  _LocalDeclCollector(this.declared);

  final Set<Element> declared;

  @override
  void visitDeclaredIdentifier(DeclaredIdentifier node) {
    final el = node.declaredFragment?.element;
    if (el != null) declared.add(el);
    super.visitDeclaredIdentifier(node);
  }

  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    final el = node.declaredFragment?.element;
    if (el != null) declared.add(el);
    super.visitVariableDeclaration(node);
  }

  @override
  void visitDeclaredVariablePattern(DeclaredVariablePattern node) {
    final el = node.declaredFragment?.element;
    if (el != null) declared.add(el);
    super.visitDeclaredVariablePattern(node);
  }

  @override
  void visitFormalParameterList(FormalParameterList node) {
    for (final param in node.parameters) {
      final el = param.declaredFragment?.element;
      if (el != null) declared.add(el);
    }
    super.visitFormalParameterList(node);
  }
}

final class _CapturedVarCollector extends RecursiveAstVisitor<void> {
  _CapturedVarCollector({
    required this.localDeclared,
    required this.seen,
    required this.output,
  });

  final Set<Element> localDeclared;
  final Set<Element> seen;
  final List<_CapturedVar> output;

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    if (node.inDeclarationContext()) return;
    final el = node.element;
    if (el == null || localDeclared.contains(el)) return;
    if (el is LocalVariableElement || el is FormalParameterElement) {
      if (seen.add(el)) {
        final name = el.name;
        if (name != null) {
          final type = el is LocalVariableElement
              ? el.type
              : (el as FormalParameterElement).type;
          output.add(_CapturedVar(name: name, type: type));
        }
      }
    }
  }
}
