import 'grammar_model.dart';

/// Associativity declared by a source grammar for an operator alternative.
enum OperatorAssociativity {
  /// Left-associative (`a + b + c == (a + b) + c`).
  left,

  /// Right-associative (`a ^ b ^ c == a ^ (b ^ c)`).
  right,

  /// Non-associative (treated as left-associative in `ExpressionBuilder`).
  nonAssoc,
}

/// Optional precedence metadata supplied by an importer for a rule.
final class OperatorPrecedenceMetadata {
  /// Creates precedence metadata mapping alternative indices to associativity
  /// and explicit numeric precedence (higher binds tighter).
  const OperatorPrecedenceMetadata({
    this.alternativeAssociativity = const {},
    this.alternativePrecedence = const {},
    this.orderedHighToLow = true,
  });

  /// Associativity per branch index of the rule's top-level [ChoiceExpr].
  final Map<int, OperatorAssociativity> alternativeAssociativity;

  /// Explicit precedence level per branch index (higher binds tighter).
  final Map<int, int> alternativePrecedence;

  /// When [alternativePrecedence] is absent for a branch, `true` means earlier
  /// alternatives bind tighter than later ones (ANTLR4 convention).
  final bool orderedHighToLow;
}

/// Eliminates direct left recursion in [model] while preserving indirect
/// left-recursion cycles with a warning diagnostic.
///
/// Handles three direct-LR forms:
/// 1. Separated lists: `A -> A sep B | B` => `B.plusSeparated(sep)`
/// 2. Operator-precedence expressions: lowered to [ExpressionExpr] (compiled
///    and exported as `ExpressionBuilder`)
/// 3. General direct LR: `A -> A α₁ | ... | β₁ | ...` => `(β₁ | ...) & (α₁ | ...).star()`
GrammarModel eliminateDirectLeftRecursion(
  GrammarModel model, {
  Map<String, OperatorPrecedenceMetadata> precedenceHints = const {},
}) {
  final diagnostics = List<GrammarDiagnostic>.of(model.diagnostics);
  final newRules = <GrammarRule>[];

  for (final rule in model.rules) {
    final hint = precedenceHints[rule.name];
    final rewritten = _rewriteDirectLeftRecursion(rule, hint, diagnostics);
    newRules.add(rewritten);
  }

  final updatedModel = model.copyWith(
    rules: newRules,
    diagnostics: diagnostics,
  );
  final indirectDiagnostics = _detectIndirectLeftRecursion(updatedModel);
  if (indirectDiagnostics.isEmpty) return updatedModel;
  return updatedModel.copyWith(
    diagnostics: [...updatedModel.diagnostics, ...indirectDiagnostics],
  );
}

