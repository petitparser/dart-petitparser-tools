import 'dart:convert';

import 'package:collection/collection.dart';
import 'package:meta/meta.dart';

/// Current JSON schema version for [encodeGrammarJson] / [decodeGrammarJson].
const int grammarJsonSchemaVersion = 1;

/// Severity level for diagnostics emitted during grammar import or compilation.
///
/// Named `GrammarDiagnosticSeverity` to avoid colliding with analyzer's
/// `DiagnosticSeverity` when both packages are imported together.
enum GrammarDiagnosticSeverity {
  /// Informational note (e.g., skipped C prologue or detected trivia rules).
  info,

  /// Non-fatal issue that may require manual review or refinement.
  warning,

  /// Fatal error that prevented importing or compiling part of a grammar.
  error,
}

/// Optional structural role metadata attached to a [GrammarRule].
enum GrammarRuleRole {
  /// A parser-level production.
  parser,

  /// A lexer/scanner token production.
  lexer,

  /// A lexer fragment (helper rule, not emitted as a standalone token).
  fragment,

  /// Synthesized or detected trivia rule (whitespace/comments).
  trivia,

  /// Virtual token declared without a lexer body (e.g., ANTLR4 `tokens { }`).
  virtualToken,

  /// Placeholder stub for an external token or unsupported construct.
  stub,
}

/// Source location within an imported grammar file.
@immutable
final class GrammarSourceSpan {
  /// Creates a source span in [filePath].
  const GrammarSourceSpan({
    required this.filePath,
    required this.offset,
    required this.length,
    this.line,
    this.column,
  });

  /// Decodes a [GrammarSourceSpan] from JSON.
  factory GrammarSourceSpan.fromJson(Map<String, Object?> json) =>
      GrammarSourceSpan(
        filePath: json['filePath']! as String,
        offset: json['offset']! as int,
        length: json['length']! as int,
        line: json['line'] as int?,
        column: json['column'] as int?,
      );

  /// Relative or logical source file path.
  final String filePath;

  /// Zero-based UTF-16 offset.
  final int offset;

  /// Length in UTF-16 code units.
  final int length;

  /// Optional 1-based line number.
  final int? line;

  /// Optional 1-based column number.
  final int? column;

  /// Serializes this span to JSON.
  Map<String, Object?> toJson() => {
    'filePath': filePath,
    'offset': offset,
    'length': length,
    if (line != null) 'line': line,
    if (column != null) 'column': column,
  };

  @override
  bool operator ==(Object other) =>
      other is GrammarSourceSpan &&
      filePath == other.filePath &&
      offset == other.offset &&
      length == other.length &&
      line == other.line &&
      column == other.column;

  @override
  int get hashCode => Object.hash(filePath, offset, length, line, column);

  @override
  String toString() =>
      line != null && column != null ? '$filePath:$line:$column' : filePath;
}

/// A diagnostic message produced by a grammar importer or transform pass.
@immutable
final class GrammarDiagnostic {
  /// Creates a diagnostic with [severity] and [message].
  const GrammarDiagnostic({
    required this.severity,
    required this.message,
    this.ruleName,
    this.span,
  });

  /// Decodes a [GrammarDiagnostic] from JSON.
  factory GrammarDiagnostic.fromJson(Map<String, Object?> json) =>
      GrammarDiagnostic(
        severity: GrammarDiagnosticSeverity.values.byName(
          json['severity']! as String,
        ),
        message: json['message']! as String,
        ruleName: json['ruleName'] as String?,
        span: json['span'] is Map<String, Object?>
            ? GrammarSourceSpan.fromJson(json['span']! as Map<String, Object?>)
            : null,
      );

  /// Severity level.
  final GrammarDiagnosticSeverity severity;

  /// Human-readable diagnostic description.
  final String message;

  /// Optional rule name associated with this diagnostic.
  final String? ruleName;

  /// Optional source span where the issue occurred.
  final GrammarSourceSpan? span;

  /// Serializes this diagnostic to JSON.
  Map<String, Object?> toJson() => {
    'severity': severity.name,
    'message': message,
    if (ruleName != null) 'ruleName': ruleName,
    if (span != null) 'span': span!.toJson(),
  };

  @override
  bool operator ==(Object other) =>
      other is GrammarDiagnostic &&
      severity == other.severity &&
      message == other.message &&
      ruleName == other.ruleName &&
      span == other.span;

  @override
  int get hashCode => Object.hash(severity, message, ruleName, span);

  @override
  String toString() =>
      '[${severity.name}]${ruleName != null ? ' ($ruleName)' : ''} $message';
}

/// Parameter declaration for a parameterized [GrammarRule].
@immutable
final class GrammarParameter {
  /// Creates a rule parameter named [name].
  const GrammarParameter({required this.name, this.defaultValue});

