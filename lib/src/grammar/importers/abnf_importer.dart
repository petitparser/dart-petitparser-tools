import 'package:petitparser/petitparser.dart';

import '../char_class_utils.dart';
import '../grammar_model.dart';
import '../left_recursion.dart';
import 'grammar_importer.dart';

final class _OptionNode {
  const _OptionNode(this.inner);
  final Object? inner;
}

final class _ProseNode {
  const _ProseNode(this.text);
  final String text;
}

final class _AbnfRuleNode {
  const _AbnfRuleNode(this.name, this.op, this.body);
  final String name;
  final String op;
  final Object? body;
}

final class _AbnfNumRange {
  const _AbnfNumRange(this.endDigits);
  final String endDigits;
}

final class _AbnfNumConcat {
  const _AbnfNumConcat(this.parts);
  final List<String> parts;
}

/// PetitParser `GrammarDefinition` for RFC 5234 and RFC 7405 ABNF.
///
/// Exposed publicly so tooling and tests can verify `linter(AbnfGrammarDefinition().build())`.
final class AbnfGrammarDefinition extends GrammarDefinition {
  @override
  Parser<Object?> start() => ref0(rulelist).end();

  Parser<Object?> rulelist() =>
      [ref0(rule), seq2(ref0(cWsp).star(), ref0(cNl))].toChoiceParser().plus();

  Parser<Object?> rule() => seq4(
    ref0(rulename),
    ref0(definedAs),
    ref0(elements),
    ref0(cNl),
  ).map4((name, op, body, _) => _AbnfRuleNode(name, op, body));

  Parser<String> rulename() => seq2(
    ref0(alpha),
    [ref0(alpha), ref0(digitChar), char('-')].toChoiceParser().star(),
  ).flatten(message: 'rule name expected');

  Parser<String> definedAs() => [
    string('=/'),
    char('='),
  ].toChoiceParser().skip(before: ref0(cWsp).star(), after: ref0(cWsp).star());

  Parser<Object?> elements() =>
      ref0(alternation).skip(after: ref0(cWsp).star());

  Parser<Object?> cWsp() =>
      [seq2(ref0(cNl), ref0(wsp)), ref0(wsp)].toChoiceParser();

  Parser<Object?> cNl() => [ref0(comment), ref0(crlf)].toChoiceParser();

  Parser<Object?> comment() => seq3(
    char(';'),
    [ref0(wsp), ref0(vchar)].toChoiceParser().star(),
    ref0(crlf),
  );

  Parser<Object?> alternation() => ref0(concatenation).plusSeparated(
    char('/').skip(before: ref0(cWsp).star(), after: ref0(cWsp).star()),
  );

  Parser<Object?> concatenation() =>
      ref0(repetition).plusSeparated(ref0(cWsp).plus());

  Parser<Object?> repetition() => seq2(ref0(repeat).optional(), ref0(element));

  Parser<Object?> repeat() => [
    seq3(
      digit().starString(),
      char('*'),
      digit().starString(),
    ).map3((min, _, max) => (min, max)),
    digit().plusString(),
  ].toChoiceParser();

  Parser<Object?> element() => [
    ref0(rulename),
    ref0(group),
    ref0(option),
    ref0(charVal),
    ref0(numVal),
    ref0(proseVal),
  ].toChoiceParser();

  Parser<Object?> group() => ref0(alternation).skip(
    before: seq2(char('('), ref0(cWsp).star()),
    after: seq2(ref0(cWsp).star(), char(')')),
  );

  Parser<Object?> option() => ref0(alternation)
      .skip(
        before: seq2(char('['), ref0(cWsp).star()),
        after: seq2(ref0(cWsp).star(), char(']')),
      )
      .map(_OptionNode.new);

  Parser<Object?> charVal() =>
      [ref0(caseSensitiveString), ref0(caseInsensitiveString)].toChoiceParser();

  Parser<Object?> caseInsensitiveString() =>
      seq2(string('%i', ignoreCase: true).optional(), ref0(quotedString));

  Parser<Object?> caseSensitiveString() =>
      seq2(string('%s', ignoreCase: true), ref0(quotedString));

  Parser<String> quotedString() =>
      pattern('^\r\n"').starString().skip(before: char('"'), after: char('"'));

  Parser<Object?> numVal() => [
    ref0(binVal),
    ref0(decVal),
    ref0(hexVal),
  ].toChoiceParser().skip(before: char('%'));

  Parser<Object?> _radixVal(String prefix, Parser<String> digits) => seq3(
    char(prefix, ignoreCase: true),
    digits,
    [
      seq2(char('.'), digits).map2((_, d) => d).plus().map(_AbnfNumConcat.new),
      seq2(char('-'), digits).map2((_, d) => _AbnfNumRange(d)),
    ].toChoiceParser().optional(),
  );