GrammarRule _rewriteDirectLeftRecursion(
  GrammarRule rule,
  OperatorPrecedenceMetadata? hint,
  List<GrammarDiagnostic> diagnostics,
) {
  final body = rule.body;
  if (body is SequenceExpr &&
      body.children.isNotEmpty &&
      _isSelfRef(body.children.first, rule.name)) {
    diagnostics.add(
      GrammarDiagnostic(
        severity: GrammarDiagnosticSeverity.warning,
        ruleName: rule.name,
        span: rule.span,
        message:
            'Rule "${rule.name}" is purely left-recursive without a base case.',
      ),
    );
    return rule;
  }
  if (body is! ChoiceExpr) return rule;

  final alts = _flattenChoice(body.children);
  final hasDirectLr = alts.any((alt) => _startsWithSelfRef(alt, rule.name));
  if (!hasDirectLr) return rule;

  // 1. Try operator-precedence ExpressionBuilder lowering first when the rule
  //    contains binary/unary operator shapes.
  final exprLowered = _tryLowerExpressionRule(rule.name, alts, hint);
  if (exprLowered != null) {
    diagnostics.add(
      GrammarDiagnostic(
        severity: GrammarDiagnosticSeverity.info,
        ruleName: rule.name,
        span: rule.span,
        message:
            'Lowered left-recursive expression rule "${rule.name}" to '
            'ExpressionBuilder.',
      ),
    );
    return rule.copyWith(body: exprLowered);
  }

  final recursiveTails = <GrammarExpr>[];
  final baseBranches = <GrammarExpr>[];
  for (final alt in alts) {
    final tail = _stripLeadingSelfRef(alt, rule.name);
    if (tail != null) {
      recursiveTails.add(tail);
    } else {
      baseBranches.add(alt);
    }
  }

  if (baseBranches.isEmpty) {
    diagnostics.add(
      GrammarDiagnostic(
        severity: GrammarDiagnosticSeverity.warning,
        ruleName: rule.name,
        span: rule.span,
        message:
            'Rule "${rule.name}" is purely left-recursive without a base case.',
      ),
    );
    return rule;
  }

  // 2. Separated-list pattern: `A -> A sep B | B` => `B.plusSeparated(sep)`
  if (recursiveTails.length == 1 && baseBranches.length == 1) {
    final tail = recursiveTails.first;
    final base = baseBranches.first;
    if (tail is SequenceExpr && tail.children.length >= 2) {
      final elem = tail.children.last;
      if (elem == base) {
        final sep = tail.children.length == 2
            ? tail.children.first
            : SequenceExpr(tail.children.sublist(0, tail.children.length - 1));
        return rule.copyWith(body: SeparatedExpr(base, sep, min: 1));
      }
    }
  }

  // 3. General direct left recursion: `(β₁ | ...) & (α₁ | ...).star()`
  final baseExpr = baseBranches.length == 1
      ? baseBranches.first
      : ChoiceExpr(baseBranches);
  final tailExpr = recursiveTails.length == 1
      ? recursiveTails.first
      : ChoiceExpr(recursiveTails);

  diagnostics.add(
    GrammarDiagnostic(
      severity: GrammarDiagnosticSeverity.info,
      ruleName: rule.name,
      span: rule.span,
      message: 'Eliminated direct left recursion in rule "${rule.name}".',
    ),
  );
  return rule.copyWith(
    body: SequenceExpr([baseExpr, RepeatExpr(tailExpr, min: 0)]),
  );
}

