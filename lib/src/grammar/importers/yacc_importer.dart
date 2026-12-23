import 'package:petitparser/petitparser.dart';

import '../grammar_model.dart';
import '../left_recursion.dart';
import 'grammar_importer.dart';

/// PetitParser `GrammarDefinition` for Yacc and Bison (`.y` / `.yacc`).
///
/// Exposed publicly so tooling and tests can verify
/// `linter(YaccGrammarDefinition().build())`.
final class YaccGrammarDefinition extends GrammarDefinition {
  Parser<Object?> _lex(Parser<Object?> p) => p.skip(before: ref0(hidden));

  @override
  Parser<Object?> start() => seq5(
    ref0(declSection),
    ref0(sectionSep).optional(),
    ref0(rulesSection).optional(),
    ref0(epilogueSection).optional(),
    ref0(hidden),
  ).end();

  Parser<Object?> hidden() => [
    whitespace(),
    ref0(lineComment),
    ref0(blockComment),
  ].toChoiceParser().star();

  Parser<Object?> lineComment() =>
      seq2(string('//'), pattern('^\n').starString());

  Parser<Object?> blockComment() =>
      seq3(string('/*'), string('*/').neg().starString(), string('*/'));

  Parser<Object?> sectionSep() => ref1(_lex, string('%%'));

  // -------------------------------------------------------------------------
  // Declarations section
  // -------------------------------------------------------------------------

  Parser<Object?> declSection() => ref0(declItem).star();

  Parser<Object?> declItem() => [
    ref0(prologue),
    ref0(startDecl),
    ref0(symbolDecl),
    ref0(otherDirective),
    seq2(ref0(sectionSep).not(), ref1(_lex, any())),
  ].toChoiceParser();

  Parser<Object?> prologue() => ref1(
    _lex,
    seq3(
      string('%{'),
      [
        ref0(stringLiteralRaw),
        ref0(charLiteralRaw),
        ref0(lineComment),
        ref0(blockComment),
        string('%}').neg(),
      ].toChoiceParser().star(),
      string('%}'),
    ),
  ).map((_) => const _YaccPrologue());

  Parser<Object?> startDecl() =>
      ref0(ident)
          .skip(before: ref1(_lex, string('%start')))
          .map((name) => _YaccStartDecl(name as String));

  Parser<Object?> symbolDecl() =>
      seq2(
        ref1(
          _lex,
          [
            string('%precedence'),
            string('%nonassoc'),
            string('%binary'),
            string('%token'),
            string('%term'),
            string('%left'),
            string('%right'),
            string('%nterm'),
            string('%type'),
          ].toChoiceParser(),
        ),
        ref0(symbolDeclArg).star(),
      ).map2(
        (directive, args) => _YaccSymbolDecl(
          directive: directive as String,
          args: args.cast<_YaccDeclArg>(),
        ),
      );

  Parser<Object?> symbolDeclArg() => [
    ref0(angleTag).map((_) => const _YaccArgSkip()),
    ref0(charLiteral).map((s) => _YaccArgChar(s as String)),
    ref0(i18nAlias).map((s) => _YaccArgI18n(s as String)),
    ref0(stringLiteral).map((s) => _YaccArgString(s as String)),
    ref0(digits).map((_) => const _YaccArgSkip()),
    ref0(ident).map((s) => _YaccArgIdent(s as String)),
  ].toChoiceParser();

  Parser<Object?> otherDirective() => seq2(
    ref1(_lex, seq2(char('%'), ref0(directiveName))),
    ref0(otherDirectiveChunk).star(),
  ).map2((_, _) => null);

  Parser<Object?> directiveName() =>
      seq2(letter(), pattern('A-Za-z0-9_-').starString());

  Parser<Object?> otherDirectiveChunk() => [
    ref0(balancedBraces),
    ref0(angleTag),
    ref0(stringLiteralRaw),
    ref0(charLiteralRaw),
    seq2([char('%'), ref0(sectionSep)].toChoiceParser().not(), any()),
  ].toChoiceParser();

  // -------------------------------------------------------------------------
  // Rules section
  // -------------------------------------------------------------------------

  Parser<Object?> rulesSection() => ref0(yaccRule).plus();

  Parser<Object?> yaccRule() =>
      seq5(
        ref0(ident).token().skip(before: ref0(hidden)),
        ref0(balancedBrackets).optional(),
        ref1(_lex, char(':')),
        ref0(altList),
        ref1(_lex, char(';')).optional(),
      ).map5((tok, _, _, alts, _) {
        final name = (tok.value as String).trim();
        return _YaccRuleNode(
          name: name,
          offset: tok.start,
          length: tok.length,
          alternatives: (alts as List).cast<_YaccAltNode>(),
        );
      });