  /// Decodes a [GrammarParameter] from JSON.
  factory GrammarParameter.fromJson(Map<String, Object?> json) =>
      GrammarParameter(
        name: json['name']! as String,
        defaultValue: json['defaultValue'] is Map<String, Object?>
            ? GrammarExpr.fromJson(
                json['defaultValue']! as Map<String, Object?>,
              )
            : null,
      );

  /// Parameter name.
  final String name;

  /// Optional default expression value.
  final GrammarExpr? defaultValue;

  /// Serializes this parameter to JSON.
  Map<String, Object?> toJson() => {
    'name': name,
    if (defaultValue != null) 'defaultValue': defaultValue!.toJson(),
  };

  @override
  bool operator ==(Object other) =>
      other is GrammarParameter &&
      name == other.name &&
      defaultValue == other.defaultValue;

  @override
  int get hashCode => Object.hash(name, defaultValue);
}

/// A named production rule inside a [GrammarModel].
@immutable
final class GrammarRule {
  /// Creates a rule named [name] with expression [body].
  GrammarRule({
    required this.name,
    required this.body,
    List<GrammarParameter> parameters = const [],
    this.comment,
    this.role,
    this.span,
  }) : parameters = List.unmodifiable(parameters);

  /// Decodes a [GrammarRule] from JSON.
  factory GrammarRule.fromJson(Map<String, Object?> json) {
    final rawParams = json['parameters'];
    final params = rawParams is List
        ? rawParams
              .whereType<Map<String, Object?>>()
              .map(GrammarParameter.fromJson)
              .toList(growable: false)
        : const <GrammarParameter>[];
    final rawRole = json['role'];
    return GrammarRule(
      name: json['name']! as String,
      body: GrammarExpr.fromJson(json['body']! as Map<String, Object?>),
      parameters: params,
      comment: json['comment'] as String?,
      role: rawRole is String ? GrammarRuleRole.values.byName(rawRole) : null,
      span: json['span'] is Map<String, Object?>
          ? GrammarSourceSpan.fromJson(json['span']! as Map<String, Object?>)
          : null,
    );
  }

  /// Rule name as declared in the source grammar.
  final String name;

  /// Root expression defining this rule.
  final GrammarExpr body;

  /// Optional rule parameters.
  final List<GrammarParameter> parameters;

  /// Optional documentation comment.
  final String? comment;

  /// Optional structural role metadata.
  final GrammarRuleRole? role;

  /// Optional source span in the originating file.
  final GrammarSourceSpan? span;

  /// Returns a copy of this rule with overridden fields.
  GrammarRule copyWith({
    String? name,
    GrammarExpr? body,
    List<GrammarParameter>? parameters,
    String? comment,
    GrammarRuleRole? role,
    GrammarSourceSpan? span,
  }) => GrammarRule(
    name: name ?? this.name,
    body: body ?? this.body,
    parameters: parameters ?? this.parameters,
    comment: comment ?? this.comment,
    role: role ?? this.role,
    span: span ?? this.span,
  );

  /// Serializes this rule to JSON.
  Map<String, Object?> toJson() => {
    'name': name,
    'body': body.toJson(),
    if (parameters.isNotEmpty)
      'parameters': parameters.map((p) => p.toJson()).toList(growable: false),
    if (comment != null) 'comment': comment,
    if (role != null) 'role': role!.name,
    if (span != null) 'span': span!.toJson(),
  };

  @override
  bool operator ==(Object other) =>
      other is GrammarRule &&
      name == other.name &&
      body == other.body &&
      const ListEquality<GrammarParameter>().equals(
        parameters,
        other.parameters,
      ) &&
      comment == other.comment &&
      role == other.role &&
      span == other.span;

  @override
  int get hashCode => Object.hash(
    name,
    body,
    const ListEquality<GrammarParameter>().hash(parameters),
    comment,
    role,
    span,
  );
}

/// Complete imported grammar intermediate representation (IR).
@immutable
final class GrammarModel {
  /// Creates a [GrammarModel] with [name], [startRule], and [rules].
  GrammarModel({
    required this.name,
    required this.startRule,
    required List<GrammarRule> rules,
    List<GrammarDiagnostic> diagnostics = const [],
  }) : rules = List.unmodifiable(rules),
       diagnostics = List.unmodifiable(diagnostics);

  /// Decodes a [GrammarModel] from a JSON map.
  factory GrammarModel.fromJson(Map<String, Object?> json) {
    final version = json['version'];
    if (version != null && version != grammarJsonSchemaVersion) {
      throw FormatException('Unsupported GrammarModel JSON version: $version');
    }
    final rawRules = json['rules'];
    if (rawRules is! List) {
      throw const FormatException('GrammarModel JSON missing "rules" list.');
    }
    final rawDiags = json['diagnostics'];
    return GrammarModel(
      name: json['name']! as String,
      startRule: json['startRule']! as String,
      rules: rawRules
          .cast<Map<String, Object?>>()
          .map(GrammarRule.fromJson)
          .toList(growable: false),
      diagnostics: rawDiags is List
          ? rawDiags
                .cast<Map<String, Object?>>()
                .map(GrammarDiagnostic.fromJson)
                .toList(growable: false)
          : const [],
    );
  }

