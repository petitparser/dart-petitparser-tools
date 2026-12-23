import 'package:path/path.dart' as p;
import 'package:petitparser/petitparser.dart';

import '../char_class_utils.dart';
import '../grammar_model.dart';
import '../left_recursion.dart';
import 'grammar_importer.dart';

/// PetitParser `GrammarDefinition` for ANTLR4 (`.g4`) grammars.
///
/// Exposed publicly so tooling and tests can verify
/// `linter(AntlrGrammarDefinition().build())`.
final class AntlrGrammarDefinition extends GrammarDefinition {
  Parser<Object?> _lex(Parser<Object?> p) => p.skip(before: ref0(hidden));

  @override
  Parser<Object?> start() =>
      [ref0(topItem).star(), ref0(hidden)].toSequenceParser().end();

  Parser<Object?> hidden() => [
    whitespace(),
    ref0(lineComment),
    ref0(blockComment),
  ].toChoiceParser().star();

  Parser<Object?> lineComment() =>
      [string('//'), pattern('^\n').starString()].toSequenceParser();

  Parser<Object?> blockComment() => [
    string('/*'),
    string('*/').neg().starString(),
    string('*/'),
  ].toSequenceParser();

  Parser<Object?> topItem() => [
    ref0(grammarHeader),
    ref0(optionsBlock).map((m) => _TopOptions(m as Map<String, String>)),
    ref0(importDirective),
    ref0(tokensBlock),
    ref0(channelsBlock),
    ref0(modeDirective),
    ref0(atAction).map((_) => const _TopIgnored()),
    ref0(ruleDef),
  ].toChoiceParser();

  Parser<Object?> grammarHeader() =>
      [
        [ref0(kwLexer), ref0(kwParser)].toChoiceParser().optional(),
        ref0(kwGrammar),
        ref0(ident),
        _lex(char(';')),
      ].toSequenceParser().map((parts) {
        final prefix = parts[0];
        final kind = switch (prefix) {
          'lexer' => _AntlrGrammarKind.lexer,
          'parser' => _AntlrGrammarKind.parser,
          _ => _AntlrGrammarKind.combined,
        };
        return _TopHeader(kind, parts[2]! as String);
      });

  Parser<Object?> optionsBlock() =>
      [
        ref0(kwOptions),
        _lex(char('{')),
        ref0(optionEntry).star(),
        _lex(char('}')),
      ].toSequenceParser().map((parts) {
        final entries = (parts[2]! as List).cast<(String, String)>();
        return <String, String>{for (final (k, v) in entries) k: v};
      });

  Parser<Object?> optionEntry() =>
      [
        ref0(ident),
        _lex(char('=')),
        [ref0(quotedString), ref0(optionValueRaw)].toChoiceParser(),
        _lex(char(';')).optional(),
      ].toSequenceParser().map(
        (parts) => (parts[0]! as String, parts[2]! as String),
      );

  Parser<Object?> optionValueRaw() =>
      _lex(pattern('^;}').plusString()).map((s) => (s as String).trim());

  /// Strict ANTLR4 `import ident ('=' ident)? (',' ...)* ';'` so parser rules
  /// named `import : 'import' ID ;` continue to parse as rules.
  Parser<Object?> importDirective() =>
      [
        ref0(kwImport),
        ref0(importItem).plusSeparated(_lex(char(','))),
        _lex(char(';')),
      ].toSequenceParser().map(
        (parts) => _TopImport(
          (parts[1]! as SeparatedList<Object?, Object?>).elements
              .cast<_AntlrImportDecl>()
              .toList(growable: false),
        ),
      );

  Parser<Object?> importItem() =>
      [
        ref0(ident),
        (_lex(char('=')), ref0(ident)).toSequenceParser().optional(),
      ].toSequenceParser().map((parts) {
        final first = parts[0]! as String;
        final rhs = parts[1] as (Object?, Object?)?;
        return rhs == null
            ? _AntlrImportDecl(first)
            : _AntlrImportDecl(rhs.$2! as String, alias: first);
      });

  Parser<Object?> tokensBlock() =>
      [
        ref0(kwTokens),
        _lex(char('{')),
        ref0(ident).starSeparated(_lex(char(','))),
        _lex(char(',')).optional(),
        _lex(char('}')),
      ].toSequenceParser().map(
        (parts) => _TopTokens(
          (parts[2]! as SeparatedList<Object?, Object?>).elements
              .cast<String>()
              .toList(growable: false),
        ),
      );

  Parser<Object?> channelsBlock() => [
    ref0(kwChannels),
    ref0(balancedBraces),
  ].toSequenceParser().map((_) => const _TopIgnored());

  Parser<Object?> modeDirective() => [
    ref0(kwMode),
    ref0(ident),
    _lex(char(';')),
  ].toSequenceParser().map((parts) => _TopMode(parts[1]! as String));

  Parser<Object?> atAction() => [
    _lex(char('@')),
    ref0(ident),
    (_lex(string('::')), ref0(ident)).toSequenceParser().optional(),
    ref0(balancedBraces),
  ].toSequenceParser();

  // -------------------------------------------------------------------------
  // Rules & alternatives
  // -------------------------------------------------------------------------

