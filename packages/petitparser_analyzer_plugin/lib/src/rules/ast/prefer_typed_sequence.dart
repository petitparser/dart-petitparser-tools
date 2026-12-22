import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/analysis_rule/rule_visitor_registry.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/error/error.dart';
import 'package:petitparser_static_analysis/petitparser_static_analysis.dart';

import 'petitparser_rule.dart';

/// Recommends strongly typed `seq2`..`seq9` over `[a, b, ...].toSequenceParser()`.
class PreferTypedSequenceRule extends PetitParserAnalysisRule {
  static const LintCode code = LintCode(
    'prefer_typed_sequence',
    "Prefer strongly typed '{0}(...)' over '.toSequenceParser()' on a list "
        'literal.',
    correctionMessage: "Replace with '{0}(...)'.",
  );

  PreferTypedSequenceRule()
    : super(
        name: 'prefer_typed_sequence',
        description:
            'Prefer typed seq2..seq9 records over untyped list-based '
            '.toSequenceParser().',
      );

  @override
  LintCode get diagnosticCode => code;

  @override
  void registerPetitParserNodeProcessors(
    RuleVisitorRegistry registry,
    RuleContext context,
  ) {
    registry.addMethodInvocation(this, _Visitor(this));
  }
}

class _Visitor extends SimpleAstVisitor<void> {
  _Visitor(this.rule);

  final PreferTypedSequenceRule rule;

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (!PetitParserTypeChecker.isPetitParserMethod(
      node.methodName.element,
      name: 'toSequenceParser',
      enclosingName: 'SequenceIterableExtension',
    )) {
      return;
    }

    final target = node.realTarget;
    if (target == null) return;
    final list = PetitParserTypeChecker.unwrapParentheses(target);
    if (list is! ListLiteral) return;
    if (!list.elements.every((e) => e is Expression)) return;

    final length = list.elements.length;
    if (length < 2 || length > 9) return;
    rule.reportAtNode(node, arguments: ['seq$length']);
  }
}
