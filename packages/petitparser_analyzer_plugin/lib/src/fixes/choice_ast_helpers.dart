import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:petitparser_static_analysis/petitparser_static_analysis.dart';

/// Kind of Dart syntax representing an ordered choice of branches.
enum ChoiceSyntaxKind {
  /// `[a, b, c].toChoiceParser(...)`
  listChoice,

  /// `a | b | c` (left-associative `|` chain)
  pipeChain,

  /// `a.or(b).or(c)` (chained `.or(...)` calls)
  orChain,
}

/// Decomposed representation of a Dart choice expression.
final class ChoiceSyntax {
  const ChoiceSyntax({
    required this.kind,
    required this.rootExpression,
    required this.branches,
    this.listLiteral,
    this.toChoiceCall,
  });

  final ChoiceSyntaxKind kind;
  final Expression rootExpression;
  final List<Expression> branches;
  final ListLiteral? listLiteral;
  final MethodInvocation? toChoiceCall;

  /// Returns the `failureJoiner` argument expression if explicitly passed, or
  /// `null` for default `selectFirst`.
  Expression? get failureJoinerArg {
    if (toChoiceCall != null) {
      return PetitParserTypeChecker.namedArgument(
        toChoiceCall!.argumentList,
        'failureJoiner',
      )?.argumentExpression;
    }
    if (rootExpression is MethodInvocation) {
      return PetitParserTypeChecker.namedArgument(
        (rootExpression as MethodInvocation).argumentList,
        'failureJoiner',
      )?.argumentExpression;
    }
    return null;
  }

  /// Returns `true` if this choice uses `selectFarthestJoined`.
  bool get usesSelectFarthestJoined {
    final arg = failureJoinerArg;
    if (arg == null) return false;
    final unwrapped = PetitParserTypeChecker.unwrapParentheses(arg);
    final name = switch (unwrapped) {
      SimpleIdentifier(:final name) => name,
      PrefixedIdentifier(:final identifier) => identifier.name,
      _ => null,
    };
    return name == 'selectFarthestJoined';
  }
}

/// Utilities for locating and manipulating PetitParser choice expressions in
/// Dart ASTs.
abstract final class ChoiceAstHelpers {
  /// Finds the innermost enclosing [ChoiceSyntax] containing [node] whose
  /// branch list contains an expression matching [node] (or enclosing [node]).
  static ChoiceSyntax? findEnclosingChoice(AstNode node) {
    AstNode? current = node;
    while (current != null) {
      if (current is Expression) {
        final parsed = parseChoice(current);
        if (parsed != null && _containsNodeAsBranch(parsed, node)) {
          // Walk outward through chained `|` or `.or(...)` to get the full
          // flattened chain when [current] is only an inner binary node.
          return _expandToOutermostChain(parsed);
        }
      }
      current = current.parent;
    }
    return null;
  }

  /// Finds the innermost enclosing [ChoiceSyntax] that strictly encloses
  /// [branchNode] as one of its branches (used when [branchNode] is itself a
  /// nested choice).
  static ChoiceSyntax? findStrictParentChoice(Expression branchNode) {
    AstNode? current = branchNode.parent;
    while (current != null) {
      if (current is Expression) {
        final parsed = parseChoice(current);
        if (parsed != null && _containsNodeAsBranch(parsed, branchNode)) {
          return _expandToOutermostChain(parsed);
        }
      }
      current = current.parent;
    }
    return null;
  }

  /// Finds the innermost [ChoiceSyntax] at or enclosing [node] (even when
  /// [node] is the choice root expression or its `ListLiteral` itself).
  static ChoiceSyntax? findChoiceAtOrEnclosing(AstNode node) {
    AstNode? current = node;
    while (current != null) {
      if (current is Expression) {
        final parsed = parseChoice(current);
        if (parsed != null) {
          return _expandToOutermostChain(parsed);
        }
      }
      current = current.parent;
    }
    return null;
  }

