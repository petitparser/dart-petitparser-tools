import 'package:checks/checks.dart';
import 'package:petitparser/petitparser.dart';
import 'package:petitparser_tools/petitparser_tools.dart';
import 'package:petitparser_tools/src/grammar/char_class_utils.dart';
import 'package:petitparser_tools/src/grammar/dart_exporter.dart'
    show toUpperCamelClassName;
import 'package:test/test.dart';

import 'test_helpers.dart';

void main() {
  group('GrammarModel JSON IR v1', () {
    test(
      'round-trips every GrammarExpr subtype, metadata, and diagnostics',
      () {
        final model = GrammarModel(
          name: 'Sample',
          startRule: 'expr',
          rules: [
            GrammarRule(
              name: 'expr',
              role: GrammarRuleRole.parser,
              comment: 'Top-level expression rule',
              span: const GrammarSourceSpan(
                filePath: 'sample.g4',
                offset: 0,
                length: 4,
                line: 1,
                column: 1,
              ),
              body: ExpressionExpr(
                primitives: [
                  RefExpr('INT'),
                  RefExpr('wrapped', arguments: [const StringLiteralExpr('x')]),
                ],
                groups: [
                  ExpressionGroupSpec(
                    operators: [
                      const ExpressionOpSpec(
                        kind: ExpressionOpKind.left,
                        operator: StringLiteralExpr('+'),
                      ),
                      const ExpressionOpSpec(
                        kind: ExpressionOpKind.wrapper,
                        operator: StringLiteralExpr('('),
                        closeOperator: StringLiteralExpr(')'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            GrammarRule(
              name: 'wrapped',
              parameters: const [
                GrammarParameter(
                  name: 'p',
                  defaultValue: StringLiteralExpr('d'),
                ),
              ],
              body: SequenceExpr([
                const StringLiteralExpr('ci', caseInsensitive: true),
                const BuiltinCharExpr(BuiltinChar.any),
                const BuiltinCharExpr(BuiltinChar.digit),
                const BuiltinCharExpr(BuiltinChar.letter),
                const BuiltinCharExpr(BuiltinChar.word),
                const BuiltinCharExpr(BuiltinChar.whitespace),
                const BuiltinCharExpr(BuiltinChar.uppercase),
                const BuiltinCharExpr(BuiltinChar.lowercase),
                const BuiltinCharExpr(BuiltinChar.newline),
                const BuiltinCharExpr(BuiltinChar.eof),
                const BuiltinCharExpr(BuiltinChar.epsilon),
                const FailureExpr('boom'),
                const OptionalExpr(CharClassExpr('a-z')),
                const LookaheadExpr(StringLiteralExpr('!'), positive: false),
                const LookaheadExpr(StringLiteralExpr('='), positive: true),
                const RepeatExpr(
                  CharClassExpr('0-9'),
                  min: 1,
                  max: 3,
                  mode: RepeatMode.lazy,
                  limit: StringLiteralExpr(';'),
                  asString: true,
                ),
                const SeparatedExpr(
                  BuiltinCharExpr(BuiltinChar.letter),
                  StringLiteralExpr(','),
                  min: 0,
                ),
                const ModifierExpr(
                  StringLiteralExpr('t'),
                  GrammarModifier.flatten,
                  message: 'expected t',
                ),
                const CommentExpr(StringLiteralExpr('c'), 'note'),
              ]),
            ),
            GrammarRule(
              name: 'INT',
              role: GrammarRuleRole.lexer,
              body: const RepeatExpr(
                CharClassExpr('0-9'),
                min: 1,
                asString: true,
              ),
            ),
          ],
          diagnostics: const [
            GrammarDiagnostic(
              severity: GrammarDiagnosticSeverity.info,
              ruleName: 'expr',
              message: 'Lowered expression rule.',
              span: GrammarSourceSpan(
                filePath: 'sample.g4',
                offset: 0,
                length: 4,
                line: 1,
                column: 1,
              ),
            ),
          ],
        );

        final encoded = encodeGrammarJson(model);
        final decoded = decodeGrammarJson(encoded);
        check(decoded).equals(model);
        check(decoded.hashCode).equals(model.hashCode);
        check(decoded.toJson()['version']).equals(grammarJsonSchemaVersion);
      },
    );

    test('compact JSON encoding and validation errors', () {
      final minimal = GrammarModel(
        name: 'Min',
        startRule: 'r',
        rules: [GrammarRule(name: 'r', body: const StringLiteralExpr('a'))],
      );
      final compact = encodeGrammarJson(minimal, pretty: false);
      check(decodeGrammarJson(compact)).equals(minimal);

      check(() => decodeGrammarJson('[]')).throws<FormatException>();
      check(
        () => decodeGrammarJson(
          '{"version": 99, "name": "x", "startRule": "a", "rules": []}',
        ),
      ).throws<FormatException>();
      check(() => decodeGrammarJson('{"name": "x", "startRule": "a"}'))
          .throws<FormatException>();
      check(() => GrammarExpr.fromJson({'kind': 'bogus'}))
          .throws<FormatException>();
    });
  });

  group('CodePointSet & PatternValidator invariant', () {
    test('deduplicates singles covered by ranges and merges overlaps', () {
      final set = CodePointSet()
        ..add(0x61)
        ..add(0x62)
        ..addRange(0x61, 0x7A)
        ..addRange(0x6D, 0x7A)
        ..add(0x2D)
        ..add(0x5E);
      final expr = set.toGrammarExpr();
      check(expr).isA<CharClassExpr>();
      final pat = (expr as CharClassExpr).pattern;
      check(PatternValidator.validatePattern(pat)).isEmpty;
      check(pat.startsWith('^')).isFalse;
      check(set.ranges).isNotEmpty;
    });

    test(
      'normalizes duplicate characters, union, empty, and reversed patterns',
      () {
        final normalized = normalizeCharClassPattern('aa0-95b');
        check(PatternValidator.validatePattern(normalized)).isEmpty;
        check(normalizeCharClassPattern('')).equals('');
        check(normalizeCharClassPattern('^z-a')).isNotEmpty;

        final combined = CodePointSet.range(
          0x61,
          0x62,
        ).union(CodePointSet.range(0x62, 0x64));
        check(combined.ranges.length).equals(1);
        check(combined.ranges.first.toString()).equals('U+61..U+64');
        check(CodePointSet().toGrammarExpr()).isA<FailureExpr>();
        check(CodePointSet.fromPattern('')).isA<CodePointSet>();
      },
    );

    test('supports ASCII case folding and caret-starting range', () {
      final set = CodePointSet.range(0x61, 0x63)..caseFoldAscii();
      final expr = set.toGrammarExpr() as CharClassExpr;
      check(expr.pattern).equals('A-Ca-c');
      check(PatternValidator.validatePattern(expr.pattern)).isEmpty;

      final caretRange =
          CodePointSet.range(0x5E, 0x60).toGrammarExpr() as CharClassExpr;
      check(caretRange.pattern.startsWith('^')).isFalse;
      check(PatternValidator.validatePattern(caretRange.pattern)).isEmpty;
    });

    test('complements single char to compact negated pattern', () {
      final set = CodePointSet()
        ..add(0x0D)
        ..add(0x0A);
      final comp = set
          .complement(unicode: false)
          .toGrammarExpr(negatedHint: true);
      check(comp).isA<CharClassExpr>();
      final pat = (comp as CharClassExpr).pattern;
      check(pat.startsWith('^')).isTrue;
      check(PatternValidator.validatePattern(pat)).isEmpty;
    });

    test('decomposes supplementary Unicode ranges into UTF-16 surrogates', () {
      final expr = buildUnicodeRangeExpr(0x10000, 0x103FF);
      final model = GrammarModel(
        name: 'Unicode',
        startRule: 'ch',
        rules: [GrammarRule(name: 'ch', body: expr)],
      );
      final compiled = compileGrammar(model);
      check(compiled.parser.parse('\u{10000}')).isA<Success<Object?>>();
      check(compiled.parser.parse('\u{103FF}')).isA<Success<Object?>>();
      check(compiled.parser.parse('\u{10400}')).isA<Failure>();
      check(compiled.parser.parse('a')).isA<Failure>();

      // Multi-high-surrogate range spanning BMP boundary.
      final wide = buildUnicodeRangeExpr(0x10500, 0x0FFF0);
      final wideCompiled = compileGrammar(
        GrammarModel(
          name: 'Wide',
          startRule: 'ch',
          rules: [GrammarRule(name: 'ch', body: wide)],
        ),
      );
      check(wideCompiled.parser.parse('\u{10123}')).isA<Success<Object?>>();
      check(wideCompiled.parser.parse('\u{FFFF}')).isA<Success<Object?>>();
    });

    test(
      'escapeDartString handles control, quote, slash, dollar, and surrogates',
      () {
        final escaped = escapeDartString("\\'\$\n\r\t\b\f\x01\uD800");
        check(escaped).contains(r'\\');
        check(escaped).contains(r"\'");
        check(escaped).contains(r'\$');
        check(escaped).contains(r'\n');
        check(escaped).contains(r'\u{1}');
        check(escaped).contains(r'\u{d800}');
      },
    );
  });

  group('compileGrammar & exportDartGrammar coverage', () {
    test('compiles parameterized rules, defaults, repeaters, lookahead, and modifiers', () {
      final model = GrammarModel(
        name: 'AllFeatures',
        startRule: 'root',
        rules: [
          GrammarRule(
            name: 'root',
            body: SequenceExpr([
              RefExpr('wrap', arguments: [const StringLiteralExpr('x')]),
              RefExpr('wrap'),
              const RepeatExpr(BuiltinCharExpr(BuiltinChar.digit), min: 2),
              const RepeatExpr(
                BuiltinCharExpr(BuiltinChar.letter),
                min: 1,
                max: 2,
                mode: RepeatMode.lazy,
                limit: StringLiteralExpr(';'),
              ),
              const RepeatExpr(
                BuiltinCharExpr(BuiltinChar.word),
                min: 0,
                max: 2,
                mode: RepeatMode.greedy,
                limit: StringLiteralExpr(';'),
              ),
              const RepeatExpr(
                BuiltinCharExpr(BuiltinChar.digit),
                min: 0,
                mode: RepeatMode.lazy,
                limit: StringLiteralExpr('!'),
              ),
              const RepeatExpr(
                BuiltinCharExpr(BuiltinChar.digit),
                min: 1,
                mode: RepeatMode.greedy,
                limit: StringLiteralExpr('!'),
              ),
              const RepeatExpr(
                BuiltinCharExpr(BuiltinChar.digit),
                min: 2,
                mode: RepeatMode.lazy,
                limit: StringLiteralExpr('!'),
              ),
              const RepeatExpr(
                BuiltinCharExpr(BuiltinChar.digit),
                min: 2,
                mode: RepeatMode.greedy,
                limit: StringLiteralExpr('!'),
              ),
              const RepeatExpr(
                BuiltinCharExpr(BuiltinChar.letter),
                min: 0,
                asString: true,
              ),
              const RepeatExpr(
                BuiltinCharExpr(BuiltinChar.letter),
                min: 1,
                asString: true,
              ),
              const SeparatedExpr(
                BuiltinCharExpr(BuiltinChar.digit),
                StringLiteralExpr(','),
                min: 0,
              ),
              const LookaheadExpr(StringLiteralExpr('z'), positive: true),
              const LookaheadExpr(StringLiteralExpr('q'), positive: false),
              const ModifierExpr(
                StringLiteralExpr('a'),
                GrammarModifier.flatten,
                message: 'expected a',
              ),
              const ModifierExpr(StringLiteralExpr('b'), GrammarModifier.token),
              const ModifierExpr(StringLiteralExpr('c'), GrammarModifier.trim),
              const ModifierExpr(
                StringLiteralExpr('d'),
                GrammarModifier.skipBefore,
                argument: BuiltinCharExpr(BuiltinChar.whitespace),
              ),
              const ModifierExpr(
                StringLiteralExpr('e'),
                GrammarModifier.skipAfter,
                argument: BuiltinCharExpr(BuiltinChar.whitespace),
              ),
              const ModifierExpr(
                StringLiteralExpr('f'),
                GrammarModifier.neg,
                message: 'not f',
              ),
              const ModifierExpr(
                StringLiteralExpr('g'),
                GrammarModifier.end,
                message: 'eof',
              ),
              const BuiltinCharExpr(BuiltinChar.uppercase),
              const BuiltinCharExpr(BuiltinChar.lowercase),
              const BuiltinCharExpr(BuiltinChar.newline),
              const CommentExpr(StringLiteralExpr('h'), 'comment'),
              RefExpr('missingRule'),
            ]),
          ),
          GrammarRule(
            name: 'wrap',
            parameters: const [
              GrammarParameter(name: 'p', defaultValue: StringLiteralExpr('y')),
            ],
            body: RefExpr('p'),
          ),
          GrammarRule(name: 'badPat', body: const CharClassExpr('')),
        ],
      );

      final compiled = compileGrammar(model);
      check(compiled.diagnostics.any((d) => d.message.contains('missingRule')))
          .isTrue;
      check(compiled.rules['badPat']!.parse('a')).isA<Failure>();

      final missingStart = compileGrammar(
        GrammarModel(name: 'Empty', startRule: 'nope', rules: const []),
      );
      check(missingStart.parser.parse('a')).isA<Failure>();
    });

    test('exports preserve naming, reserved word collisions, parameterized refs, and passes dart analyze', () async {
      final model = GrammarModel(
        name: '123_my_grammar',
        startRule: 'start',
        rules: [
          GrammarRule(
            name: 'start',
            comment: 'Entry rule\nWith second line',
            body: SequenceExpr([
              RefExpr('build'),
              RefExpr('class'),
              RefExpr('ref0'),
              RefExpr('helper', arguments: [const StringLiteralExpr('a')]),
              const ModifierExpr(
                StringLiteralExpr('x'),
                GrammarModifier.flatten,
              ),
              const BuiltinCharExpr(BuiltinChar.eof),
            ]),
          ),
          GrammarRule(name: 'build', body: const StringLiteralExpr('b')),
          GrammarRule(name: 'class', body: const StringLiteralExpr('c')),
          GrammarRule(name: 'ref0', body: const StringLiteralExpr('r')),
          GrammarRule(
            name: 'UPPER_RULE',
            role: GrammarRuleRole.lexer,
            body: const StringLiteralExpr('u'),
          ),
          GrammarRule(
            name: 'helper',
            parameters: const [GrammarParameter(name: 'p')],
            body: RefExpr('p'),
          ),
        ],
      );

      check(toUpperCamelClassName('123_my_grammar')).equals('G123MyGrammar');
      check(toUpperCamelClassName('!!!')).equals('ImportedGrammarDefinition');

      final dart = exportDartGrammar(
        model,
        options: const DartExportOptions(naming: DartNamingConvention.preserve),
      );
      check(dart).contains('// ignore_for_file: non_constant_identifier_names');
      check(dart).contains('ref1(helper,');
      final issues = await analyzeGeneratedDart(dart);
      check(issues).isEmpty;
    });
  });

  group('GraphCorrectnessLinter bridge', () {
    test('reports left_recursion when LR elimination is suppressed', () {
      final model = GrammarModel(
        name: 'LeftRec',
        startRule: 'expr',
        rules: [
          GrammarRule(
            name: 'expr',
            body: ChoiceExpr([
              SequenceExpr([
                RefExpr('expr'),
                const StringLiteralExpr('+'),
                RefExpr('num'),
              ]),
              RefExpr('num'),
            ]),
          ),
          GrammarRule(
            name: 'num',
            body: const RepeatExpr(BuiltinCharExpr(BuiltinChar.digit), min: 1),
          ),
        ],
      );
      final compiled = compileGrammar(model);
      final evaluated = compileGrammarToEvaluatedGrammar(compiled);
      final issues = GraphCorrectnessLinter.lint(evaluated);
      check(issues.any((i) => i.kind == GraphIssueKind.leftRecursion)).isTrue;
    });
  });
}
