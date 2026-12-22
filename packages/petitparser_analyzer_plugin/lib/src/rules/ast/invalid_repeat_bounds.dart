import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/analysis_rule/rule_visitor_registry.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/error/error.dart';
import 'package:petitparser_static_analysis/petitparser_static_analysis.dart';

import 'petitparser_rule.dart';

/// Detects invalid constant repetition bounds on PetitParser repeat combinators
/// (`repeat`, `repeatString`, `repeatLazy`, `repeatGreedy`, `repeatSeparated`,
/// `times`, `timesString`, `timesSeparated`).
class InvalidRepeatBoundsRule extends PetitParserAnalysisRule {
  static const LintCode code = LintCode(
    'invalid_repeat_bounds',
    '{0}',
    correctionMessage:
        'Ensure min >= 0, max >= min, and count > 0 for repetition bounds.',
    severity: DiagnosticSeverity.WARNING,
  );

  InvalidRepeatBoundsRule()
    : super(
        name: 'invalid_repeat_bounds',
        description:
            'Detects negative, inverted, or zero repetition bounds on '
            'PetitParser repeat and times combinators.',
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

  final InvalidRepeatBoundsRule rule;

  @override
  void visitMethodInvocation(MethodInvocation node) {
    final element = node.methodName.element;
    if (!PetitParserTypeChecker.isPetitParserMethod(element)) return;

    final name = node.methodName.name;
    final args = PetitParserTypeChecker.positionalArguments(node.argumentList);

    switch (name) {
      case 'times' || 'timesString':
        if (args.length == 1) _checkCount(args[0], name);
      case 'timesSeparated':
        if (args.length == 2) _checkCount(args[1], name);
      case 'repeat':
        if (args.length == 1) {
          _checkCount(args[0], name);
        } else if (args.length == 2) {
          if (ConstantEval.isNullConstant(args[1])) {
            _checkCount(args[0], name);
          } else {
            _checkMinMax(node.argumentList, args[0], args[1], name);
          }
        }
      case 'repeatString':
        if (args.length == 2) {
          _checkMinMax(node.argumentList, args[0], args[1], name);
        }
      case 'repeatLazy' || 'repeatGreedy' || 'repeatSeparated':
        if (args.length == 3) {
          _checkMinMax(node.argumentList, args[1], args[2], name);
        }
    }
  }

  void _checkCount(Expression countExpr, String methodName) {
    final count = ConstantEval.evalInt(countExpr);
    if (count == null) return;
    if (count < 0) {
      rule.reportAtNode(
        countExpr,
        arguments: [
          "Repetition count in '$methodName($count)' must not be negative.",
        ],
      );
    } else if (count == 0) {
      rule.reportAtNode(
        countExpr,
        arguments: [
          "Repetition count in '$methodName(0)' is zero and never consumes "
              'input; use epsilon() instead if intentional.',
        ],
      );
    }
  }

  void _checkMinMax(
    ArgumentList argumentList,
    Expression minExpr,
    Expression maxExpr,
    String methodName,
  ) {
    final min = ConstantEval.evalInt(minExpr);
    final max = ConstantEval.evalInt(maxExpr);

    if (min != null && min < 0) {
      rule.reportAtNode(
        minExpr,
        arguments: [
          "Minimum repetition bound '$min' in '$methodName' must be >= 0.",
        ],
      );
      return;
    }

    if (min != null && max != null) {
      if (max < min) {
        rule.reportAtNode(
          argumentList,
          arguments: [
            "Maximum repetition bound '$max' in '$methodName' must be >= "
                "minimum bound '$min'.",
          ],
        );
      } else if (min == 0 && max == 0) {
        rule.reportAtNode(
          argumentList,
          arguments: [
            "Repetition bounds '(0, 0)' in '$methodName' never consume input; "
                'use epsilon() instead if intentional.',
          ],
        );
      }
    } else if (max != null && max < 0) {
      rule.reportAtNode(
        maxExpr,
        arguments: [
          "Maximum repetition bound '$max' in '$methodName' must be >= 0.",
        ],
      );
    }
  }
}