  /// Parses [expr] as a [ChoiceSyntax] if it is a `[...].toChoiceParser()`,
  /// `a | b`, or `a.or(b)` parser expression.
  static ChoiceSyntax? parseChoice(Expression expr) {
    final unwrapped = PetitParserTypeChecker.unwrapParentheses(expr);

    // 1. `[a, b].toChoiceParser(...)`
    if (unwrapped is MethodInvocation &&
        unwrapped.methodName.name == 'toChoiceParser' &&
        PetitParserTypeChecker.isParserType(unwrapped.staticType)) {
      final target = unwrapped.realTarget;
      if (target != null) {
        final targetUnwrapped = PetitParserTypeChecker.unwrapParentheses(
          target,
        );
        if (targetUnwrapped is ListLiteral) {
          final branches = <Expression>[];
          for (final element in targetUnwrapped.elements) {
            if (element is! Expression) return null;
            branches.add(element);
          }
          if (branches.length >= 2) {
            return ChoiceSyntax(
              kind: ChoiceSyntaxKind.listChoice,
              rootExpression: unwrapped,
              branches: branches,
              listLiteral: targetUnwrapped,
              toChoiceCall: unwrapped,
            );
          }
        }
      }
    }

    // 2. `a | b | c`
    if (unwrapped is BinaryExpression &&
        unwrapped.operator.type == TokenType.BAR &&
        PetitParserTypeChecker.isParserType(unwrapped.staticType)) {
      final branches = <Expression>[];
      _collectPipeBranches(unwrapped, branches);
      if (branches.length >= 2) {
        return ChoiceSyntax(
          kind: ChoiceSyntaxKind.pipeChain,
          rootExpression: unwrapped,
          branches: branches,
        );
      }
    }

    // 3. `a.or(b)`
    if (unwrapped is MethodInvocation &&
        unwrapped.methodName.name == 'or' &&
        unwrapped.realTarget != null &&
        PetitParserTypeChecker.isParserType(unwrapped.realTarget!.staticType) &&
        PetitParserTypeChecker.isParserType(unwrapped.staticType)) {
      final branches = <Expression>[];
      if (_collectOrBranches(unwrapped, branches) && branches.length >= 2) {
        return ChoiceSyntax(
          kind: ChoiceSyntaxKind.orChain,
          rootExpression: unwrapped,
          branches: branches,
        );
      }
    }

    return null;
  }

  /// Returns the branch index in [choice] containing [offset], or `-1`.
  static int branchIndexAtOffset(ChoiceSyntax choice, int offset) {
    for (var i = 0; i < choice.branches.length; i++) {
      final b = choice.branches[i];
      if (offset >= b.offset && offset <= b.end) return i;
    }
    return -1;
  }

  /// Returns the branch index matching an exact `(offset, length)` span, or
  /// falling back to containment.
  static int branchIndexForSpan(ChoiceSyntax choice, int offset, int length) {
    final end = offset + length;
    for (var i = 0; i < choice.branches.length; i++) {
      final b = choice.branches[i];
      if (b.offset == offset && b.end == end) return i;
    }
    for (var i = 0; i < choice.branches.length; i++) {
      final b = choice.branches[i];
      if (offset >= b.offset && end <= b.end) return i;
    }
    return -1;
  }

  /// Escapes [value] for a single-quoted Dart string literal.
  static String escapeSingleQuoted(String value) {
    final buf = StringBuffer();
    for (var i = 0; i < value.length; i++) {
      final ch = value[i];
      final code = value.codeUnitAt(i);
      switch (ch) {
        case r'\':
          buf.write(r'\\');
        case "'":
          buf.write(r"\'");
        case r'$':
          buf.write(r'\$');
        case '\n':
          buf.write(r'\n');
        case '\r':
          buf.write(r'\r');
        case '\t':
          buf.write(r'\t');
        default:
          if (code < 0x20 || code == 0x7f) {
            buf.write(r'\x');
            buf.write(code.toRadixString(16).padLeft(2, '0'));
          } else {
            buf.write(ch);
          }
      }
    }
    return buf.toString();
  }

  /// Wraps [text] in parentheses when placing [branch] into [targetSlotIndex]
  /// of a choice of [kind] would otherwise alter Dart operator precedence
  /// (for example, moving `char('a') & char('b')` into slot 0 of `.or(...)`).
  static String formatBranchForSlot(
    Expression branch,
    String text, {
    required ChoiceSyntaxKind kind,
    required int targetSlotIndex,
  }) {
    if (branch is ParenthesizedExpression) return text;
    if (kind == ChoiceSyntaxKind.orChain && targetSlotIndex == 0) {
      if (_needsParensAsMethodTarget(branch)) {
        return '($text)';
      }
    } else if (kind == ChoiceSyntaxKind.pipeChain) {
      if (_needsParensInPipeOperand(branch)) {
        return '($text)';
      }
    }
    return text;
  }

