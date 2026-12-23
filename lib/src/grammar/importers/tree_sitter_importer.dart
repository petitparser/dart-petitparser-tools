import 'dart:convert';

import 'package:petitparser/petitparser.dart';

import '../grammar_model.dart';
import '../left_recursion.dart';
import '../regex_parser.dart';
import 'grammar_importer.dart';

/// PetitParser `GrammarDefinition` for Tree-sitter `grammar.js` files.
///
/// Regex literals `/.../` appear exclusively in [primary] expression position
/// while binary `/` division appears exclusively in [multiplicative] infix
/// position, eliminating the need for a stateful hand-written lexer.
///
/// Exposed publicly so tooling and tests can verify
/// `linter(TreeSitterJsGrammarDefinition().build())`.
final class TreeSitterJsGrammarDefinition extends GrammarDefinition {
  Parser<Object?> _lex(Parser<Object?> p) => p.skip(before: ref0(hidden));

  @override
  Parser<Object?> start() =>
      [ref0(statement).star(), ref0(hidden)].toSequenceParser().end();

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

  // -------------------------------------------------------------------------
  // Statements
  // -------------------------------------------------------------------------

  Parser<Object?> statement() => [
    ref0(varDecl),
    ref0(functionDecl),
    ref0(moduleExportsStmt),
    ref0(returnStmt),
    ref0(exprStmt),
    _lex(char(';')).map((_) => const _JsNoop()),
  ].toChoiceParser();

  Parser<Object?> varDecl() =>
      [
        [ref0(kwConst), ref0(kwLet), ref0(kwVar)].toChoiceParser(),
        ref0(ident),
        _lex(char('=')),
        ref0(expression),
        _lex(char(';')).optional(),
      ].toSequenceParser().map(
        (parts) => _JsVarDecl(parts[1]! as String, parts[3]! as _JsExpr),
      );

  Parser<Object?> functionDecl() =>
      [
        ref0(kwFunction),
        ref0(ident),
        ref0(paramList),
        ref0(block),
      ].toSequenceParser().map(
        (parts) => _JsFuncDecl(
          parts[1]! as String,
          parts[2]! as List<String>,
          parts[3]! as List<_JsStmt>,
        ),
      );

  Parser<Object?> moduleExportsStmt() => [
    ref0(kwModule),
    _lex(char('.')),
    ref0(kwExports),
    _lex(char('=')),
    ref0(expression),
    _lex(char(';')).optional(),
  ].toSequenceParser().map((parts) => _JsExportsStmt(parts[4]! as _JsExpr));

  Parser<Object?> returnStmt() => [
    ref0(kwReturn),
    ref0(expression).optional(),
    _lex(char(';')).optional(),
  ].toSequenceParser().map((parts) => _JsReturnStmt(parts[1] as _JsExpr?));

  Parser<Object?> exprStmt() => [
    ref0(expression),
    _lex(char(';')).optional(),
  ].toSequenceParser().map((parts) => _JsExprStmt(parts[0]! as _JsExpr));

  Parser<Object?> block() => [
    _lex(char('{')),
    ref0(statement).star(),
    _lex(char('}')),
  ].toSequenceParser().pick(1).map((list) => (list! as List).cast<_JsStmt>());

  Parser<Object?> paramList() =>
      [
        _lex(char('(')),
        ref0(ident).starSeparated(_lex(char(','))),
        _lex(char(',')).optional(),
        _lex(char(')')),
      ].toSequenceParser().map(
        (parts) => (parts[1]! as SeparatedList<Object?, Object?>).elements
            .cast<String>()
            .toList(growable: false),
      );

  // -------------------------------------------------------------------------
  // Expressions (PEG distinguishes regex literals from `/` division cleanly)
  // -------------------------------------------------------------------------

  Parser<Object?> expression() =>
      [ref0(arrowFunction), ref0(additive)].toChoiceParser();

  Parser<Object?> arrowFunction() =>
      [
        [
          ref0(paramList),
          ref0(ident).map((s) => <String>[s as String]),
        ].toChoiceParser(),
        _lex(string('=>')),
        [ref0(block), ref0(expression)].toChoiceParser(),
      ].toSequenceParser().map((parts) {
        final params = (parts[0]! as List).cast<String>();
        final body = parts[2];
        if (body is List<_JsStmt>) {
          return _JsArrowExpr(params, body);
        }
        return _JsArrowExpr(params, [_JsReturnStmt(body as _JsExpr?)]);
      });

  Parser<Object?> additive() =>
      [
        ref0(multiplicative),
        [_lex(anyOf('+-')), ref0(multiplicative)].toSequenceParser().star(),
      ].toSequenceParser().map((parts) {
        var acc = parts[0]! as _JsExpr;
        for (final tail in parts[1]! as List) {
          final pair = tail as List<Object?>;
          acc = _JsBinaryExpr(pair[0]! as String, acc, pair[1]! as _JsExpr);
        }
        return acc;
      });

  Parser<Object?> multiplicative() =>
      [
        ref0(unary),
        [_lex(anyOf('*/')), ref0(unary)].toSequenceParser().star(),
      ].toSequenceParser().map((parts) {
        var acc = parts[0]! as _JsExpr;
        for (final tail in parts[1]! as List) {
          final pair = tail as List<Object?>;
          acc = _JsBinaryExpr(pair[0]! as String, acc, pair[1]! as _JsExpr);
        }
        return acc;
      });

  Parser<Object?> unary() => [
    (
      _lex(char('-')),
      ref0(unary),
    ).toSequenceParser().map((p) => _JsNegExpr(p.$2 as _JsExpr)),
    (ref0(kwNew), ref0(ident), ref0(argList).optional()).toSequenceParser().map(
      (p) => _JsNewExpr(p.$2 as String, (p.$3 as List<_JsArg>?) ?? const []),
    ),
    ref0(postfix),
  ].toChoiceParser();