  Parser<Object?> ruleDef() =>
      [
        ref0(ruleModifier).star(),
        ref0(ident).token().skip(before: ref0(hidden)),
        ref0(ruleHeaderClause).star(),
        _lex(char(':')),
        ref0(altList),
        ref0(exceptionHandler).star(),
        _lex(char(';')),
      ].toSequenceParser().map((parts) {
        final mods = (parts[0]! as List).cast<String>();
        final tok = parts[1]! as Token<Object?>;
        final clauses = parts[2]! as List;
        var ruleCi = false;
        bool? hasRuleCi;
        for (final c in clauses) {
          if (c is Map<String, String> && c.containsKey('caseInsensitive')) {
            hasRuleCi = c['caseInsensitive']!.toLowerCase() == 'true';
            ruleCi = hasRuleCi;
          }
        }
        return _ParsedRule(
          name: (tok.value as String).trim(),
          offset: tok.start,
          length: tok.length,
          isFragment: mods.contains('fragment'),
          caseInsensitive: hasRuleCi == null ? null : ruleCi,
          alternatives: (parts[4]! as List).cast<_ParsedAlt>(),
        );
      });

  Parser<Object?> ruleModifier() => [
    ref0(kwFragment),
    ref0(kwPublic),
    ref0(kwPrivate),
    ref0(kwProtected),
  ].toChoiceParser();

  Parser<Object?> ruleHeaderClause() => [
    ref0(balancedBrackets),
    [ref0(kwReturns), ref0(balancedBrackets)].toSequenceParser(),
    [ref0(kwLocals), ref0(balancedBrackets)].toSequenceParser(),
    [
      ref0(kwThrows),
      ref0(ident).plusSeparated(_lex(char(','))),
    ].toSequenceParser(),
    ref0(optionsBlock),
    ref0(atAction),
    ref0(balancedBraces),
  ].toChoiceParser();

  Parser<Object?> exceptionHandler() => [
    [
      ref0(kwCatch),
      ref0(balancedBrackets),
      ref0(balancedBraces),
    ].toSequenceParser(),
    [ref0(kwFinally), ref0(balancedBraces)].toSequenceParser(),
  ].toChoiceParser();

  Parser<Object?> altList() =>
      ref0(alternative)
          .plusSeparated(_lex(char('|')))
          .map((sep) => sep.elements);

  Parser<Object?> alternative() => ref0(altItem).star().map(_ParsedAlt.new);

  Parser<Object?> altItem() => [
    ref0(altLabel),
    ref0(lexerCommandClause),
    ref0(elementOptions).map((m) => _AltOptions(m as Map<String, String>)),
    ref0(actionOrPredicate),
    ref0(element),
  ].toChoiceParser();

  Parser<Object?> altLabel() => [
    _lex(char('#')),
    ref0(ident),
  ].toSequenceParser().map((_) => const _AltSkip());

  Parser<Object?> lexerCommandClause() =>
      [
        _lex(string('->')),
        ref0(lexerCommand).plusSeparated(_lex(char(','))),
      ].toSequenceParser().map(
        (parts) => _AltCommands(
          (parts[1]! as SeparatedList<Object?, Object?>).elements
              .cast<_AntlrLexerCommand>()
              .toList(growable: false),
        ),
      );

  Parser<Object?> lexerCommand() =>
      [
        ref0(ident),
        [
          _lex(char('(')),
          pattern('^)').starString().skip(before: ref0(hidden)),
          _lex(char(')')),
        ].toSequenceParser().pick(1).optional(),
      ].toSequenceParser().map(
        (parts) => _AntlrLexerCommand(
          parts[0]! as String,
          argument: (parts[1] as String?)?.trim(),
        ),
      );

  Parser<Object?> elementOptions() =>
      [
        _lex(char('<')),
        ref0(elementOptionEntry).starSeparated(_lex(char(','))),
        _lex(char('>')),
      ].toSequenceParser().map((parts) {
        final entries = (parts[1]! as SeparatedList<Object?, Object?>).elements
            .cast<(String, String)>();
        return <String, String>{for (final (k, v) in entries) k: v};
      });

  Parser<Object?> elementOptionEntry() =>
      [
        ref0(ident),
        [
          _lex(char('=')),
          [
            ref0(quotedString),
            _lex(pattern('^,>').plusString()),
          ].toChoiceParser(),
        ].toSequenceParser().pick(1).optional(),
      ].toSequenceParser().map(
        (parts) => (parts[0]! as String, ((parts[1] as String?) ?? '').trim()),
      );

  Parser<Object?> actionOrPredicate() => [
    ref0(balancedBraces),
    _lex(char('?')).optional(),
  ].toSequenceParser().map((_) => const _AltSkip());

  Parser<Object?> element() =>
      [
        ref0(elemLabel).optional(),
        _lex(char('~')).optional(),
        ref0(atom),
        ref0(elementOptions).optional(),
        ref0(quantifier).optional(),
      ].toSequenceParser().map(
        (parts) => _AltElement(
          negated: parts[1] != null,
          atom: parts[2]! as _AtomNode,
          assocRight: (parts[3] as Map<String, String>?)?['assoc'] == 'right',
          quantifier: parts[4] as _Quant?,
        ),
      );

  Parser<Object?> elemLabel() => [
    ref0(ident),
    [_lex(string('+=')), _lex(char('='))].toChoiceParser(),
  ].toSequenceParser();

  Parser<Object?> quantifier() => [_lex(anyOf('?*+')), char('?').optional()]
      .toSequenceParser()
      .map((parts) => _Quant(parts[0]! as String, parts[1] != null));

  Parser<Object?> atom() => [
    ref0(groupAtom),
    ref0(charSetAtom),
    ref0(rangeOrStringAtom),
    ref0(wildcardAtom),
    ref0(ruleRefAtom),
  ].toChoiceParser();

