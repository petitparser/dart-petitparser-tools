import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/analysis_rule/rule_visitor_registry.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/nullability_suffix.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:analyzer/error/error.dart';
import 'package:petitparser_static_analysis/petitparser_static_analysis.dart';

import 'petitparser_rule.dart';

/// Syntactic Tier 1 detection of single-character repeaters wrapped in
/// `.flatten()` (e.g. `digit().plus().flatten()`) that allocate an intermediate
/// `List<String>` instead of using `.starString()`, `.plusString()`,
/// `.timesString()`, or `.repeatString()`.
class CharacterRepeaterRule extends PetitParserAnalysisRule {
  static const LintCode code = LintCode(
    'character_repeater',
    "Replace '.{0}(...).flatten(...)' on a character parser with '.{1}(...)' "
        'to avoid allocating an intermediate List<String>.',
    correctionMessage: "Use '.{1}' instead.",
  );

  /// Maps possessive repeating method names to their string-repeater
  /// counterparts.
  static const Map<String, String> stringRepeaterNames = {
    'star': 'starString',
    'plus': 'plusString',
    'times': 'timesString',
    'repeat': 'repeatString',
  };

  CharacterRepeaterRule()
    : super(
        name: 'character_repeater',
        description:
            'Detects flattened possessive repeaters over single-character '
            'parsers that can use starString, plusString, timesString, or '
            'repeatString instead.',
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

  /// Extracts a matched `<charFactory>.<repeater>(...).flatten(...)` chain if
  /// [flattenCall] is a semantics-preserving candidate for replacement.
  static CharacterRepeaterMatch? match(MethodInvocation flattenCall) {
    if (!PetitParserTypeChecker.isPetitParserMethod(
      flattenCall.methodName.element,
      name: 'flatten',
      enclosingName: 'FlattenParserExtension',
    )) {
      return null;
    }

    final flattenTarget = flattenCall.realTarget;
    if (flattenTarget == null) return null;
    final repeaterCall = PetitParserTypeChecker.unwrapParentheses(
      flattenTarget,
    );
    if (repeaterCall is! MethodInvocation) return null;

    final repeaterName = repeaterCall.methodName.name;
    var replacementName = stringRepeaterNames[repeaterName];
    if (replacementName == null) return null;

    if (!PetitParserTypeChecker.isPetitParserMethod(
      repeaterCall.methodName.element,
      name: repeaterName,
      enclosingName: 'PossessiveRepeatingParserExtension',
    )) {
      return null;
    }

    final positionalArgs = PetitParserTypeChecker.positionalArguments(
      repeaterCall.argumentList,
    );
    var replacementPositionalArgs = positionalArgs;
    if (repeaterName == 'repeat') {
      if (positionalArgs.isEmpty) return null;
      if (positionalArgs.length == 1 ||
          (positionalArgs.length == 2 &&
              ConstantEval.isNullConstant(positionalArgs[1]))) {
        // `repeat(n)` and `repeat(n, null)` mean exact count `n`; use
        // `timesString(n)` to avoid invalid `repeatString(n, null)` and avoid
        // evaluating `n` twice.
        replacementName = 'timesString';
        replacementPositionalArgs = [positionalArgs.first];
      } else if (positionalArgs.length == 2) {
        final maxType = positionalArgs[1].staticType;
        if (maxType == null ||
            maxType.nullabilitySuffix == NullabilitySuffix.question ||
            maxType.isDartCoreNull ||
            maxType is DynamicType) {
          // `repeatString(int min, int max)` requires a non-nullable `int max`.
          return null;
        }
      }
    }

    final charTarget = repeaterCall.realTarget;
    if (charTarget == null) return null;
    if (!PetitParserTypeChecker.isSingleCharacterFactoryCall(
      charTarget,
      evalBool: (expr) => ConstantEval.evalBool(expr) ?? true,
    )) {
      return null;
    }

    // Match PetitParser's CharacterRepeater optimizer invariant: when a custom
    // `message:` is passed to `.flatten(message: ...)`, failure position is
    // only identical when `min <= 1`.
    final messageArg = PetitParserTypeChecker.namedArgument(
      flattenCall.argumentList,
      'message',
    );
    final hasCustomMessage =
        messageArg != null &&
        !ConstantEval.isNullConstant(messageArg.argumentExpression);
    if (hasCustomMessage) {
      final min = _minCount(repeaterName, repeaterCall.argumentList);
      if (min == null || min > 1) return null;
    }

    return CharacterRepeaterMatch(
      flattenCall: flattenCall,
      repeaterCall: repeaterCall,
      charTarget: charTarget,
      repeaterName: repeaterName,
      replacementName: replacementName,
      replacementPositionalArgs: replacementPositionalArgs,
      messageArgument: hasCustomMessage ? messageArg : null,
    );
  }

  static int? _minCount(String repeaterName, ArgumentList args) {
    if (repeaterName == 'star') return 0;
    if (repeaterName == 'plus') return 1;
    final positional = PetitParserTypeChecker.positionalArguments(args);
    if (positional.isEmpty) return null;
    return ConstantEval.evalInt(positional.first);
  }
}

/// Matched components of a `<singleChar>.<repeater>(...).flatten(...)` call.
final class CharacterRepeaterMatch {
  const CharacterRepeaterMatch({
    required this.flattenCall,
    required this.repeaterCall,
    required this.charTarget,
    required this.repeaterName,
    required this.replacementName,
    required this.replacementPositionalArgs,
    required this.messageArgument,
  });

  final MethodInvocation flattenCall;
  final MethodInvocation repeaterCall;
  final Expression charTarget;
  final String repeaterName;
  final String replacementName;
  final List<Expression> replacementPositionalArgs;
  final NamedArgument? messageArgument;
}

class _Visitor extends SimpleAstVisitor<void> {
  _Visitor(this.rule);

  final CharacterRepeaterRule rule;

  @override
  void visitMethodInvocation(MethodInvocation node) {
    final matched = CharacterRepeaterRule.match(node);
    if (matched == null) return;
    rule.reportAtNode(
      node,
      arguments: [matched.repeaterName, matched.replacementName],
    );
  }
}
