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

/// PetitParser `GrammarDefinition` for RFC 5234 and RFC 7405 ABNF.
///
/// Exposed publicly so tooling and tests can verify `linter(AbnfGrammarDefinition().build())`.
final class AbnfGrammarDefinition extends GrammarDefinition {
  @override
  Parser<Object?> start() => ref0(rulelist).end();

  Parser<Object?> rulelist() => [
    ref0(rule),
    [ref0(cWsp).star(), ref0(cNl)].toSequenceParser(),
  ].toChoiceParser().plus();

  Parser<Object?> rule() => [
    ref0(rulename),
    ref0(definedAs),
    ref0(elements),
    ref0(cNl),
  ].toSequenceParser();

  Parser<Object?> rulename() => [
    ref0(alpha),
    [ref0(alpha), ref0(digitChar), char('-')].toChoiceParser().star(),
  ].toSequenceParser().flatten();

  Parser<Object?> definedAs() => <Parser<Object?>>[
    ref0(cWsp).star(),
    [string('=/'), char('=')].toChoiceParser(),
    ref0(cWsp).star(),
  ].toSequenceParser().pick(1);

  Parser<Object?> elements() =>
      [ref0(alternation), ref0(cWsp).star()].toSequenceParser().pick(0);

  Parser<Object?> cWsp() => [
    [ref0(cNl), ref0(wsp)].toSequenceParser(),
    ref0(wsp),
  ].toChoiceParser();

  Parser<Object?> cNl() => [ref0(comment), ref0(crlf)].toChoiceParser();

  Parser<Object?> comment() => [
    char(';'),
    [ref0(wsp), ref0(vchar)].toChoiceParser().star(),
    ref0(crlf),
  ].toSequenceParser();

  Parser<Object?> alternation() => ref0(concatenation).plusSeparated(
    [ref0(cWsp).star(), char('/'), ref0(cWsp).star()].toSequenceParser(),
  );

  Parser<Object?> concatenation() =>
      ref0(repetition).plusSeparated(ref0(cWsp).plus());

  Parser<Object?> repetition() =>
      [ref0(repeat).optional(), ref0(element)].toSequenceParser();

