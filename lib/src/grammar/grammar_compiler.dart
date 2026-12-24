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
  Parser<Object?> compile(
    GrammarExpr child, {
    String? rule,
    Map<String, Parser<Object?>>? env,
    int? depth,
  }) => _compileExpr(
    child,
    rulesByName: rulesByName,
    labeledRules: labeledRules,
    diagnostics: diagnostics,
    activeRule: rule ?? activeRule,
    params: env ?? params,
    paramDepth: depth ?? paramDepth,
  );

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
          final param = target.parameters[i];
          if (i < arguments.length) {
            bound[param.name] = compile(arguments[i], depth: paramDepth + 1);
          } else if (param.defaultValue != null) {
            bound[param.name] = compile(
              param.defaultValue!,
              depth: paramDepth + 1,
            );
          }
        }
        return compile(
          target.body,
          rule: name,
          env: bound,
          depth: paramDepth + 1,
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
      if (value.length == 1 && !caseInsensitive) return char(value);
      return string(value, ignoreCase: caseInsensitive);

    case CharClassExpr(pattern: final pat):
      final normalized = normalizeCharClassPattern(pat);
      try {
        return pattern(normalized);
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
      if (children.length == 1) return compile(children.first);
      return children.map(compile).toSequenceParser();

    case ChoiceExpr(:final children):
      if (children.isEmpty) return failure<Object?>(message: 'Empty choice');
      if (children.length == 1) return compile(children.first);
      return children.map(compile).toChoiceParser();

    case RepeatExpr(
      :final child,
      :final min,
      :final max,
      :final mode,
      :final limit,
      :final asString,
    ):
      final inner = compile(child);
      if (min == 0 && max == 0) return epsilon();
      if (min == 0 && max == 1) return inner.optional();
      if (max != null) {
        if (min == max) return inner.times(min);
        final limitParser = limit == null ? endOfInput() : compile(limit);
        return switch (mode) {
          RepeatMode.lazy => inner.repeatLazy(limitParser, min, max),
          RepeatMode.greedy => inner.repeatGreedy(limitParser, min, max),
          RepeatMode.possessive => inner.repeat(min, max),
        };
      }
      if (mode == RepeatMode.lazy || mode == RepeatMode.greedy) {
        final limitParser = limit == null ? endOfInput() : compile(limit);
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
      if (asString && min == 0) {
        return inner is Parser<String>
            ? inner.starString()
            : inner.star().flatten(message: 'expected zero or more matches');
      }
      if (asString && min == 1) {
        return inner is Parser<String>
            ? inner.plusString()
            : inner.plus().flatten(message: 'expected one or more matches');
      }
      if (min == 0) return inner.star();
      if (min == 1) return inner.plus();
      return inner.repeat(min, unbounded);

    case SeparatedExpr(:final element, :final separator, :final min):
      final elem = compile(element);
      final sep = compile(separator);
      return min == 0 ? elem.starSeparated(sep) : elem.plusSeparated(sep);

    case OptionalExpr(:final child):
      return compile(child).optional();

    case LookaheadExpr(:final child, :final positive):
      final inner = compile(child);
      return positive ? inner.and() : inner.not();

    case ModifierExpr(
      :final child,
      :final modifier,
      :final argument,
      :final message,
    ):
      final inner = compile(child);
      final arg = argument == null ? null : compile(argument);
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
        builder.primitive(compile(p));
      }
      for (final group in groups) {
        for (final op in group.operators) {
          if (op.kind != ExpressionOpKind.wrapper) continue;
          final openParser = compile(op.operator);
          final closeParser = op.closeOperator == null
              ? epsilon()
              : compile(op.closeOperator!);
          builder.wrapper(openParser, closeParser, (l, a, r) => [l, a, r]);
        }
        final nonWrappers = group.operators
            .where((o) => o.kind != ExpressionOpKind.wrapper)
            .toList(growable: false);
        if (nonWrappers.isEmpty) continue;
        final g = builder.group();
        for (final op in nonWrappers) {
          final opParser = compile(op.operator);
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

    case CommentExpr(:final child):
      return compile(child);
  }
}