  Parser<Object?> altList() =>
      ref0(alternative)
          .plusSeparated(ref1(_lex, char('|')))
          .map((sep) => sep.elements);

  Parser<Object?> alternative() => ref0(altItem).star().map(_YaccAltNode.new);

  Parser<Object?> altItem() => [
    ref0(midRuleTypedAction),
    ref0(glrPredicate),
    ref0(ruleDirective),
    ref0(balancedBraces).map((_) => const _YaccSkipItem()),
    ref0(charLiteral).map((s) => _YaccCharItem(s as String)),
    ref0(stringLiteral).map((s) => _YaccStringItem(s as String)),
    ref0(symbolRef),
  ].toChoiceParser();

  Parser<Object?> ruleHeaderLookahead() => seq3(
    ref0(ident),
    ref0(balancedBrackets).optional(),
    ref1(_lex, char(':')),
  );

  Parser<Object?> symbolRef() => ref0(ident)
      .skip(
        before: ref0(ruleHeaderLookahead).not(),
        after: ref0(balancedBrackets).optional(),
      )
      .map((s) => _YaccSymbolItem(s as String));

  Parser<Object?> midRuleTypedAction() => seq3(
    ref1(_lex, char(r'$')),
    ref0(angleTag),
    ref0(balancedBraces).optional(),
  ).map3((_, _, _) => const _YaccSkipItem());

  Parser<Object?> glrPredicate() => seq2(
    ref1(_lex, string('%?')),
    ref0(balancedBraces),
  ).map2((_, _) => const _YaccSkipItem());

  Parser<Object?> ruleDirective() => [
    ref0(emptyDirective),
    ref0(precDirective),
    ref0(dprecDirective),
    ref0(mergeDirective),
  ].toChoiceParser();

  Parser<Object?> emptyDirective() =>
      ref1(_lex, string('%empty')).map((_) => const _YaccEmptyItem());

  Parser<Object?> precDirective() =>
      [ref0(charLiteral), ref0(stringLiteral), ref0(ident)]
          .toChoiceParser()
          .skip(before: ref1(_lex, string('%prec')))
          .map((s) => _YaccPrecItem(s as String));

  Parser<Object?> dprecDirective() => seq2(
    ref1(_lex, string('%dprec')),
    ref0(digits),
  ).map2((_, _) => const _YaccSkipItem());

  Parser<Object?> mergeDirective() => seq2(
    ref1(_lex, string('%merge')),
    ref0(angleTag),
  ).map2((_, _) => const _YaccSkipItem());

  // -------------------------------------------------------------------------
  // Epilogue section
  // -------------------------------------------------------------------------

  Parser<Object?> epilogueSection() => seq2(
    ref0(sectionSep),
    any().starString(),
  ).map2((_, _) => const _YaccEpilogue());

  // -------------------------------------------------------------------------
  // Lexical helpers
  // -------------------------------------------------------------------------

  Parser<Object?> ident() => ref1(
    _lex,
    seq2(
      pattern('A-Za-z_.'),
      pattern('A-Za-z0-9_.-').starString(),
    ).map2((head, tail) => '$head$tail'),
  );

  Parser<Object?> digits() => ref1(_lex, digit().plusString());

  Parser<Object?> i18nAlias() =>
      ref0(stringLiteral)
          .skip(before: ref1(_lex, string('_(')), after: ref1(_lex, char(')')));

  Parser<Object?> stringLiteral() => ref1(_lex, ref0(stringLiteralRaw));
  Parser<Object?> charLiteral() => ref1(_lex, ref0(charLiteralRaw));

