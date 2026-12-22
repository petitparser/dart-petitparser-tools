import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/analysis_rule/rule_visitor_registry.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/error/error.dart';
import 'package:petitparser_static_analysis/petitparser_static_analysis.dart';

import 'petitparser_rule.dart';

/// Recommends `char(...)` instead of `string(...)` when matching a single
/// character literal.
class AvoidSingleCharStringRule extends PetitParserAnalysisRule {
  static const LintCode code = LintCode(
    'avoid_single_char_string',
    "Prefer 'char' over 'string' for a single character.",
    correctionMessage: "Replace 'string' with 'char'.",
  );

  AvoidSingleCharStringRule()
    : super(
        name: 'avoid_single_char_string',
        description:
            'Prefer char() over string() when matching a single character to '
            'avoid substring comparison overhead.',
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

  final AvoidSingleCharStringRule rule;

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (!PetitParserTypeChecker.isTopLevelCall(node, 'string')) return;
    final args = PetitParserTypeChecker.positionalArguments(node.argumentList);
    if (args.isEmpty) return;

    final value = ConstantEval.evalString(args.first);
    if (value == null) return;

    final isSingleCodeUnit = value.length == 1;
    final isSingleAstralRune = value.length == 2 && value.runes.length == 1;
    if (!isSingleCodeUnit && !isSingleAstralRune) return;

    rule.reportAtNode(node);
  }
}
