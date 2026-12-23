import 'package:petitparser/petitparser.dart';

import 'char_class_utils.dart';
import 'grammar_model.dart';

/// Result of compiling a [GrammarModel] into executable PetitParser instances.
final class CompiledGrammar {
  /// Creates a [CompiledGrammar].
  CompiledGrammar({
    required this.model,
    required this.startRule,
    required this.parser,
    required Map<String, LabeledParser<Object?>> rules,
    List<GrammarDiagnostic> diagnostics = const [],
  }) : rules = Map.unmodifiable(rules),
       diagnostics = List.unmodifiable(diagnostics);

  /// Source grammar model.
  final GrammarModel model;

  /// Effective entry-point rule name.
  final String startRule;

  /// Root executable parser for [startRule].
  final Parser<Object?> parser;

  /// Map of non-parameterized rule names to their [LabeledParser] wrappers.
  final Map<String, LabeledParser<Object?>> rules;

  /// Compilation diagnostics merged with [GrammarModel.diagnostics].
  final List<GrammarDiagnostic> diagnostics;
}

/// Compiles [model] into a pure-Dart [CompiledGrammar].
///
/// Wraps every non-parameterized rule in a [LabeledParser] so the compiled
/// graph integrates directly with `petitparser_tools`'s reflection, linting,
/// dependency graph, railroad SVG, and static-run engines.
CompiledGrammar compileGrammar(GrammarModel model) {
  final diagnostics = List<GrammarDiagnostic>.of(model.diagnostics);
  final rulesByName = <String, GrammarRule>{
    for (final rule in model.rules) rule.name: rule,
  };
  final placeholders = <String, SettableParser<Object?>>{};
  final labeledRules = <String, LabeledParser<Object?>>{};

  for (final rule in model.rules) {
    if (rule.parameters.isEmpty) {
      final placeholder = undefined<Object?>(
        message: 'Unresolved rule "${rule.name}"',
      );
      placeholders[rule.name] = placeholder;
      labeledRules[rule.name] = placeholder.labeled(rule.name);
    }
  }

  for (final rule in model.rules) {
    if (rule.parameters.isNotEmpty) continue;
    final body = _compileExpr(
      rule.body,
      rulesByName: rulesByName,
      labeledRules: labeledRules,
      diagnostics: diagnostics,
      activeRule: rule.name,
      params: const {},
    );
    placeholders[rule.name]!.set(body);
  }

  final effectiveStart = labeledRules.containsKey(model.startRule)
      ? model.startRule
      : (labeledRules.keys.isNotEmpty
            ? labeledRules.keys.first
            : model.startRule);
  final root =
      labeledRules[effectiveStart] ??
      failure<Object?>(message: 'Missing start rule "$effectiveStart"')
          .labeled(effectiveStart);

  return CompiledGrammar(
    model: model,
    startRule: effectiveStart,
    parser: root,
    rules: labeledRules,
    diagnostics: diagnostics,
  );
}