ExpressionExpr? _tryLowerExpressionRule(
  String ruleName,
  List<GrammarExpr> alts,
  OperatorPrecedenceMetadata? hint,
) {
  final primitives = <GrammarExpr>[];
  final entries = <_ClassifiedOp>[];
  var sawBinary = false;

  for (var i = 0; i < alts.length; i++) {
    final alt = alts[i];
    final seq = alt is SequenceExpr ? alt.children : [alt];
    final assoc = hint?.alternativeAssociativity[i];
    final explicitPrec = hint?.alternativePrecedence[i];

    // Binary: `E op E`
    if (seq.length == 3 &&
        _isSelfRef(seq[0], ruleName) &&
        _isSelfRef(seq[2], ruleName) &&
        !_containsSelfRef(seq[1], ruleName)) {
      sawBinary = true;
      entries.add(
        _ClassifiedOp(
          spec: ExpressionOpSpec(
            kind: assoc == OperatorAssociativity.right
                ? ExpressionOpKind.right
                : ExpressionOpKind.left,
            operator: seq[1],
          ),
          index: i,
          explicitPrec: explicitPrec,
        ),
      );
      continue;
    }

    // Binary with multi-element operator: `E op1 op2 ... E`
    if (seq.length > 3 &&
        _isSelfRef(seq.first, ruleName) &&
        _isSelfRef(seq.last, ruleName) &&
        !seq
            .sublist(1, seq.length - 1)
            .any((e) => _containsSelfRef(e, ruleName))) {
      sawBinary = true;
      entries.add(
        _ClassifiedOp(
          spec: ExpressionOpSpec(
            kind: assoc == OperatorAssociativity.right
                ? ExpressionOpKind.right
                : ExpressionOpKind.left,
            operator: SequenceExpr(seq.sublist(1, seq.length - 1)),
          ),
          index: i,
          explicitPrec: explicitPrec,
        ),
      );
      continue;
    }

    // Wrapper: `open E close`
    if (seq.length == 3 &&
        !_containsSelfRef(seq[0], ruleName) &&
        _isSelfRef(seq[1], ruleName) &&
        !_containsSelfRef(seq[2], ruleName)) {
      entries.add(
        _ClassifiedOp(
          spec: ExpressionOpSpec(
            kind: ExpressionOpKind.wrapper,
            operator: seq[0],
            closeOperator: seq[2],
          ),
          index: i,
          explicitPrec: explicitPrec,
        ),
      );
      continue;
    }

    // Prefix unary: `op E`
    if (seq.length >= 2 &&
        _isSelfRef(seq.last, ruleName) &&
        !seq
            .sublist(0, seq.length - 1)
            .any((e) => _containsSelfRef(e, ruleName))) {
      entries.add(
        _ClassifiedOp(
          spec: ExpressionOpSpec(
            kind: ExpressionOpKind.prefix,
            operator: seq.length == 2
                ? seq.first
                : SequenceExpr(seq.sublist(0, seq.length - 1)),
          ),
          index: i,
          explicitPrec: explicitPrec,
        ),
      );
      continue;
    }

    // Postfix unary: `E op`
    if (seq.length >= 2 &&
        _isSelfRef(seq.first, ruleName) &&
        !seq.sublist(1).any((e) => _containsSelfRef(e, ruleName))) {
      entries.add(
        _ClassifiedOp(
          spec: ExpressionOpSpec(
            kind: ExpressionOpKind.postfix,
            operator: seq.length == 2 ? seq[1] : SequenceExpr(seq.sublist(1)),
          ),
          index: i,
          explicitPrec: explicitPrec,
        ),
      );
      continue;
    }

    // Bail out if an alternative has non-operator self-recursion.
    if (_containsSelfRef(alt, ruleName)) {
      return null;
    }

    primitives.add(alt);
  }

  if (primitives.isEmpty || entries.isEmpty) return null;
  if (!sawBinary && hint == null) return null;

  // Group operators by precedence level (highest precedence first).
  final hasExplicitPrec = entries.any((e) => e.explicitPrec != null);
  final groups = <ExpressionGroupSpec>[];
  if (hasExplicitPrec) {
    final byPrec = <int, List<ExpressionOpSpec>>{};
    for (final entry in entries) {
      final level = entry.explicitPrec ?? 0;
      byPrec.putIfAbsent(level, () => []).add(entry.spec);
    }
    final sortedLevels = byPrec.keys.toList()..sort((a, b) => b.compareTo(a));
    for (final level in sortedLevels) {
      groups.add(ExpressionGroupSpec(operators: byPrec[level]!));
    }
  } else {
    final ordered = hint?.orderedHighToLow ?? true
        ? entries
        : entries.reversed.toList();
    // Preserve wrappers first when unordered, otherwise keep declared order.
    for (final entry in ordered) {
      groups.add(ExpressionGroupSpec(operators: [entry.spec]));
    }
  }

  return ExpressionExpr(primitives: primitives, groups: groups);
}

final class _ClassifiedOp {
  const _ClassifiedOp({
    required this.spec,
    required this.index,
    required this.explicitPrec,
  });

  final ExpressionOpSpec spec;
  final int index;
  final int? explicitPrec;
}

List<GrammarExpr> _flattenChoice(List<GrammarExpr> items) {
  final result = <GrammarExpr>[];
  for (final item in items) {
    if (item is ChoiceExpr) {
      result.addAll(_flattenChoice(item.children));
    } else {
      result.add(item);
    }
  }
  return result;
}

bool _isSelfRef(GrammarExpr expr, String ruleName) =>
    expr is RefExpr && expr.name == ruleName && expr.arguments.isEmpty;

bool _startsWithSelfRef(GrammarExpr expr, String ruleName) {
  if (_isSelfRef(expr, ruleName)) return true;
  if (expr is SequenceExpr && expr.children.isNotEmpty) {
    return _startsWithSelfRef(expr.children.first, ruleName);
  }
  return false;
}

GrammarExpr? _stripLeadingSelfRef(GrammarExpr expr, String ruleName) {
  if (expr is SequenceExpr &&
      expr.children.isNotEmpty &&
      _isSelfRef(expr.children.first, ruleName)) {
    final rest = expr.children.sublist(1);
    if (rest.isEmpty) return const BuiltinCharExpr(BuiltinChar.epsilon);
    if (rest.length == 1) return rest.first;
    return SequenceExpr(rest);
  }
  return null;
}