  Parser<Object?> stringLiteralRaw() =>
      [ref0(cEscape).skip(before: char(r'\')), pattern(r'^"\')]
          .toChoiceParser()
          .star()
          .skip(before: char('"'), after: char('"'))
          .map((chars) => chars.join());

  Parser<Object?> charLiteralRaw() =>
      [ref0(cEscape).skip(before: char(r'\')), pattern(r"^'\")]
          .toChoiceParser()
          .star()
          .skip(before: char("'"), after: char("'"))
          .map((chars) => chars.join());

  Parser<String> cEscape() => [
    pattern('0-9A-Fa-f')
        .repeatString(1, 2)
        .skip(before: char('x'))
        .map((hex) => String.fromCharCode(int.parse(hex, radix: 16))),
    pattern('0-7')
        .repeatString(1, 3)
        .map((oct) => String.fromCharCode(int.parse(oct, radix: 8))),
    any().map(_decodeCescape),
  ].toChoiceParser();

  Parser<Object?> angleTag() => ref1(_lex, ref0(angleTagRaw));

  Parser<Object?> angleTagRaw() => seq3(
    char('<'),
    [ref0(angleTagRaw), pattern('^<>')].toChoiceParser().star(),
    char('>'),
  );

  Parser<Object?> balancedBraces() => ref1(_lex, ref0(balancedBracesRaw));

  Parser<Object?> balancedBracesRaw() => seq3(
    char('{'),
    [
      ref0(stringLiteralRaw),
      ref0(charLiteralRaw),
      ref0(lineComment),
      ref0(blockComment),
      ref0(balancedBracesRaw),
      pattern('^{}'),
    ].toChoiceParser().star(),
    char('}'),
  );

  Parser<Object?> balancedBrackets() => ref1(_lex, ref0(balancedBracketsRaw));

  Parser<Object?> balancedBracketsRaw() => seq3(
    char('['),
    [
      ref0(stringLiteralRaw),
      ref0(charLiteralRaw),
      ref0(balancedBracketsRaw),
      pattern('^[]'),
    ].toChoiceParser().star(),
    char(']'),
  );
}

String _decodeCescape(String ch) => switch (ch) {
  'n' => '\n',
  'r' => '\r',
  't' => '\t',
  'b' => '\b',
  'f' => '\f',
  'v' => '\v',
  'a' => '\x07',
  '0' => '\x00',
  _ => ch,
};

final class _YaccPrologue {
  const _YaccPrologue();
}

final class _YaccEpilogue {
  const _YaccEpilogue();
}

final class _YaccStartDecl {
  const _YaccStartDecl(this.symbol);
  final String symbol;
}

final class _YaccSymbolDecl {
  const _YaccSymbolDecl({required this.directive, required this.args});
  final String directive;
  final List<_YaccDeclArg> args;
}

sealed class _YaccDeclArg {
  const _YaccDeclArg();
}

final class _YaccArgSkip extends _YaccDeclArg {
  const _YaccArgSkip();
}

final class _YaccArgChar extends _YaccDeclArg {
  const _YaccArgChar(this.value);
  final String value;
}

final class _YaccArgString extends _YaccDeclArg {
  const _YaccArgString(this.value);
  final String value;
}

final class _YaccArgI18n extends _YaccDeclArg {
  const _YaccArgI18n(this.value);
  final String value;
}

final class _YaccArgIdent extends _YaccDeclArg {
  const _YaccArgIdent(this.value);
  final String value;
}

final class _YaccRuleNode {
  const _YaccRuleNode({
    required this.name,
    required this.offset,
    required this.length,
    required this.alternatives,
  });
  final String name;
  final int offset;
  final int length;
  final List<_YaccAltNode> alternatives;
}

final class _YaccAltNode {
  const _YaccAltNode(this.items);
  final List<Object?> items;
}

final class _YaccSkipItem {
  const _YaccSkipItem();
}

final class _YaccEmptyItem {
  const _YaccEmptyItem();
}

final class _YaccCharItem {
  const _YaccCharItem(this.value);
  final String value;
}

final class _YaccStringItem {
  const _YaccStringItem(this.value);
  final String value;
}

final class _YaccSymbolItem {
  const _YaccSymbolItem(this.name);
  final String name;
}

final class _YaccPrecItem {
  const _YaccPrecItem(this.symbol);
  final String symbol;
}

final class _TokenAlias {
  const _TokenAlias(this.text, {required this.isI18n});
  final String text;
  final bool isI18n;
}

final class _PrecInfo {
  const _PrecInfo(this.level, this.assoc);
  final int level;
  final OperatorAssociativity assoc;
}

final Parser<Object?> _yaccParser = YaccGrammarDefinition().build();

/// Imports a single Yacc / Bison (`.y` / `.yacc`) grammar into a [GrammarModel].
GrammarModel importYaccGrammar(
  String source, {
  String? name,
  GrammarImportOptions options = const GrammarImportOptions(),
}) => importYaccGrammars([
  GrammarImportSource(content: source, name: name),
], options: options);

/// Imports one or more Yacc / Bison sources into a [GrammarModel] using
/// [YaccGrammarDefinition].
GrammarModel importYaccGrammars(
  List<GrammarImportSource> sources, {
  GrammarImportOptions options = const GrammarImportOptions(),
}) {
  if (sources.isEmpty) {
    throw ArgumentError('At least one Yacc/Bison source is required.');
  }
  final primary = sources.first;
  final filePath = primary.path ?? '${primary.name ?? 'grammar'}.y';
  final result = _yaccParser.parse(primary.content);
  if (result is Failure) {
    final loc = primary.content.locationAt(result.position);
    return GrammarModel(
      name: options.name ?? primary.name ?? 'YaccGrammar',
      startRule: options.startRule ?? 'start',
      rules: const [],
      diagnostics: [
        GrammarDiagnostic(
          severity: GrammarDiagnosticSeverity.error,
          message:
              'Yacc/Bison parse error at line ${loc.line}, column ${loc.column}: '
              '${result.message}',
        ),
      ],
    );
  }

  final (rawDecls, _, rawRules, rawEpilogue, _) =
      result.value as (Object?, Object?, Object?, Object?, Object?);
  final declItems = rawDecls! as List<Object?>;
  final ruleNodes = (rawRules as List?)?.cast<_YaccRuleNode>() ?? const [];
  final hasEpilogue = rawEpilogue != null;

  final diagnostics = <GrammarDiagnostic>[];
  String? startSymbol;
  final precedence = <String, _PrecInfo>{};
  final tokenAliases = <String, _TokenAlias>{};
  final declaredTerminals = <String>{};
  var precLevel = 0;

  for (final item in declItems) {
    if (item is _YaccPrologue) {
      diagnostics.add(
        const GrammarDiagnostic(
          severity: GrammarDiagnosticSeverity.info,
          message: 'Skipped Yacc/Bison %{ ... %} C/C++ prologue.',
        ),
      );
    } else if (item is _YaccStartDecl) {
      startSymbol = item.symbol;
    } else if (item is _YaccSymbolDecl) {
      _PrecInfo? prec;
      final isTerminal =
          item.directive != '%nterm' && item.directive != '%type';
      switch (item.directive) {
        case '%left':
          precLevel++;
          prec = _PrecInfo(precLevel, OperatorAssociativity.left);
        case '%right':
          precLevel++;
          prec = _PrecInfo(precLevel, OperatorAssociativity.right);
        case '%nonassoc' || '%binary':
          precLevel++;
          prec = _PrecInfo(precLevel, OperatorAssociativity.nonAssoc);
        case '%precedence':
          precLevel++;
          prec = _PrecInfo(precLevel, OperatorAssociativity.left);
      }
      String? lastIdent;
      for (final arg in item.args) {
        switch (arg) {
          case _YaccArgIdent(:final value):
            lastIdent = value;
            if (isTerminal) declaredTerminals.add(value);
            if (prec != null) precedence[value] = prec;
          case _YaccArgChar(:final value):
            if (prec != null) precedence[value] = prec;
          case _YaccArgString(:final value):
            if (lastIdent != null) {
              tokenAliases[lastIdent] = _TokenAlias(value, isI18n: false);
            }
            if (prec != null) precedence[value] = prec;
          case _YaccArgI18n(:final value):
            if (lastIdent != null) {
              tokenAliases[lastIdent] = _TokenAlias(value, isI18n: true);
            }
          case _YaccArgSkip():
            break;
        }
      }
    }
  }

  if (hasEpilogue) {
    diagnostics.add(
      const GrammarDiagnostic(
        severity: GrammarDiagnosticSeverity.info,
        message: 'Skipped Yacc/Bison C/C++ epilogue section after second %%.',
      ),
    );
  }

  final ruleMap = <String, List<GrammarExpr>>{};
  final ruleOrder = <String>[];
  final ruleSpans = <String, GrammarSourceSpan>{};
  final rulePrecHints = <String, Map<int, int>>{};
  final ruleAssocHints = <String, Map<int, OperatorAssociativity>>{};
  final usedStringLiterals = <String>{};

  for (final r in ruleNodes) {
    if (!ruleOrder.contains(r.name)) {
      ruleOrder.add(r.name);
      final loc = primary.content.locationAt(r.offset);
      ruleSpans[r.name] = GrammarSourceSpan(
        filePath: filePath,
        offset: r.offset,
        length: r.length,
        line: loc.line,
        column: loc.column,
      );
    }
    final alts = ruleMap.putIfAbsent(r.name, () => []);
    for (final altNode in r.alternatives) {
      final elems = <GrammarExpr>[];
      final terminals = <String>[];
      String? precSymbol;

      for (final item in altNode.items) {
        switch (item) {
          case _YaccSkipItem():
            break;
          case _YaccEmptyItem():
            elems.add(const BuiltinCharExpr(BuiltinChar.epsilon));
          case _YaccCharItem(:final value):
            elems.add(StringLiteralExpr(value));
            terminals.add(value);
          case _YaccStringItem(:final value):
            usedStringLiterals.add(value);
            elems.add(StringLiteralExpr(value));
            terminals.add(value);
          case _YaccPrecItem(:final symbol):
            precSymbol = symbol;
          case _YaccSymbolItem(:final name):
            if (name == 'error') {
              diagnostics.add(
                GrammarDiagnostic(
                  severity: GrammarDiagnosticSeverity.info,
                  ruleName: r.name,
                  message:
                      'Yacc/Bison built-in error recovery token mapped to '
                      'failure().',
                ),
              );
              elems.add(const FailureExpr('Yacc error recovery token'));
            } else if (name == 'YYEOF') {
              elems.add(const BuiltinCharExpr(BuiltinChar.eof));
            } else {
              elems.add(RefExpr(name));
              if (declaredTerminals.contains(name)) terminals.add(name);
            }
        }
      }

      final expr = elems.isEmpty
          ? const BuiltinCharExpr(BuiltinChar.epsilon)
          : (elems.length == 1 ? elems.first : SequenceExpr(elems));
      final idx = alts.length;
      alts.add(expr);

      final precSym = precSymbol;
      if (precSym != null) {
        final info = precedence[precSym];
        if (info != null) {
          rulePrecHints.putIfAbsent(r.name, () => {})[idx] = info.level;
          ruleAssocHints.putIfAbsent(r.name, () => {})[idx] = info.assoc;
        }
      } else {
        for (final sym in terminals.reversed) {
          final info = precedence[sym];
          if (info != null) {
            rulePrecHints.putIfAbsent(r.name, () => {})[idx] = info.level;
            ruleAssocHints.putIfAbsent(r.name, () => {})[idx] = info.assoc;
            break;
          }
        }
      }
    }
  }

  final definedRules = ruleOrder.toSet();
  final rules = <GrammarRule>[];
  final precedenceHints = <String, OperatorPrecedenceMetadata>{};

  for (final name in ruleOrder) {
    final alts = ruleMap[name]!;
    final body = alts.length == 1 ? alts.first : ChoiceExpr(alts);
    rules.add(
      GrammarRule(
        name: name,
        body: body,
        role: GrammarRuleRole.parser,
        span: ruleSpans[name],
      ),
    );
    final precMap = rulePrecHints[name];
    final assocMap = ruleAssocHints[name];
    if (precMap != null && precMap.isNotEmpty) {
      precedenceHints[name] = OperatorPrecedenceMetadata(
        alternativePrecedence: precMap,
        alternativeAssociativity: assocMap ?? const {},
        orderedHighToLow: false,
      );
    }
  }

  final referencedTokens = <String>{};
  for (final rule in rules) {
    transformExpr(rule.body, (node) {
      if (node is RefExpr && !definedRules.contains(node.name)) {
        referencedTokens.add(node.name);
      }
      return node;
    });
  }

  final stubTokens = <String>[];
  for (final tok in referencedTokens) {
    if (tok == 'YYEOF') continue;
    final alias = tokenAliases[tok];
    if (alias != null &&
        !alias.isI18n &&
        usedStringLiterals.contains(alias.text)) {
      rules.add(
        GrammarRule(
          name: tok,
          body: StringLiteralExpr(alias.text),
          role: GrammarRuleRole.lexer,
        ),
      );
      continue;
    }
    stubTokens.add(tok);
    rules.add(
      GrammarRule(
        name: tok,
        body: FailureExpr('TODO: define lexer token $tok'),
        role: GrammarRuleRole.stub,
      ),
    );
  }

  if (stubTokens.isNotEmpty) {
    stubTokens.sort();
    diagnostics.add(
      GrammarDiagnostic(
        severity: GrammarDiagnosticSeverity.warning,
        message:
            'Synthesized stub rules for undefined Yacc/Bison lexer tokens: '
            '${stubTokens.join(', ')}.',
      ),
    );
  }

  final startRule =
      options.startRule ??
      startSymbol ??
      (ruleOrder.isNotEmpty ? ruleOrder.first : 'start');

  var model = GrammarModel(
    name: options.name ?? primary.name ?? 'YaccGrammar',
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
