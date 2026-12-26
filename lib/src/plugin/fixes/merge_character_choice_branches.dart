import 'dart:math' as math;

import 'package:analysis_server_plugin/edit/dart/correction_producer.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer_plugin/utilities/change_builder/change_builder_core.dart';
import 'package:analyzer_plugin/utilities/fixes/fixes.dart';
import 'package:analyzer_plugin/utilities/range_factory.dart';

import '../../static_analysis/static_analysis.dart';
import 'choice_ast_helpers.dart';
import 'fix_kinds.dart';

typedef _CharRange = ({int start, int stop});

final class _ExtractedBranch {
  const _ExtractedBranch({
    required this.rawRanges,
    required this.negated,
    required this.ignoreCase,
    required this.unicode,
    this.orderedDiscreteChars,
  });

  final List<_CharRange> rawRanges;
  final bool negated;
  final bool ignoreCase;
  final bool unicode;
  final List<int>? orderedDiscreteChars;
}

final class _ParsedPattern {
  const _ParsedPattern({required this.ranges, required this.negated});

  final List<_CharRange> ranges;
  final bool negated;
}

/// Quick fix merging adjacent constant single-character alternatives into the
/// most idiomatic PetitParser character parser (`word()`, `letter()`,
/// `digit()`, `lowercase()`, `uppercase()`, `any()`, `char(...)`, `anyOf(...)`,
/// `noneOf(...)`, or `pattern(...)`).
///
/// Branches with custom `message:`, dynamic arguments, `whitespace()`, or
/// mixed `unicode:` flags are declined so semantics and readability are never
/// silently altered.
class MergeCharacterChoiceBranches extends ResolvedCorrectionProducer {
  MergeCharacterChoiceBranches({required super.context});

  static const _maxBmpCode = 0xFFFF;
  static const _maxUnicodeCode = 0x10FFFF;
  static const _maxCaseExpansionPoints = 4096;
  static const _maxPatternRanges = 16;
  static const _maxNoneOfCodePoints = 16;
  static const _maxAnyOfCodePoints = 32;
  static const _hyphenCode = 0x2D;
  static const _caretCode = 0x5E;

  static const List<_CharRange> _digitRanges = [(start: 0x30, stop: 0x39)];
  static const List<_CharRange> _uppercaseRanges = [(start: 0x41, stop: 0x5A)];
  static const List<_CharRange> _lowercaseRanges = [(start: 0x61, stop: 0x7A)];
  static const List<_CharRange> _letterRanges = [
    (start: 0x41, stop: 0x5A),
    (start: 0x61, stop: 0x7A),
  ];
  static const List<_CharRange> _wordRanges = [
    (start: 0x30, stop: 0x39),
    (start: 0x41, stop: 0x5A),
    (start: 0x5F, stop: 0x5F),
    (start: 0x61, stop: 0x7A),
  ];

  String _mergedLabel = 'anyOf(...)';

  @override
  CorrectionApplicability get applicability =>
      CorrectionApplicability.acrossSingleFile;

  @override
  FixKind get fixKind => PetitParserFixKinds.mergeCharacterChoiceBranches;

  @override
  FixKind get multiFixKind =>
      PetitParserFixKinds.mergeCharacterChoiceBranchesMulti;

  @override
  List<String> get fixArguments => [_mergedLabel];