  Parser<Object?> postfix() =>
      [ref0(primary), ref0(postfixOp).star()].toSequenceParser().map((parts) {
        var acc = parts[0]! as _JsExpr;
        for (final op in parts[1]! as List) {
          acc = switch (op) {
            _MemberOp(:final name) => _JsMemberExpr(acc, name),
            _IndexOp(:final key) => _JsIndexExpr(acc, key),
            _CallOp(:final args) => _JsCallExpr(acc, args),
            _ => acc,
          };
        }
        return acc;
      });

  Parser<Object?> postfixOp() => [
    (
      _lex(char('.')),
      ref0(ident),
    ).toSequenceParser().map((p) => _MemberOp(p.$2 as String)),
    [
      _lex(char('[')),
      ref0(expression),
      _lex(char(']')),
    ].toSequenceParser().pick(1).map((k) => _IndexOp(k as _JsExpr)),
    ref0(argList).map((args) => _CallOp(args as List<_JsArg>)),
  ].toChoiceParser();

  Parser<Object?> argList() =>
      [
        _lex(char('(')),
        ref0(argItem).starSeparated(_lex(char(','))),
        _lex(char(',')).optional(),
        _lex(char(')')),
      ].toSequenceParser().map(
        (parts) => (parts[1]! as SeparatedList<Object?, Object?>).elements
            .cast<_JsArg>()
            .toList(growable: false),
      );

  Parser<Object?> argItem() =>
      [_lex(string('...')).optional(), ref0(expression)].toSequenceParser().map(
        (parts) => _JsArg(parts[1]! as _JsExpr, spread: parts[0] != null),
      );

  Parser<Object?> primary() => [
    ref0(regexLiteral),
    ref0(templateLiteral),
    ref0(stringLiteral),
    ref0(numberLiteral),
    ref0(boolOrNull),
    ref0(arrayLiteral),
    ref0(objectLiteral),
    ref0(parenExpr),
    ref0(ident).map((s) => _JsIdentExpr(s as String)),
  ].toChoiceParser();

  Parser<Object?> parenExpr() => [
    _lex(char('(')),
    ref0(expression),
    _lex(char(')')),
  ].toSequenceParser().pick(1);

  Parser<Object?> arrayLiteral() =>
      [
        _lex(char('[')),
        ref0(argItem).starSeparated(_lex(char(','))),
        _lex(char(',')).optional(),
        _lex(char(']')),
      ].toSequenceParser().map(
        (parts) => _JsArrayExpr(
          (parts[1]! as SeparatedList<Object?, Object?>).elements
              .cast<_JsArg>()
              .toList(growable: false),
        ),
      );

  Parser<Object?> objectLiteral() =>
      [
        _lex(char('{')),
        ref0(objectProp).starSeparated(_lex(char(','))),
        _lex(char(',')).optional(),
        _lex(char('}')),
      ].toSequenceParser().map(
        (parts) => _JsObjectExpr(
          (parts[1]! as SeparatedList<Object?, Object?>).elements
              .cast<({String key, _JsExpr? value})>()
              .toList(growable: false),
        ),
      );

  Parser<Object?> objectProp() =>
      [
        [ref0(stringLiteralText), ref0(ident)].toChoiceParser(),
        (
          _lex(char(':')),
          ref0(expression),
        ).toSequenceParser().map((p) => p.$2).optional(),
      ].toSequenceParser().map(
        (parts) => (key: parts[0]! as String, value: parts[1] as _JsExpr?),
      );

  // -------------------------------------------------------------------------
  // Lexical atoms
  // -------------------------------------------------------------------------

  Parser<Object?> _kw(String word) => _lex(
    (string(word), ref0(identPart).not()).toSequenceParser().map((p) => p.$1),
  );

  Parser<Object?> kwConst() => _kw('const');
  Parser<Object?> kwLet() => _kw('let');
  Parser<Object?> kwVar() => _kw('var');
  Parser<Object?> kwFunction() => _kw('function');
  Parser<Object?> kwReturn() => _kw('return');
  Parser<Object?> kwNew() => _kw('new');
  Parser<Object?> kwModule() => _kw('module');
  Parser<Object?> kwExports() => _kw('exports');

  Parser<Object?> identPart() => pattern(r'A-Za-z0-9_$');

  Parser<Object?> ident() => _lex(
    (
      pattern(r'A-Za-z_$'),
      pattern(r'A-Za-z0-9_$').starString(),
    ).toSequenceParser().map((p) => '${p.$1}${p.$2}'),
  );

  Parser<Object?> boolOrNull() => [
    _kw('true').map((_) => const _JsLiteralExpr(true)),
    _kw('false').map((_) => const _JsLiteralExpr(false)),
    _kw('null').map((_) => const _JsLiteralExpr(null)),
    _kw('undefined').map((_) => const _JsLiteralExpr(null)),
  ].toChoiceParser();

  Parser<Object?> numberLiteral() => _lex(
    [
      digit().plusString(),
      (char('.'), digit().plusString()).toSequenceParser().optional(),
    ].toSequenceParser().map((parts) {
      final frac = parts[1] as (String, String)?;
      final raw = frac == null ? parts[0]! as String : '${parts[0]}.${frac.$2}';
      return _JsLiteralExpr(num.parse(raw));
    }),
  );

  Parser<Object?> stringLiteral() =>
      ref0(stringLiteralText).map(_JsLiteralExpr.new);

  Parser<Object?> stringLiteralText() => _lex(
    [ref0(singleQuotedString), ref0(doubleQuotedString)].toChoiceParser(),
  );

