import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/analysis_rule/rule_visitor_registry.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/error/error.dart';

import '../../../static_analysis/static_analysis.dart';
import 'character_repeater.dart';
import 'petitparser_rule.dart';

/// Flags `.flatten()` calls without a `message:` argument, which prevents
/// PetitParser's `FlattenParser` from entering its fast parsing mode.
class UnoptimizedFlattenRule extends PetitParserAnalysisRule {
  static const LintCode code = LintCode(
    'unoptimized_flatten',
    "Call '.flatten(message: ...)' with a failure message to enable fast "
        'parsing mode.',
    correctionMessage: "Add a 'message:' argument to '.flatten()'.",
  );

  UnoptimizedFlattenRule()
    : super(
        name: 'unoptimized_flatten',
        description:
            'Detects .flatten() calls without a message: argument that prevent '
            'fast parsing mode.',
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

  final UnoptimizedFlattenRule rule;

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (!PetitParserTypeChecker.isPetitParserMethod(
      node.methodName.element,
      name: 'flatten',
      enclosingName: 'FlattenParserExtension',
    )) {
      return;
    }

    final messageArg = PetitParserTypeChecker.namedArgument(
      node.argumentList,
      'message',
    );
    if (messageArg != null &&
        !ConstantEval.isNullConstant(messageArg.argumentExpression)) {
      return;
    }

    // Avoid overlapping with `character_repeater`, whose fix replaces the
    // entire `<char>.<repeater>().flatten()` chain with `.*String()`.
    if (CharacterRepeaterRule.match(node) != null) return;

    rule.reportAtNode(node.methodName);
  }
}