  @override
  Future<void> compute(ChangeBuilder builder) async {
    final diag = diagnostic;
    if (diag == null) return;
    final choice = ChoiceAstHelpers.findChoiceAtOrEnclosing(node);
    if (choice == null) return;

    final diagStart = diag.offset;
    final diagEnd = diag.offset + diag.length;

    // Identify the contiguous slice of branches overlapping the diagnostic.
    final indices = <int>[];
    for (var i = 0; i < choice.branches.length; i++) {
      final b = choice.branches[i];
      if (b.end > diagStart && b.offset < diagEnd) {
        indices.add(i);
      }
    }
    if (indices.length < 2) return;

    final startIdx = indices.first;
    final endIdx = indices.last;
    final extracted = <_ExtractedBranch>[];
    for (var i = startIdx; i <= endIdx; i++) {
      final branch = _extractBranch(choice.branches[i]);
      if (branch == null) return;
      extracted.add(branch);
    }

    final unicode = extracted.first.unicode;
    if (extracted.any((b) => b.unicode != unicode)) return;
    final maxCode = unicode ? _maxUnicodeCode : _maxBmpCode;

    final preserveIgnoreCase = extracted.every(
      (b) => b.ignoreCase && !b.negated,
    );
    final anyNegated = extracted.any((b) => b.negated);

    final combinedRanges = <_CharRange>[];
    if (preserveIgnoreCase) {
      for (final branch in extracted) {
        combinedRanges.addAll(branch.rawRanges);
      }
    } else {
      for (final branch in extracted) {
        var ranges = branch.rawRanges;
        if (branch.ignoreCase) {
          final expanded = _expandCaseRanges(
            ranges,
            unicode: unicode,
            maxCode: maxCode,
          );
          if (expanded == null) return;
          ranges = expanded;
        }
        if (branch.negated) {
          ranges = _complementRanges(ranges, maxCode);
        }
        combinedRanges.addAll(ranges);
      }
    }

    final mergedRanges = _mergeRanges(combinedRanges);
    if (mergedRanges.isEmpty) return;

    final merged = _formatMergedParser(
      ranges: mergedRanges,
      branches: extracted,
      emitIgnoreCase: preserveIgnoreCase,
      unicode: unicode,
      maxCode: maxCode,
      preferNegated: !preserveIgnoreCase && anyNegated,
    );
    if (merged == null) return;

    _mergedLabel = merged.label;
    final mergedCall = merged.call;
    final replacesEntireChoice =
        startIdx == 0 && endIdx == choice.branches.length - 1;

    await builder.addDartFileEdit(file, (builder) {
      if (replacesEntireChoice) {
        final AstNode replaceNode =
            choice.kind == ChoiceSyntaxKind.pipeChain &&
                choice.rootExpression.parent is ParenthesizedExpression
            ? choice.rootExpression.parent!
            : choice.rootExpression;
        builder.addSimpleReplacement(range.node(replaceNode), mergedCall);
      } else {
        switch (choice.kind) {
          case ChoiceSyntaxKind.listChoice:
            builder.addSimpleReplacement(
              range.startEnd(
                choice.branches[startIdx],
                choice.branches[endIdx],
              ),
              mergedCall,
            );
          case ChoiceSyntaxKind.pipeChain:
            // Replace only the contiguous branch slice so multiple mergeable
            // runs in the same `|` chain never produce overlapping edits under
            // `acrossSingleFile`.
            builder.addSimpleReplacement(
              range.startEnd(
                choice.branches[startIdx],
                choice.branches[endIdx],
              ),
              mergedCall,
            );
          case ChoiceSyntaxKind.orChain:
            final endCall = choice.branches[endIdx].parent?.parent;
            if (endCall is MethodInvocation &&
                endCall.methodName.name == 'or') {
              // Replace only the affected `.or(...)` segment so multiple runs
              // in the same chain never overlap under `acrossSingleFile`.
              if (startIdx == 0) {
                builder.addSimpleReplacement(
                  range.startEnd(choice.branches.first, endCall),
                  mergedCall,
                );
              } else {
                builder.addSimpleReplacement(
                  range.startEnd(choice.branches[startIdx], endCall),
                  '$mergedCall)',
                );
              }
            }
        }
      }
    });
  }