  /// Logical grammar name.
  final String name;

  /// Entry-point rule name.
  final String startRule;

  /// Ordered production rules.
  final List<GrammarRule> rules;

  /// Diagnostics collected while importing or transforming the grammar.
  final List<GrammarDiagnostic> diagnostics;

  /// Looks up a rule by [ruleName], or returns `null` if absent.
  GrammarRule? findRule(String ruleName) {
    for (final rule in rules) {
      if (rule.name == ruleName) return rule;
    }
    return null;
  }

  /// Returns a copy of this model with overridden fields.
  GrammarModel copyWith({
    String? name,
    String? startRule,
    List<GrammarRule>? rules,
    List<GrammarDiagnostic>? diagnostics,
  }) => GrammarModel(
    name: name ?? this.name,
    startRule: startRule ?? this.startRule,
    rules: rules ?? this.rules,
    diagnostics: diagnostics ?? this.diagnostics,
  );

  /// Serializes this grammar model to a JSON map.
  Map<String, Object?> toJson() => {
    'version': grammarJsonSchemaVersion,
    'name': name,
    'startRule': startRule,
    'rules': rules.map((r) => r.toJson()).toList(growable: false),
    if (diagnostics.isNotEmpty)
      'diagnostics': diagnostics.map((d) => d.toJson()).toList(growable: false),
  };

  @override
  bool operator ==(Object other) =>
      other is GrammarModel &&
      name == other.name &&
      startRule == other.startRule &&
      const ListEquality<GrammarRule>().equals(rules, other.rules) &&
      const ListEquality<GrammarDiagnostic>().equals(
        diagnostics,
        other.diagnostics,
      );

  @override
  int get hashCode => Object.hash(
    name,
    startRule,
    const ListEquality<GrammarRule>().hash(rules),
    const ListEquality<GrammarDiagnostic>().hash(diagnostics),
  );
}

/// Encodes [model] to JSON IR v1 text.
String encodeGrammarJson(GrammarModel model, {bool pretty = true}) => pretty
    ? const JsonEncoder.withIndent('  ').convert(model.toJson())
    : jsonEncode(model.toJson());

/// Decodes a [GrammarModel] from JSON IR v1 text.
GrammarModel decodeGrammarJson(String source) {
  final decoded = jsonDecode(source);
  if (decoded is! Map<String, Object?>) {
    throw const FormatException('Expected a JSON object for GrammarModel.');
  }
  return GrammarModel.fromJson(decoded);
}

/// Built-in single-character or boundary primitives supported by PetitParser.
enum BuiltinChar {
  /// Matches any single character (`any()`).
  any,

  /// Matches an ASCII digit (`digit()`).
  digit,

  /// Matches an ASCII letter (`letter()`).
  letter,

  /// Matches a word character (`word()`).
  word,

  /// Matches whitespace (`whitespace()`).
  whitespace,

  /// Matches an uppercase ASCII letter (`uppercase()`).
  uppercase,

  /// Matches a lowercase ASCII letter (`lowercase()`).
  lowercase,

  /// Matches a newline (`newline()`).
  newline,

  /// Matches end of input (`endOfInput()`).
  eof,

  /// Matches empty input without consuming (`epsilon()`).
  epsilon,
}

/// Repetition eagerness strategy for [RepeatExpr].
enum RepeatMode {
  /// Possessive/default PetitParser repetition (`star`, `plus`, `repeat`).
  possessive,

  /// Non-greedy repetition terminated by a limit (`starLazy`, `plusLazy`).
  lazy,

  /// Backtracking greedy repetition terminated by a limit (`starGreedy`).
  greedy,
}

/// Unary modifier operations supported by [ModifierExpr].
enum GrammarModifier {
  /// `flatten()` — returns the consumed substring.
  flatten,

  /// `token()` — wraps parsed value in a `Token`.
  token,

  /// `trim()` — consumes optional leading/trailing trivia.
  trim,

  /// `end()` — requires end of input after matching.
  end,

  /// `neg()` — succeeds consuming 1 char when child fails.
  neg,

  /// `skip(before: ...)` — skips leading argument before matching child.
  skipBefore,

  /// `skip(after: ...)` — skips trailing argument after matching child.
  skipAfter,
}

/// Operator kind inside an [ExpressionGroupSpec].
enum ExpressionOpKind {
  /// Prefix unary operator (`op E`).
  prefix,

  /// Postfix unary operator (`E op`).
  postfix,

  /// Left-associative binary infix operator (`E op E`).
  left,

  /// Right-associative binary infix operator (`E op E`).
  right,

  /// Delimited wrapper expression (`open E close`).
  wrapper,
}

/// Single operator entry in an [ExpressionGroupSpec].
@immutable
final class ExpressionOpSpec {
  /// Creates an operator spec of [kind] matching [operator].
  const ExpressionOpSpec({
    required this.kind,
    required this.operator,
    this.closeOperator,
  });

