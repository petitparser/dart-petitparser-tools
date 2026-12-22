import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/analysis_rule/rule_visitor_registry.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/error/error.dart';
import 'package:petitparser_static_analysis/petitparser_static_analysis.dart';

import 'petitparser_rule.dart';

/// Detects invalid constant arguments to `pattern(...)`, `range(...)`, and
/// `char(...)` that fail at runtime or silently produce unintended character
/// predicates.
class InvalidPatternRule extends PetitParserAnalysisRule {
  static const LintCode code = LintCode(
    'invalid_pattern',
    '{0}',
    correctionMessage: 'Fix the character pattern or range bounds.',
    severity: DiagnosticSeverity.WARNING,
  );

  InvalidPatternRule()
    : super(
        name: 'invalid_pattern',
        description:
            'Detects empty patterns, reversed ranges, ambiguous dashes, '
            'duplicate characters, and invalid character lengths in '
            'pattern(), range(), and char() calls.',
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

  final InvalidPatternRule rule;

  @override
  void visitMethodInvocation(MethodInvocation node) {
    final element = node.methodName.element;
    if (PetitParserTypeChecker.isTopLevelFunction(element, 'pattern')) {
      _checkPattern(node);
    } else if (PetitParserTypeChecker.isTopLevelFunction(element, 'range')) {
      _checkRange(node);
    } else if (PetitParserTypeChecker.isTopLevelFunction(element, 'char')) {
      _checkChar(node);
    }
  }

  void _checkPattern(MethodInvocation node) {
    final positional = PetitParserTypeChecker.positionalArguments(
      node.argumentList,
    );
    if (positional.isEmpty) return;
    final value = ConstantEval.evalString(positional.first);
    if (value == null) return;
    final unicode = _evalUnicode(node.argumentList);
    if (unicode == null) return;

    final issues = PatternValidator.validatePattern(value, unicode: unicode);
    if (issues.isNotEmpty) {
      rule.reportAtNode(positional.first, arguments: [issues.first.message]);
    }
  }

  void _checkRange(MethodInvocation node) {
    final positional = PetitParserTypeChecker.positionalArguments(
      node.argumentList,
    );
    if (positional.length < 2) return;
    final start = ConstantEval.evalString(positional[0]);
    final stop = ConstantEval.evalString(positional[1]);
    if (start == null || stop == null) return;
    final unicode = _evalUnicode(node.argumentList);
    if (unicode == null) return;

    final issues = PatternValidator.validateRange(
      start,
      stop,
      unicode: unicode,
    );
    if (issues.isNotEmpty) {
      rule.reportAtNode(node.argumentList, arguments: [issues.first.message]);
    }
  }

  void _checkChar(MethodInvocation node) {
    final positional = PetitParserTypeChecker.positionalArguments(
      node.argumentList,
    );
    if (positional.isEmpty) return;
    final value = ConstantEval.evalString(positional.first);
    if (value == null) return;
    final unicode = _evalUnicode(node.argumentList);
    if (unicode == null) return;

    final issue = PatternValidator.validateChar(value, unicode: unicode);
    if (issue != null) {
      rule.reportAtNode(positional.first, arguments: [issue.message]);
    }
  }

  /// Returns `false` when `unicode:` is omitted, the resolved bool when
  /// constant, or `null` when `unicode:` is dynamically computed.
  bool? _evalUnicode(ArgumentList args) {
    final named = PetitParserTypeChecker.namedArgument(args, 'unicode');
    if (named == null) return false;
    return ConstantEval.evalBool(named.argumentExpression);
  }
}