  _ExtractedBranch? _extractBranch(Expression expr) {
    final unwrapped = PetitParserTypeChecker.unwrapParentheses(expr);
    if (unwrapped is! MethodInvocation) return null;

    if (PetitParserTypeChecker.namedArgument(
          unwrapped.argumentList,
          'message',
        ) !=
        null) {
      return null;
    }

    final ignoreCaseArg = PetitParserTypeChecker.namedArgument(
      unwrapped.argumentList,
      'ignoreCase',
    );
    bool ignoreCase = false;
    if (ignoreCaseArg != null) {
      final evaluated = ConstantEval.evalBool(ignoreCaseArg.argumentExpression);
      if (evaluated == null) return null;
      ignoreCase = evaluated;
    }

    final unicodeArg = PetitParserTypeChecker.namedArgument(
      unwrapped.argumentList,
      'unicode',
    );
    bool unicode = false;
    if (unicodeArg != null) {
      final evaluated = ConstantEval.evalBool(unicodeArg.argumentExpression);
      if (evaluated == null) return null;
      unicode = evaluated;
    }

    final positional = PetitParserTypeChecker.positionalArguments(
      unwrapped.argumentList,
    );

    if (PetitParserTypeChecker.isTopLevelCall(unwrapped, 'char')) {
      if (positional.length != 1) return null;
      final value = ConstantEval.evalString(positional.single);
      if (value == null) return null;
      final codes = _codesOf(value, unicode: unicode);
      if (codes.length != 1) return null;
      final code = codes.single;
      return _ExtractedBranch(
        rawRanges: [(start: code, stop: code)],
        negated: false,
        ignoreCase: ignoreCase,
        unicode: unicode,
        orderedDiscreteChars: codes,
      );
    }

    if (PetitParserTypeChecker.isTopLevelCall(unwrapped, 'anyOf')) {
      if (positional.length != 1) return null;
      final value = ConstantEval.evalString(positional.single);
      if (value == null) return null;
      final codes = _codesOf(value, unicode: unicode);
      if (codes.isEmpty) return null;
      return _ExtractedBranch(
        rawRanges: _mergeRanges([for (final c in codes) (start: c, stop: c)]),
        negated: false,
        ignoreCase: ignoreCase,
        unicode: unicode,
        orderedDiscreteChars: codes,
      );
    }

    if (PetitParserTypeChecker.isTopLevelCall(unwrapped, 'noneOf')) {
      if (positional.length != 1) return null;
      final value = ConstantEval.evalString(positional.single);
      if (value == null) return null;
      final codes = _codesOf(value, unicode: unicode);
      return _ExtractedBranch(
        rawRanges: _mergeRanges([for (final c in codes) (start: c, stop: c)]),
        negated: true,
        ignoreCase: ignoreCase,
        unicode: unicode,
      );
    }

    if (PetitParserTypeChecker.isTopLevelCall(unwrapped, 'range')) {
      if (positional.length != 2) return null;
      final startStr = ConstantEval.evalString(positional[0]);
      final stopStr = ConstantEval.evalString(positional[1]);
      if (startStr == null || stopStr == null) return null;
      final startCodes = _codesOf(startStr, unicode: unicode);
      final stopCodes = _codesOf(stopStr, unicode: unicode);
      if (startCodes.length != 1 || stopCodes.length != 1) return null;
      final startCode = startCodes.single;
      final stopCode = stopCodes.single;
      if (startCode > stopCode) return null;
      return _ExtractedBranch(
        rawRanges: [(start: startCode, stop: stopCode)],
        negated: false,
        ignoreCase: ignoreCase,
        unicode: unicode,
      );
    }

    if (PetitParserTypeChecker.isTopLevelCall(unwrapped, 'pattern')) {
      if (positional.length != 1) return null;
      final value = ConstantEval.evalString(positional.single);
      if (value == null) return null;
      final parsed = _parsePattern(value, unicode: unicode);
      if (parsed == null) return null;
      return _ExtractedBranch(
        rawRanges: parsed.ranges,
        negated: parsed.negated,
        ignoreCase: ignoreCase,
        unicode: unicode,
      );
    }

    if (PetitParserTypeChecker.isTopLevelCall(unwrapped, 'any')) {
      if (positional.isNotEmpty || ignoreCaseArg != null) return null;
      return _ExtractedBranch(
        rawRanges: [(start: 0, stop: unicode ? _maxUnicodeCode : _maxBmpCode)],
        negated: false,
        ignoreCase: false,
        unicode: unicode,
      );
    }

    if (positional.isEmpty && ignoreCaseArg == null && unicodeArg == null) {
      final builtinRanges = _builtinRanges(unwrapped);
      if (builtinRanges != null) {
        return _ExtractedBranch(
          rawRanges: builtinRanges,
          negated: false,
          ignoreCase: false,
          unicode: false,
        );
      }
    }

    if (PetitParserTypeChecker.isPetitParserMethod(
      unwrapped.methodName.element,
      name: 'toParser',
      enclosingName: 'StringParserExtension',
    )) {
      final value = ConstantEval.evalString(unwrapped.realTarget);
      if (value == null) return null;
      final isPatternArg = PetitParserTypeChecker.namedArgument(
        unwrapped.argumentList,
        'isPattern',
      );
      bool isPattern = false;
      if (isPatternArg != null) {
        final evaluated = ConstantEval.evalBool(
          isPatternArg.argumentExpression,
        );
        if (evaluated == null) return null;
        isPattern = evaluated;
      }
      if (isPattern) {
        final parsed = _parsePattern(value, unicode: unicode);
        if (parsed == null) return null;
        return _ExtractedBranch(
          rawRanges: parsed.ranges,
          negated: parsed.negated,
          ignoreCase: ignoreCase,
          unicode: unicode,
        );
      }
      final codes = _codesOf(value, unicode: unicode);
      if (codes.length != 1) return null;
      final code = codes.single;
      return _ExtractedBranch(
        rawRanges: [(start: code, stop: code)],
        negated: false,
        ignoreCase: ignoreCase,
        unicode: unicode,
        orderedDiscreteChars: codes,
      );
    }

    return null;
  }