  /// Decodes an [ExpressionOpSpec] from JSON.
  factory ExpressionOpSpec.fromJson(
    Map<String, Object?> json,
  ) => ExpressionOpSpec(
    kind: ExpressionOpKind.values.byName(json['kind']! as String),
    operator: GrammarExpr.fromJson(json['operator']! as Map<String, Object?>),
    closeOperator: json['closeOperator'] is Map<String, Object?>
        ? GrammarExpr.fromJson(json['closeOperator']! as Map<String, Object?>)
        : null,
  );

  /// Operator associativity / fixity kind.
  final ExpressionOpKind kind;

  /// Operator expression (or opening delimiter for [ExpressionOpKind.wrapper]).
  final GrammarExpr operator;

  /// Closing delimiter expression for [ExpressionOpKind.wrapper].
  final GrammarExpr? closeOperator;

  /// Serializes this operator spec to JSON.
  Map<String, Object?> toJson() => {
    'kind': kind.name,
    'operator': operator.toJson(),
    if (closeOperator != null) 'closeOperator': closeOperator!.toJson(),
  };

  @override
  bool operator ==(Object other) =>
      other is ExpressionOpSpec &&
      kind == other.kind &&
      operator == other.operator &&
      closeOperator == other.closeOperator;

  @override
  int get hashCode => Object.hash(kind, operator, closeOperator);
}

/// One precedence level in an [ExpressionExpr], ordered highest-to-lowest.
@immutable
final class ExpressionGroupSpec {
  /// Creates a precedence group containing [operators].
  ExpressionGroupSpec({required List<ExpressionOpSpec> operators})
    : operators = List.unmodifiable(operators);

  /// Decodes an [ExpressionGroupSpec] from JSON.
  factory ExpressionGroupSpec.fromJson(Map<String, Object?> json) =>
      ExpressionGroupSpec(
        operators: (json['operators']! as List)
            .cast<Map<String, Object?>>()
            .map(ExpressionOpSpec.fromJson)
            .toList(growable: false),
      );

  /// Operators sharing this precedence level.
  final List<ExpressionOpSpec> operators;

  /// Serializes this group to JSON.
  Map<String, Object?> toJson() => {
    'operators': operators.map((o) => o.toJson()).toList(growable: false),
  };

  @override
  bool operator ==(Object other) =>
      other is ExpressionGroupSpec &&
      const ListEquality<ExpressionOpSpec>().equals(operators, other.operators);

  @override
  int get hashCode => const ListEquality<ExpressionOpSpec>().hash(operators);
}

/// Base class for all grammar expression IR nodes.
@immutable
sealed class GrammarExpr {
  const GrammarExpr();

  /// Decodes a [GrammarExpr] from its JSON representation.
  factory GrammarExpr.fromJson(Map<String, Object?> json) {
    final kind = json['kind'];
    return switch (kind) {
      'ref' => RefExpr(
        json['name']! as String,
        arguments: _decodeExprList(json['arguments']),
      ),
      'string' => StringLiteralExpr(
        json['value']! as String,
        caseInsensitive: json['caseInsensitive'] as bool? ?? false,
      ),
      'charClass' => CharClassExpr(json['pattern']! as String),
      'builtin' => BuiltinCharExpr(
        BuiltinChar.values.byName(json['char']! as String),
      ),
      'failure' => FailureExpr(json['message']! as String),
      'sequence' => SequenceExpr(_decodeExprList(json['children'])),
      'choice' => ChoiceExpr(_decodeExprList(json['children'])),
      'repeat' => RepeatExpr(
        GrammarExpr.fromJson(json['child']! as Map<String, Object?>),
        min: json['min'] as int? ?? 0,
        max: json['max'] as int?,
        mode: json['mode'] is String
            ? RepeatMode.values.byName(json['mode']! as String)
            : RepeatMode.possessive,
        limit: json['limit'] is Map<String, Object?>
            ? GrammarExpr.fromJson(json['limit']! as Map<String, Object?>)
            : null,
        asString: json['asString'] as bool? ?? false,
      ),
      'separated' => SeparatedExpr(
        GrammarExpr.fromJson(json['element']! as Map<String, Object?>),
        GrammarExpr.fromJson(json['separator']! as Map<String, Object?>),
        includeSeparators: json['includeSeparators'] as bool? ?? true,
        optionalSeparatorAtEnd:
            json['optionalSeparatorAtEnd'] as bool? ?? false,
        min: json['min'] as int? ?? 1,
      ),
      'optional' => OptionalExpr(
        GrammarExpr.fromJson(json['child']! as Map<String, Object?>),
      ),
      'lookahead' => LookaheadExpr(
        GrammarExpr.fromJson(json['child']! as Map<String, Object?>),
        positive: json['positive']! as bool,
      ),
      'modifier' => ModifierExpr(
        GrammarExpr.fromJson(json['child']! as Map<String, Object?>),
        GrammarModifier.values.byName(json['modifier']! as String),
        argument: json['argument'] is Map<String, Object?>
            ? GrammarExpr.fromJson(json['argument']! as Map<String, Object?>)
            : null,
        message: json['message'] as String?,
      ),
      'expression' => ExpressionExpr(
        primitives: _decodeExprList(json['primitives']),
        groups: (json['groups']! as List)
            .cast<Map<String, Object?>>()
            .map(ExpressionGroupSpec.fromJson)
            .toList(growable: false),
      ),
      'pick' => PickExpr(
        GrammarExpr.fromJson(json['child']! as Map<String, Object?>),
        json['index']! as int,
      ),
      'permute' => PermuteExpr(
        GrammarExpr.fromJson(json['child']! as Map<String, Object?>),
        (json['indices']! as List).cast<int>(),
      ),
      'comment' => CommentExpr(
        GrammarExpr.fromJson(json['child']! as Map<String, Object?>),
        json['text']! as String,
      ),
      'action' => ActionExpr(
        GrammarExpr.fromJson(json['child']! as Map<String, Object?>),
        json['code']! as String,
      ),
      _ => throw FormatException('Unknown GrammarExpr kind: $kind'),
    };
  }

