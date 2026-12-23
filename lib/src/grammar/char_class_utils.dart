import 'package:meta/meta.dart';

import 'grammar_model.dart';

/// Maximum BMP code unit.
const int maxBmpCodeUnit = 0xFFFF;

/// Maximum Unicode scalar value.
const int maxUnicodeCodePoint = 0x10FFFF;

/// Inclusive `[start, end]` Unicode scalar interval.
@immutable
final class CodePointRange {
  /// Creates an inclusive interval `[start, end]`.
  const CodePointRange(this.start, this.end) : assert(start <= end);

  /// First code point in this range (inclusive).
  final int start;

  /// Last code point in this range (inclusive).
  final int end;

  /// Whether this range represents a single code point.
  bool get isSingle => start == end;

  @override
  bool operator ==(Object other) =>
      other is CodePointRange && start == other.start && end == other.end;

  @override
  int get hashCode => Object.hash(start, end);

  @override
  String toString() => isSingle
      ? 'U+${start.toRadixString(16)}'
      : 'U+${start.toRadixString(16)}..U+${end.toRadixString(16)}';
}

/// Sorted, merged, disjoint set of Unicode scalar code point intervals.
///
/// Guarantees duplicate-free, range-normalized PetitParser `pattern(...)`
/// output that passes `PatternValidator.validatePattern` with zero issues.
final class CodePointSet {
  /// Creates an empty [CodePointSet].
  CodePointSet();

  /// Creates a [CodePointSet] initialized from PetitParser `pattern(...)`
  /// syntax.
  factory CodePointSet.fromPattern(String pattern, {bool unicode = false}) {
    final set = CodePointSet();
    if (pattern.isEmpty) return set;

    final codes = (unicode ? pattern.runes : pattern.codeUnits).toList();
    var index = 0;
    var negated = false;
    if (codes[0] == 0x5E) {
      negated = true;
      index = 1;
    }

    while (index < codes.length) {
      final start = codes[index];
      if (index + 2 < codes.length && codes[index + 1] == 0x2D) {
        final end = codes[index + 2];
        if (start <= end) {
          set.addRange(start, end);
        } else {
          set.addRange(end, start);
        }
        index += 3;
      } else {
        set.add(start);
        index += 1;
      }
    }
    return negated ? set.complement(unicode: unicode) : set;
  }

  /// Creates a [CodePointSet] containing a single code point range.
  factory CodePointSet.range(int start, int end) =>
      CodePointSet()..addRange(start, end);

  /// Creates a [CodePointSet] matching ASCII digits (`0-9`).
  factory CodePointSet.asciiDigits() => CodePointSet()..addRange(0x30, 0x39);

  /// Creates a [CodePointSet] matching ASCII word chars (`a-zA-Z0-9_`).
  factory CodePointSet.asciiWord() => CodePointSet()
    ..addRange(0x30, 0x39)
    ..addRange(0x41, 0x5A)
    ..add(0x5F)
    ..addRange(0x61, 0x7A);

  /// Creates a [CodePointSet] matching JS regex `\s` whitespace characters.
  factory CodePointSet.jsWhitespace() => CodePointSet()
    ..addRange(0x09, 0x0D)
    ..add(0x20)
    ..add(0xA0)
    ..add(0x1680)
    ..addRange(0x2000, 0x200A)
    ..addRange(0x2028, 0x2029)
    ..add(0x202F)
    ..add(0x205F)
    ..add(0x3000)
    ..add(0xFEFF);

  final List<CodePointRange> _ranges = [];

  /// Disjoint, sorted ranges currently stored in this set.
  List<CodePointRange> get ranges => List.unmodifiable(_ranges);

  /// Whether this set contains no code points.
  bool get isEmpty => _ranges.isEmpty;

  /// Whether this set contains at least one code point.
  bool get isNotEmpty => _ranges.isNotEmpty;

  /// Adds a single code point [codePoint].
  void add(int codePoint) => addRange(codePoint, codePoint);