  List<_CharRange>? _builtinRanges(MethodInvocation invocation) {
    if (PetitParserTypeChecker.isTopLevelCall(invocation, 'digit')) {
      return _digitRanges;
    }
    if (PetitParserTypeChecker.isTopLevelCall(invocation, 'lowercase')) {
      return _lowercaseRanges;
    }
    if (PetitParserTypeChecker.isTopLevelCall(invocation, 'uppercase')) {
      return _uppercaseRanges;
    }
    if (PetitParserTypeChecker.isTopLevelCall(invocation, 'letter')) {
      return _letterRanges;
    }
    if (PetitParserTypeChecker.isTopLevelCall(invocation, 'word')) {
      return _wordRanges;
    }
    return null;
  }

  ({String call, String label})? _formatMergedParser({
    required List<_CharRange> ranges,
    required List<_ExtractedBranch> branches,
    required bool emitIgnoreCase,
    required bool unicode,
    required int maxCode,
    required bool preferNegated,
  }) {
    final namedArgs = _namedArgs(ignoreCase: emitIgnoreCase, unicode: unicode);

    // 1. Full range -> any().
    if (ranges.length == 1 &&
        ranges.single.start == 0 &&
        ranges.single.stop == maxCode) {
      final anyPrefix = _prefixDot('any');
      final anyArgs = unicode ? 'unicode: true' : '';
      return (call: '${anyPrefix}any($anyArgs)', label: 'any()');
    }

    // 2. Exact built-in shorthands.
    if (!unicode && !emitIgnoreCase) {
      final shorthand = _matchBuiltinShorthand(ranges);
      if (shorthand != null) {
        final prefixDot = _prefixDot(shorthand);
        return (call: '$prefixDot$shorthand()', label: '$shorthand()');
      }
    }

    // 3. Negated form when inputs were negated or range spans both ends.
    final spansBothEnds =
        ranges.first.start == 0 && ranges.last.stop == maxCode;
    if (!emitIgnoreCase && (preferNegated || spansBothEnds)) {
      final complement = _complementRanges(ranges, maxCode);
      if (complement.isNotEmpty && complement.length <= _maxPatternRanges) {
        if (complement.every((r) => r.stop - r.start < 2) &&
            _totalCodePoints(complement) <= _maxNoneOfCodePoints) {
          final codes = _expandToCodePoints(complement);
          final escaped = _escapeCodePoints(codes, unicode: unicode);
          final prefixDot = _prefixDot('noneOf');
          return (
            call: "${prefixDot}noneOf('$escaped'$namedArgs)",
            label: 'noneOf(...)',
          );
        }
        final rawBody = _formatPatternBody(complement, allowLeadingCaret: true);
        final verified = _parsePattern('^$rawBody', unicode: unicode);
        if (verified != null &&
            verified.negated &&
            _rangesEqual(_complementRanges(verified.ranges, maxCode), ranges)) {
          final escaped = _escapeString(rawBody, unicode: unicode);
          final prefixDot = _prefixDot('pattern');
          return (
            call: "${prefixDot}pattern('^$escaped'$namedArgs)",
            label: 'pattern(...)',
          );
        }
      }
      return null;
    }

    // 4. Single code point -> char(...).
    if (ranges.length == 1 && ranges.single.start == ranges.single.stop) {
      final escaped = _escapeCodePoints([
        ranges.single.start,
      ], unicode: unicode);
      final prefixDot = _prefixDot('char');
      return (
        call: "${prefixDot}char('$escaped'$namedArgs)",
        label: 'char(...)',
      );
    }

    // 5. Discrete characters (no range of length >= 3) -> anyOf(...).
    if (ranges.every((r) => r.stop - r.start < 2)) {
      if (_totalCodePoints(ranges) > _maxAnyOfCodePoints) return null;
      final List<int> codes;
      if (branches.every((b) => b.orderedDiscreteChars != null)) {
        final seen = <int>{};
        codes = <int>[
          for (final b in branches)
            for (final c in b.orderedDiscreteChars!)
              if (seen.add(c)) c,
        ];
      } else {
        codes = _expandToCodePoints(ranges);
      }
      final escaped = _escapeCodePoints(codes, unicode: unicode);
      final prefixDot = _prefixDot('anyOf');
      return (
        call: "${prefixDot}anyOf('$escaped'$namedArgs)",
        label: 'anyOf(...)',
      );
    }

    // 6. Pattern with ranges -> pattern(...).
    if (ranges.length > _maxPatternRanges) return null;
    final rawBody = _formatPatternBody(ranges, allowLeadingCaret: false);
    final verified = _parsePattern(rawBody, unicode: unicode);
    if (verified == null ||
        verified.negated ||
        !_rangesEqual(verified.ranges, ranges)) {
      return null;
    }
    final escaped = _escapeString(rawBody, unicode: unicode);
    final prefixDot = _prefixDot('pattern');
    return (
      call: "${prefixDot}pattern('$escaped'$namedArgs)",
      label: 'pattern(...)',
    );
  }