  /// Serializes this expression to JSON.
  Map<String, Object?> toJson();
}

List<GrammarExpr> _decodeExprList(Object? raw) {
  if (raw is! List) return const [];
  return raw
      .cast<Map<String, Object?>>()
      .map(GrammarExpr.fromJson)
      .toList(growable: false);
}

/// Reference to another rule (or parameter) in the same [GrammarModel].
@immutable
final class RefExpr extends GrammarExpr {
  /// Creates a reference to [name] with optional [arguments].
  RefExpr(this.name, {List<GrammarExpr> arguments = const []})
    : arguments = List.unmodifiable(arguments);

  /// Target rule name.
  final String name;

  /// Optional arguments for parameterized rules.
  final List<GrammarExpr> arguments;

  @override
  Map<String, Object?> toJson() => {
    'kind': 'ref',
    'name': name,
    if (arguments.isNotEmpty)
      'arguments': arguments.map((e) => e.toJson()).toList(growable: false),
  };

  @override
  bool operator ==(Object other) =>
      other is RefExpr &&
      name == other.name &&
      const ListEquality<GrammarExpr>().equals(arguments, other.arguments);

  @override
  int get hashCode =>
      Object.hash(name, const ListEquality<GrammarExpr>().hash(arguments));

  @override
  String toString() =>
      arguments.isEmpty ? 'Ref($name)' : 'Ref($name, $arguments)';
}

/// Literal character or string match.
@immutable
final class StringLiteralExpr extends GrammarExpr {
  /// Creates a literal matching [value].
  const StringLiteralExpr(this.value, {this.caseInsensitive = false});

  /// Exact text to match.
  final String value;

  /// Whether matching ignores ASCII case.
  final bool caseInsensitive;

  @override
  Map<String, Object?> toJson() => {
    'kind': 'string',
    'value': value,
    if (caseInsensitive) 'caseInsensitive': true,
  };

  @override
  bool operator ==(Object other) =>
      other is StringLiteralExpr &&
      value == other.value &&
      caseInsensitive == other.caseInsensitive;

  @override
  int get hashCode => Object.hash(value, caseInsensitive);

  @override
  String toString() =>
      caseInsensitive ? "StringCI('$value')" : "String('$value')";
}

/// PetitParser `pattern(...)` character class expression.
@immutable
final class CharClassExpr extends GrammarExpr {
  /// Creates a character class using normalized PetitParser [pattern] syntax.
  const CharClassExpr(this.pattern);

  /// Normalized PetitParser pattern string (without surrounding `[...]`).
  final String pattern;

  @override
  Map<String, Object?> toJson() => {'kind': 'charClass', 'pattern': pattern};

  @override
  bool operator ==(Object other) =>
      other is CharClassExpr && pattern == other.pattern;

  @override
  int get hashCode => pattern.hashCode;

  @override
  String toString() => "CharClass('$pattern')";
}

/// Built-in PetitParser primitive character or boundary expression.
@immutable
final class BuiltinCharExpr extends GrammarExpr {
  /// Creates a built-in expression for [kind].
  const BuiltinCharExpr(this.kind);

  /// Built-in primitive kind.
  final BuiltinChar kind;

  @override
  Map<String, Object?> toJson() => {'kind': 'builtin', 'char': kind.name};

  @override
  bool operator ==(Object other) =>
      other is BuiltinCharExpr && kind == other.kind;

  @override
  int get hashCode => kind.hashCode;

  @override
  String toString() => 'Builtin(${kind.name})';
}

/// Explicit failure / placeholder stub expression.
@immutable
final class FailureExpr extends GrammarExpr {
  /// Creates a failure expression with [message].
  const FailureExpr(this.message);

  /// Failure message.
  final String message;

  @override
  Map<String, Object?> toJson() => {'kind': 'failure', 'message': message};