  /// Adds an inclusive range `[start, end]`, merging overlapping or adjacent
  /// intervals.
  void addRange(int start, int end) {
    if (start > end) {
      final tmp = start;
      start = end;
      end = tmp;
    }
    if (end < 0 || start > maxUnicodeCodePoint) return;
    if (start < 0) start = 0;
    if (end > maxUnicodeCodePoint) end = maxUnicodeCodePoint;

    var insertAt = 0;
    while (insertAt < _ranges.length && _ranges[insertAt].end < start - 1) {
      insertAt++;
    }

    var mergedStart = start;
    var mergedEnd = end;
    var removeCount = 0;
    while (insertAt + removeCount < _ranges.length &&
        _ranges[insertAt + removeCount].start <= end + 1) {
      final current = _ranges[insertAt + removeCount];
      if (current.start < mergedStart) mergedStart = current.start;
      if (current.end > mergedEnd) mergedEnd = current.end;
      removeCount++;
    }

    _ranges.replaceRange(insertAt, insertAt + removeCount, [
      CodePointRange(mergedStart, mergedEnd),
    ]);
  }

  /// Adds all ranges from [other] into this set.
  void unionWith(CodePointSet other) {
    for (final range in other._ranges) {
      addRange(range.start, range.end);
    }
  }

  /// Returns a new [CodePointSet] containing the union of `this` and [other].
  CodePointSet union(CodePointSet other) {
    final result = CodePointSet();
    for (final range in _ranges) {
      result.addRange(range.start, range.end);
    }
    for (final range in other._ranges) {
      result.addRange(range.start, range.end);
    }
    return result;
  }

  /// Returns the complement over BMP (`0..0xFFFF`) or full Unicode
  /// (`0..0x10FFFF` when [unicode] is `true`).
  CodePointSet complement({bool unicode = false}) {
    final max = unicode ? maxUnicodeCodePoint : maxBmpCodeUnit;
    final result = CodePointSet();
    var cursor = 0;
    for (final range in _ranges) {
      if (range.start > max) break;
      if (range.start > cursor) {
        result.addRange(cursor, range.start - 1);
      }
      final next = range.end + 1;
      if (next > cursor) cursor = next;
      if (cursor > max) break;
    }
    if (cursor <= max) {
      result.addRange(cursor, max);
    }
    return result;
  }

  /// Adds ASCII case-folded counterparts (`A-Z` <-> `a-z`) for all contained
  /// ASCII letters.
  void caseFoldAscii() {
    final extras = <CodePointRange>[];
    for (final range in _ranges) {
      // Overlap with 'A'..'Z'
      final upperStart = range.start < 0x41 ? 0x41 : range.start;
      final upperEnd = range.end > 0x5A ? 0x5A : range.end;
      if (upperStart <= upperEnd) {
        extras.add(CodePointRange(upperStart + 0x20, upperEnd + 0x20));
      }
      // Overlap with 'a'..'z'
      final lowerStart = range.start < 0x61 ? 0x61 : range.start;
      final lowerEnd = range.end > 0x7A ? 0x7A : range.end;
      if (lowerStart <= lowerEnd) {
        extras.add(CodePointRange(lowerStart - 0x20, lowerEnd - 0x20));
      }
    }
    for (final extra in extras) {
      addRange(extra.start, extra.end);
    }
  }

  /// Returns `true` if this set contains every BMP code unit `0..0xFFFF`.
  bool get coversFullBmp =>
      _ranges.length == 1 &&
      _ranges.first.start == 0 &&
      _ranges.first.end >= maxBmpCodeUnit;

  /// Converts this set into a canonical [GrammarExpr].
  ///
  /// BMP characters are emitted as a single [StringLiteralExpr] or a
  /// duplicate-free [CharClassExpr] guaranteed to pass `PatternValidator`.
  /// Supplementary Unicode code points (`> 0xFFFF`) are decomposed into exact
  /// UTF-16 surrogate-pair expressions via [buildUnicodeRangeExpr].
  GrammarExpr toGrammarExpr({bool negatedHint = false}) {
    if (_ranges.isEmpty) {
      return const FailureExpr('Empty character class');
    }

    final bmp = CodePointSet();
    final supplementary = <CodePointRange>[];
    for (final range in _ranges) {
      if (range.start <= maxBmpCodeUnit) {
        bmp.addRange(
          range.start,
          range.end < maxBmpCodeUnit ? range.end : maxBmpCodeUnit,
        );
      }
      if (range.end > maxBmpCodeUnit) {
        supplementary.add(
          CodePointRange(
            range.start > maxBmpCodeUnit + 1 ? range.start : maxBmpCodeUnit + 1,
            range.end,
          ),
        );
      }
    }

    final alternatives = <GrammarExpr>[];
    if (bmp.isNotEmpty) {
      alternatives.add(_bmpToExpr(bmp, negatedHint: negatedHint));
    }
    for (final range in supplementary) {
      alternatives.add(buildUnicodeRangeExpr(range.start, range.end));
    }

    if (alternatives.length == 1) return alternatives.first;
    return ChoiceExpr(alternatives);
  }