  String _prefixDot(String functionName) {
    final prefix = PetitParserTypeChecker.importPrefixFor(
      unitResult.libraryFragment,
      functionName,
    );
    return prefix == null ? '' : '$prefix.';
  }

  static String _namedArgs({required bool ignoreCase, required bool unicode}) {
    final buf = StringBuffer();
    if (ignoreCase) buf.write(', ignoreCase: true');
    if (unicode) buf.write(', unicode: true');
    return buf.toString();
  }

  static String? _matchBuiltinShorthand(List<_CharRange> ranges) {
    if (_rangesEqual(ranges, _wordRanges)) return 'word';
    if (_rangesEqual(ranges, _letterRanges)) return 'letter';
    if (_rangesEqual(ranges, _digitRanges)) return 'digit';
    if (_rangesEqual(ranges, _lowercaseRanges)) return 'lowercase';
    if (_rangesEqual(ranges, _uppercaseRanges)) return 'uppercase';
    return null;
  }

  static List<int> _codesOf(String value, {required bool unicode}) =>
      unicode ? value.runes.toList() : value.codeUnits;

  static _ParsedPattern? _parsePattern(String input, {required bool unicode}) {
    var body = input;
    var negated = false;
    if (body.startsWith('^')) {
      negated = true;
      body = body.substring(1);
    }
    final codes = _codesOf(body, unicode: unicode);
    final ranges = <_CharRange>[];
    var i = 0;
    while (i < codes.length) {
      if (i + 2 < codes.length && codes[i + 1] == _hyphenCode) {
        final start = codes[i];
        final stop = codes[i + 2];
        if (start > stop) return null;
        ranges.add((start: start, stop: stop));
        i += 3;
      } else {
        ranges.add((start: codes[i], stop: codes[i]));
        i += 1;
      }
    }
    return _ParsedPattern(ranges: _mergeRanges(ranges), negated: negated);
  }