  @override
  bool operator ==(Object other) =>
      other is FailureExpr && message == other.message;

  @override
  int get hashCode => message.hashCode;

  @override
  String toString() => "Failure('$message')";
}

/// Ordered sequence of expressions.
@immutable
final class SequenceExpr extends GrammarExpr {
  /// Creates a sequence matching [children] in order.
  SequenceExpr(List<GrammarExpr> children)
    : children = List.unmodifiable(children);

  /// Sequence elements.
  final List<GrammarExpr> children;

  @override
  Map<String, Object?> toJson() => {
    'kind': 'sequence',
    'children': children.map((e) => e.toJson()).toList(growable: false),
  };

  @override
  bool operator ==(Object other) =>
      other is SequenceExpr &&
      const ListEquality<GrammarExpr>().equals(children, other.children);

  @override
  int get hashCode => const ListEquality<GrammarExpr>().hash(children);

  @override
  String toString() => 'Sequence($children)';
}

/// Ordered PEG choice across alternative expressions.
@immutable
final class ChoiceExpr extends GrammarExpr {
  /// Creates an ordered choice across [children].
  ChoiceExpr(List<GrammarExpr> children)
    : children = List.unmodifiable(children);

  /// Ordered alternatives.
  final List<GrammarExpr> children;

  @override
  Map<String, Object?> toJson() => {
    'kind': 'choice',
    'children': children.map((e) => e.toJson()).toList(growable: false),
  };

  @override
  bool operator ==(Object other) =>
      other is ChoiceExpr &&
      const ListEquality<GrammarExpr>().equals(children, other.children);

  @override
  int get hashCode => const ListEquality<GrammarExpr>().hash(children);

  @override
  String toString() => 'Choice($children)';
}

/// Repetition (`*`, `+`, `{min, max}`, lazy/greedy, string-flattening).
@immutable
final class RepeatExpr extends GrammarExpr {
  /// Creates a repetition of [child].
  const RepeatExpr(
    this.child, {
    this.min = 0,
    this.max,
    this.mode = RepeatMode.possessive,
    this.limit,
    this.asString = false,
  });

  /// Repeated element expression.
  final GrammarExpr child;

  /// Minimum repeat count.
  final int min;

  /// Maximum repeat count, or `null` for unbounded.
  final int? max;

  /// Repetition mode (possessive, lazy, greedy).
  final RepeatMode mode;

  /// Termination limit expression for lazy/greedy modes.
  final GrammarExpr? limit;

  /// Whether to emit string-returning repeaters (`starString`/`plusString`).
  final bool asString;

  @override
  Map<String, Object?> toJson() => {
    'kind': 'repeat',
    'child': child.toJson(),
    if (min != 0) 'min': min,
    if (max != null) 'max': max,
    if (mode != RepeatMode.possessive) 'mode': mode.name,
    if (limit != null) 'limit': limit!.toJson(),
    if (asString) 'asString': true,
  };

  @override
  bool operator ==(Object other) =>
      other is RepeatExpr &&
      child == other.child &&
      min == other.min &&
      max == other.max &&
      mode == other.mode &&
      limit == other.limit &&
      asString == other.asString;

  @override
  int get hashCode => Object.hash(child, min, max, mode, limit, asString);

  @override
  String toString() => 'Repeat($child, min: $min, max: $max, mode: $mode)';
}

/// Separated list expression (`plusSeparated` / `starSeparated`).
@immutable
final class SeparatedExpr extends GrammarExpr {
  /// Creates a separated list of [element] delimited by [separator].
  const SeparatedExpr(
    this.element,
    this.separator, {
    this.includeSeparators = true,
    this.optionalSeparatorAtEnd = false,
    this.min = 1,
  });

  /// Element parser.
  final GrammarExpr element;

  /// Separator parser.
  final GrammarExpr separator;

  /// Whether matched separators are included in the result.
  final bool includeSeparators;

  /// Whether a trailing separator is allowed.
  final bool optionalSeparatorAtEnd;

  /// Minimum number of elements (`0` for `starSeparated`, `1` for `plusSeparated`).
  final int min;

  @override
  Map<String, Object?> toJson() => {
    'kind': 'separated',
    'element': element.toJson(),
    'separator': separator.toJson(),
    if (!includeSeparators) 'includeSeparators': false,
    if (optionalSeparatorAtEnd) 'optionalSeparatorAtEnd': true,
    if (min != 1) 'min': min,
  };

  @override
  bool operator ==(Object other) =>
      other is SeparatedExpr &&
      element == other.element &&
      separator == other.separator &&
      includeSeparators == other.includeSeparators &&
      optionalSeparatorAtEnd == other.optionalSeparatorAtEnd &&
      min == other.min;

  @override
  int get hashCode => Object.hash(
    element,
    separator,
    includeSeparators,
    optionalSeparatorAtEnd,
    min,
  );

  @override
  String toString() => 'Separated($element, $separator, min: $min)';
}