  Parser<Object?> binVal() => ref2(_radixVal, 'b', ref0(binDigits));

  Parser<Object?> decVal() => ref2(_radixVal, 'd', ref0(decDigits));

  Parser<Object?> hexVal() => ref2(_radixVal, 'x', ref0(hexDigits));

  Parser<String> binDigits() => pattern('01').plusString();
  Parser<String> decDigits() => pattern('0-9').plusString();
  Parser<String> hexDigits() => pattern('0-9A-Fa-f').plusString();

  Parser<Object?> proseVal() =>
      pattern('^\r\n>')
          .starString()
          .skip(before: char('<'), after: char('>'))
          .map(_ProseNode.new);

  Parser<String> alpha() => pattern('A-Za-z');
  Parser<String> digitChar() => pattern('0-9');
  Parser<String> wsp() => pattern(' \t');
  Parser<String> vchar() => pattern('\x21-\x7E');
  Parser<String> crlf() => string('\r\n');
}

/// Imports a single RFC 5234 / RFC 7405 ABNF source into a [GrammarModel].
GrammarModel importAbnfGrammar(
  String source, {
  String? name,
  GrammarImportOptions options = const GrammarImportOptions(),
}) => importAbnfGrammars([
  GrammarImportSource(content: source, name: name),
], options: options);

