import 'package:analyzer/dart/ast/syntactic_entity.dart';
import 'package:meta/meta.dart';
import 'package:petitparser/petitparser.dart';

/// Exact UTF-16 source span in a Dart file.
final class AstSpan {
  /// Creates an [AstSpan] at [offset] of [length] in [filePath].
  const AstSpan({
    required this.filePath,
    required this.offset,
    required this.length,
    this.label,
  });

  /// Creates an [AstSpan] from an analyzer [SyntacticEntity] in [filePath].
  factory AstSpan.fromEntity(
    String filePath,
    SyntacticEntity entity, {
    String? label,
  }) => AstSpan(
    filePath: filePath,
    offset: entity.offset,
    length: entity.length,
    label: label,
  );

  /// Normalized absolute path of the Dart file containing this span.
  final String filePath;

  /// Zero-based UTF-16 character offset.
  final int offset;

  /// Span length in UTF-16 code units.
  final int length;

  /// Optional short human-readable label (e.g., parser name).
  final String? label;

  /// Exclusive end offset in UTF-16 code units.
  int get end => offset + length;

  @override
  bool operator ==(Object other) =>
      other is AstSpan &&
      filePath == other.filePath &&
      offset == other.offset &&
      length == other.length;

  @override
  int get hashCode => Object.hash(filePath, offset, length);

  @override
  String toString() => '$filePath:$offset+$length';
}

/// Stable identifier for a parser rule or standalone parser declaration.
final class RuleKey {
  /// Creates a [RuleKey] identifying a parser rule or declaration.
  const RuleKey({required this.name, this.enclosingName, this.filePath});

  /// Method or variable name of the rule.
  final String name;

  /// Enclosing `GrammarDefinition` class or mixin name, or `null` for
  /// top-level declarations.
  final String? enclosingName;

  /// Declaring file path (used to disambiguate identically named rules across
  /// files).
  final String? filePath;

  /// Human-readable display name (`Class.rule` or `rule`).
  String get displayName =>
      enclosingName == null ? name : '$enclosingName.$name';

  @override
  bool operator ==(Object other) =>
      other is RuleKey &&
      name == other.name &&
      enclosingName == other.enclosingName &&
      filePath == other.filePath;

  @override
  int get hashCode => Object.hash(name, enclosingName, filePath);

  @override
  String toString() => displayName;
}

/// Collision-free side-table attributing evaluated [Parser] nodes, rule
/// boundaries, `refN(...)` call sites, and parent→child argument edges back to
/// exact Dart [AstSpan]s.
///
/// Using an explicit side-table instead of an `Expando<AstSpan>` keyed solely
/// on [Parser] objects prevents shared `SettableParser` placeholders,
/// `resolve()` mutations, and `.copy()` clones from overwriting or dropping
/// source spans.
final class ParserOriginMap {
  /// Creates an empty [ParserOriginMap].
  ParserOriginMap();

  /// Span of the Dart expression that constructed a [Parser] node.
  @internal
  final Map<Parser<Object?>, AstSpan> nodeOrigins = Map.identity();

  /// Span of each parser method's or variable's declaring name.
  @internal
  final Map<RuleKey, AstSpan> ruleDefinitions = {};

  /// Canonical [LabeledParser] wrapper for each evaluated parser rule.
  @internal
  final Map<RuleKey, LabeledParser<Object?>> labeledRules = {};

  /// Identity set of evaluator-created parser boundary wrappers.
  ///
  /// Tracking boundary wrappers by exact identity guarantees that user-written
  /// `.labeled('foo')` calls inside another parser can never hijack rule
  /// attribution.
  @internal
  final Set<LabeledParser<Object?>> ruleWrappers = Set.identity();

  /// Reverse lookup from evaluator-created [LabeledParser] wrapper to its
  /// [RuleKey].
  @internal
  final Map<LabeledParser<Object?>, RuleKey> ruleKeyForWrapper = Map.identity();

  /// Every `refN(...)` call-site span referencing each [RuleKey].
  @internal
  final Map<RuleKey, List<AstSpan>> refCallSites = {};