/// Optional match (`child.optional()`).
@immutable
final class OptionalExpr extends GrammarExpr {
  /// Creates an optional expression wrapping [child].
  const OptionalExpr(this.child);

  /// Optional inner expression.
  final GrammarExpr child;

  @override
  Map<String, Object?> toJson() => {
    'kind': 'optional',
    'child': child.toJson(),
  };

  @override
  bool operator ==(Object other) =>
      other is OptionalExpr && child == other.child;

  @override
  int get hashCode => child.hashCode;

  @override
  String toString() => 'Optional($child)';
}

/// Zero-width positive (`and()`) or negative (`not()`) lookahead.
@immutable
final class LookaheadExpr extends GrammarExpr {
  /// Creates a lookahead expression wrapping [child].
  const LookaheadExpr(this.child, {required this.positive});

  /// Inner expression checked without consuming input.
  final GrammarExpr child;

  /// `true` for `and()`, `false` for `not()`.
  final bool positive;

  @override
  Map<String, Object?> toJson() => {
    'kind': 'lookahead',
    'child': child.toJson(),
    'positive': positive,
  };

  @override
  bool operator ==(Object other) =>
      other is LookaheadExpr &&
      child == other.child &&
      positive == other.positive;

  @override
  int get hashCode => Object.hash(child, positive);

  @override
  String toString() => positive ? 'And($child)' : 'Not($child)';
}

/// Modifier combinator (`flatten`, `token`, `trim`, `end`, `neg`, `skip`).
@immutable
final class ModifierExpr extends GrammarExpr {
  /// Creates a modifier wrapping [child].
  const ModifierExpr(this.child, this.modifier, {this.argument, this.message});

  /// Target expression.
  final GrammarExpr child;

  /// Modifier operation.
  final GrammarModifier modifier;

  /// Optional argument expression (e.g., trimmer or skipper).
  final GrammarExpr? argument;

  /// Optional error message (e.g., for `flatten(message: ...)`).
  final String? message;

  @override
  Map<String, Object?> toJson() => {
    'kind': 'modifier',
    'child': child.toJson(),
    'modifier': modifier.name,
    if (argument != null) 'argument': argument!.toJson(),
    if (message != null) 'message': message,
  };

  @override
  bool operator ==(Object other) =>
      other is ModifierExpr &&
      child == other.child &&
      modifier == other.modifier &&
      argument == other.argument &&
      message == other.message;

  @override
  int get hashCode => Object.hash(child, modifier, argument, message);

  @override
  String toString() => 'Modifier(${modifier.name}, $child)';
}

/// Precedence-ordered expression rule compiled/exported via `ExpressionBuilder`.
@immutable
final class ExpressionExpr extends GrammarExpr {
  /// Creates an expression builder IR node with [primitives] and [groups]
  /// ordered from highest precedence to lowest precedence.
  ExpressionExpr({
    required List<GrammarExpr> primitives,
    required List<ExpressionGroupSpec> groups,
  }) : primitives = List.unmodifiable(primitives),
       groups = List.unmodifiable(groups);

  /// Base primitive expressions.
  final List<GrammarExpr> primitives;

  /// Operator precedence groups ordered highest to lowest.
  final List<ExpressionGroupSpec> groups;

  @override
  Map<String, Object?> toJson() => {
    'kind': 'expression',
    'primitives': primitives.map((e) => e.toJson()).toList(growable: false),
    'groups': groups.map((g) => g.toJson()).toList(growable: false),
  };

  @override
  bool operator ==(Object other) =>
      other is ExpressionExpr &&
      const ListEquality<GrammarExpr>().equals(primitives, other.primitives) &&
      const ListEquality<ExpressionGroupSpec>().equals(groups, other.groups);

  @override
  int get hashCode => Object.hash(
    const ListEquality<GrammarExpr>().hash(primitives),
    const ListEquality<ExpressionGroupSpec>().hash(groups),
  );

  @override
  String toString() =>
      'Expression(primitives: ${primitives.length}, groups: ${groups.length})';
}

/// Picks element [index] from a sequence result (`pick(index)`).
@immutable
final class PickExpr extends GrammarExpr {
  /// Creates a pick expression selecting [index] from [child].
  const PickExpr(this.child, this.index);

  /// Wrapped sequence expression.
  final GrammarExpr child;

  /// Selected zero-based element index.
  final int index;

  @override
  Map<String, Object?> toJson() => {
    'kind': 'pick',
    'child': child.toJson(),
    'index': index,
  };

  @override
  bool operator ==(Object other) =>
      other is PickExpr && child == other.child && index == other.index;

  @override
  int get hashCode => Object.hash(child, index);
}

/// Reorders elements from a sequence result (`permute(indices)`).
@immutable
final class PermuteExpr extends GrammarExpr {
  /// Creates a permute expression selecting [indices] from [child].
  PermuteExpr(this.child, List<int> indices)
    : indices = List.unmodifiable(indices);

  /// Wrapped sequence expression.
  final GrammarExpr child;

