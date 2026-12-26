/// Classification of static problems in `pattern(...)`, `range(...)`, and
/// `char(...)` arguments.
enum PatternIssueKind {
  /// Pattern string is empty (`''` or `'^'`).
  emptyPattern,

  /// Character range has start code point greater than stop (`'z-a'`).
  reversedRange,

  /// Unescaped `-` appears in an ambiguous position (e.g., `'a-z-9'` or `'--a'`).
  ambiguousDash,

  /// Duplicate single character or character already covered by another entry.
  duplicateCharacter,

  /// `char()` or `range()` bound does not contain exactly one character.
  invalidCharacterLength,
}

/// A validation finding for a `pattern(...)`, `range(...)`, or `char(...)` call.
final class PatternIssue {
  /// Creates a [PatternIssue] with [kind] and human-readable [message].
  const PatternIssue(this.kind, this.message);

  /// Category of pattern validation defect.
  final PatternIssueKind kind;

  /// Actionable human-readable diagnostic message.
  final String message;

  @override
  String toString() => 'PatternIssue($kind: $message)';
}

/// Pure-Dart validator for PetitParser `pattern(...)`, `range(...)`, and
/// `char(...)` constant arguments.
abstract final class PatternValidator {
  static const int _dash = 0x2d; // '-'
  static const int _caret = 0x5e; // '^'

  /// Validates a `pattern(input, unicode: unicode)` argument according to
  /// PetitParser's exact pattern parser semantics.
  ///
  /// Idiomatic literal dashes at the very start (`'-a'`, `'^-a'`, `'-a-z'`) or
  /// very end (`'a-'`, `'a-z-'`, `'a-zA-Z0-9_-'`) are accepted without warning.
  static List<PatternIssue> validatePattern(
    String input, {
    bool unicode = false,
  }) {
    final codes = (unicode ? input.runes : input.codeUnits).toList();
    if (codes.isEmpty) {
      return const [
        PatternIssue(
          PatternIssueKind.emptyPattern,
          'Pattern is empty and never matches any character.',
        ),
      ];
    }

    var index = 0;
    if (codes[0] == _caret) {
      index = 1;
      if (index >= codes.length) {
        return const [
          PatternIssue(
            PatternIssueKind.emptyPattern,
            "Negated pattern '^' has no characters; use 'any()' instead.",
          ),
        ];
      }
    }

    final bodyStart = index;
    final issues = <PatternIssue>[];
    final seenSingles = <int>{};
    final ranges = <(int, int)>[];
    var reportedDuplicate = false;

    while (index < codes.length) {
      // PetitParser matches `seq3(any, char('-'), any)` greedily before `any`.
      if (index + 2 < codes.length && codes[index + 1] == _dash) {
        final start = codes[index];
        final stop = codes[index + 2];
        if (start == _dash) {
          issues.add(
            PatternIssue(
              PatternIssueKind.ambiguousDash,
              "Ambiguous range '${_format(start)}-${_format(stop)}' starts "
              "with '-'; place a literal '-' at the start or end of the pattern.",
            ),
          );
        }
        if (start > stop) {
          issues.add(
            PatternIssue(
              PatternIssueKind.reversedRange,
              "Reversed character range '${_format(start)}-${_format(stop)}': "
              'start character must not be greater than end character.',
            ),
          );
        } else {
          ranges.add((start, stop));
        }
        index += 3;
      } else {
        final code = codes[index];
        final isBoundary = index == bodyStart || index == codes.length - 1;
        if (code == _dash && !isBoundary) {
          issues.add(
            const PatternIssue(
              PatternIssueKind.ambiguousDash,
              "Ambiguous unescaped '-' in middle of pattern; place a literal "
              "'-' at the start or end of the pattern.",
            ),
          );
        }
        if (!seenSingles.add(code) && !reportedDuplicate) {
          reportedDuplicate = true;
          issues.add(
            PatternIssue(
              PatternIssueKind.duplicateCharacter,
              "Duplicate character '${_format(code)}' in pattern.",
            ),
          );
        }
        index += 1;
      }
    }

    // Check if any standalone single character is already covered by a range.
    if (!reportedDuplicate && ranges.isNotEmpty) {
      for (final single in seenSingles) {
        for (final (start, stop) in ranges) {
          if (start <= single && single <= stop) {
            issues.add(
              PatternIssue(
                PatternIssueKind.duplicateCharacter,
                "Character '${_format(single)}' is already covered by range "
                "'${_format(start)}-${_format(stop)}'.",
              ),
            );
            reportedDuplicate = true;
            break;
          }
        }
        if (reportedDuplicate) break;
      }
    }

    return issues;
  }

  /// Validates `range(start, stop, unicode: unicode)` arguments.
  static List<PatternIssue> validateRange(
    String start,
    String stop, {
    bool unicode = false,
  }) {
    final startCodes = (unicode ? start.runes : start.codeUnits).toList();
    final stopCodes = (unicode ? stop.runes : stop.codeUnits).toList();
    final issues = <PatternIssue>[];

    if (startCodes.length != 1) {
      issues.add(
        PatternIssue(
          PatternIssueKind.invalidCharacterLength,
          "Range start '$start' must be a single "
          '${unicode ? 'Unicode character' : 'UTF-16 code unit'}.',
        ),
      );
    }
    if (stopCodes.length != 1) {
      issues.add(
        PatternIssue(
          PatternIssueKind.invalidCharacterLength,
          "Range stop '$stop' must be a single "
          '${unicode ? 'Unicode character' : 'UTF-16 code unit'}.',
        ),
      );
    }
    if (startCodes.length == 1 &&
        stopCodes.length == 1 &&
        startCodes.single > stopCodes.single) {
      issues.add(
        PatternIssue(
          PatternIssueKind.reversedRange,
          "Reversed character range '${_format(startCodes.single)}-"
          "${_format(stopCodes.single)}': start character must not be greater "
          'than end character.',
        ),
      );
    }
    return issues;
  }

  /// Validates a `char(value, unicode: unicode)` argument.
  static PatternIssue? validateChar(String value, {bool unicode = false}) {
    final codes = (unicode ? value.runes : value.codeUnits).toList();
    if (codes.length == 1) return null;
    if (!unicode && value.runes.length == 1) {
      return PatternIssue(
        PatternIssueKind.invalidCharacterLength,
        "'$value' is a multi-code-unit Unicode character; pass 'unicode: true'.",
      );
    }
    return PatternIssue(
      PatternIssueKind.invalidCharacterLength,
      "'$value' must be a single "
      '${unicode ? 'Unicode character' : 'UTF-16 code unit'}.',
    );
  }

  static String _format(int code) {
    if (code == 0x09) return r'\t';
    if (code == 0x0a) return r'\n';
    if (code == 0x0d) return r'\r';
    if (code < 0x20 || code == 0x7f) {
      return '\\x${code.toRadixString(16).padLeft(2, '0')}';
    }
    return String.fromCharCode(code);
  }
}
