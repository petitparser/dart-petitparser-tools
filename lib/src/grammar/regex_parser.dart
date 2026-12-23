import 'package:petitparser/petitparser.dart';

import 'char_class_utils.dart';
import 'grammar_model.dart';

/// PetitParser `GrammarDefinition` for JavaScript regular expression patterns.
///
/// Exposed publicly so tooling and tests can verify
/// `linter(JsRegexGrammarDefinition().build())`.
final class JsRegexGrammarDefinition extends GrammarDefinition {
  @override
  Parser<Object?> start() => ref0(alternation).end();

  Parser<Object?> alternation() =>
      ref0(sequence).plusSeparated(char('|')).map((sep) {
        final items = sep.elements.cast<_RxNode>().toList(growable: false);
        return items.length == 1 ? items.first : _RxAlt(items);
      });

  Parser<Object?> sequence() => ref0(quantified).star().map(_RxSeq.new);

  Parser<Object?> quantified() =>
      (ref0(atom), ref0(quantifier).optional()).toSequenceParser().map((pair) {
        final (node, quant) = pair;
        if (quant == null) return node;
        final q = quant as _RxQuant;
        return _RxRepeat(node as _RxNode, min: q.min, max: q.max, lazy: q.lazy);
      });

  Parser<Object?> quantifier() => [
    ref0(braceQuantifier),
    (anyOf('*+?'), char('?').optional()).toSequenceParser().map((pair) {
      final (op, lazyTok) = pair;
      final lazy = lazyTok != null;
      return switch (op) {
        '*' => _RxQuant(0, null, lazy),
        '+' => _RxQuant(1, null, lazy),
        _ => _RxQuant(0, 1, lazy),
      };
    }),
  ].toChoiceParser();

  Parser<Object?> braceQuantifier() =>
      [
        char('{'),
        digit().plusString(),
        (char(','), digit().starString()).toSequenceParser().optional(),
        char('}'),
        char('?').optional(),
      ].toSequenceParser().map((parts) {
        final min = int.parse(parts[1]! as String);
        final tail = parts[2] as (String, String)?;
        final max = tail == null
            ? min
            : (tail.$2.isEmpty ? null : int.parse(tail.$2));
        return _RxQuant(min, max, parts[4] != null);
      });

  Parser<Object?> atom() => [
    ref0(group),
    ref0(charClass),
    ref0(dot),
    ref0(anchor),
    ref0(escapeAtom),
    ref0(literalChar),
  ].toChoiceParser();

  Parser<Object?> dot() => char('.').map((_) => const _RxDot());

  Parser<Object?> anchor() => anyOf(r'^$').map(_RxAnchor.new);

  Parser<Object?> group() => [
    ref0(lookbehindPositive),
    ref0(lookbehindNegative),
    ref0(lookaheadPositive),
    ref0(lookaheadNegative),
    ref0(nonCapturingGroup),
    ref0(namedGroup),
    ref0(capturingGroup),
  ].toChoiceParser();

  Parser<Object?> lookbehindPositive() => [
    string('(?<='),
    ref0(alternation),
    char(')'),
  ].toSequenceParser().pick(1).map((_) => const _RxLookbehind());

  Parser<Object?> lookbehindNegative() => [
    string('(?<!'),
    ref0(alternation),
    char(')'),
  ].toSequenceParser().pick(1).map((_) => const _RxLookbehind());

  Parser<Object?> lookaheadPositive() => [
    string('(?='),
    ref0(alternation),
    char(')'),
  ].toSequenceParser().pick(1).map((e) => _RxLookahead(e as _RxNode, true));

  Parser<Object?> lookaheadNegative() => [
    string('(?!'),
    ref0(alternation),
    char(')'),
  ].toSequenceParser().pick(1).map((e) => _RxLookahead(e as _RxNode, false));

  Parser<Object?> nonCapturingGroup() =>
      [string('(?:'), ref0(alternation), char(')')].toSequenceParser().pick(1);

  Parser<Object?> namedGroup() => [
    string('(?<'),
    pattern('^>').plusString(),
    char('>'),
    ref0(alternation),
    char(')'),
  ].toSequenceParser().pick(3);

  Parser<Object?> capturingGroup() =>
      [char('('), ref0(alternation), char(')')].toSequenceParser().pick(1);

  Parser<Object?> charClass() =>
      [
        char('['),
        char('^').optional(),
        ref0(charClassItem).star(),
        char(']'),
      ].toSequenceParser().map(
        (parts) => _RxCharClass(
          negated: parts[1] != null,
          items: (parts[2]! as List).cast<_RxClassItem>(),
        ),
      );

  Parser<Object?> charClassItem() => [
    ref0(classRange),
    ref0(classEscape),
    ref0(classLiteral),
  ].toChoiceParser();