  /// Parent→child edge spans keyed by `(parent identity, childIndex)`.
  ///
  /// For example, records the exact AST argument span of each `ChoiceParser`
  /// branch or `LimitedRepeatingParser` limit argument even when the child
  /// parser object itself is shared across multiple sites.
  @internal
  final Map<Parser<Object?>, Map<int, AstSpan>> childOrigins = Map.identity();

  /// Declaration/call-site spans for user-written `undefined()` / `.settable()`
  /// [SettableParser]s.
  @internal
  final Map<SettableParser<Object?>, AstSpan> settableOrigins = Map.identity();

  /// Call-site spans for user-written [ResolvableParser]s (`undefined()`,
  /// `.settable()`, or standalone `refN(...)`).
  @internal
  final Map<ResolvableParser<Object?>, AstSpan> resolvableOrigins =
      Map.identity();

  /// Evaluator-synthesized adapter parsers (such as internal `.cast<String>()`
  /// or `.castList<Object?>()` wrappers) that were not explicitly written in
  /// user Dart code and should be excluded from diagnostics like
  /// `unused_result`.
  @internal
  final Set<Parser<Object?>> syntheticNodes = Set.identity();

  /// Parsers constructed with an explicit non-`null` `message:` argument in
  /// source code, including dynamic expressions that constant evaluation cannot
  /// fold to a `String`.
  @internal
  final Set<Parser<Object?>> customMessageNodes = Set.identity();

  /// Parser nodes resolved from a formal parameter or pattern variable (for
  /// example, inside a parametrized helper `Parser<T> tok(Parser<T> p)`).
  @internal
  final Set<Parser<Object?>> parameterDerivedNodes = Set.identity();

  /// Marks [parser] as an evaluator-synthesized adapter node.
  T markSynthetic<T extends Parser<Object?>>(T parser) {
    syntheticNodes.add(parser);
    return parser;
  }

  /// Returns `true` if [parser] was synthesized internally by the evaluator.
  bool isSynthetic(Parser<Object?> parser) => syntheticNodes.contains(parser);

  /// Records that [parser] had an explicit non-`null` `message:` argument.
  void markCustomMessage(Parser<Object?> parser) {
    customMessageNodes.add(parser);
  }

  /// Returns `true` if [parser] had an explicit non-`null` `message:` argument.
  bool hasCustomMessage(Parser<Object?> parser) =>
      customMessageNodes.contains(parser);

  /// Records that [parser] was received via a formal parameter or pattern
  /// variable.
  void markParameterDerived(Parser<Object?> parser) {
    parameterDerivedNodes.add(parser);
  }

  /// Returns `true` if [parser] originated from a formal parameter or pattern
  /// variable.
  bool isParameterDerived(Parser<Object?> parser) =>
      parameterDerivedNodes.contains(parser);

  /// Records the construction span for [parser].
  void recordNode(Parser<Object?> parser, AstSpan span) {
    nodeOrigins[parser] = span;
  }

  /// Records the span of child [index] inside [parent].
  void recordChild(Parser<Object?> parent, int index, AstSpan span) {
    (childOrigins[parent] ??= {})[index] = span;
  }

  /// Copies recorded child spans from [source] onto [target] (used when
  /// PetitParser combinators like `or` / `seq` / `then` flatten a list parser
  /// into a new instance).
  void copyChildren(Parser<Object?> source, Parser<Object?> target) {
    final sourceMap = childOrigins[source];
    if (sourceMap == null) return;
    final targetMap = childOrigins[target] ??= {};
    targetMap.addAll(sourceMap);
  }

  /// Registers an evaluator-owned [LabeledParser] boundary wrapper for [key].
  void registerRuleWrapper(
    RuleKey key,
    LabeledParser<Object?> wrapper,
    AstSpan definitionSpan,
  ) {
    ruleDefinitions[key] = definitionSpan;
    labeledRules[key] = wrapper;
    ruleWrappers.add(wrapper);
    ruleKeyForWrapper[wrapper] = key;
    nodeOrigins[wrapper] = definitionSpan;
  }

  /// Records a `refN(...)` call site targeting [key].
  void recordRefCallSite(RuleKey key, AstSpan span) {
    (refCallSites[key] ??= []).add(span);
  }