  static List<_CharRange> _mergeRanges(List<_CharRange> ranges) {
    if (ranges.length <= 1) return List.of(ranges);
    final sorted = List.of(
      ranges,
    )..sort((a, b) => a.start != b.start ? a.start - b.start : a.stop - b.stop);
    final merged = <_CharRange>[sorted.first];
    for (var i = 1; i < sorted.length; i++) {
      final next = sorted[i];
      final last = merged.last;
      if (last.stop + 1 >= next.start) {
        merged[merged.length - 1] = (
          start: last.start,
          stop: math.max(last.stop, next.stop),
        );
      } else {
        merged.add(next);
      }
    }
    return merged;
  }

  static List<_CharRange> _complementRanges(
    List<_CharRange> ranges,
    int maxCode,
  ) {
    final result = <_CharRange>[];
    var cursor = 0;
    for (final range in ranges) {
      if (cursor < range.start) {
        result.add((start: cursor, stop: range.start - 1));
      }
      cursor = math.max(cursor, range.stop + 1);
    }
    if (cursor <= maxCode) {
      result.add((start: cursor, stop: maxCode));
    }
    return result;
  }

  static List<_CharRange>? _expandCaseRanges(
    List<_CharRange> ranges, {
    required bool unicode,
    required int maxCode,
  }) {
    if (ranges.length == 1 &&
        ranges.single.start == 0 &&
        ranges.single.stop == maxCode) {
      return ranges;
    }
    if (_totalCodePoints(ranges) > _maxCaseExpansionPoints) return null;
    final expanded = <_CharRange>[];
    for (final range in ranges) {
      expanded.add(range);
      for (var code = range.start; code <= range.stop; code++) {
        final ch = String.fromCharCode(code);
        final lower = ch.toLowerCase();
        if (lower != ch) {
          final lowerCodes = _codesOf(lower, unicode: unicode);
          if (lowerCodes.length == 1) {
            final c = lowerCodes.single;
            expanded.add((start: c, stop: c));
          }
        }
        final upper = ch.toUpperCase();
        if (upper != ch) {
          final upperCodes = _codesOf(upper, unicode: unicode);
          if (upperCodes.length == 1) {
            final c = upperCodes.single;
            expanded.add((start: c, stop: c));
          }
        }
      }
    }
    return _mergeRanges(expanded);
  }