/// Imports one or more RFC 5234 / RFC 7405 ABNF sources into a [GrammarModel].
GrammarModel importAbnfGrammars(
  List<GrammarImportSource> sources, {
  GrammarImportOptions options = const GrammarImportOptions(),
}) {
  if (sources.isEmpty) {
    throw ArgumentError('At least one ABNF source is required.');
  }
  final combined = sources.map((s) => s.content).join('\n\n');
  final normalized = _normalizeAbnf(combined);
  final diagnostics = <GrammarDiagnostic>[];
  final result = _abnfParser.parse(normalized);

  if (result is Failure) {
    final loc = normalized.locationAt(result.position);
    return GrammarModel(
      name: options.name ?? sources.first.name ?? 'AbnfGrammar',
      startRule: options.startRule ?? 'start',
      rules: const [],
      diagnostics: [
        GrammarDiagnostic(
          severity: GrammarDiagnosticSeverity.error,
          message:
              'ABNF parse error at line ${loc.line}, column ${loc.column}: '
              '${result.message}',
        ),
      ],
    );
  }

  final rawList = result.value as List<Object?>;
  final canonicalNames = <String, String>{};
  final ruleAlts = <String, List<GrammarExpr>>{};
  final ruleOrder = <String>[];

  for (final entry in rawList) {
    if (entry is _AbnfRuleNode) {
      canonicalNames.putIfAbsent(entry.name.toLowerCase(), () => entry.name);
    }
  }

  late GrammarExpr Function(Object? node, String ruleName) buildAlternation;

  GrammarExpr buildElement(Object? node, String ruleName) {
    if (node is _OptionNode) {
      return OptionalExpr(buildAlternation(node.inner, ruleName));
    }
    if (node is _ProseNode) {
      diagnostics.add(
        GrammarDiagnostic(
          severity: GrammarDiagnosticSeverity.warning,
          ruleName: ruleName,
          message:
              'ABNF prose value "<${node.text}>" cannot be translated '
              'automatically and was emitted as failure().',
        ),
      );
      return FailureExpr('ABNF prose: ${node.text}');
    }
    if (node is String) {
      return RefExpr(canonicalNames[node.toLowerCase()] ?? node);
    }
    if (node is SeparatedList) {
      return buildAlternation(node, ruleName);
    }
    if (node case (final String? prefix, final String value)) {
      final caseSensitive = prefix?.toLowerCase() == '%s';
      if (value.isEmpty) return const BuiltinCharExpr(BuiltinChar.epsilon);
      return StringLiteralExpr(value, caseInsensitive: !caseSensitive);
    }
    if (node case (
      final String base,
      final String firstDigits,
      final Object? tail,
    )) {
      final radix = switch (base.toLowerCase()) {
        'b' => 2,
        'd' => 10,
        _ => 16,
      };
      final firstCode = int.parse(firstDigits, radix: radix);
      if (tail == null) {
        return firstCode <= maxBmpCodeUnit
            ? StringLiteralExpr(String.fromCharCode(firstCode))
            : buildUnicodeRangeExpr(firstCode, firstCode);
      }
      if (tail is _AbnfNumRange) {
        final endCode = int.parse(tail.endDigits, radix: radix);
        return buildUnicodeRangeExpr(firstCode, endCode);
      }
      if (tail is _AbnfNumConcat) {
        final codes = <int>[
          firstCode,
          for (final part in tail.parts) int.parse(part, radix: radix),
        ];
        return StringLiteralExpr(String.fromCharCodes(codes));
      }
    }
    return const BuiltinCharExpr(BuiltinChar.epsilon);
  }

  GrammarExpr buildRepetition(Object? node, String ruleName) {
    if (node is! (Object?, Object?)) {
      return const BuiltinCharExpr(BuiltinChar.epsilon);
    }
    final (rep, rawElem) = node;
    final elem = buildElement(rawElem, ruleName);
    if (rep == null) return elem;
    if (rep is String) {
      final count = int.parse(rep);
      if (count == 0) return const BuiltinCharExpr(BuiltinChar.epsilon);
      if (count == 1) return elem;
      return RepeatExpr(elem, min: count, max: count);
    }
    if (rep case (final String minStr, final String maxStr)) {
      final min = minStr.isEmpty ? 0 : int.parse(minStr);
      final max = maxStr.isEmpty ? null : int.parse(maxStr);
      if (min == 0 && max == 0) {
        return const BuiltinCharExpr(BuiltinChar.epsilon);
      }
      if (min == 0 && max == 1) return OptionalExpr(elem);
      if (min == 1 && max == 1) return elem;
      return RepeatExpr(elem, min: min, max: max);
    }
    return elem;
  }

  GrammarExpr buildConcatenation(Object? node, String ruleName) {
    final elems = node is SeparatedList ? node.elements : [node];
    if (elems.length == 1) return buildRepetition(elems.first, ruleName);
    return SequenceExpr([for (final e in elems) buildRepetition(e, ruleName)]);
  }

  buildAlternation = (Object? node, String ruleName) {
    final elems = node is SeparatedList ? node.elements : [node];
    if (elems.length == 1) return buildConcatenation(elems.first, ruleName);
    return ChoiceExpr([for (final e in elems) buildConcatenation(e, ruleName)]);
  };

  for (final entry in rawList) {
    if (entry is! _AbnfRuleNode) continue;
    final canonical = canonicalNames[entry.name.toLowerCase()]!;
    final expr = buildAlternation(entry.body, canonical);
    if (entry.op == '=/' && ruleAlts.containsKey(canonical)) {
      final existing = ruleAlts[canonical]!;
      if (expr is ChoiceExpr) {
        existing.addAll(expr.children);
      } else {
        existing.add(expr);
      }
    } else {
      if (!ruleOrder.contains(canonical)) ruleOrder.add(canonical);
      if (entry.op == '=') {
        ruleAlts[canonical] = expr is ChoiceExpr ? [...expr.children] : [expr];
      } else {
        ruleAlts.putIfAbsent(canonical, () => []).add(expr);
      }
    }
  }

  final rules = <GrammarRule>[
    for (final name in ruleOrder)
      GrammarRule(
        name: name,
        body: ruleAlts[name]!.length == 1
            ? ruleAlts[name]!.first
            : ChoiceExpr(ruleAlts[name]!),
        role: GrammarRuleRole.parser,
      ),
  ];

  // Transitively inject referenced RFC 5234 Appendix B.1 Core Rules.
  if (options.injectAbnfCoreRules) {
    final definedLower = {for (final r in rules) r.name.toLowerCase()};
    final queue = <String>[];
    void scanExpr(GrammarExpr e) {
      transformExpr(e, (node) {
        if (node is RefExpr) {
          final lower = node.name.toLowerCase();
          if (!definedLower.contains(lower) &&
              _abnfCoreRules.containsKey(lower)) {
            definedLower.add(lower);
            queue.add(lower);
          }
        }
        return node;
      });
    }

    for (final rule in rules) {
      scanExpr(rule.body);
    }
    while (queue.isNotEmpty) {
      final lower = queue.removeAt(0);
      final core = _abnfCoreRules[lower]!;
      rules.add(core);
      scanExpr(core.body);
    }

    final coreCanonical = {
      for (final core in _abnfCoreRules.values)
        core.name.toLowerCase(): core.name,
    };
    for (var i = 0; i < rules.length; i++) {
      final rule = rules[i];
      rules[i] = rule.copyWith(
        body: transformExpr(rule.body, (node) {
          if (node is RefExpr &&
              !canonicalNames.containsKey(node.name.toLowerCase()) &&
              coreCanonical.containsKey(node.name.toLowerCase())) {
            return RefExpr(coreCanonical[node.name.toLowerCase()]!);
          }
          return node;
        }),
      );
    }
  }

  var model = GrammarModel(
    name: options.name ?? sources.first.name ?? 'AbnfGrammar',
    startRule:
        options.startRule ?? (rules.isNotEmpty ? rules.first.name : 'start'),
    rules: rules,
    diagnostics: diagnostics,
  );
  if (options.eliminateLeftRecursion) {
    model = eliminateDirectLeftRecursion(model);
  }
  return model;
}