  /// Returns `true` if [parser] is an evaluator-created parser boundary
  /// wrapper (and NOT a user-written `.labeled(...)` call).
  bool isRuleWrapper(Parser<Object?> parser) =>
      parser is LabeledParser && ruleWrappers.contains(parser);

  /// Returns the [RuleKey] for [parser] if it is an evaluator-created
  /// parser wrapper, or `null` otherwise.
  RuleKey? ruleKeyOf(Parser<Object?> parser) =>
      parser is LabeledParser ? ruleKeyForWrapper[parser] : null;

  /// Unwraps any evaluator-created [ruleWrappers] around [parser] (guarding
  /// against direct cycles) so structural checks like `shadowed_choice` and
  /// `repeated_choice` see through `ref0(rule)` wrappers just like runtime
  /// `GrammarDefinition.build()`.
  Parser<Object?> unwrapRuleWrappers(Parser<Object?> parser) {
    var current = parser;
    final visited = Set<Parser<Object?>>.identity();
    while (current is LabelParser &&
        ruleWrappers.contains(current) &&
        visited.add(current)) {
      current = current.delegate;
    }
    return current;
  }

  /// Returns the best available [AstSpan] for [parser].
  AstSpan? spanFor(Parser<Object?> parser) {
    if (parser is SettableParser) {
      final settable = settableOrigins[parser];
      if (settable != null) return settable;
    }
    if (parser is ResolvableParser) {
      final resolvable = resolvableOrigins[parser];
      if (resolvable != null) return resolvable;
    }
    return nodeOrigins[parser];
  }

  /// Returns [spanFor] for [parser], or if [parser] was synthesized internally
  /// (for example inside `ExpressionBuilder.build()`), performs a bounded
  /// breadth-first search through its unattributed children to locate the
  /// nearest user-authored [AstSpan].
  AstSpan? findSpanOrDescendant(Parser<Object?> parser) {
    final direct = spanFor(parser);
    if (direct != null) return direct;
    final visited = Set<Parser<Object?>>.identity()..add(parser);
    final queue = <Parser<Object?>>[...parser.children];
    for (var i = 0; i < queue.length && i < 64; i++) {
      final current = queue[i];
      if (!visited.add(current)) continue;
      final found = spanFor(current);
      if (found != null) return found;
      if (current is LabelParser && ruleWrappers.contains(current)) continue;
      queue.addAll(current.children);
    }
    return null;
  }

  /// Returns the recorded span for child [index] of [parent], falling back to
  /// the child's own origin span (or nearest descendant span for synthesized
  /// nodes like `ExpressionBuilder` wrappers) and finally [parent]'s origin
  /// span.
  AstSpan? childSpanFor(Parser<Object?> parent, int index) {
    final edge = childOrigins[parent]?[index];
    if (edge != null) return edge;
    if (index >= 0 && index < parent.children.length) {
      final childSpan = findSpanOrDescendant(parent.children[index]);
      if (childSpan != null) return childSpan;
    }
    return spanFor(parent);
  }

  /// Rebuilds all identity-hashed collections in place after crossing a Dart
  /// `Isolate` boundary.
  ///
  /// Dart's `Isolate` message transfer preserves object identity (`identical`)
  /// across the copied graph, but `Map.identity()` and `Set.identity()` retain
  /// stale bucket indices from the sending isolate's identity hash codes.
  @internal
  void rehashAfterIsolateTransfer() {
    _rehashMap(nodeOrigins);
    _rehashSet(ruleWrappers);
    _rehashMap(ruleKeyForWrapper);
    _rehashMap(childOrigins);
    _rehashMap(settableOrigins);
    _rehashMap(resolvableOrigins);
    _rehashSet(syntheticNodes);
    _rehashSet(customMessageNodes);
    _rehashSet(parameterDerivedNodes);
  }

  static void _rehashMap<K, V>(Map<K, V> map) {
    if (map.isEmpty) return;
    final entries = map.entries.toList(growable: false);
    map
      ..clear()
      ..addEntries(entries);
  }

  static void _rehashSet<E>(Set<E> set) {
    if (set.isEmpty) return;
    final items = set.toList(growable: false);
    set
      ..clear()
      ..addAll(items);
  }
}
