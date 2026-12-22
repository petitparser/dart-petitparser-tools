import 'package:petitparser/petitparser.dart';

/// Sound placeholder [Parser] representing any Dart expression that static
/// evaluation cannot faithfully replay (such as runtime variables, external
/// helper calls, dynamic keyword tables, or custom [Parser] subclasses).
///
/// [OpaqueParser] upholds three-valued static analysis soundness invariants:
/// - **Non-nullable** in [Analyzer] (`isNullable` is always `false`, preventing
///   false `left_recursion`, `nullable_repeater`, `unreachable_choice`,
///   `nullable_limit`, `nullable_lookahead`, and `unreachable_optional`).
/// - **Unique identity** per construction site in [isEqualTo] (two distinct
///   [OpaqueParser] instances are never equal, preventing false
///   `repeated_choice` and `duplicate_parser`, while cloning via [copy]
///   preserves identity with itself).
/// - **Non-subsuming** in `shadowed_choice` (does not implement
///   [SingleCharacterParser], [StringParser], or [SequentialParser]).
class OpaqueParser extends Parser<Object?> {
  /// Creates a fresh [OpaqueParser] with a unique [id] (unless explicitly
  /// copied).
  OpaqueParser({this.description = 'opaque', int? id}) : id = id ?? _nextId++;

  static int _nextId = 0;

  /// Monotonic identity discriminating independently constructed opaque nodes.
  final int id;

  /// Human-readable description of the expression degraded to this placeholder.
  final String description;

  @override
  Result<Object?> parseOn(Context context) =>
      context.failure('Opaque parser ($description)');

  @override
  int fastParseOn(String buffer, int position) => -1;

  @override
  OpaqueParser copy() => OpaqueParser(description: description, id: id);

  @override
  bool hasEqualProperties(covariant OpaqueParser other) =>
      super.hasEqualProperties(other) && id == other.id;

  @override
  String toString() => '${super.toString()}[$description]';
}