  Parser<Object?> classRange() =>
      [ref0(classAtomCode), char('-'), ref0(classAtomCode)]
          .toSequenceParser()
          .map((parts) => _RxClassRange(parts[0]! as int, parts[2]! as int));

  Parser<Object?> classEscape() =>
      (char(r'\'), ref0(classEscapeBody)).toSequenceParser().map((p) => p.$2);

  Parser<Object?> classEscapeBody() => [
    ref0(propertyEscape),
    ref0(hexEscape),
    ref0(unicodeEscape),
    any().map(_escapeOrShorthand),
  ].toChoiceParser();

  Parser<Object?> classAtomCode() => [
    (char(r'\'), ref0(classCodeEscape)).toSequenceParser().map((p) => p.$2),
    pattern('^]\\').map((s) => s.runes.first),
  ].toChoiceParser();

  Parser<Object?> classCodeEscape() => [
    ref0(hexEscapeCode),
    ref0(unicodeEscapeCode),
    any().map((s) => _simpleEscapeCode(s.codeUnitAt(0))),
  ].toChoiceParser();

  Parser<Object?> classLiteral() =>
      pattern('^]').map((s) => _RxClassCode(s.runes.first));

  Parser<Object?> escapeAtom() =>
      (char(r'\'), ref0(escapeAtomBody)).toSequenceParser().map((p) => p.$2);

  Parser<Object?> escapeAtomBody() => [
    ref0(atomPropertyEscape),
    ref0(hexEscapeAtom),
    ref0(unicodeEscapeAtom),
    any().map(_atomEscapeNode),
  ].toChoiceParser();

  Parser<Object?> propertyEscape() =>
      [
        anyOf('pP'),
        char('{'),
        pattern('^}').starString(),
        char('}'),
      ].toSequenceParser().map(
        (parts) =>
            _RxClassProperty(negated: parts[0] == 'P', property: parts[2]),
      );

  Parser<Object?> atomPropertyEscape() =>
      ref0(propertyEscape).map((e) => _RxPropertyAtom(e as _RxClassProperty));

  Parser<Object?> hexEscapeCode() => (
    char('x'),
    pattern('0-9A-Fa-f').timesString(2),
  ).toSequenceParser().map((p) => int.parse(p.$2, radix: 16));

  Parser<Object?> hexEscape() =>
      ref0(hexEscapeCode).map((c) => _RxClassCode(c as int));

  Parser<Object?> hexEscapeAtom() =>
      ref0(hexEscapeCode).map((c) => _RxCode(c as int));

  Parser<Object?> unicodeEscapeCode() => [
    [
      string('u{'),
      pattern('0-9A-Fa-f').plusString(),
      char('}'),
    ].toSequenceParser().pick(1),
    (
      char('u'),
      pattern('0-9A-Fa-f').timesString(4),
    ).toSequenceParser().map((p) => p.$2),
  ].toChoiceParser().map((hex) => int.parse(hex, radix: 16));

  Parser<Object?> unicodeEscape() =>
      ref0(unicodeEscapeCode).map((c) => _RxClassCode(c as int));

  Parser<Object?> unicodeEscapeAtom() =>
      ref0(unicodeEscapeCode).map((c) => _RxCode(c as int));

  Parser<Object?> literalChar() =>
      pattern('^|()[\\.*+?{}^\$').map((s) => _RxCode(s.runes.first));
}

final class _RxQuant {
  const _RxQuant(this.min, this.max, this.lazy);
  final int min;
  final int? max;
  final bool lazy;
}

sealed class _RxNode {
  const _RxNode();
}

final class _RxAlt extends _RxNode {
  const _RxAlt(this.alts);
  final List<_RxNode> alts;
}

final class _RxSeq extends _RxNode {
  const _RxSeq(this.items);
  final List<Object?> items;
}

final class _RxRepeat extends _RxNode {
  const _RxRepeat(
    this.child, {
    required this.min,
    required this.max,
    required this.lazy,
  });
  final _RxNode child;
  final int min;
  final int? max;
  final bool lazy;
}

final class _RxDot extends _RxNode {
  const _RxDot();
}

final class _RxAnchor extends _RxNode {
  const _RxAnchor(this.symbol);
  final String symbol;
}

final class _RxLookahead extends _RxNode {
  const _RxLookahead(this.child, this.positive);
  final _RxNode child;
  final bool positive;
}

final class _RxLookbehind extends _RxNode {
  const _RxLookbehind();
}

final class _RxCode extends _RxNode {
  const _RxCode(this.codePoint);
  final int codePoint;
}

final class _RxShorthand extends _RxNode {
  const _RxShorthand(this.kind);
  final String kind;
}

final class _RxBackref extends _RxNode {
  const _RxBackref(this.digit);
  final String digit;
}

final class _RxPropertyAtom extends _RxNode {
  const _RxPropertyAtom(this.prop);
  final _RxClassProperty prop;
}

final class _RxCharClass extends _RxNode {
  const _RxCharClass({required this.negated, required this.items});
  final bool negated;
  final List<_RxClassItem> items;
}

sealed class _RxClassItem {
  const _RxClassItem();
}

final class _RxClassCode extends _RxClassItem {
  const _RxClassCode(this.codePoint);
  final int codePoint;
}

final class _RxClassRange extends _RxClassItem {
  const _RxClassRange(this.start, this.end);
  final int start;
  final int end;
}

final class _RxClassShorthand extends _RxClassItem {
  const _RxClassShorthand(this.kind);
  final String kind;
}

final class _RxClassProperty extends _RxClassItem {
  const _RxClassProperty({required this.negated, required this.property});
  final bool negated;
  final String property;
}

int _simpleEscapeCode(int esc) => switch (esc) {
  0x6E => 0x0A,
  0x72 => 0x0D,
  0x74 => 0x09,
  0x62 => 0x08,
  0x66 => 0x0C,
  0x76 => 0x0B,
  0x30 => 0x00,
  _ => esc,
};

_RxClassItem _escapeOrShorthand(String ch) {
  if (const {'d', 'D', 'w', 'W', 's', 'S'}.contains(ch)) {
    return _RxClassShorthand(ch);
  }
  return _RxClassCode(_simpleEscapeCode(ch.codeUnitAt(0)));
}

_RxNode _atomEscapeNode(String ch) {
  if (const {'d', 'D', 'w', 'W', 's', 'S', 'b', 'B'}.contains(ch)) {
    return _RxShorthand(ch);
  }
  final code = ch.codeUnitAt(0);
  if (code >= 0x31 && code <= 0x39) return _RxBackref(ch);
  return _RxCode(_simpleEscapeCode(code));
}

final Parser<Object?> _jsRegexParser = JsRegexGrammarDefinition().build();

/// Translates a JavaScript regular expression pattern [source] with optional
/// [flags] (`i`, `s`, `u`, `m`) into a [GrammarExpr].
///
/// Uses [JsRegexGrammarDefinition] (PetitParser) and [CodePointSet] to
/// guarantee duplicate-free, `PatternValidator`-clean `pattern(...)` output,
/// properly expands `\d`/`\D`/`\w`/`\W`/`\s`/`\S` inside character classes,
/// respects `/s` (`dotAll`) for `.`, and emits warnings on unsupported features
/// (anchors, lookbehind, backreferences, `\p{...}`).
GrammarExpr parseJsRegex(
  String source, {
  String flags = '',
  String? ruleName,
  List<GrammarDiagnostic>? diagnostics,
}) {
  if (source.isEmpty) return const BuiltinCharExpr(BuiltinChar.epsilon);
  final result = _jsRegexParser.parse(source);
  if (result is Failure) {
    diagnostics?.add(
      GrammarDiagnostic(
        severity: GrammarDiagnosticSeverity.warning,
        ruleName: ruleName,
        message: 'Failed to parse regex "/$source/$flags": ${result.message}',
      ),
    );
    return FailureExpr('Invalid regex: $source');
  }
  final lower = _RxLowerer(
    ignoreCase: flags.contains('i'),
    dotAll: flags.contains('s'),
    unicode: flags.contains('u'),
    ruleName: ruleName,
    diagnostics: diagnostics,
  );
  return lower.lower(result.value as _RxNode);
}

final class _RxLowerer {
  _RxLowerer({
    required this.ignoreCase,
    required this.dotAll,
    required this.unicode,
    this.ruleName,
    this.diagnostics,
  });

  final bool ignoreCase;
  final bool dotAll;
  final bool unicode;
  final String? ruleName;
  final List<GrammarDiagnostic>? diagnostics;

  void _warn(String message) {
    diagnostics?.add(
      GrammarDiagnostic(
        severity: GrammarDiagnosticSeverity.warning,
        ruleName: ruleName,
        message: message,
      ),
    );
  }

  GrammarExpr lower(_RxNode node) {
    switch (node) {
      case _RxAlt(:final alts):
        return ChoiceExpr([for (final a in alts) lower(a)]);
      case _RxSeq(:final items):
        final lowered = [for (final i in items) lower(i as _RxNode)];
        for (var i = 0; i < lowered.length; i++) {
          final item = lowered[i];
          if (item is RepeatExpr &&
              item.mode == RepeatMode.lazy &&
              item.limit == null) {
            if (i + 1 < lowered.length) {
              lowered[i] = RepeatExpr(
                item.child,
                min: item.min,
                max: item.max,
                mode: item.mode,
                limit: lowered[i + 1],
                asString: item.asString,
              );
            } else {
              _warn(
                'Lazy regex quantifier has no following sibling limit and will '
                'fall back to endOfInput().',
              );
            }
          }
        }
        if (lowered.isEmpty) return const BuiltinCharExpr(BuiltinChar.epsilon);
        if (lowered.length == 1) return lowered.first;
        return SequenceExpr(lowered);
      case _RxRepeat(:final child, :final min, :final max, :final lazy):
        final inner = lower(child);
        if (min == 0 && max == 0) {
          return const BuiltinCharExpr(BuiltinChar.epsilon);
        }
        if (min == 0 && max == 1 && !lazy) return OptionalExpr(inner);
        if (min == 1 && max == 1) return inner;
        return RepeatExpr(
          inner,
          min: min,
          max: max,
          mode: lazy ? RepeatMode.lazy : RepeatMode.possessive,
        );
      case _RxDot():
        return dotAll
            ? const BuiltinCharExpr(BuiltinChar.any)
            : const CharClassExpr('^\r\n\u2028\u2029');
      case _RxAnchor(:final symbol):
        _warn(
          'Regex anchor "$symbol" is not directly supported in PetitParser '
          'expressions and was treated as epsilon.',
        );
        return const BuiltinCharExpr(BuiltinChar.epsilon);
      case _RxLookahead(:final child, :final positive):
        return LookaheadExpr(lower(child), positive: positive);
      case _RxLookbehind():
        _warn('Regex lookbehind assertion is not supported in PetitParser.');
        return const BuiltinCharExpr(BuiltinChar.epsilon);
      case _RxCode(:final codePoint):
        return _codePointExpr(codePoint);
      case _RxShorthand(:final kind):
        return switch (kind) {
          'd' => CodePointSet.asciiDigits().toGrammarExpr(),
          'D' =>
            CodePointSet.asciiDigits()
                .complement(unicode: unicode)
                .toGrammarExpr(negatedHint: true),
          'w' => CodePointSet.asciiWord().toGrammarExpr(),
          'W' =>
            CodePointSet.asciiWord()
                .complement(unicode: unicode)
                .toGrammarExpr(negatedHint: true),
          's' => CodePointSet.jsWhitespace().toGrammarExpr(),
          'S' =>
            CodePointSet.jsWhitespace()
                .complement(unicode: unicode)
                .toGrammarExpr(negatedHint: true),
          _ => () {
            _warn('Regex word boundary "\\$kind" is not supported.');
            return const BuiltinCharExpr(BuiltinChar.epsilon);
          }(),
        };
      case _RxBackref(:final digit):
        _warn('Regex backreference "\\$digit" is not supported.');
        return const FailureExpr('Unsupported regex backreference');
      case _RxPropertyAtom(:final prop):
        _warn(
          'Regex Unicode property escape '
          '"\\${prop.negated ? 'P' : 'p'}{${prop.property}}" is not supported '
          'natively by PetitParser.',
        );
        return const BuiltinCharExpr(BuiltinChar.any);
      case _RxCharClass(:final negated, :final items):
        final set = CodePointSet();
        for (final item in items) {
          switch (item) {
            case _RxClassCode(:final codePoint):
              set.add(codePoint);
            case _RxClassRange(:final start, :final end):
              set.addRange(start, end);
            case _RxClassShorthand(:final kind):
              set.unionWith(switch (kind) {
                'd' => CodePointSet.asciiDigits(),
                'D' => CodePointSet.asciiDigits().complement(unicode: unicode),
                'w' => CodePointSet.asciiWord(),
                'W' => CodePointSet.asciiWord().complement(unicode: unicode),
                's' => CodePointSet.jsWhitespace(),
                _ => CodePointSet.jsWhitespace().complement(unicode: unicode),
              });
            case _RxClassProperty(:final negated, :final property):
              _warn(
                'Regex Unicode property escape '
                '"\\${negated ? 'P' : 'p'}{$property}" is not supported '
                'natively by PetitParser.',
              );
          }
        }
        if (ignoreCase) set.caseFoldAscii();
        final effective = negated ? set.complement(unicode: unicode) : set;
        return effective.toGrammarExpr(negatedHint: negated);
    }
  }

  GrammarExpr _codePointExpr(int cp) {
    if (cp <= maxBmpCodeUnit) {
      return StringLiteralExpr(
        String.fromCharCode(cp),
        caseInsensitive: ignoreCase,
      );
    }
    return buildUnicodeRangeExpr(cp, cp);
  }
}
