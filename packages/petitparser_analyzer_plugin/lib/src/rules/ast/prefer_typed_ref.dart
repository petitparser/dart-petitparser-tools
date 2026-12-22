import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/analysis_rule/rule_visitor_registry.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/error/error.dart';
import 'package:petitparser_static_analysis/petitparser_static_analysis.dart';

import 'petitparser_rule.dart';

/// Recommends strongly typed `ref0`..`ref9` over the deprecated untyped `ref`.
class PreferTypedRefRule extends PetitParserAnalysisRule {
  static const LintCode code = LintCode(
    'prefer_typed_ref',
    "Prefer strongly typed '{0}' over untyped 'ref'.",
    correctionMessage: "Replace 'ref' with '{0}'.",
  );

  PreferTypedRefRule()
    : super(
        name: 'prefer_typed_ref',
        description:
            'Prefer strongly typed ref0..ref9 over deprecated untyped ref().',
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

  final PreferTypedRefRule rule;

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (!PetitParserTypeChecker.isTopLevelCall(node, 'ref')) return;
    final args = PetitParserTypeChecker.positionalArguments(node.argumentList);
    if (args.isEmpty) return;
    final paramCount = args.length - 1;
    if (paramCount > 9) return;
    rule.reportAtNode(node, arguments: ['ref$paramCount']);
  }
}