  Parser<Object?> singleQuotedString() => [
    char("'"),
    [
      (char(r'\'), ref0(jsEscape)).toSequenceParser().map((p) => p.$2),
      pattern(r"^'\"),
    ].toChoiceParser().star(),
    char("'"),
  ].toSequenceParser().pick(1).map((chars) => (chars as List).join());

  Parser<Object?> doubleQuotedString() => [
    char('"'),
    [
      (char(r'\'), ref0(jsEscape)).toSequenceParser().map((p) => p.$2),
      pattern(r'^"\'),
    ].toChoiceParser().star(),
    char('"'),
  ].toSequenceParser().pick(1).map((chars) => (chars as List).join());

  Parser<Object?> jsEscape() => [
    [string('u{'), pattern('0-9A-Fa-f').plusString(), char('}')]
        .toSequenceParser()
        .pick(1)
        .map((hex) => String.fromCharCode(int.parse(hex, radix: 16))),
    (char('u'), pattern('0-9A-Fa-f').timesString(4)).toSequenceParser().map(
      (p) => String.fromCharCode(int.parse(p.$2, radix: 16)),
    ),
    (char('x'), pattern('0-9A-Fa-f').timesString(2)).toSequenceParser().map(
      (p) => String.fromCharCode(int.parse(p.$2, radix: 16)),
    ),
    any().map(
      (s) => switch (s) {
        'n' => '\n',
        'r' => '\r',
        't' => '\t',
        'b' => '\b',
        'f' => '\f',
        _ => s,
      },
    ),
  ].toChoiceParser();

  Parser<Object?> templateLiteral() => _lex(
    [
          char('`'),
          [
            (char(r'\'), any()).toSequenceParser().map((p) => '${p.$1}${p.$2}'),
            pattern('`').neg(),
          ].toChoiceParser().star(),
          char('`'),
        ]
        .toSequenceParser()
        .pick(1)
        .map((chars) => _JsTemplateExpr((chars as List).join())),
  );

  Parser<Object?> regexLiteral() => _lex(
    [
      char('/'),
      anyOf('/*').not(),
      [
        ref0(regexCharClassRaw),
        (char(r'\'), any()).toSequenceParser().map((p) => '${p.$1}${p.$2}'),
        pattern(r'^/\['),
      ].toChoiceParser().star(),
      char('/'),
      letter().starString(),
    ].toSequenceParser().map(
      (parts) => _JsRegexExpr((parts[2] as List).join(), parts[4] as String),
    ),
  );

  Parser<Object?> regexCharClassRaw() => [
    char('['),
    [
      (char(r'\'), any()).toSequenceParser().map((p) => '${p.$1}${p.$2}'),
      pattern(r'^]\'),
    ].toChoiceParser().star(),
    char(']'),
  ].toSequenceParser().map((parts) => '[${(parts[1] as List).join()}]');
}

// ---------------------------------------------------------------------------
// Typed JS AST produced by TreeSitterJsGrammarDefinition
// ---------------------------------------------------------------------------

sealed class _JsStmt {
  const _JsStmt();
}

final class _JsNoop extends _JsStmt {
  const _JsNoop();
}

final class _JsVarDecl extends _JsStmt {
  const _JsVarDecl(this.name, this.init);
  final String name;
  final _JsExpr init;
}

final class _JsFuncDecl extends _JsStmt {
  const _JsFuncDecl(this.name, this.params, this.body);
  final String name;
  final List<String> params;
  final List<_JsStmt> body;
}

final class _JsExportsStmt extends _JsStmt {
  const _JsExportsStmt(this.expr);
  final _JsExpr expr;
}

final class _JsReturnStmt extends _JsStmt {
  const _JsReturnStmt(this.expr);
  final _JsExpr? expr;
}

final class _JsExprStmt extends _JsStmt {
  const _JsExprStmt(this.expr);
  final _JsExpr expr;
}

sealed class _JsExpr {
  const _JsExpr();
}

final class _JsLiteralExpr extends _JsExpr {
  const _JsLiteralExpr(this.value);
  final Object? value;
}

final class _JsTemplateExpr extends _JsExpr {
  const _JsTemplateExpr(this.raw);
  final String raw;
}

final class _JsRegexExpr extends _JsExpr {
  const _JsRegexExpr(this.pattern, this.flags);
  final String pattern;
  final String flags;
}

final class _JsIdentExpr extends _JsExpr {
  const _JsIdentExpr(this.name);
  final String name;
}

final class _JsNegExpr extends _JsExpr {
  const _JsNegExpr(this.inner);
  final _JsExpr inner;
}

final class _JsBinaryExpr extends _JsExpr {
  const _JsBinaryExpr(this.op, this.left, this.right);
  final String op;
  final _JsExpr left;
  final _JsExpr right;
}

final class _JsArrayExpr extends _JsExpr {
  const _JsArrayExpr(this.items);
  final List<_JsArg> items;
}

final class _JsObjectExpr extends _JsExpr {
  const _JsObjectExpr(this.props);
  final List<({String key, _JsExpr? value})> props;
}

final class _JsArrowExpr extends _JsExpr {
  const _JsArrowExpr(this.params, this.body);
  final List<String> params;
  final List<_JsStmt> body;
}

final class _JsMemberExpr extends _JsExpr {
  const _JsMemberExpr(this.target, this.name);
  final _JsExpr target;
  final String name;
}

final class _JsIndexExpr extends _JsExpr {
  const _JsIndexExpr(this.target, this.key);
  final _JsExpr target;
  final _JsExpr key;
}

final class _JsCallExpr extends _JsExpr {
  const _JsCallExpr(this.callee, this.args);
  final _JsExpr callee;
  final List<_JsArg> args;
}

final class _JsNewExpr extends _JsExpr {
  const _JsNewExpr(this.className, this.args);
  final String className;
  final List<_JsArg> args;
}

final class _JsArg {
  const _JsArg(this.expr, {required this.spread});
  final _JsExpr expr;
  final bool spread;
}

final class _MemberOp {
  const _MemberOp(this.name);
  final String name;
}

final class _IndexOp {
  const _IndexOp(this.key);
  final _JsExpr key;
}

final class _CallOp {
  const _CallOp(this.args);
  final List<_JsArg> args;
}

final Parser<Object?> _treeSitterJsParser = TreeSitterJsGrammarDefinition()
    .build();

/// Imports a Tree-sitter `grammar.js` file using [TreeSitterJsGrammarDefinition]
/// and a pure-Dart bounded static evaluator (zero Node.js required; safe in
/// untrusted workspaces).
GrammarModel importTreeSitterGrammar(
  String source, {
  String? name,
  GrammarImportOptions options = const GrammarImportOptions(),
}) {
  final diagnostics = <GrammarDiagnostic>[];
  final parsed = _treeSitterJsParser.parse(source);
  if (parsed is Failure) {
    final loc = source.locationAt(parsed.position);
    diagnostics.add(
      GrammarDiagnostic(
        severity: GrammarDiagnosticSeverity.error,
        message:
            'Failed to parse grammar.js at line ${loc.line}, '
            'column ${loc.column}: ${parsed.message}. Provide src/grammar.json '
            'for heavily dynamic Tree-sitter grammars.',
      ),
    );
    return GrammarModel(
      name: options.name ?? name ?? 'TreeSitterGrammar',
      startRule: options.startRule ?? 'start',
      rules: const [],
      diagnostics: diagnostics,
    );
  }

  final stmts = ((parsed.value as List<Object?>)[0]! as List).cast<_JsStmt>();
  final spec = _JsAstEvaluator(diagnostics).evaluate(stmts);
  if (spec == null) {
    diagnostics.add(
      const GrammarDiagnostic(
        severity: GrammarDiagnosticSeverity.error,
        message:
            'Unable to evaluate grammar({ ... }) in grammar.js. Provide '
            'src/grammar.json for heavily dynamic Tree-sitter grammars.',
      ),
    );
    return GrammarModel(
      name: options.name ?? name ?? 'TreeSitterGrammar',
      startRule: options.startRule ?? 'start',
      rules: const [],
      diagnostics: diagnostics,
    );
  }

  return _buildTreeSitterModel(
    grammarName: options.name ?? spec.name ?? name ?? 'TreeSitterGrammar',
    ruleMap: spec.rules,
    extras: spec.extras,
    externals: spec.externals,
    diagnostics: diagnostics,
    options: options,
    precedenceHints: spec.precedenceHints,
  );
}

/// Imports a compiled Tree-sitter `src/grammar.json` AST directly.
GrammarModel importTreeSitterJsonGrammar(
  String source, {
  String? name,
  GrammarImportOptions options = const GrammarImportOptions(),
}) {
  final decoded = jsonDecode(source);
  if (decoded is! Map<String, Object?>) {
    throw const FormatException(
      'Expected a JSON object for Tree-sitter grammar.json.',
    );
  }
  final diagnostics = <GrammarDiagnostic>[];
  final rawRules = decoded['rules'];
  if (rawRules is! Map<String, Object?>) {
    throw const FormatException('grammar.json missing "rules" object.');
  }

  final ruleMap = <String, GrammarExpr>{};
  final precedenceHints = <String, OperatorPrecedenceMetadata>{};
  for (final entry in rawRules.entries) {
    final hintCollector = _PrecCollector();
    final expr = _decodeJsonRule(
      entry.value,
      ruleName: entry.key,
      diagnostics: diagnostics,
      precCollector: hintCollector,
    );
    ruleMap[entry.key] = expr;
    final meta = hintCollector.toMetadata();
    if (meta != null) precedenceHints[entry.key] = meta;
  }

  final rawExtras = decoded['extras'];
  final extras = rawExtras is List
      ? rawExtras
            .map(
              (e) => _decodeJsonRule(
                e,
                ruleName: '_extras',
                diagnostics: diagnostics,
              ),
            )
            .toList(growable: false)
      : <GrammarExpr>[parseJsRegex(r'\s', ruleName: '_extras')];

  final rawExternals = decoded['externals'];
  final externals = <String>[];
  if (rawExternals is List) {
    for (final ext in rawExternals) {
      if (ext is Map<String, Object?> && ext['type'] == 'SYMBOL') {
        final sym = ext['name'];
        if (sym is String) externals.add(sym);
      }
    }
  }

  return _buildTreeSitterModel(
    grammarName:
        options.name ??
        (decoded['name'] as String?) ??
        name ??
        'TreeSitterGrammar',
    ruleMap: ruleMap,
    extras: extras,
    externals: externals,
    diagnostics: diagnostics,
    options: options,
    precedenceHints: precedenceHints,
  );
}

GrammarModel _buildTreeSitterModel({
  required String grammarName,
  required Map<String, GrammarExpr> ruleMap,
  required List<GrammarExpr> extras,
  required List<String> externals,
  required List<GrammarDiagnostic> diagnostics,
  required GrammarImportOptions options,
  required Map<String, OperatorPrecedenceMetadata> precedenceHints,
}) {
  final useTrim =
      options.triviaStrategy == TriviaStrategy.trim && extras.isNotEmpty;
  final triviaRef = RefExpr('_trivia');
  final rules = <GrammarRule>[];

  for (final entry in ruleMap.entries) {
    final body = useTrim
        ? _applyExtrasTrim(entry.value, triviaRef)
        : entry.value;
    rules.add(
      GrammarRule(name: entry.key, body: body, role: GrammarRuleRole.parser),
    );
  }

  for (final ext in externals) {
    if (ruleMap.containsKey(ext)) continue;
    diagnostics.add(
      GrammarDiagnostic(
        severity: GrammarDiagnosticSeverity.warning,
        ruleName: ext,
        message: 'External Tree-sitter scanner symbol "$ext" emitted as stub.',
      ),
    );
    rules.add(
      GrammarRule(
        name: ext,
        body: FailureExpr('External Tree-sitter symbol "$ext"'),
        role: GrammarRuleRole.stub,
      ),
    );
  }

  if (useTrim) {
    final triviaBody = extras.length == 1 ? extras.first : ChoiceExpr(extras);
    rules.add(
      GrammarRule(
        name: '_trivia',
        body: triviaBody,
        role: GrammarRuleRole.trivia,
        comment: 'Synthesized from Tree-sitter extras.',
      ),
    );
  }

  final startRule =
      options.startRule ?? (ruleMap.isNotEmpty ? ruleMap.keys.first : 'start');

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

const String _immediateMarker = '@tree-sitter-immediate';

GrammarExpr _applyExtrasTrim(GrammarExpr expr, GrammarExpr trivia) {
  return switch (expr) {
    CommentExpr(:final child, text: _immediateMarker) => ModifierExpr(
      child,
      GrammarModifier.flatten,
    ),
    ModifierExpr(modifier: GrammarModifier.token, :final child) => ModifierExpr(
      ModifierExpr(child, GrammarModifier.flatten),
      GrammarModifier.trim,
      argument: trivia,
    ),
    ModifierExpr(modifier: GrammarModifier.flatten) => ModifierExpr(
      expr,
      GrammarModifier.trim,
      argument: trivia,
    ),
    StringLiteralExpr(:final value) when value.isNotEmpty => ModifierExpr(
      expr,
      GrammarModifier.trim,
      argument: trivia,
    ),
    CharClassExpr() => ModifierExpr(
      expr,
      GrammarModifier.trim,
      argument: trivia,
    ),
    SequenceExpr(:final children) => SequenceExpr([
      for (final c in children) _applyExtrasTrim(c, trivia),
    ]),
    ChoiceExpr(:final children) => ChoiceExpr([
      for (final c in children) _applyExtrasTrim(c, trivia),
    ]),
    RepeatExpr(
      :final child,
      :final min,
      :final max,
      :final mode,
      :final limit,
      :final asString,
    ) =>
      RepeatExpr(
        _applyExtrasTrim(child, trivia),
        min: min,
        max: max,
        mode: mode,
        limit: limit,
        asString: asString,
      ),
    OptionalExpr(:final child) => OptionalExpr(_applyExtrasTrim(child, trivia)),
    _ => expr,
  };
}

final class _PrecCollector {
  final Map<int, OperatorAssociativity> assoc = {};
  final Map<int, int> prec = {};

  void record(int branchIndex, OperatorAssociativity? a, int? p) {
    if (a != null) assoc[branchIndex] = a;
    if (p != null) prec[branchIndex] = p;
  }

  OperatorPrecedenceMetadata? toMetadata() {
    if (assoc.isEmpty && prec.isEmpty) return null;
    return OperatorPrecedenceMetadata(
      alternativeAssociativity: assoc,
      alternativePrecedence: prec,
      orderedHighToLow: false,
    );
  }
}

GrammarExpr _decodeJsonRule(
  Object? node, {
  required String ruleName,
  required List<GrammarDiagnostic> diagnostics,
  _PrecCollector? precCollector,
  bool isTopChoice = true,
}) {
  if (node is! Map<String, Object?>) {
    return const BuiltinCharExpr(BuiltinChar.epsilon);
  }
  final type = node['type'];
  switch (type) {
    case 'BLANK':
      return const BuiltinCharExpr(BuiltinChar.epsilon);
    case 'STRING':
      return StringLiteralExpr(node['value'] as String? ?? '');
    case 'PATTERN':
      return parseJsRegex(
        node['value'] as String? ?? '',
        flags: node['flags'] as String? ?? '',
        ruleName: ruleName,
        diagnostics: diagnostics,
      );
    case 'SYMBOL':
      return RefExpr(node['name'] as String? ?? '');
    case 'SEQ':
      final members = (node['members'] as List? ?? const [])
          .map(
            (m) => _decodeJsonRule(
              m,
              ruleName: ruleName,
              diagnostics: diagnostics,
              isTopChoice: false,
            ),
          )
          .toList(growable: false);
      return members.length == 1 ? members.first : SequenceExpr(members);
    case 'CHOICE':
      final rawMembers = node['members'] as List? ?? const [];
      final members = <GrammarExpr>[];
      for (var i = 0; i < rawMembers.length; i++) {
        final m = rawMembers[i];
        if (isTopChoice && precCollector != null && m is Map<String, Object?>) {
          final mType = m['type'];
          final mVal = m['value'];
          final p = mVal is num ? mVal.toInt() : null;
          if (mType == 'PREC_LEFT') {
            precCollector.record(i, OperatorAssociativity.left, p);
          } else if (mType == 'PREC_RIGHT') {
            precCollector.record(i, OperatorAssociativity.right, p);
          } else if (mType == 'PREC' || mType == 'PREC_DYNAMIC') {
            precCollector.record(i, null, p);
          }
        }
        members.add(
          _decodeJsonRule(
            m,
            ruleName: ruleName,
            diagnostics: diagnostics,
            isTopChoice: false,
          ),
        );
      }
      return members.length == 1 ? members.first : ChoiceExpr(members);
    case 'REPEAT':
      return RepeatExpr(
        _decodeJsonRule(
          node['content'],
          ruleName: ruleName,
          diagnostics: diagnostics,
          isTopChoice: false,
        ),
        min: 0,
      );
    case 'REPEAT1':
      return RepeatExpr(
        _decodeJsonRule(
          node['content'],
          ruleName: ruleName,
          diagnostics: diagnostics,
          isTopChoice: false,
        ),
        min: 1,
      );
    case 'TOKEN':
      return ModifierExpr(
        _decodeJsonRule(
          node['content'],
          ruleName: ruleName,
          diagnostics: diagnostics,
          isTopChoice: false,
        ),
        GrammarModifier.token,
      );
    case 'IMMEDIATE_TOKEN':
      return CommentExpr(
        _decodeJsonRule(
          node['content'],
          ruleName: ruleName,
          diagnostics: diagnostics,
          isTopChoice: false,
        ),
        _immediateMarker,
      );
    case 'FIELD':
    case 'ALIAS':
    case 'PREC':
    case 'PREC_LEFT':
    case 'PREC_RIGHT':
    case 'PREC_DYNAMIC':
    case 'RESERVED':
      return _decodeJsonRule(
        node['content'],
        ruleName: ruleName,
        diagnostics: diagnostics,
        isTopChoice: false,
      );
    default:
      diagnostics.add(
        GrammarDiagnostic(
          severity: GrammarDiagnosticSeverity.warning,
          ruleName: ruleName,
          message: 'Unknown Tree-sitter JSON node type "$type".',
        ),
      );
      return FailureExpr('Unknown Tree-sitter node: $type');
  }
}

// ---------------------------------------------------------------------------
// Bounded static evaluator over typed JS AST
// ---------------------------------------------------------------------------

final class _GrammarSpec {
  const _GrammarSpec({
    required this.name,
    required this.rules,
    required this.extras,
    required this.externals,
    required this.precedenceHints,
  });
  final String? name;
  final Map<String, GrammarExpr> rules;
  final List<GrammarExpr> extras;
  final List<String> externals;
  final Map<String, OperatorPrecedenceMetadata> precedenceHints;
}

final class _JsFunc {
  const _JsFunc(this.params, this.body, this.closureEnv);
  final List<String> params;
  final List<_JsStmt> body;
  final Map<String, Object?> closureEnv;
}

final class _RuleProxy {
  const _RuleProxy(this.name);
  final String name;
}

final class _DslRef {
  const _DslRef(this.name);
  final String name;
}

final class _PrecWrap {
  const _PrecWrap(this.assoc, this.level, this.expr);
  final OperatorAssociativity? assoc;
  final int? level;
  final GrammarExpr expr;
}

final class _ChoiceWithPrec {
  const _ChoiceWithPrec(this.children, this.meta);
  final List<GrammarExpr> children;
  final OperatorPrecedenceMetadata meta;
}

final class _JsAstEvaluator {
  _JsAstEvaluator(this.diagnostics);

  static const int _maxDepth = 32;
  static const int _maxUnroll = 256;

  final List<GrammarDiagnostic> diagnostics;
  int _depth = 0;

  _GrammarSpec? evaluate(List<_JsStmt> stmts) {
    final env = <String, Object?>{};
    _GrammarSpec? spec;
    for (final stmt in stmts) {
      switch (stmt) {
        case _JsVarDecl(:final name, :final init):
          env[name] = _eval(init, env);
        case _JsFuncDecl(:final name, :final params, :final body):
          env[name] = _JsFunc(params, body, Map<String, Object?>.of(env));
        case _JsExportsStmt(:final expr):
          final val = _eval(expr, env);
          if (val is _GrammarSpec) spec = val;
        case _JsExprStmt(:final expr):
          _eval(expr, env);
        case _JsReturnStmt():
        case _JsNoop():
          break;
      }
    }
    return spec;
  }

  Object? _eval(_JsExpr expr, Map<String, Object?> env) {
    if (++_depth > _maxDepth) {
      _depth--;
      return const FailureExpr('Static evaluation depth limit exceeded');
    }
    try {
      switch (expr) {
        case _JsLiteralExpr(:final value):
          return value;
        case _JsTemplateExpr(:final raw):
          return _interpolate(raw, env);
        case _JsRegexExpr(:final pattern, :final flags):
          return (pattern: pattern, flags: flags);
        case _JsIdentExpr(:final name):
          if (env.containsKey(name)) return env[name];
          return _DslRef(name);
        case _JsNegExpr(:final inner):
          final v = _eval(inner, env);
          return v is num ? -v : 0;
        case _JsBinaryExpr(:final op, :final left, :final right):
          final l = _eval(left, env);
          final r = _eval(right, env);
          return switch (op) {
            '+' =>
              (l is String || r is String)
                  ? '${l ?? ''}${r ?? ''}'
                  : (l is num && r is num ? l + r : null),
            '-' => l is num && r is num ? l - r : null,
            '*' => l is num && r is num ? l * r : null,
            '/' => l is num && r is num && r != 0 ? l / r : null,
            _ => null,
          };
        case _JsArrayExpr(:final items):
          final list = <Object?>[];
          for (final item in items) {
            final v = _eval(item.expr, env);
            if (item.spread && v is List) {
              if (list.length + v.length <= _maxUnroll) list.addAll(v);
            } else if (list.length < _maxUnroll) {
              list.add(v);
            }
          }
          return list;
        case _JsObjectExpr(:final props):
          return <String, Object?>{
            for (final prop in props)
              prop.key: prop.value == null
                  ? env[prop.key]
                  : _eval(prop.value!, env),
          };
        case _JsArrowExpr(:final params, :final body):
          return _JsFunc(params, body, Map<String, Object?>.of(env));
        case _JsMemberExpr(:final target, :final name):
          final t = _eval(target, env);
          if (t is _RuleProxy) return _RuleProxy(name);
          if (t is _DslRef) return _DslRef('${t.name}.$name');
          if (t is Map) return t[name];
          return null;
        case _JsIndexExpr(:final target, :final key):
          final t = _eval(target, env);
          final k = _eval(key, env);
          if (t is Map && k != null) return t['$k'];
          if (t is List && k is num) {
            final idx = k.toInt();
            return idx >= 0 && idx < t.length ? t[idx] : null;
          }
          return null;
        case _JsNewExpr(:final className, :final args):
          final evalArgs = _evalArgs(args, env);
          if (className == 'RegExp' && evalArgs.isNotEmpty) {
            return (
              pattern: '${evalArgs.first ?? ''}',
              flags: evalArgs.length > 1 ? '${evalArgs[1] ?? ''}' : '',
            );
          }
          return null;
        case _JsCallExpr(:final callee, :final args):
          final evalArgs = _evalArgs(args, env);
          if (callee is _JsIdentExpr && callee.name == 'grammar') {
            return _evalGrammarCall(evalArgs, env);
          }
          if (callee is _JsIdentExpr && callee.name == 'require') {
            diagnostics.add(
              GrammarDiagnostic(
                severity: GrammarDiagnosticSeverity.warning,
                message:
                    'External require(${evalArgs.join(', ')}) cannot be loaded '
                    'by the static grammar.js evaluator.',
              ),
            );
            return null;
          }
          if (callee is _JsMemberExpr) {
            final t = _eval(callee.target, env);
            if (t is _DslRef) {
              return _invokeDsl('${t.name}.${callee.name}', evalArgs);
            }
            if (t is List && callee.name == 'map' && evalArgs.isNotEmpty) {
              final fn = evalArgs.first;
              if (fn is _JsFunc) {
                return [
                  for (var i = 0; i < t.length && i < _maxUnroll; i++)
                    _invokeFunc(fn, [t[i], i]),
                ];
              }
            }
            return null;
          }
          final fn = _eval(callee, env);
          if (fn is _DslRef) return _invokeDsl(fn.name, evalArgs);
          if (fn is _JsFunc) return _invokeFunc(fn, evalArgs);
          return null;
      }
    } finally {
      _depth--;
    }
  }

  List<Object?> _evalArgs(List<_JsArg> args, Map<String, Object?> env) {
    final result = <Object?>[];
    for (final arg in args) {
      final v = _eval(arg.expr, env);
      if (arg.spread && v is List) {
        result.addAll(v.take(_maxUnroll));
      } else {
        result.add(v);
      }
    }
    return result;
  }

  Object? _invokeFunc(_JsFunc fn, List<Object?> args) {
    final local = Map<String, Object?>.of(fn.closureEnv);
    for (var i = 0; i < fn.params.length; i++) {
      local[fn.params[i]] = i < args.length ? args[i] : null;
    }
    for (final stmt in fn.body) {
      switch (stmt) {
        case _JsVarDecl(:final name, :final init):
          local[name] = _eval(init, local);
        case _JsFuncDecl(:final name, :final params, :final body):
          local[name] = _JsFunc(params, body, Map<String, Object?>.of(local));
        case _JsReturnStmt(:final expr):
          return expr == null ? null : _eval(expr, local);
        case _JsExprStmt(:final expr):
          _eval(expr, local);
        case _JsExportsStmt():
        case _JsNoop():
          break;
      }
    }
    return null;
  }

  String _interpolate(String raw, Map<String, Object?> env) {
    return raw.replaceAllMapped(RegExp(r'\$\{([A-Za-z_$][A-Za-z0-9_$.]*)\}'), (
      match,
    ) {
      final path = match.group(1)!.split('.');
      Object? cur = env[path.first];
      for (var i = 1; i < path.length; i++) {
        cur = cur is Map ? cur[path[i]] : null;
      }
      if (cur is ({String pattern, String flags})) return cur.pattern;
      return cur == null ? '' : '$cur';
    });
  }

  Object? _invokeDsl(String name, List<Object?> args) {
    GrammarExpr asExpr(Object? v) {
      if (v is _PrecWrap) return v.expr;
      if (v is _ChoiceWithPrec) return ChoiceExpr(v.children);
      if (v is GrammarExpr) return v;
      if (v is _RuleProxy) return RefExpr(v.name);
      if (v is String) return StringLiteralExpr(v);
      if (v is ({String pattern, String flags})) {
        return parseJsRegex(
          v.pattern,
          flags: v.flags,
          diagnostics: diagnostics,
        );
      }
      return const BuiltinCharExpr(BuiltinChar.epsilon);
    }

    switch (name) {
      case 'seq':
        final parts = args.map(asExpr).toList(growable: false);
        return parts.length == 1 ? parts.first : SequenceExpr(parts);
      case 'choice':
        final assoc = <int, OperatorAssociativity>{};
        final prec = <int, int>{};
        final parts = <GrammarExpr>[];
        for (var i = 0; i < args.length; i++) {
          final raw = args[i];
          if (raw is _PrecWrap) {
            if (raw.assoc != null) assoc[i] = raw.assoc!;
            if (raw.level != null) prec[i] = raw.level!;
            parts.add(raw.expr);
          } else {
            parts.add(asExpr(raw));
          }
        }
        if (parts.length == 1) return parts.first;
        if (assoc.isNotEmpty || prec.isNotEmpty) {
          return _ChoiceWithPrec(
            parts,
            OperatorPrecedenceMetadata(
              alternativeAssociativity: assoc,
              alternativePrecedence: prec,
              orderedHighToLow: false,
            ),
          );
        }
        return ChoiceExpr(parts);
      case 'repeat':
        return args.isEmpty
            ? const BuiltinCharExpr(BuiltinChar.epsilon)
            : RepeatExpr(asExpr(args.first), min: 0);
      case 'repeat1':
        return args.isEmpty
            ? const BuiltinCharExpr(BuiltinChar.epsilon)
            : RepeatExpr(asExpr(args.first), min: 1);
      case 'optional':
        return args.isEmpty
            ? const BuiltinCharExpr(BuiltinChar.epsilon)
            : OptionalExpr(asExpr(args.first));
      case 'blank':
        return const BuiltinCharExpr(BuiltinChar.epsilon);
      case 'token':
        return args.isEmpty
            ? const BuiltinCharExpr(BuiltinChar.epsilon)
            : ModifierExpr(asExpr(args.first), GrammarModifier.token);
      case 'token.immediate':
        return args.isEmpty
            ? const BuiltinCharExpr(BuiltinChar.epsilon)
            : CommentExpr(asExpr(args.first), _immediateMarker);
      case 'field':
        return args.length >= 2
            ? asExpr(args[1])
            : const BuiltinCharExpr(BuiltinChar.epsilon);
      case 'alias':
        return args.isNotEmpty
            ? asExpr(args.first)
            : const BuiltinCharExpr(BuiltinChar.epsilon);
      case 'reserved':
        return args.length >= 2
            ? asExpr(args[1])
            : const BuiltinCharExpr(BuiltinChar.epsilon);
      case 'prec':
      case 'prec.dynamic':
        if (args.length >= 2) {
          final p = args.first is num ? (args.first! as num).toInt() : null;
          return _PrecWrap(null, p, asExpr(args[1]));
        }
        return args.isNotEmpty
            ? asExpr(args.first)
            : const BuiltinCharExpr(BuiltinChar.epsilon);
      case 'prec.left':
        if (args.length >= 2) {
          final p = args.first is num ? (args.first! as num).toInt() : null;
          return _PrecWrap(OperatorAssociativity.left, p, asExpr(args[1]));
        }
        return args.isNotEmpty
            ? _PrecWrap(OperatorAssociativity.left, null, asExpr(args.first))
            : const BuiltinCharExpr(BuiltinChar.epsilon);
      case 'prec.right':
        if (args.length >= 2) {
          final p = args.first is num ? (args.first! as num).toInt() : null;
          return _PrecWrap(OperatorAssociativity.right, p, asExpr(args[1]));
        }
        return args.isNotEmpty
            ? _PrecWrap(OperatorAssociativity.right, null, asExpr(args.first))
            : const BuiltinCharExpr(BuiltinChar.epsilon);
      case 'Object.entries':
        if (args.isNotEmpty && args.first is Map) {
          return (args.first! as Map).entries
              .map((e) => [e.key, e.value])
              .toList(growable: false);
        }
        return const [];
      case 'Object.values':
        if (args.isNotEmpty && args.first is Map) {
          return (args.first! as Map).values.toList(growable: false);
        }
        return const [];
      default:
        diagnostics.add(
          GrammarDiagnostic(
            severity: GrammarDiagnosticSeverity.warning,
            message: 'Unsupported Tree-sitter JS call "$name(...)".',
          ),
        );
        return FailureExpr('Unsupported JS call: $name');
    }
  }

  _GrammarSpec? _evalGrammarCall(List<Object?> args, Map<String, Object?> env) {
    final obj = args.length == 1
        ? args.first
        : (args.length >= 2 ? args[1] : null);
    if (obj is! Map<String, Object?>) return null;

    final name = obj['name'] is String ? obj['name']! as String : null;
    final rawRules = obj['rules'];
    final ruleMap = <String, GrammarExpr>{};
    final precedenceHints = <String, OperatorPrecedenceMetadata>{};

    if (rawRules is Map<String, Object?>) {
      for (final entry in rawRules.entries) {
        final fn = entry.value;
        final evaluated = fn is _JsFunc
            ? _invokeFunc(fn, [const _RuleProxy(r'$')])
            : fn;
        if (evaluated is _ChoiceWithPrec) {
          precedenceHints[entry.key] = evaluated.meta;
          ruleMap[entry.key] = ChoiceExpr(evaluated.children);
        } else {
          ruleMap[entry.key] = _valueToExpr(evaluated, entry.key);
        }
      }
    }

    final extras = <GrammarExpr>[];
    final rawExtras = obj['extras'];
    if (rawExtras is _JsFunc) {
      final list = _invokeFunc(rawExtras, [const _RuleProxy(r'$')]);
      if (list is List) {
        for (final item in list) {
          extras.add(_valueToExpr(item, '_extras'));
        }
      }
    } else {
      extras.add(parseJsRegex(r'\s', ruleName: '_extras'));
    }

    final externals = <String>[];
    final rawExternals = obj['externals'];
    if (rawExternals is _JsFunc) {
      final list = _invokeFunc(rawExternals, [const _RuleProxy(r'$')]);
      if (list is List) {
        for (final item in list) {
          if (item is _RuleProxy) externals.add(item.name);
        }
      }
    }

    return _GrammarSpec(
      name: name,
      rules: ruleMap,
      extras: extras,
      externals: externals,
      precedenceHints: precedenceHints,
    );
  }

  GrammarExpr _valueToExpr(Object? val, String ruleName) {
    if (val is _PrecWrap) return val.expr;
    if (val is _ChoiceWithPrec) return ChoiceExpr(val.children);
    if (val is GrammarExpr) return val;
    if (val is _RuleProxy) return RefExpr(val.name);
    if (val is String) return StringLiteralExpr(val);
    if (val is ({String pattern, String flags})) {
      return parseJsRegex(
        val.pattern,
        flags: val.flags,
        ruleName: ruleName,
        diagnostics: diagnostics,
      );
    }
    return const BuiltinCharExpr(BuiltinChar.epsilon);
  }
}