  static GrammarExpr _bmpToExpr(CodePointSet bmp, {required bool negatedHint}) {
    if (bmp.coversFullBmp) {
      return const BuiltinCharExpr(BuiltinChar.any);
    }
    if (bmp._ranges.length == 1 && bmp._ranges.first.isSingle) {
      return StringLiteralExpr(String.fromCharCode(bmp._ranges.first.start));
    }

    final positivePattern = _encodeBmpRanges(bmp._ranges, negated: false);
    if (negatedHint) {
      final comp = bmp.complement(unicode: false);
      if (comp.isNotEmpty) {
        final negatedPattern = _encodeBmpRanges(comp._ranges, negated: true);
        if (negatedPattern.length <= positivePattern.length + 1) {
          return CharClassExpr(negatedPattern);
        }
      }
    }

    // Prefer negated form when much more compact (e.g., `^\r\n`).
    final comp = bmp.complement(unicode: false);
    if (comp.isNotEmpty && comp._ranges.length <= 4) {
      final negatedPattern = _encodeBmpRanges(comp._ranges, negated: true);
      if (negatedPattern.length < positivePattern.length) {
        return CharClassExpr(negatedPattern);
      }
    }

    return CharClassExpr(positivePattern);
  }

  /// Encodes disjoint sorted BMP ranges into a canonical PetitParser `pattern`
  /// string with zero duplicate characters, zero ambiguous dashes, and no
  /// unescaped leading caret when [negated] is `false`.
  static String _encodeBmpRanges(
    List<CodePointRange> ranges, {
    required bool negated,
  }) {
    final multiRanges = <CodePointRange>[];
    final singles = <int>[];
    for (final range in ranges) {
      if (range.isSingle) {
        singles.add(range.start);
      } else {
        multiRanges.add(range);
      }
    }

    final buffer = StringBuffer();
    if (negated) buffer.write('^');

    var hasLeadingDash = false;
    const hasTrailingDash = false;
    var hasCaret = false;

    final normalSingles = <int>[];
    for (final cp in singles) {
      if (cp == 0x2D) {
        hasLeadingDash = true;
      } else if (cp == 0x5E && !negated) {
        hasCaret = true;
      } else {
        normalSingles.add(cp);
      }
    }

    // If a literal '-' is present, put it first (right after optional '^').
    if (hasLeadingDash && !hasTrailingDash) {
      buffer.write('-');
    }

    for (final cp in normalSingles) {
      buffer.writeCharCode(cp);
    }

    for (final range in multiRanges) {
      // Split ranges containing '-' if needed? No: inside `a-z`, '-' is a
      // range operator, not literal; only range endpoints equal to '-' could
      // look ambiguous if placed awkwardly. PetitParser parses `codes[i]`,
      // `'-'`, `codes[i+2]` strictly left-to-right!
      if (range.start == 0x5E && !negated && buffer.isEmpty) {
        // Defer a range starting with '^' so '^' is never at index 0.
        hasCaret = true;
        if (range.start + 1 == range.end) {
          buffer.writeCharCode(range.end);
        } else {
          buffer
            ..writeCharCode(range.start + 1)
            ..write('-')
            ..writeCharCode(range.end);
        }
      } else {
        buffer
          ..writeCharCode(range.start)
          ..write('-')
          ..writeCharCode(range.end);
      }
    }

    if (hasCaret) {
      // Place '^' at the end so it is never at index 0.
      buffer.write('^');
    }

    // Guard edge case: if a non-negated pattern still ended up starting with
    // '^' (impossible above, kept defensive), move it to the end.
    final raw = buffer.toString();
    if (!negated && raw.startsWith('^') && raw.length > 1) {
      return '${raw.substring(1)}^';
    }
    return raw;
  }
}

/// Normalizes a raw PetitParser `pattern(...)` string by removing duplicates,
/// merging overlapping ranges, and fixing leading caret or dash placement.
String normalizeCharClassPattern(String pattern, {bool unicode = false}) {
  if (pattern.isEmpty) return pattern;
  final rawNegated = pattern.startsWith('^');
  final set = CodePointSet.fromPattern(pattern, unicode: unicode);
  final expr = set.toGrammarExpr(negatedHint: rawNegated);
  return switch (expr) {
    CharClassExpr(:final pattern) => pattern,
    StringLiteralExpr(:final value) => value,
    _ => pattern,
  };
}

