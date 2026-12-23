import 'package:checks/checks.dart';
import 'package:petitparser/petitparser.dart';
import 'package:petitparser_tools/petitparser_tools.dart';
import 'package:test/test.dart';

void main() {
  group('GrammarModel JSON IR v1', () {
    test('round-trips rules, metadata, expressions, and diagnostics', () {
      final model = GrammarModel(
        name: 'Sample',
        startRule: 'expr',
        rules: [
          GrammarRule(
            name: 'expr',
            role: GrammarRuleRole.parser,
            span: const GrammarSourceSpan(
              filePath: 'sample.g4',
              offset: 0,
              length: 4,
              line: 1,
              column: 1,
            ),
            body: ExpressionExpr(
              primitives: [RefExpr('INT')],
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
          ),
        ],
      );

      final encoded = encodeGrammarJson(model);
      final decoded = decodeGrammarJson(encoded);
      check(decoded).equals(model);
    });
  });

  group('CodePointSet & PatternValidator invariant', () {
    test('deduplicates singles covered by ranges and merges overlaps', () {
      final set = CodePointSet()
        ..add(0x61) // 'a'
        ..add(0x62) // 'b'
        ..addRange(0x61, 0x7A) // 'a-z'
        ..addRange(0x6D, 0x7A) // overlapping
        ..add(0x2D) // '-'
        ..add(0x5E); // '^'
      final expr = set.toGrammarExpr();
      check(expr).isA<CharClassExpr>();
      final pat = (expr as CharClassExpr).pattern;
      check(PatternValidator.validatePattern(pat)).isEmpty;
      // Non-negated '^' must not sit at index 0.
      check(pat.startsWith('^')).isFalse;
    });

    test('normalizes duplicate characters in raw patterns', () {
      final normalized = normalizeCharClassPattern('aa0-95b');
      check(PatternValidator.validatePattern(normalized)).isEmpty;
    });

    test('supports ASCII case folding', () {
      final set = CodePointSet.range(0x61, 0x63)..caseFoldAscii();
      final expr = set.toGrammarExpr() as CharClassExpr;
      check(expr.pattern).equals('A-Ca-c');
      check(PatternValidator.validatePattern(expr.pattern)).isEmpty;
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