  /// Wraps [text] in parentheses when replacing a node whose AST parent is
  /// [parent] with [expr] would otherwise alter Dart operator precedence (for
  /// example, replacing `[a & b, a & b].toChoiceParser().flatten()` with
  /// `(a & b).flatten()`).
  static String parenthesizeIfNeededForParent(
    Expression expr,
    String text,
    AstNode? parent,
  ) {
    if (expr is ParenthesizedExpression) return text;
    final needsParens = switch (parent) {
      MethodInvocation() ||
      PropertyAccess() ||
      IndexExpression() ||
      PostfixExpression() ||
      PrefixExpression() => _needsParensAsMethodTarget(expr),
      BinaryExpression() => _needsParensAsMethodTarget(expr),
      _ => false,
    };
    return needsParens ? '($text)' : text;
  }

  /// Walks outward through any enclosing [ParenthesizedExpression]s.
  static Expression liftOutOfParentheses(Expression expr) {
    var current = expr;
    while (current.parent is ParenthesizedExpression) {
      current = current.parent as ParenthesizedExpression;
    }
    return current;
  }

  static bool _needsParensAsMethodTarget(Expression expr) =>
      expr is BinaryExpression ||
      expr is ConditionalExpression ||
      expr is CascadeExpression ||
      expr is AssignmentExpression ||
      expr is PrefixExpression ||
      expr is AsExpression ||
      expr is IsExpression ||
      expr is ThrowExpression ||
      expr is FunctionExpression;

  static bool _needsParensInPipeOperand(Expression expr) =>
      expr is ConditionalExpression ||
      expr is CascadeExpression ||
      expr is AssignmentExpression ||
      expr is ThrowExpression ||
      expr is FunctionExpression ||
      (expr is BinaryExpression && _isLowerPrecedenceThanPipe(expr.operator));

  static bool _isLowerPrecedenceThanPipe(Token operator) =>
      operator.type == TokenType.EQ_EQ ||
      operator.type == TokenType.BANG_EQ ||
      operator.type == TokenType.AMPERSAND_AMPERSAND ||
      operator.type == TokenType.BAR_BAR ||
      operator.type == TokenType.QUESTION_QUESTION;

  static bool _containsNodeAsBranch(ChoiceSyntax choice, AstNode node) =>
      choice.branches.any((b) => node.offset >= b.offset && node.end <= b.end);

  static ChoiceSyntax _expandToOutermostChain(ChoiceSyntax choice) {
    if (choice.kind == ChoiceSyntaxKind.pipeChain) {
      var top = choice.rootExpression;
      while (top.parent is BinaryExpression &&
          (top.parent as BinaryExpression).operator.type == TokenType.BAR &&
          (top.parent as BinaryExpression).leftOperand == top &&
          PetitParserTypeChecker.isParserType(
            (top.parent as BinaryExpression).staticType,
          )) {
        top = top.parent as BinaryExpression;
      }
      return parseChoice(top) ?? choice;
    }
    if (choice.kind == ChoiceSyntaxKind.orChain) {
      var top = choice.rootExpression;
      while (top.parent is MethodInvocation &&
          (top.parent as MethodInvocation).methodName.name == 'or' &&
          (top.parent as MethodInvocation).realTarget == top &&
          PetitParserTypeChecker.isParserType(
            (top.parent as MethodInvocation).staticType,
          )) {
        final parentCall = top.parent as MethodInvocation;
        if (PetitParserTypeChecker.namedArgument(
              parentCall.argumentList,
              'failureJoiner',
            ) !=
            null) {
          break;
        }
        top = parentCall;
      }
      return parseChoice(top) ?? choice;
    }
    return choice;
  }

  static void _collectPipeBranches(
    BinaryExpression expr,
    List<Expression> out,
  ) {
    final left = expr.leftOperand;
    // Left-associative `a | b | c` flattens on the left without crossing
    // explicit parentheses `a | (b | c)` (which represent a nested choice!).
    if (left is BinaryExpression &&
        left.operator.type == TokenType.BAR &&
        PetitParserTypeChecker.isParserType(left.staticType)) {
      _collectPipeBranches(left, out);
    } else {
      out.add(left);
    }
    out.add(expr.rightOperand);
  }

  static bool _collectOrBranches(MethodInvocation call, List<Expression> out) {
    final target = call.realTarget;
    final positional = PetitParserTypeChecker.positionalArguments(
      call.argumentList,
    );
    if (target == null || positional.length != 1) return false;

    final hasJoiner =
        PetitParserTypeChecker.namedArgument(
          call.argumentList,
          'failureJoiner',
        ) !=
        null;

    if (!hasJoiner &&
        target is MethodInvocation &&
        target.methodName.name == 'or' &&
        PetitParserTypeChecker.namedArgument(
              target.argumentList,
              'failureJoiner',
            ) ==
            null) {
      if (!_collectOrBranches(target, out)) return false;
    } else {
      out.add(target);
    }
    out.add(positional.single);
    return true;
  }
}