  Parser<Object?> repeat() => [
    [digit().starString(), char('*'), digit().starString()].toSequenceParser(),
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

  Parser<Object?> group() => [
    char('('),
    ref0(cWsp).star(),
    ref0(alternation),
    ref0(cWsp).star(),
    char(')'),
  ].toSequenceParser().pick(2);

  Parser<Object?> option() => [
    char('['),
    ref0(cWsp).star(),
    ref0(alternation),
    ref0(cWsp).star(),
    char(']'),
  ].toSequenceParser().pick(2).map(_OptionNode.new);

  Parser<Object?> charVal() =>
      [ref0(caseSensitiveString), ref0(caseInsensitiveString)].toChoiceParser();

  Parser<Object?> caseInsensitiveString() => [
    string('%i', ignoreCase: true).optional(),
    ref0(quotedString),
  ].toSequenceParser();

  Parser<Object?> caseSensitiveString() =>
      [string('%s', ignoreCase: true), ref0(quotedString)].toSequenceParser();

  Parser<Object?> quotedString() => [
    char('"'),
    pattern('^\r\n"').starString(),
    char('"'),
  ].toSequenceParser().pick(1);

  Parser<Object?> numVal() => <Parser<Object?>>[
    char('%'),
    [ref0(binVal), ref0(decVal), ref0(hexVal)].toChoiceParser(),
  ].toSequenceParser().pick(1);

  Parser<Object?> binVal() => <Parser<Object?>>[
    char('b', ignoreCase: true),
    ref0(binDigits),
    [
      [char('.'), ref0(binDigits)].toSequenceParser().plus(),
      [char('-'), ref0(binDigits)].toSequenceParser(),
    ].toChoiceParser().optional(),
  ].toSequenceParser();

  Parser<Object?> decVal() => <Parser<Object?>>[
    char('d', ignoreCase: true),
    ref0(decDigits),
    [
      [char('.'), ref0(decDigits)].toSequenceParser().plus(),
      [char('-'), ref0(decDigits)].toSequenceParser(),
    ].toChoiceParser().optional(),
  ].toSequenceParser();

  Parser<Object?> hexVal() => <Parser<Object?>>[
    char('x', ignoreCase: true),
    ref0(hexDigits),
    [
      [char('.'), ref0(hexDigits)].toSequenceParser().plus(),
      [char('-'), ref0(hexDigits)].toSequenceParser(),
    ].toChoiceParser().optional(),
  ].toSequenceParser();

  Parser<String> binDigits() => pattern('01').plusString();
  Parser<String> decDigits() => pattern('0-9').plusString();
  Parser<String> hexDigits() => pattern('0-9A-Fa-f').plusString();

  Parser<Object?> proseVal() => [
    char('<'),
    pattern('^\r\n>').starString(),
    char('>'),
  ].toSequenceParser().pick(1).map(_ProseNode.new);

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
  final parser = AbnfGrammarDefinition().build();
  final result = parser.parse(normalized);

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
    if (entry is List && entry.length == 4 && entry[0] is String) {
      final rawName = entry[0]! as String;
      canonicalNames.putIfAbsent(rawName.toLowerCase(), () => rawName);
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
    if (node is List && node.length == 2 && node[1] is String) {
      final caseSensitive =
          node[0] is String && (node[0]! as String).toLowerCase() == '%s';
      final value = node[1]! as String;
      if (value.isEmpty) return const BuiltinCharExpr(BuiltinChar.epsilon);
      return StringLiteralExpr(value, caseInsensitive: !caseSensitive);
    }
    if (node is List && node.length == 3 && node[0] is String) {
      final radix = switch ((node[0]! as String).toLowerCase()) {
        'b' => 2,
        'd' => 10,
        _ => 16,
      };
      final firstCode = int.parse(node[1]! as String, radix: radix);
      final tail = node[2];
      if (tail == null) {
        return firstCode <= maxBmpCodeUnit
            ? StringLiteralExpr(String.fromCharCode(firstCode))
            : buildUnicodeRangeExpr(firstCode, firstCode);
      }
      if (tail is List && tail.length == 2 && tail[0] == '-') {
        final endCode = int.parse(tail[1]! as String, radix: radix);
        return buildUnicodeRangeExpr(firstCode, endCode);
      }
      if (tail is List) {
        final codes = <int>[firstCode];
        for (final part in tail) {
          if (part is List && part.length == 2 && part[1] is String) {
            codes.add(int.parse(part[1]! as String, radix: radix));
          }
        }
        return StringLiteralExpr(String.fromCharCodes(codes));
      }
    }
    return const BuiltinCharExpr(BuiltinChar.epsilon);
  }

  GrammarExpr buildRepetition(Object? node, String ruleName) {
    if (node is! List || node.length != 2) {
      return const BuiltinCharExpr(BuiltinChar.epsilon);
    }
    final rep = node[0];
    final elem = buildElement(node[1], ruleName);
    if (rep == null) return elem;
    if (rep is String) {
      final count = int.parse(rep);
      if (count == 0) return const BuiltinCharExpr(BuiltinChar.epsilon);
      if (count == 1) return elem;
      return RepeatExpr(elem, min: count, max: count);
    }
    if (rep is List && rep.length == 3) {
      final minStr = rep[0] as String;
      final maxStr = rep[2] as String;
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
    if (entry is! List || entry.length != 4 || entry[0] is! String) continue;
    final rawName = entry[0]! as String;
    final op = entry[1]! as String;
    final canonical = canonicalNames[rawName.toLowerCase()]!;
    final expr = buildAlternation(entry[2], canonical);
    if (op == '=/' && ruleAlts.containsKey(canonical)) {
      final existing = ruleAlts[canonical]!;
      if (expr is ChoiceExpr) {
        existing.addAll(expr.children);
      } else {
        existing.add(expr);
      }
    } else {
      if (!ruleOrder.contains(canonical)) ruleOrder.add(canonical);
      if (op == '=') {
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