Parser<Object?> _compileExpr(
  GrammarExpr expr, {
  required Map<String, GrammarRule> rulesByName,
  required Map<String, LabeledParser<Object?>> labeledRules,
  required List<GrammarDiagnostic> diagnostics,
  required String activeRule,
  required Map<String, Parser<Object?>> params,
  int paramDepth = 0,
}) {
  switch (expr) {
    case RefExpr(:final name, :final arguments):
      if (arguments.isEmpty && params.containsKey(name)) {
        return params[name]!;
      }
      if (arguments.isEmpty && labeledRules.containsKey(name)) {
        return labeledRules[name]!;
      }
      final target = rulesByName[name];
      if (target != null && target.parameters.isNotEmpty) {
        if (paramDepth > 24) {
          return failure<Object?>(message: 'Param depth exceeded for "$name"');
        }
        final bound = <String, Parser<Object?>>{};
        for (var i = 0; i < target.parameters.length; i++) {
          final p = target.parameters[i];
          if (i < arguments.length) {
            bound[p.name] = _compileExpr(
              arguments[i],
              rulesByName: rulesByName,
              labeledRules: labeledRules,
              diagnostics: diagnostics,
              activeRule: activeRule,
              params: params,
              paramDepth: paramDepth + 1,
            );
          } else if (p.defaultValue != null) {
            bound[p.name] = _compileExpr(
              p.defaultValue!,
              rulesByName: rulesByName,
              labeledRules: labeledRules,
              diagnostics: diagnostics,
              activeRule: activeRule,
              params: params,
              paramDepth: paramDepth + 1,
            );
          }
        }
        return _compileExpr(
          target.body,
          rulesByName: rulesByName,
          labeledRules: labeledRules,
          diagnostics: diagnostics,
          activeRule: name,
          params: bound,
          paramDepth: paramDepth + 1,
        );
      }
      diagnostics.add(
        GrammarDiagnostic(
          severity: GrammarDiagnosticSeverity.warning,
          ruleName: activeRule,
          message: 'Unresolved reference "$name".',
        ),
      );
      return failure<Object?>(message: 'Unresolved reference "$name"');

    case StringLiteralExpr(:final value, :final caseInsensitive):
      if (value.isEmpty) return epsilon();
      if (value.length == 1 && !caseInsensitive) {
        return char(value);
      }
      return string(value, ignoreCase: caseInsensitive);

    case CharClassExpr(:final pattern):
      final normalized = normalizeCharClassPattern(pattern);
      try {
        return _patternParser(normalized);
      } on Object catch (e) {
        diagnostics.add(
          GrammarDiagnostic(
            severity: GrammarDiagnosticSeverity.warning,
            ruleName: activeRule,
            message: 'Invalid pattern "$normalized": $e',
          ),
        );
        return failure<Object?>(message: 'Invalid pattern "$normalized"');
      }

    case BuiltinCharExpr(:final kind):
      return switch (kind) {
        BuiltinChar.any => any(),
        BuiltinChar.digit => digit(),
        BuiltinChar.letter => letter(),
        BuiltinChar.word => word(),
        BuiltinChar.whitespace => whitespace(),
        BuiltinChar.uppercase => uppercase(),
        BuiltinChar.lowercase => lowercase(),
        BuiltinChar.newline => newline(),
        BuiltinChar.eof => endOfInput(),
        BuiltinChar.epsilon => epsilon(),
      };

    case FailureExpr(:final message):
      return failure<Object?>(message: message);

    case SequenceExpr(:final children):
      if (children.isEmpty) return epsilon();
      if (children.length == 1) {
        return _compileExpr(
          children.first,
          rulesByName: rulesByName,
          labeledRules: labeledRules,
          diagnostics: diagnostics,
          activeRule: activeRule,
          params: params,
          paramDepth: paramDepth,
        );
      }
      return children
          .map(
            (c) => _compileExpr(
              c,
              rulesByName: rulesByName,
              labeledRules: labeledRules,
              diagnostics: diagnostics,
              activeRule: activeRule,
              params: params,
              paramDepth: paramDepth,
            ),
          )
          .toSequenceParser();

    case ChoiceExpr(:final children):
      if (children.isEmpty) return failure<Object?>(message: 'Empty choice');
      if (children.length == 1) {
        return _compileExpr(
          children.first,
          rulesByName: rulesByName,
          labeledRules: labeledRules,
          diagnostics: diagnostics,
          activeRule: activeRule,
          params: params,
          paramDepth: paramDepth,
        );
      }
      return children
          .map(
            (c) => _compileExpr(
              c,
              rulesByName: rulesByName,
              labeledRules: labeledRules,
              diagnostics: diagnostics,
              activeRule: activeRule,
              params: params,
              paramDepth: paramDepth,
            ),
          )
          .toChoiceParser();

    case RepeatExpr(
      :final child,
      :final min,
      :final max,
      :final mode,
      :final limit,
      :final asString,
    ):
      final inner = _compileExpr(
        child,
        rulesByName: rulesByName,
        labeledRules: labeledRules,
        diagnostics: diagnostics,
        activeRule: activeRule,
        params: params,
        paramDepth: paramDepth,
      );
      if (min == 0 && max == 0) return epsilon();
      if (min == 0 && max == 1) return inner.optional();
      if (max != null) {
        if (min == max) return inner.times(min);
        return switch (mode) {
          RepeatMode.lazy => inner.repeatLazy(
            limit == null
                ? endOfInput()
                : _compileExpr(
                    limit,
                    rulesByName: rulesByName,
                    labeledRules: labeledRules,
                    diagnostics: diagnostics,
                    activeRule: activeRule,
                    params: params,
                    paramDepth: paramDepth,
                  ),
            min,
            max,
          ),
          RepeatMode.greedy => inner.repeatGreedy(
            limit == null
                ? endOfInput()
                : _compileExpr(
                    limit,
                    rulesByName: rulesByName,
                    labeledRules: labeledRules,
                    diagnostics: diagnostics,
                    activeRule: activeRule,
                    params: params,
                    paramDepth: paramDepth,
                  ),
            min,
            max,
          ),
          RepeatMode.possessive => inner.repeat(min, max),
        };
      }
      if (mode == RepeatMode.lazy || mode == RepeatMode.greedy) {
        final limitParser = limit == null
            ? endOfInput()
            : _compileExpr(
                limit,
                rulesByName: rulesByName,
                labeledRules: labeledRules,
                diagnostics: diagnostics,
                activeRule: activeRule,
                params: params,
                paramDepth: paramDepth,
              );
        if (min == 0) {
          return mode == RepeatMode.lazy
              ? inner.starLazy(limitParser)
              : inner.starGreedy(limitParser);
        }
        if (min == 1) {
          return mode == RepeatMode.lazy
              ? inner.plusLazy(limitParser)
              : inner.plusGreedy(limitParser);
        }
        return mode == RepeatMode.lazy
            ? inner.repeatLazy(limitParser, min, unbounded)
            : inner.repeatGreedy(limitParser, min, unbounded);
      }
      if (asString && min == 0) return inner.star().flatten();
      if (asString && min == 1) return inner.plus().flatten();
      if (min == 0) return inner.star();
      if (min == 1) return inner.plus();
      return inner.repeat(min, unbounded);

    case SeparatedExpr(:final element, :final separator, :final min):
      final elem = _compileExpr(
        element,
        rulesByName: rulesByName,
        labeledRules: labeledRules,
        diagnostics: diagnostics,
        activeRule: activeRule,
        params: params,
        paramDepth: paramDepth,
      );
      final sep = _compileExpr(
        separator,
        rulesByName: rulesByName,
        labeledRules: labeledRules,
        diagnostics: diagnostics,
        activeRule: activeRule,
        params: params,
        paramDepth: paramDepth,
      );
      return min == 0 ? elem.starSeparated(sep) : elem.plusSeparated(sep);

    case OptionalExpr(:final child):
      return _compileExpr(
        child,
        rulesByName: rulesByName,
        labeledRules: labeledRules,
        diagnostics: diagnostics,
        activeRule: activeRule,
        params: params,
        paramDepth: paramDepth,
      ).optional();

    case LookaheadExpr(:final child, :final positive):
      final inner = _compileExpr(
        child,
        rulesByName: rulesByName,
        labeledRules: labeledRules,
        diagnostics: diagnostics,
        activeRule: activeRule,
        params: params,
        paramDepth: paramDepth,
      );
      return positive ? inner.and() : inner.not();

    case ModifierExpr(
      :final child,
      :final modifier,
      :final argument,
      :final message,
    ):
      final inner = _compileExpr(
        child,
        rulesByName: rulesByName,
        labeledRules: labeledRules,
        diagnostics: diagnostics,
        activeRule: activeRule,
        params: params,
        paramDepth: paramDepth,
      );
      final arg = argument == null
          ? null
          : _compileExpr(
              argument,
              rulesByName: rulesByName,
              labeledRules: labeledRules,
              diagnostics: diagnostics,
              activeRule: activeRule,
              params: params,
              paramDepth: paramDepth,
            );
      return switch (modifier) {
        GrammarModifier.flatten => inner.flatten(message: message),
        GrammarModifier.token => inner.token(),
        GrammarModifier.trim => inner.trim(arg),
        GrammarModifier.end => inner.end(
          message: message ?? 'end of input expected',
        ),
        GrammarModifier.neg => inner.neg(
          message: message ?? 'unexpected match',
        ),
        GrammarModifier.skipBefore => inner.skip(before: arg),
        GrammarModifier.skipAfter => inner.skip(after: arg),
      };

    case ExpressionExpr(:final primitives, :final groups):
      final builder = ExpressionBuilder<Object?>();
      for (final p in primitives) {
        builder.primitive(
          _compileExpr(
            p,
            rulesByName: rulesByName,
            labeledRules: labeledRules,
            diagnostics: diagnostics,
            activeRule: activeRule,
            params: params,
            paramDepth: paramDepth,
          ),
        );
      }
      for (final group in groups) {
        for (final op in group.operators) {
          if (op.kind != ExpressionOpKind.wrapper) continue;
          final openParser = _compileExpr(
            op.operator,
            rulesByName: rulesByName,
            labeledRules: labeledRules,
            diagnostics: diagnostics,
            activeRule: activeRule,
            params: params,
            paramDepth: paramDepth,
          );
          final closeParser = op.closeOperator == null
              ? epsilon()
              : _compileExpr(
                  op.closeOperator!,
                  rulesByName: rulesByName,
                  labeledRules: labeledRules,
                  diagnostics: diagnostics,
                  activeRule: activeRule,
                  params: params,
                  paramDepth: paramDepth,
                );
          builder.wrapper(openParser, closeParser, (l, a, r) => [l, a, r]);
        }
        final nonWrappers = group.operators
            .where((o) => o.kind != ExpressionOpKind.wrapper)
            .toList(growable: false);
        if (nonWrappers.isEmpty) continue;
        final g = builder.group();
        for (final op in nonWrappers) {
          final opParser = _compileExpr(
            op.operator,
            rulesByName: rulesByName,
            labeledRules: labeledRules,
            diagnostics: diagnostics,
            activeRule: activeRule,
            params: params,
            paramDepth: paramDepth,
          );
          switch (op.kind) {
            case ExpressionOpKind.prefix:
              g.prefix(opParser, (opVal, a) => [opVal, a]);
            case ExpressionOpKind.postfix:
              g.postfix(opParser, (a, opVal) => [a, opVal]);
            case ExpressionOpKind.left:
              g.left(opParser, (a, opVal, b) => [a, opVal, b]);
            case ExpressionOpKind.right:
              g.right(opParser, (a, opVal, b) => [a, opVal, b]);
            case ExpressionOpKind.wrapper:
              break;
          }
        }
      }
      return builder.build();

    case PickExpr(:final child, :final index):
      return _compileExpr(
        child,
        rulesByName: rulesByName,
        labeledRules: labeledRules,
        diagnostics: diagnostics,
        activeRule: activeRule,
        params: params,
        paramDepth: paramDepth,
      ).castList<Object?>().pick(index);

    case PermuteExpr(:final child, :final indices):
      return _compileExpr(
        child,
        rulesByName: rulesByName,
        labeledRules: labeledRules,
        diagnostics: diagnostics,
        activeRule: activeRule,
        params: params,
        paramDepth: paramDepth,
      ).castList<Object?>().permute(indices);

    case CommentExpr(:final child):
    case ActionExpr(:final child):
      return _compileExpr(
        child,
        rulesByName: rulesByName,
        labeledRules: labeledRules,
        diagnostics: diagnostics,
        activeRule: activeRule,
        params: params,
        paramDepth: paramDepth,
      );
  }
}

Parser<String> _patternParser(String p) => pattern(p);