  static bool _rangesEqual(List<_CharRange> a, List<_CharRange> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].start != b[i].start || a[i].stop != b[i].stop) return false;
    }
    return true;
  }

  static int _totalCodePoints(List<_CharRange> ranges) {
    var total = 0;
    for (final r in ranges) {
      total += r.stop - r.start + 1;
    }
    return total;
  }

  static List<int> _expandToCodePoints(List<_CharRange> ranges) => [
    for (final r in ranges)
      for (var code = r.start; code <= r.stop; code++) code,
  ];

  static String _formatPatternBody(
    List<_CharRange> ranges, {
    required bool allowLeadingCaret,
  }) {
    final multiRanges = <_CharRange>[];
    final singles = <int>[];
    var hasHyphen = false;

    void addPart(_CharRange range) {
      var start = range.start;
      var stop = range.stop;
      if (start == _hyphenCode) {
        hasHyphen = true;
        start += 1;
      }
      if (stop == _hyphenCode) {
        hasHyphen = true;
        stop -= 1;
      }
      if (start > stop) return;
      if (stop - start >= 2) {
        multiRanges.add((start: start, stop: stop));
      } else {
        for (var code = start; code <= stop; code++) {
          if (code == _hyphenCode) {
            hasHyphen = true;
          } else {
            singles.add(code);
          }
        }
      }
    }

    for (final range in ranges) {
      addPart(range);
    }

    if (!allowLeadingCaret) {
      if (multiRanges.isNotEmpty && multiRanges.first.start == _caretCode) {
        if (multiRanges.length > 1) {
          final first = multiRanges.removeAt(0);
          multiRanges.add(first);
        } else if (singles.any((c) => c != _caretCode)) {
          final idx = singles.indexWhere((c) => c != _caretCode);
          final anchor = singles.removeAt(idx);
          final buf = StringBuffer()..writeCharCode(anchor);
          for (final r in multiRanges) {
            buf
              ..writeCharCode(r.start)
              ..write('-')
              ..writeCharCode(r.stop);
          }
          for (final c in singles) {
            buf.writeCharCode(c);
          }
          if (hasHyphen) buf.write('-');
          return buf.toString();
        } else {
          // Only one multi-range and it starts with '^' -> split '^' to end.
          final only = multiRanges.removeAt(0);
          final restStart = only.start + 1;
          final restStop = only.stop;
          final buf = StringBuffer();
          if (restStop - restStart >= 2) {
            buf
              ..writeCharCode(restStart)
              ..write('-')
              ..writeCharCode(restStop);
          } else {
            for (var c = restStart; c <= restStop; c++) {
              buf.writeCharCode(c);
            }
          }
          for (final c in singles) {
            buf.writeCharCode(c);
          }
          buf.write('^');
          if (hasHyphen) buf.write('-');
          return buf.toString();
        }
      } else if (multiRanges.isEmpty &&
          singles.isNotEmpty &&
          singles.first == _caretCode &&
          singles.length > 1) {
        final first = singles.removeAt(0);
        singles.add(first);
      }
    }

    final buf = StringBuffer();
    for (final r in multiRanges) {
      buf
        ..writeCharCode(r.start)
        ..write('-')
        ..writeCharCode(r.stop);
    }
    for (final c in singles) {
      buf.writeCharCode(c);
    }
    if (hasHyphen) buf.write('-');
    return buf.toString();
  }

  static String _escapeString(String value, {required bool unicode}) =>
      _escapeCodePoints(_codesOf(value, unicode: unicode), unicode: unicode);

  static String _escapeCodePoints(
    List<int> codePoints, {
    required bool unicode,
  }) {
    final buf = StringBuffer();
    for (final code in codePoints) {
      switch (code) {
        case 0x5C:
          buf.write(r'\\');
        case 0x27:
          buf.write(r"\'");
        case 0x24:
          buf.write(r'\$');
        case 0x0A:
          buf.write(r'\n');
        case 0x0D:
          buf.write(r'\r');
        case 0x09:
          buf.write(r'\t');
        default:
          if (code < 0x20 || code == 0x7F) {
            buf
              ..write(r'\x')
              ..write(code.toRadixString(16).padLeft(2, '0'));
          } else if ((code >= 0x80 && code <= 0x9F) ||
              (!unicode && code >= 0xD800 && code <= 0xDFFF)) {
            buf
              ..write(r'\u')
              ..write(code.toRadixString(16).padLeft(4, '0'));
          } else {
            buf.writeCharCode(code);
          }
      }
    }
    return buf.toString();
  }
}