  Parser<Object?> groupAtom() =>
      [
        _lex(char('(')),
        [ref0(optionsBlock), _lex(char(':'))].toSequenceParser().optional(),
        ref0(altList),
        _lex(char(')')),
      ].toSequenceParser().map(
        (parts) => _GroupAtom((parts[2]! as List).cast<_ParsedAlt>()),
      );

  Parser<Object?> charSetAtom() => _lex(
    [char('['), ref0(charSetItem).star(), char(']')].toSequenceParser().pick(1),
  ).map((items) => _CharSetAtom((items! as List).cast<_CsItem>()));

  Parser<Object?> charSetItem() => [
    ref0(charSetRange),
    ref0(charSetUnit).map((u) => _CsSingle(u as _CsUnit)),
  ].toChoiceParser();

  Parser<Object?> charSetRange() =>
      [ref0(charSetUnit), char('-'), ref0(charSetUnit)].toSequenceParser().map(
        (parts) => _CsRange(parts[0]! as _CsUnit, parts[2]! as _CsUnit),
      );

  Parser<Object?> charSetUnit() => [
    (char(r'\'), ref0(charSetEscape)).toSequenceParser().map((p) => p.$2),
    pattern('^]').map((s) => _CsCode(s.runes.first)),
  ].toChoiceParser();

  Parser<Object?> charSetEscape() => [
    ref0(unicodePropertyEscape),
    ref0(unicodeEscape).map((cp) => _CsCode(cp as int)),
    any().map((s) => _CsCode(_antlrEscapeCode(s.codeUnitAt(0)))),
  ].toChoiceParser();

  Parser<Object?> unicodePropertyEscape() => [
    anyOf('pP'),
    char('{'),
    pattern('^}').starString(),
    char('}'),
  ].toSequenceParser().map((parts) => _CsProperty(parts[0] == 'P', parts[2]));

  Parser<Object?> rangeOrStringAtom() =>
      [
        ref0(quotedString),
        (
          _lex(string('..')),
          ref0(quotedString),
        ).toSequenceParser().map((p) => p.$2).optional(),
      ].toSequenceParser().map((parts) {
        final first = parts[0]! as String;
        final second = parts[1] as String?;
        return second == null ? _StringAtom(first) : _RangeAtom(first, second);
      });

  Parser<Object?> wildcardAtom() =>
      _lex(char('.')).map((_) => const _WildcardAtom());

  Parser<Object?> ruleRefAtom() => [
    [ref0(kwCatch), ref0(kwFinally)].toChoiceParser().not(),
    ref0(ident),
    ref0(balancedBrackets).optional(),
  ].toSequenceParser().map((parts) => _RefAtom(parts[1]! as String));

  // -------------------------------------------------------------------------
  // Lexical helpers
  // -------------------------------------------------------------------------

  Parser<Object?> _kw(String word) => _lex(
    (string(word), ref0(identPart).not()).toSequenceParser().map((p) => p.$1),
  );

  Parser<Object?> kwLexer() => _kw('lexer');
  Parser<Object?> kwParser() => _kw('parser');
  Parser<Object?> kwGrammar() => _kw('grammar');
  Parser<Object?> kwOptions() => _kw('options');
  Parser<Object?> kwImport() => _kw('import');
  Parser<Object?> kwTokens() => _kw('tokens');
  Parser<Object?> kwChannels() => _kw('channels');
  Parser<Object?> kwMode() => _kw('mode');
  Parser<Object?> kwFragment() => _kw('fragment');
  Parser<Object?> kwPublic() => _kw('public');
  Parser<Object?> kwPrivate() => _kw('private');
  Parser<Object?> kwProtected() => _kw('protected');
  Parser<Object?> kwReturns() => _kw('returns');
  Parser<Object?> kwLocals() => _kw('locals');
  Parser<Object?> kwThrows() => _kw('throws');
  Parser<Object?> kwCatch() => _kw('catch');
  Parser<Object?> kwFinally() => _kw('finally');

  Parser<Object?> identPart() => pattern('A-Za-z0-9_');

  Parser<Object?> ident() => _lex(
    (
      pattern('A-Za-z_'),
      pattern('A-Za-z0-9_').starString(),
    ).toSequenceParser().map((p) => '${p.$1}${p.$2}'),
  );

  Parser<Object?> quotedString() => _lex(ref0(quotedStringRaw));

  Parser<Object?> quotedStringRaw() => [
    char("'"),
    [
      (char(r'\'), ref0(stringEscape)).toSequenceParser().map((p) => p.$2),
      pattern(r"^'\"),
    ].toChoiceParser().star(),
    char("'"),
  ].toSequenceParser().pick(1).map((chars) => (chars as List).join());

  Parser<Object?> doubleQuotedRaw() => [
    char('"'),
    [
      (char(r'\'), ref0(stringEscape)).toSequenceParser().map((p) => p.$2),
      pattern(r'^"\'),
    ].toChoiceParser().star(),
    char('"'),
  ].toSequenceParser().pick(1).map((chars) => (chars as List).join());

  Parser<Object?> stringEscape() => [
    ref0(unicodeEscape).map((cp) => String.fromCharCode(cp as int)),
    any().map((s) => String.fromCharCode(_antlrEscapeCode(s.codeUnitAt(0)))),
  ].toChoiceParser();

  Parser<Object?> unicodeEscape() => [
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

  Parser<Object?> balancedBraces() => _lex(ref0(balancedBracesRaw));

  Parser<Object?> balancedBracesRaw() => [
    char('{'),
    [
      ref0(quotedStringRaw),
      ref0(doubleQuotedRaw),
      ref0(lineComment),
      ref0(blockComment),
      ref0(balancedBracesRaw),
      pattern('^{}'),
    ].toChoiceParser().star(),
    char('}'),
  ].toSequenceParser();

  Parser<Object?> balancedBrackets() => _lex(ref0(balancedBracketsRaw));

  Parser<Object?> balancedBracketsRaw() => [
    char('['),
    [
      ref0(quotedStringRaw),
      ref0(doubleQuotedRaw),
      ref0(balancedBracketsRaw),
      pattern('^[]'),
    ].toChoiceParser().star(),
    char(']'),
  ].toSequenceParser();
}

int _antlrEscapeCode(int esc) => switch (esc) {
  0x6E => 0x0A,
  0x72 => 0x0D,
  0x74 => 0x09,
  0x62 => 0x08,
  0x66 => 0x0C,
  _ => esc,
};

// ---------------------------------------------------------------------------
// Internal AST produced by AntlrGrammarDefinition
// ---------------------------------------------------------------------------

enum _AntlrGrammarKind { combined, parser, lexer }

final class _AntlrImportDecl {
  const _AntlrImportDecl(this.grammarName, {this.alias});
  final String grammarName;
  final String? alias;
}

final class _AntlrLexerCommand {
  const _AntlrLexerCommand(this.name, {this.argument});
  final String name;
  final String? argument;
}

final class _TopHeader {
  const _TopHeader(this.kind, this.name);
  final _AntlrGrammarKind kind;
  final String name;
}

final class _TopOptions {
  const _TopOptions(this.values);
  final Map<String, String> values;
}

final class _TopImport {
  const _TopImport(this.imports);
  final List<_AntlrImportDecl> imports;
}

final class _TopTokens {
  const _TopTokens(this.tokens);
  final List<String> tokens;
}

final class _TopMode {
  const _TopMode(this.mode);
  final String mode;
}

final class _TopIgnored {
  const _TopIgnored();
}

final class _ParsedRule {
  const _ParsedRule({
    required this.name,
    required this.offset,
    required this.length,
    required this.isFragment,
    required this.caseInsensitive,
    required this.alternatives,
  });
  final String name;
  final int offset;
  final int length;
  final bool isFragment;
  final bool? caseInsensitive;
  final List<_ParsedAlt> alternatives;
}

final class _ParsedAlt {
  const _ParsedAlt(this.items);
  final List<Object?> items;
}

final class _AltSkip {
  const _AltSkip();
}

final class _AltOptions {
  const _AltOptions(this.values);
  final Map<String, String> values;
}

final class _AltCommands {
  const _AltCommands(this.commands);
  final List<_AntlrLexerCommand> commands;
}

final class _Quant {
  const _Quant(this.op, this.lazy);
  final String op;
  final bool lazy;
}

final class _AltElement {
  const _AltElement({
    required this.negated,
    required this.atom,
    required this.assocRight,
    required this.quantifier,
  });
  final bool negated;
  final _AtomNode atom;
  final bool assocRight;
  final _Quant? quantifier;
}

sealed class _AtomNode {
  const _AtomNode();
}

final class _GroupAtom extends _AtomNode {
  const _GroupAtom(this.alts);
  final List<_ParsedAlt> alts;
}

final class _CharSetAtom extends _AtomNode {
  const _CharSetAtom(this.items);
  final List<_CsItem> items;
}

final class _StringAtom extends _AtomNode {
  const _StringAtom(this.value);
  final String value;
}

final class _RangeAtom extends _AtomNode {
  const _RangeAtom(this.start, this.end);
  final String start;
  final String end;
}

final class _WildcardAtom extends _AtomNode {
  const _WildcardAtom();
}

final class _RefAtom extends _AtomNode {
  const _RefAtom(this.name);
  final String name;
}

sealed class _CsItem {
  const _CsItem();
}

final class _CsSingle extends _CsItem {
  const _CsSingle(this.unit);
  final _CsUnit unit;
}

final class _CsRange extends _CsItem {
  const _CsRange(this.start, this.end);
  final _CsUnit start;
  final _CsUnit end;
}

sealed class _CsUnit {
  const _CsUnit();
}

final class _CsCode extends _CsUnit {
  const _CsCode(this.codePoint);
  final int codePoint;
}

final class _CsProperty extends _CsUnit {
  const _CsProperty(this.negated, this.property);
  final bool negated;
  final String property;
}

final class _AntlrAlt {
  const _AntlrAlt({
    required this.expr,
    this.commands = const [],
    this.assocRight = false,
  });
  final GrammarExpr expr;
  final List<_AntlrLexerCommand> commands;
  final bool assocRight;
}

final class _AntlrRule {
  const _AntlrRule({
    required this.name,
    required this.alternatives,
    required this.isLexer,
    required this.isFragment,
    required this.mode,
    required this.span,
  });
  final String name;
  final List<_AntlrAlt> alternatives;
  final bool isLexer;
  final bool isFragment;
  final String mode;
  final GrammarSourceSpan span;
}

final class _ParsedAntlrFile {
  const _ParsedAntlrFile({
    required this.grammarName,
    required this.kind,
    required this.path,
    required this.tokenVocab,
    required this.imports,
    required this.caseInsensitive,
    required this.virtualTokens,
    required this.nonDefaultModes,
    required this.rules,
    required this.diagnostics,
  });
  final String grammarName;
  final _AntlrGrammarKind kind;
  final String? path;
  final String? tokenVocab;
  final List<_AntlrImportDecl> imports;
  final bool caseInsensitive;
  final List<String> virtualTokens;
  final Set<String> nonDefaultModes;
  final List<_AntlrRule> rules;
  final List<GrammarDiagnostic> diagnostics;
}

final Parser<Object?> _antlrParser = AntlrGrammarDefinition().build();

/// Imports a single ANTLR4 (`.g4`) source string into a [GrammarModel].
GrammarModel importAntlrGrammar(
  String source, {
  String? name,
  GrammarImportOptions options = const GrammarImportOptions(),
}) => importAntlrGrammars([
  GrammarImportSource(content: source, name: name),
], options: options);

/// Imports one or more ANTLR4 (`.g4`) sources — including split lexer/parser
/// grammars (`tokenVocab`) and delegated grammars (`import`) — into a unified
/// [GrammarModel] using [AntlrGrammarDefinition].
GrammarModel importAntlrGrammars(
  List<GrammarImportSource> sources, {
  GrammarSourceResolver? resolver,
  GrammarImportOptions options = const GrammarImportOptions(),
}) {
  if (sources.isEmpty) {
    throw ArgumentError('At least one ANTLR4 source is required.');
  }

  final diagnostics = <GrammarDiagnostic>[];
  final parsedOrder = <_ParsedAntlrFile>[];
  final providedByName = <String, GrammarImportSource>{};

  for (final source in sources) {
    final stem = source.path != null
        ? p.basenameWithoutExtension(source.path!)
        : source.name;
    if (stem != null && stem.isNotEmpty) {
      providedByName[stem] = source;
    }
    final parsed = _parseAntlrFile(source);
    parsedOrder.add(parsed);
    providedByName[parsed.grammarName] = source;
    diagnostics.addAll(parsed.diagnostics);
  }

  // Recursively resolve `tokenVocab` and `import` dependencies.
  final visited = <String>{for (final f in parsedOrder) f.grammarName};
  final queue = <_ParsedAntlrFile>[...parsedOrder];
  final allModes = <String>{};

  while (queue.isNotEmpty) {
    final current = queue.removeAt(0);
    allModes.addAll(current.nonDefaultModes);
    final deps = <String>[
      if (current.tokenVocab != null) current.tokenVocab!,
      ...current.imports.map((i) => i.grammarName),
    ];
    for (final dep in deps) {
      if (visited.contains(dep)) continue;
      visited.add(dep);
      final provided =
          providedByName[dep] ?? resolver?.call(dep, fromPath: current.path);
      if (provided == null) {
        diagnostics.add(
          GrammarDiagnostic(
            severity: GrammarDiagnosticSeverity.warning,
            message:
                'Unresolved ANTLR4 dependency "$dep" referenced by '
                '"${current.grammarName}".',
            span: current.path == null
                ? null
                : GrammarSourceSpan(
                    filePath: current.path!,
                    offset: 0,
                    length: 0,
                  ),
          ),
        );
        continue;
      }
      final parsed = _parseAntlrFile(provided);
      parsedOrder.add(parsed);
      diagnostics.addAll(parsed.diagnostics);
      queue.add(parsed);
    }
  }

  final primary = parsedOrder.firstWhere(
    (f) => f.kind == _AntlrGrammarKind.parser,
    orElse: () => parsedOrder.firstWhere(
      (f) => f.kind == _AntlrGrammarKind.combined,
      orElse: () => parsedOrder.first,
    ),
  );
  final primaryParserRule = primary.rules
      .where((r) => !r.isLexer && !r.isFragment)
      .map((r) => r.name)
      .firstOrNull;

  final mergedRules = <String, _AntlrRule>{};
  final virtualTokenNames = <String>{};
  final parserOrder = <String>[];
  final lexerOrder = <String>[];

  final mergeOrder = <_ParsedAntlrFile>[
    ...parsedOrder.where(
      (f) => f != primary && f.kind == _AntlrGrammarKind.lexer,
    ),
    ...parsedOrder.where(
      (f) => f != primary && f.kind != _AntlrGrammarKind.lexer,
    ),
    primary,
  ];

  for (final file in mergeOrder) {
    virtualTokenNames.addAll(file.virtualTokens);
    for (final rule in file.rules) {
      mergedRules[rule.name] = rule;
      if (rule.isLexer) {
        if (!lexerOrder.contains(rule.name)) lexerOrder.add(rule.name);
      } else {
        if (!parserOrder.contains(rule.name)) parserOrder.add(rule.name);
      }
    }
  }

  // Merge `-> type(TARGET)` alternatives into TARGET.
  final extraTypeAlts = <String, List<_AntlrAlt>>{};
  for (final name in lexerOrder) {
    final rule = mergedRules[name]!;
    for (final alt in rule.alternatives) {
      for (final cmd in alt.commands) {
        if (cmd.name == 'type' && cmd.argument != null) {
          extraTypeAlts
              .putIfAbsent(cmd.argument!, () => [])
              .add(_AntlrAlt(expr: alt.expr));
        }
      }
    }
  }
  for (final entry in extraTypeAlts.entries) {
    final existing = mergedRules[entry.key];
    if (existing != null) {
      mergedRules[entry.key] = _AntlrRule(
        name: existing.name,
        alternatives: [...existing.alternatives, ...entry.value],
        isLexer: existing.isLexer,
        isFragment: existing.isFragment,
        mode: existing.mode,
        span: existing.span,
      );
    } else {
      mergedRules[entry.key] = _AntlrRule(
        name: entry.key,
        alternatives: entry.value,
        isLexer: true,
        isFragment: false,
        mode: 'DEFAULT_MODE',
        span: GrammarSourceSpan(
          filePath: primary.path ?? '${primary.grammarName}.g4',
          offset: 0,
          length: 0,
        ),
      );
      lexerOrder.add(entry.key);
    }
  }

  if (allModes.isNotEmpty) {
    final modeList = (allModes.toList()..sort()).join(', ');
    diagnostics.add(
      GrammarDiagnostic(
        severity: GrammarDiagnosticSeverity.warning,
        message:
            'ANTLR4 lexer modes detected ($modeList). PetitParser does not '
            'have stateful lexer modes; mode rules were imported flat and may '
            'need manual scoping.',
      ),
    );
  }

  final triviaRuleNames = <String>[];
  for (final name in lexerOrder) {
    final rule = mergedRules[name]!;
    if (rule.isFragment || rule.mode != 'DEFAULT_MODE') continue;
    final isTrivia =
        rule.alternatives.isNotEmpty &&
        rule.alternatives.every(
          (alt) => alt.commands.any(
            (c) =>
                c.name == 'skip' ||
                (c.name == 'channel' && c.argument == 'HIDDEN'),
          ),
        );
    if (isTrivia) triviaRuleNames.add(name);
  }

  final useTriviaTrim =
      options.triviaStrategy == TriviaStrategy.trim &&
      triviaRuleNames.isNotEmpty;
  if (triviaRuleNames.isNotEmpty) {
    diagnostics.add(
      GrammarDiagnostic(
        severity: GrammarDiagnosticSeverity.info,
        message: useTriviaTrim
            ? 'Detected trivia rules (${triviaRuleNames.join(', ')}) and '
                  'synthesized _trivia for automatic trimming.'
            : 'Detected trivia rules (${triviaRuleNames.join(', ')}); '
                  'preserved without trimming.',
      ),
    );
  }

  final triviaRef = RefExpr('_trivia');
  final rules = <GrammarRule>[];
  final precedenceHints = <String, OperatorPrecedenceMetadata>{};

  for (final name in parserOrder) {
    final rule = mergedRules[name]!;
    final altExprs = <GrammarExpr>[];
    final assocMap = <int, OperatorAssociativity>{};
    for (var i = 0; i < rule.alternatives.length; i++) {
      final alt = rule.alternatives[i];
      var expr = alt.expr;
      if (useTriviaTrim) {
        expr = _trimParserInlineLiterals(expr, triviaRef);
      }
      altExprs.add(expr);
      if (alt.assocRight) assocMap[i] = OperatorAssociativity.right;
    }
    final body = altExprs.isEmpty
        ? const BuiltinCharExpr(BuiltinChar.epsilon)
        : (altExprs.length == 1 ? altExprs.first : ChoiceExpr(altExprs));
    if (assocMap.isNotEmpty) {
      precedenceHints[name] = OperatorPrecedenceMetadata(
        alternativeAssociativity: assocMap,
        orderedHighToLow: true,
      );
    }
    rules.add(
      GrammarRule(
        name: name,
        body: body,
        role: GrammarRuleRole.parser,
        span: rule.span,
      ),
    );
  }

  for (final name in lexerOrder) {
    final rule = mergedRules[name]!;
    final isTrivia = triviaRuleNames.contains(name);
    final altExprs = rule.alternatives.map((a) => a.expr).toList();
    var body = altExprs.isEmpty
        ? const BuiltinCharExpr(BuiltinChar.epsilon)
        : (altExprs.length == 1 ? altExprs.first : ChoiceExpr(altExprs));
    if (useTriviaTrim && !rule.isFragment && !isTrivia) {
      body = ModifierExpr(body, GrammarModifier.trim, argument: triviaRef);
    }
    rules.add(
      GrammarRule(
        name: name,
        body: body,
        role: isTrivia
            ? GrammarRuleRole.trivia
            : (rule.isFragment
                  ? GrammarRuleRole.fragment
                  : GrammarRuleRole.lexer),
        span: rule.span,
      ),
    );
  }

  if (useTriviaTrim) {
    final triviaAlts = triviaRuleNames.map(RefExpr.new).toList();
    final triviaBody = triviaAlts.length == 1
        ? triviaAlts.first
        : ChoiceExpr(triviaAlts);
    rules.add(
      GrammarRule(
        name: '_trivia',
        body: triviaBody,
        role: GrammarRuleRole.trivia,
        comment: 'Synthesized from ANTLR4 skipped/hidden lexer rules.',
      ),
    );
  }

  for (final tokenName in virtualTokenNames) {
    if (mergedRules.containsKey(tokenName)) continue;
    diagnostics.add(
      GrammarDiagnostic(
        severity: GrammarDiagnosticSeverity.warning,
        ruleName: tokenName,
        message: 'Virtual ANTLR4 token "$tokenName" has no lexer rule body.',
      ),
    );
    rules.add(
      GrammarRule(
        name: tokenName,
        body: FailureExpr('Virtual ANTLR4 token "$tokenName"'),
        role: GrammarRuleRole.virtualToken,
      ),
    );
  }

  final grammarName = options.name ?? primary.grammarName;
  final startRule =
      options.startRule ??
      primaryParserRule ??
      (parserOrder.isNotEmpty
          ? parserOrder.first
          : (lexerOrder.isNotEmpty ? lexerOrder.first : 'start'));

  var model = GrammarModel(
    name: grammarName,
    startRule: startRule,
    rules: rules,
    diagnostics: diagnostics,
  );
  if (options.eliminateLeftRecursion) {
    model = eliminateDirectLeftRecursion(
      model,
      precedenceHints: precedenceHints,
    );
  }
  return model;
}

GrammarExpr _trimParserInlineLiterals(GrammarExpr expr, GrammarExpr trivia) {
  return transformExpr(expr, (node) {
    if (node is StringLiteralExpr && node.value.isNotEmpty) {
      return ModifierExpr(node, GrammarModifier.trim, argument: trivia);
    }
    return node;
  });
}

_ParsedAntlrFile _parseAntlrFile(GrammarImportSource source) {
  final filePath =
      source.path ?? (source.name != null ? '${source.name}.g4' : 'input.g4');
  final fallbackName = source.path != null
      ? p.basenameWithoutExtension(source.path!)
      : (source.name ?? 'AntlrGrammar');
  final result = _antlrParser.parse(source.content);
  if (result is Failure) {
    final loc = source.content.locationAt(result.position);
    return _ParsedAntlrFile(
      grammarName: fallbackName,
      kind: _AntlrGrammarKind.combined,
      path: filePath,
      tokenVocab: null,
      imports: const [],
      caseInsensitive: false,
      virtualTokens: const [],
      nonDefaultModes: const {},
      rules: const [],
      diagnostics: [
        GrammarDiagnostic(
          severity: GrammarDiagnosticSeverity.error,
          message:
              'ANTLR4 parse error at line ${loc.line}, column ${loc.column}: '
              '${result.message}',
          span: GrammarSourceSpan(
            filePath: filePath,
            offset: result.position,
            length: 0,
            line: loc.line,
            column: loc.column,
          ),
        ),
      ],
    );
  }

  final items = (result.value as List<Object?>)[0] as List<Object?>;
  var kind = _AntlrGrammarKind.combined;
  String? grammarName;
  String? tokenVocab;
  var caseInsensitive = false;
  var mode = 'DEFAULT_MODE';
  final imports = <_AntlrImportDecl>[];
  final virtualTokens = <String>[];
  final nonDefaultModes = <String>{};
  final rules = <_AntlrRule>[];
  final diagnostics = <GrammarDiagnostic>[];

  for (final item in items) {
    switch (item) {
      case _TopHeader():
        kind = item.kind;
        grammarName = item.name;
      case _TopOptions(:final values):
        if (values['tokenVocab'] != null) tokenVocab = values['tokenVocab'];
        if (values['caseInsensitive'] != null) {
          caseInsensitive = values['caseInsensitive']!.toLowerCase() == 'true';
        }
      case _TopImport(imports: final decls):
        imports.addAll(decls);
      case _TopTokens(:final tokens):
        virtualTokens.addAll(tokens);
      case _TopMode(mode: final m):
        mode = m;
        if (m != 'DEFAULT_MODE') nonDefaultModes.add(m);
      case _ParsedRule():
        final firstUnit = item.name.codeUnitAt(0);
        final isLexer =
            item.isFragment ||
            kind == _AntlrGrammarKind.lexer ||
            (firstUnit >= 0x41 && firstUnit <= 0x5A);
        final ci = item.caseInsensitive ?? caseInsensitive;
        final loc = source.content.locationAt(item.offset);
        final lower = _AntlrLowerer(
          isLexer: isLexer,
          caseInsensitive: ci,
          ruleName: item.name,
          nonDefaultModes: nonDefaultModes,
          diagnostics: diagnostics,
        );
        final alts = item.alternatives
            .map(lower.lowerAlt)
            .toList(growable: false);
        rules.add(
          _AntlrRule(
            name: item.name,
            alternatives: alts,
            isLexer: isLexer,
            isFragment: item.isFragment,
            mode: mode,
            span: GrammarSourceSpan(
              filePath: filePath,
              offset: item.offset,
              length: item.length,
              line: loc.line,
              column: loc.column,
            ),
          ),
        );
    }
  }

  // Re-read header kind cleanly (switch pattern variable shadowing guard).
  for (final item in items) {
    if (item is _TopHeader) {
      kind = item.kind;
      grammarName = item.name;
      break;
    }
  }

  return _ParsedAntlrFile(
    grammarName: grammarName ?? fallbackName,
    kind: kind,
    path: filePath,
    tokenVocab: tokenVocab,
    imports: imports,
    caseInsensitive: caseInsensitive,
    virtualTokens: virtualTokens,
    nonDefaultModes: nonDefaultModes,
    rules: rules,
    diagnostics: diagnostics,
  );
}

final class _AntlrLowerer {
  _AntlrLowerer({
    required this.isLexer,
    required this.caseInsensitive,
    required this.ruleName,
    required this.nonDefaultModes,
    required this.diagnostics,
  });

  final bool isLexer;
  final bool caseInsensitive;
  final String ruleName;
  final Set<String> nonDefaultModes;
  final List<GrammarDiagnostic> diagnostics;

  _AntlrAlt lowerAlt(_ParsedAlt alt) {
    final elements = <GrammarExpr>[];
    final commands = <_AntlrLexerCommand>[];
    var assocRight = false;

    for (final item in alt.items) {
      switch (item) {
        case _AltSkip():
          break;
        case _AltOptions(:final values):
          if (values['assoc'] == 'right') assocRight = true;
        case _AltCommands(commands: final cmds):
          commands.addAll(cmds);
          for (final cmd in cmds) {
            if ((cmd.name == 'pushMode' || cmd.name == 'mode') &&
                cmd.argument != null &&
                cmd.argument != 'DEFAULT_MODE') {
              nonDefaultModes.add(cmd.argument!);
            }
          }
        case _AltElement():
          if (item.assocRight) assocRight = true;
          var expr = _lowerAtom(item.atom, negated: item.negated);
          final q = item.quantifier;
          if (q != null) {
            expr = switch (q.op) {
              '?' => OptionalExpr(expr),
              '*' => RepeatExpr(
                expr,
                min: 0,
                mode: q.lazy ? RepeatMode.lazy : RepeatMode.possessive,
              ),
              '+' => RepeatExpr(
                expr,
                min: 1,
                mode: q.lazy ? RepeatMode.lazy : RepeatMode.possessive,
              ),
              _ => expr,
            };
          }
          elements.add(expr);
      }
    }

    // Attach lazy limits to immediate following sibling.
    for (var i = 0; i < elements.length; i++) {
      final e = elements[i];
      if (e is RepeatExpr &&
          e.mode != RepeatMode.possessive &&
          e.limit == null) {
        if (i + 1 < elements.length) {
          elements[i] = RepeatExpr(
            e.child,
            min: e.min,
            max: e.max,
            mode: e.mode,
            limit: elements[i + 1],
            asString: e.asString,
          );
        } else {
          diagnostics.add(
            GrammarDiagnostic(
              severity: GrammarDiagnosticSeverity.warning,
              ruleName: ruleName,
              message:
                  'Lazy repeater in rule "$ruleName" has no following sibling '
                  'limit and will fall back to endOfInput().',
            ),
          );
        }
      }
    }

    final expr = elements.isEmpty
        ? const BuiltinCharExpr(BuiltinChar.epsilon)
        : (elements.length == 1 ? elements.first : SequenceExpr(elements));
    return _AntlrAlt(expr: expr, commands: commands, assocRight: assocRight);
  }

  GrammarExpr _lowerAtom(_AtomNode atom, {required bool negated}) {
    switch (atom) {
      case _GroupAtom(:final alts):
        final lowered = alts.map((a) => lowerAlt(a).expr).toList();
        final inner = lowered.isEmpty
            ? const BuiltinCharExpr(BuiltinChar.epsilon)
            : (lowered.length == 1 ? lowered.first : ChoiceExpr(lowered));
        return negated ? _negate(inner) : inner;

      case _CharSetAtom(:final items):
        final set = CodePointSet();
        for (final item in items) {
          switch (item) {
            case _CsSingle(:final unit):
              final cp = _unitCode(unit);
              if (cp != null) set.add(cp);
            case _CsRange(:final start, :final end):
              final a = _unitCode(start);
              final b = _unitCode(end);
              if (a != null && b != null) set.addRange(a, b);
          }
        }
        if (caseInsensitive) set.caseFoldAscii();
        final effective = negated ? set.complement(unicode: false) : set;
        return effective.toGrammarExpr(negatedHint: negated);

      case _RangeAtom(:final start, :final end):
        if (start.runes.length == 1 && end.runes.length == 1) {
          final set = CodePointSet.range(start.runes.first, end.runes.first);
          if (caseInsensitive) set.caseFoldAscii();
          final effective = negated ? set.complement(unicode: false) : set;
          return effective.toGrammarExpr(negatedHint: negated);
        }
        return StringLiteralExpr(start, caseInsensitive: caseInsensitive);

      case _StringAtom(:final value):
        if (negated) {
          if (value.runes.length == 1) {
            final set = CodePointSet()..add(value.runes.first);
            if (caseInsensitive) set.caseFoldAscii();
            return set
                .complement(unicode: false)
                .toGrammarExpr(negatedHint: true);
          }
          return _negate(
            StringLiteralExpr(value, caseInsensitive: caseInsensitive),
          );
        }
        return StringLiteralExpr(value, caseInsensitive: caseInsensitive);

      case _WildcardAtom():
        return const BuiltinCharExpr(BuiltinChar.any);

      case _RefAtom(:final name):
        if (name == 'EOF') return const BuiltinCharExpr(BuiltinChar.eof);
        final ref = RefExpr(name);
        return negated ? _negate(ref) : ref;
    }
  }

  int? _unitCode(_CsUnit unit) {
    switch (unit) {
      case _CsCode(:final codePoint):
        return codePoint;
      case _CsProperty(:final negated, :final property):
        diagnostics.add(
          GrammarDiagnostic(
            severity: GrammarDiagnosticSeverity.warning,
            ruleName: ruleName,
            message:
                'Unicode property escape "\\${negated ? 'P' : 'p'}{$property}" '
                'is not supported natively by PetitParser patterns and was omitted.',
          ),
        );
        return null;
    }
  }

  GrammarExpr _negate(GrammarExpr inner) {
    final charSet = _tryExtractCodePointSet(inner);
    if (charSet != null) {
      return charSet
          .complement(unicode: false)
          .toGrammarExpr(negatedHint: true);
    }
    if (!isLexer && inner is RefExpr) {
      diagnostics.add(
        GrammarDiagnostic(
          severity: GrammarDiagnosticSeverity.warning,
          ruleName: ruleName,
          message:
              'Negated token reference "~${inner.name}" inside parser rule '
              'compiles to negative lookahead + any() (1 char), not 1 token.',
        ),
      );
    }
    return SequenceExpr([
      LookaheadExpr(inner, positive: false),
      const BuiltinCharExpr(BuiltinChar.any),
    ]);
  }

  CodePointSet? _tryExtractCodePointSet(GrammarExpr expr) {
    switch (expr) {
      case StringLiteralExpr(:final value, :final caseInsensitive):
        if (value.runes.length != 1) return null;
        final set = CodePointSet()..add(value.runes.first);
        if (caseInsensitive) set.caseFoldAscii();
        return set;
      case CharClassExpr(:final pattern):
        return CodePointSet.fromPattern(pattern);
      case ChoiceExpr(:final children):
        final union = CodePointSet();
        for (final child in children) {
          final sub = _tryExtractCodePointSet(child);
          if (sub == null) return null;
          union.unionWith(sub);
        }
        return union;
      default:
        return null;
    }
  }
}