/// Normalizes line endings to CRLF, strips common leading indentation, and
/// ensures a trailing CRLF.
String _normalizeAbnf(String raw) {
  final lf = raw.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  final lines = lf.split('\n');
  int? minIndent;
  for (final line in lines) {
    if (line.trim().isEmpty) continue;
    var indent = 0;
    while (indent < line.length &&
        (line.codeUnitAt(indent) == 0x20 || line.codeUnitAt(indent) == 0x09)) {
      indent++;
    }
    if (minIndent == null || indent < minIndent) minIndent = indent;
  }
  final dedented = minIndent == null || minIndent == 0
      ? lines
      : [
          for (final line in lines)
            line.length >= minIndent
                ? line.substring(minIndent)
                : line.trimLeft(),
        ];
  final joined = dedented.join('\r\n');
  return joined.endsWith('\r\n') ? joined : '$joined\r\n';
}

final _abnfParser = AbnfGrammarDefinition().build();

/// RFC 5234 Appendix B.1 Core Rules (normalized via [CodePointSet]).
final Map<String, GrammarRule> _abnfCoreRules = {
  'alpha': GrammarRule(
    name: 'ALPHA',
    body: CodePointSet.fromPattern('A-Za-z').toGrammarExpr(),
    role: GrammarRuleRole.lexer,
  ),
  'bit': GrammarRule(
    name: 'BIT',
    body: const CharClassExpr('01'),
    role: GrammarRuleRole.lexer,
  ),
  'char': GrammarRule(
    name: 'CHAR',
    body: const CharClassExpr('\x01-\x7F'),
    role: GrammarRuleRole.lexer,
  ),
  'cr': GrammarRule(
    name: 'CR',
    body: const StringLiteralExpr('\r'),
    role: GrammarRuleRole.lexer,
  ),
  'crlf': GrammarRule(
    name: 'CRLF',
    body: SequenceExpr([RefExpr('CR'), RefExpr('LF')]),
    role: GrammarRuleRole.lexer,
  ),
  'ctl': GrammarRule(
    name: 'CTL',
    body:
        (CodePointSet()
              ..addRange(0x00, 0x1F)
              ..add(0x7F))
            .toGrammarExpr(),
    role: GrammarRuleRole.lexer,
  ),
  'digit': GrammarRule(
    name: 'DIGIT',
    body: const CharClassExpr('0-9'),
    role: GrammarRuleRole.lexer,
  ),
  'dquote': GrammarRule(
    name: 'DQUOTE',
    body: const StringLiteralExpr('"'),
    role: GrammarRuleRole.lexer,
  ),
  'hexdig': GrammarRule(
    name: 'HEXDIG',
    body:
        (CodePointSet()
              ..addRange(0x30, 0x39)
              ..addRange(0x41, 0x46)
              ..addRange(0x61, 0x66))
            .toGrammarExpr(),
    role: GrammarRuleRole.lexer,
  ),
  'htab': GrammarRule(
    name: 'HTAB',
    body: const StringLiteralExpr('\t'),
    role: GrammarRuleRole.lexer,
  ),
  'lf': GrammarRule(
    name: 'LF',
    body: const StringLiteralExpr('\n'),
    role: GrammarRuleRole.lexer,
  ),
  'lwsp': GrammarRule(
    name: 'LWSP',
    body: RepeatExpr(
      ChoiceExpr([
        RefExpr('WSP'),
        SequenceExpr([RefExpr('CRLF'), RefExpr('WSP')]),
      ]),
    ),
    role: GrammarRuleRole.lexer,
  ),
  'octet': GrammarRule(
    name: 'OCTET',
    body: const CharClassExpr('\x00-\xFF'),
    role: GrammarRuleRole.lexer,
  ),
  'sp': GrammarRule(
    name: 'SP',
    body: const StringLiteralExpr(' '),
    role: GrammarRuleRole.lexer,
  ),
  'vchar': GrammarRule(
    name: 'VCHAR',
    body: const CharClassExpr('\x21-\x7E'),
    role: GrammarRuleRole.lexer,
  ),
  'wsp': GrammarRule(
    name: 'WSP',
    body: ChoiceExpr([RefExpr('SP'), RefExpr('HTAB')]),
    role: GrammarRuleRole.lexer,
  ),
};