  /// Selected zero-based element indices.
  final List<int> indices;

  @override
  Map<String, Object?> toJson() => {
    'kind': 'permute',
    'child': child.toJson(),
    'indices': indices,
  };

  @override
  bool operator ==(Object other) =>
      other is PermuteExpr &&
      child == other.child &&
      const ListEquality<int>().equals(indices, other.indices);

  @override
  int get hashCode =>
      Object.hash(child, const ListEquality<int>().hash(indices));
}

/// Annotates an expression with an explanatory comment for export.
@immutable
final class CommentExpr extends GrammarExpr {
  /// Creates a commented expression wrapping [child].
  const CommentExpr(this.child, this.text);

  /// Wrapped expression.
  final GrammarExpr child;

  /// Comment text.
  final String text;

  @override
  Map<String, Object?> toJson() => {
    'kind': 'comment',
    'child': child.toJson(),
    'text': text,
  };

  @override
  bool operator ==(Object other) =>
      other is CommentExpr && child == other.child && text == other.text;

  @override
  int get hashCode => Object.hash(child, text);
}

/// Preserves source-grammar semantic action text as metadata.
@immutable
final class ActionExpr extends GrammarExpr {
  /// Creates an action annotation wrapping [child].
  const ActionExpr(this.child, this.code);

  /// Wrapped expression.
  final GrammarExpr child;

  /// Source action snippet.
  final String code;

  @override
  Map<String, Object?> toJson() => {
    'kind': 'action',
    'child': child.toJson(),
    'code': code,
  };

  @override
  bool operator ==(Object other) =>
      other is ActionExpr && child == other.child && code == other.code;

  @override
  int get hashCode => Object.hash(child, code);
}

/// Recursively transforms [expr] bottom-up using [transform].
GrammarExpr transformExpr(
  GrammarExpr expr,
  GrammarExpr Function(GrammarExpr node) transform,
) {
  final rewritten = switch (expr) {
    RefExpr(:final name, :final arguments) =>
      arguments.isEmpty
          ? expr
          : RefExpr(
              name,
              arguments: arguments
                  .map((a) => transformExpr(a, transform))
                  .toList(growable: false),
            ),
    StringLiteralExpr() => expr,
    CharClassExpr() => expr,
    BuiltinCharExpr() => expr,
    FailureExpr() => expr,
    SequenceExpr(:final children) => SequenceExpr(
      children.map((c) => transformExpr(c, transform)).toList(growable: false),
    ),
    ChoiceExpr(:final children) => ChoiceExpr(
      children.map((c) => transformExpr(c, transform)).toList(growable: false),
    ),
    RepeatExpr(
      :final child,
      :final min,
      :final max,
      :final mode,
      :final limit,
      :final asString,
    ) =>
      RepeatExpr(
        transformExpr(child, transform),
        min: min,
        max: max,
        mode: mode,
        limit: limit == null ? null : transformExpr(limit, transform),
        asString: asString,
      ),
    SeparatedExpr(
      :final element,
      :final separator,
      :final includeSeparators,
      :final optionalSeparatorAtEnd,
      :final min,
    ) =>
      SeparatedExpr(
        transformExpr(element, transform),
        transformExpr(separator, transform),
        includeSeparators: includeSeparators,
        optionalSeparatorAtEnd: optionalSeparatorAtEnd,
        min: min,
      ),
    OptionalExpr(:final child) => OptionalExpr(transformExpr(child, transform)),
    LookaheadExpr(:final child, :final positive) => LookaheadExpr(
      transformExpr(child, transform),
      positive: positive,
    ),
    ModifierExpr(
      :final child,
      :final modifier,
      :final argument,
      :final message,
    ) =>
      ModifierExpr(
        transformExpr(child, transform),
        modifier,
        argument: argument == null ? null : transformExpr(argument, transform),
        message: message,
      ),
    ExpressionExpr(:final primitives, :final groups) => ExpressionExpr(
      primitives: primitives
          .map((p) => transformExpr(p, transform))
          .toList(growable: false),
      groups: groups
          .map(
            (g) => ExpressionGroupSpec(
              operators: g.operators
                  .map(
                    (op) => ExpressionOpSpec(
                      kind: op.kind,
                      operator: transformExpr(op.operator, transform),
                      closeOperator: op.closeOperator == null
                          ? null
                          : transformExpr(op.closeOperator!, transform),
                    ),
                  )
                  .toList(growable: false),
            ),
          )
          .toList(growable: false),
    ),
    PickExpr(:final child, :final index) => PickExpr(
      transformExpr(child, transform),
      index,
    ),
    PermuteExpr(:final child, :final indices) => PermuteExpr(
      transformExpr(child, transform),
      indices,
    ),
    CommentExpr(:final child, :final text) => CommentExpr(
      transformExpr(child, transform),
      text,
    ),
    ActionExpr(:final child, :final code) => ActionExpr(
      transformExpr(child, transform),
      code,
    ),
  };
  return transform(rewritten);
}