/// Builds a BMP / UTF-16 surrogate-pair [GrammarExpr] matching Unicode scalar
/// values in `[start, end]`.
GrammarExpr buildUnicodeRangeExpr(int start, int end) {
  if (start > end) {
    final tmp = start;
    start = end;
    end = tmp;
  }
  if (end <= maxBmpCodeUnit) {
    return CodePointSet.range(start, end).toGrammarExpr();
  }

  final parts = <GrammarExpr>[];
  var currentStart = start;
  if (currentStart <= maxBmpCodeUnit) {
    parts.add(CodePointSet.range(currentStart, maxBmpCodeUnit).toGrammarExpr());
    currentStart = maxBmpCodeUnit + 1;
  }

  final startOffset = currentStart - 0x10000;
  final endOffset = end - 0x10000;
  final startHigh = 0xD800 + (startOffset >> 10);
  final startLow = 0xDC00 + (startOffset & 0x3FF);
  final endHigh = 0xD800 + (endOffset >> 10);
  final endLow = 0xDC00 + (endOffset & 0x3FF);

  if (startHigh == endHigh) {
    parts.add(_surrogateSeq(startHigh, startHigh, startLow, endLow));
  } else {
    var midHighStart = startHigh;
    if (startLow != 0xDC00) {
      parts.add(_surrogateSeq(startHigh, startHigh, startLow, 0xDFFF));
      midHighStart++;
    }
    var midHighEnd = endHigh;
    if (endLow != 0xDFFF) {
      midHighEnd--;
    }
    if (midHighStart <= midHighEnd) {
      parts.add(_surrogateSeq(midHighStart, midHighEnd, 0xDC00, 0xDFFF));
    }
    if (endLow != 0xDFFF) {
      parts.add(_surrogateSeq(endHigh, endHigh, 0xDC00, endLow));
    }
  }

  if (parts.length == 1) return parts.first;
  return ChoiceExpr(parts);
}

GrammarExpr _surrogateSeq(
  int highStart,
  int highEnd,
  int lowStart,
  int lowEnd,
) => SequenceExpr([
  _codeUnitExpr(highStart, highEnd),
  _codeUnitExpr(lowStart, lowEnd),
]);

GrammarExpr _codeUnitExpr(int start, int end) {
  if (start == end) {
    return StringLiteralExpr(String.fromCharCode(start));
  }
  return CharClassExpr(
    '${String.fromCharCode(start)}-${String.fromCharCode(end)}',
  );
}

/// Escapes a string literal as a valid single-quoted Dart string literal.
String escapeDartString(String value) {
  final buffer = StringBuffer("'");
  for (var i = 0; i < value.length; i++) {
    final code = value.codeUnitAt(i);
    switch (code) {
      case 0x5C:
        buffer.write(r'\\');
      case 0x27:
        buffer.write(r"\'");
      case 0x24:
        buffer.write(r'\$');
      case 0x0A:
        buffer.write(r'\n');
      case 0x0D:
        buffer.write(r'\r');
      case 0x09:
        buffer.write(r'\t');
      case 0x08:
        buffer.write(r'\b');
      case 0x0C:
        buffer.write(r'\f');
      default:
        if (code < 0x20 ||
            (code >= 0x7F && code <= 0x9F) ||
            (code >= 0xD800 && code <= 0xDFFF)) {
          buffer.write('\\u{${code.toRadixString(16)}}');
        } else {
          buffer.writeCharCode(code);
        }
    }
  }
  buffer.write("'");
  return buffer.toString();
}

/// Escapes a raw code unit for readable Dart pattern literals.
String escapeCharClassCode(int code) => switch (code) {
  0x5C => r'\\',
  0x27 => r"\'",
  0x24 => r'\$',
  0x0A => r'\n',
  0x0D => r'\r',
  0x09 => r'\t',
  0x08 => r'\b',
  0x0C => r'\f',
  _
      when code < 0x20 ||
          (code >= 0x7F && code <= 0x9F) ||
          (code >= 0xD800 && code <= 0xDFFF) =>
    '\\u{${code.toRadixString(16)}}',
  _ => String.fromCharCode(code),
};
