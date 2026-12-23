import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/analysis_rule/rule_visitor_registry.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/error/error.dart';

import '../../assists/sequence_map_upgrade.dart';
import 'petitparser_rule.dart';

/// Recommends `.map2(..)`..`.map9(..)` over `.map((x) => ...)` on positional
/// record parsers.
class PreferTypedMapRule extends PetitParserAnalysisRule {
  static const LintCode code = LintCode(
    'prefer_typed_map',
    "Prefer '.{0}(...)' over '.map(...)' on a positional record parser.",
    correctionMessage: "Replace with '.{0}(...)'.",
  );

  PreferTypedMapRule()
    : super(
        name: 'prefer_typed_map',
        description:
            "Prefer typed '.map2'..'.map9' over '.map' on positional record "
            'parsers.',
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

  final PreferTypedMapRule rule;

  @override
  void visitMethodInvocation(MethodInvocation node) {
    final arity = matchRecordMapArity(node);
    if (arity == null) return;
    rule.reportAtNode(node.methodName, arguments: ['map$arity']);
  }
}