bool _containsSelfRef(GrammarExpr expr, String ruleName) {
  var found = false;
  transformExpr(expr, (node) {
    if (_isSelfRef(node, ruleName)) found = true;
    return node;
  });
  return found;
}

List<GrammarDiagnostic> _detectIndirectLeftRecursion(GrammarModel model) {
  final rulesByName = {for (final r in model.rules) r.name: r};
  final firstRefs = <String, Set<String>>{};
  for (final rule in model.rules) {
    firstRefs[rule.name] = _collectLeadingRefs(rule.body, rulesByName);
  }

  final reportedCycles = <String>{};
  final diagnostics = <GrammarDiagnostic>[];

  for (final rule in model.rules) {
    final cycle = _findCycle(rule.name, firstRefs);
    if (cycle != null && cycle.length > 2) {
      final canonical = ([
        ...cycle.sublist(0, cycle.length - 1),
      ]..sort()).join('->');
      if (reportedCycles.add(canonical)) {
        diagnostics.add(
          GrammarDiagnostic(
            severity: GrammarDiagnosticSeverity.warning,
            ruleName: rule.name,
            span: rule.span,
            message:
                'Indirect left-recursion cycle detected: ${cycle.join(' -> ')}.',
          ),
        );
      }
    }
  }
  return diagnostics;
}

Set<String> _collectLeadingRefs(
  GrammarExpr expr,
  Map<String, GrammarRule> rules,
) {
  final result = <String>{};
  switch (expr) {
    case RefExpr(:final name):
      if (rules.containsKey(name)) result.add(name);
    case SequenceExpr(:final children):
      for (final child in children) {
        result.addAll(_collectLeadingRefs(child, rules));
        if (!_isPotentiallyNullable(child)) break;
      }
    case ChoiceExpr(:final children):
      for (final child in children) {
        result.addAll(_collectLeadingRefs(child, rules));
      }
    case OptionalExpr(:final child):
    case RepeatExpr(:final child):
    case ModifierExpr(:final child):
    case PickExpr(:final child):
    case PermuteExpr(:final child):
    case CommentExpr(:final child):
    case ActionExpr(:final child):
      result.addAll(_collectLeadingRefs(child, rules));
    case SeparatedExpr(:final element):
      result.addAll(_collectLeadingRefs(element, rules));
    case ExpressionExpr(:final primitives):
      for (final p in primitives) {
        result.addAll(_collectLeadingRefs(p, rules));
      }
    case StringLiteralExpr():
    case CharClassExpr():
    case BuiltinCharExpr():
    case FailureExpr():
    case LookaheadExpr():
      break;
  }
  return result;
}

bool _isPotentiallyNullable(GrammarExpr expr) => switch (expr) {
  OptionalExpr() => true,
  RepeatExpr(:final min) => min == 0,
  SeparatedExpr(:final min) => min == 0,
  StringLiteralExpr(:final value) => value.isEmpty,
  BuiltinCharExpr(:final kind) => kind == BuiltinChar.epsilon,
  SequenceExpr(:final children) => children.every(_isPotentiallyNullable),
  ChoiceExpr(:final children) => children.any(_isPotentiallyNullable),
  ModifierExpr(:final child) => _isPotentiallyNullable(child),
  CommentExpr(:final child) => _isPotentiallyNullable(child),
  ActionExpr(:final child) => _isPotentiallyNullable(child),
  _ => false,
};

List<String>? _findCycle(String start, Map<String, Set<String>> graph) {
  final visited = <String>{};
  final path = <String>[];

  List<String>? dfs(String current) {
    path.add(current);
    visited.add(current);
    for (final next in graph[current] ?? const <String>{}) {
      if (next == start) {
        return [...path, start];
      }
      if (!visited.contains(next)) {
        final found = dfs(next);
        if (found != null) return found;
      }
    }
    path.removeLast();
    return null;
  }

  return dfs(start);
}
