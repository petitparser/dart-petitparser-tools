/// @docImport 'package:petitparser/reflection.dart';
library;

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
final class OpaqueParser extends Parser<Object?> {
  /// Creates a fresh [OpaqueParser] with a unique [id] (unless explicitly
  /// copied).
  OpaqueParser({this.description = 'opaque', this.reason, int? id})
    : id = id ?? _nextId++;

  static int _nextId = 0;

  /// Monotonic identity discriminating independently constructed opaque nodes.
  final int id;

  /// Human-readable description of the expression degraded to this placeholder.
  final String description;

  /// Optional explicit failure message explaining why Static Mode cannot
  /// execute this placeholder.
  final String? reason;

  /// Intention-revealing failure message reported by [parseOn].
  String get failureMessage {
    final explicit = reason;
    if (explicit != null) return explicit;
    if (description.startsWith('external:')) {
      return "External parser '${description.substring(9)}' cannot run in "
          'Static mode; switch to Live mode';
    }
    if (description.startsWith('external_parametrized:')) {
      return "External parametrized parser '${description.substring(22)}' "
          'cannot run in Static mode; switch to Live mode';
    }
    if (description.startsWith('external_set:')) {
      return 'Dynamically assigned SettableParser cannot run in Static mode; '
          'switch to Live mode';
    }
    if (description.startsWith('parametrized_depth:')) {
      return 'Parametrized parser recursion limit reached in '
          "'${description.substring(19)}'; switch to Live mode";
    }
    if (description.startsWith('call:')) {
      return "Dynamic call '${description.substring(5)}()' cannot run in "
          'Static mode; switch to Live mode';
    }
    if (description.startsWith('method:')) {
      return "Unsupported parser method '.${description.substring(7)}()' "
          'cannot run in Static mode; switch to Live mode';
    }
    if (description.startsWith('ref:')) {
      return "Unresolved reference '${description.substring(4)}' cannot run "
          'in Static mode; switch to Live mode';
    }
    if (description.startsWith('binary:')) {
      return "Unsupported operator '${description.substring(7)}' cannot run "
          'in Static mode; switch to Live mode';
    }
    return switch (description) {
      'budget_exceeded' =>
        'Static analysis node budget exceeded; switch to Live mode',
      'conditional' =>
        'Dynamic conditional expression cannot run in Static mode; '
            'switch to Live mode',
      'switch' || 'switch_guard' || 'switch_unmatched' =>
        'Dynamic switch expression cannot run in Static mode; '
            'switch to Live mode',
      'cascade' =>
        'Dynamic cascade expression cannot run in Static mode; '
            'switch to Live mode',
      'block' || 'body' =>
        'Complex function body cannot run in Static mode; switch to Live mode',
      'unresolved_id' =>
        'Unresolved parser reference cannot run in Static mode; '
            'switch to Live mode',
      'conditional_set' || 'escaped_settable' =>
        'Dynamically assigned SettableParser cannot run in Static mode; '
            'switch to Live mode',
      'parametrized_depth' =>
        'Parametrized parser recursion limit reached; switch to Live mode',
      'parametrized_arg' =>
        'Dynamic parser argument cannot run in Static mode; '
            'switch to Live mode',
      'opaque' =>
        'Dynamic parser cannot run in Static mode; switch to Live mode',
      _ =>
        "Dynamic parser '$description' cannot run in Static mode; "
            'switch to Live mode',
    };
  }

  @override
  Result<Object?> parseOn(Context context) => context.failure(failureMessage);

  @override
  int fastParseOn(String buffer, int position) => -1;

  @override
  OpaqueParser copy() =>
      OpaqueParser(description: description, reason: reason, id: id);

  @override
  bool hasEqualProperties(covariant OpaqueParser other) =>
      super.hasEqualProperties(other) && id == other.id;

  @override
  int get equalHash => Object.hash(super.equalHash, id);

  @override
  String toString() => '${super.toString()}[$description]';
}
