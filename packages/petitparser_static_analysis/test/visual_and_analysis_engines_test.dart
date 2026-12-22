import 'dart:io';

import 'package:analyzer/dart/analysis/analysis_context_collection.dart';
import 'package:analyzer/dart/analysis/results.dart';
import 'package:checks/checks.dart';
import 'package:petitparser/petitparser.dart';
import 'package:petitparser/reflection.dart';
import 'package:petitparser_static_analysis/petitparser_static_analysis.dart';
import 'package:test/test.dart';

Future<List<ResolvedUnitResult>> _resolveFiles(
  Directory tempDir,
  Map<String, String> files,
) async {
  final paths = <String>[];
  for (final entry in files.entries) {
    final file = File('${tempDir.path}/lib/${entry.key}')
      ..createSync(recursive: true)
      ..writeAsStringSync(entry.value);
    paths.add(file.absolute.path);
  }
  final collection = AnalysisContextCollection(includedPaths: paths);
  try {
    final results = <ResolvedUnitResult>[];
    for (final path in paths) {
      final context = collection.contextFor(path);
      final result = await context.currentSession.getResolvedUnit(path);
      results.add(result as ResolvedUnitResult);
    }
    return results;
  } finally {
    await collection.dispose();
  }
}

/// Strips `<style>...</style>` blocks before asserting zero inline hex colors
/// on SVG markup elements (paths, rects, circles, texts, markers).
String _stripStyleBlocks(String svg) =>
    svg.replaceAll(RegExp(r'<style>[\s\S]*?</style>'), '');

void main() {
  group('FastRemoveDuplicate & DuplicateParserBucketIndex', () {
    test(
      'produces identical deduplicated graph to upstream RemoveDuplicate',
      () {
        Parser<dynamic> buildGrammar() => [
          seq3(char('a'), digit().plusString(), char('b')),
          seq3(char('a'), digit().plusString(), char('c')),
          seq2(string('hello', message: 'hi'), whitespace().star()),
          seq2(string('hello', message: 'hi'), whitespace().star()),
          char('z').flatten(message: 'z'),
          char('z').flatten(message: 'z'),
        ].toChoiceParser();

        final fastRoot = buildGrammar();
        final baselineRoot = buildGrammar();

        final fastOptimized = optimize(
          fastRoot,
          rules: const [FastRemoveDuplicate()],
        );
        final baselineRemoveDup = allOptimizerRules.firstWhere(
          (r) =>
              OptimizerDiff.classifyOptimizeRule(r) ==
              OptimizerRewriteKind.removeDuplicate,
        );
        final baselineOptimized = optimize(
          baselineRoot,
          rules: [baselineRemoveDup],
        );

        check(allParser(fastOptimized).length)
            .equals(allParser(baselineOptimized).length);
        check(fastOptimized.isEqualTo(baselineOptimized)).isTrue;
      },
    );

    test('never merges distinct OpaqueParser instances', () {
      final a = OpaqueParser(description: 'x');
      final b = OpaqueParser(description: 'x');
      final root = seq2(a, b);
      final groups = DuplicateParserBucketIndex.forAnalyzer(Analyzer(root))
          .duplicateGroups();
      check(groups).isEmpty;

      final optimized = optimize(root, rules: const [FastRemoveDuplicate()]);
      check(allParser(optimized).length).equals(3);
    });

    test('scales cleanly on a 220-rule synthetic parser graph', () {
      final branches = <Parser<dynamic>>[
        for (var i = 0; i < 220; i++)
          seq3(
            char(String.fromCharCode(65 + (i % 26))),
            string('kw_${i % 20}'),
            digit().plusString(),
          ),
      ];
      final root = branches.toChoiceParser();
      final sw = Stopwatch()..start();
      final groups = DuplicateParserBucketIndex.forAnalyzer(Analyzer(root))
          .duplicateGroups();
      sw.stop();
      check(groups).isNotEmpty;
      check(sw.elapsedMilliseconds).isLessThan(1000);
    });
  });

  group('Visual & analysis engines over resolved Dart grammars', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('pp_visual_engines_test_');
      final workspaceConfig = File('.dart_tool/package_config.json');
      final targetConfig = File(
        '${tempDir.path}/.dart_tool/package_config.json',
      )..createSync(recursive: true);
      targetConfig.writeAsStringSync(workspaceConfig.readAsStringSync());
      File('${tempDir.path}/pubspec.yaml').writeAsStringSync('''
name: temp_visual_pkg
environment:
  sdk: ^3.14.0
dependencies:
  petitparser: ^7.3.0
''');
    });

    tearDown(() {
      tempDir.deleteSync(recursive: true);
    });

    test('RuleAnalysis provides tiered nullability, FIRST/FOLLOW attribution, '
        'cycles, and explicit parameterized/missing lookup errors', () async {
      final units = await _resolveFiles(tempDir, {
        'calc.dart': r'''
import 'package:petitparser/petitparser.dart';

class CalcGrammar extends GrammarDefinition<Object?> {
  @override
  Parser<Object?> start() => ref0(expr).end();

  Parser<Object?> expr() =>
      seq3(ref0(term), ref1(tok, char('+')), ref0(expr)) | ref0(term);

  Parser<Object?> term() =>
      ref0(number) | seq3(char('('), ref0(expr), char(')'));

  Parser<String> number() => digit().plusString().labeled('expr');

  Parser<Object?> maybeSpace() => whitespace().star();

  Parser<Object?> unusedRule() => string('dead');

  Parser<T> tok<T>(Parser<T> p) => p.trim();
}
''',
      });

      final eval = SymbolicParserEvaluator.evaluate(units.single.unit);
      final grammar = eval.grammars.single;
      final analysis = RuleAnalysis(grammar);

      // Lookup: found, parameterized, not found (never falls back to start!).
      final exprLookup = analysis.lookupByName('expr');
      check(exprLookup).isA<RuleLookupFound>();
      final exprKey = (exprLookup as RuleLookupFound).key;

      final tokLookup = analysis.lookupByName('tok');
      check(tokLookup)
          .isA<RuleLookupParameterized>()
          .has('parameterCount', (r) => r.parameterCount)
          .equals(1);
      check((tokLookup as RuleLookupParameterized).callSiteCount).equals(1);

      final missingLookup = analysis.lookupByName('doesNotExist');
      check(missingLookup)
          .isA<RuleLookupNotFound>()
          .has('message', (r) => r.message)
          .contains('doesNotExist');

      final maybeSpaceKey =
          (analysis.lookupByName('maybeSpace') as RuleLookupFound).key;
      final unusedKey =
          (analysis.lookupByName('unusedRule') as RuleLookupFound).key;
      final termKey = (analysis.lookupByName('term') as RuleLookupFound).key;
      final numberKey =
          (analysis.lookupByName('number') as RuleLookupFound).key;

      // Lightweight tier.
      check(analysis.isRuleNullable(exprKey)).isFalse;
      check(analysis.isRuleNullable(maybeSpaceKey)).isTrue;
      check(analysis.isReachableFromStart(exprKey)).isTrue;
      check(analysis.isReachableFromStart(unusedKey)).isFalse;
      check(analysis.isCyclic(exprKey)).isTrue;
      check(analysis.isCyclic(termKey)).isTrue;
      check(analysis.isCyclic(numberKey)).isFalse;
      check(analysis.directCallees(exprKey)).contains(termKey);
      check(analysis.directCallers(termKey)).contains(exprKey);

      // Heavy tier: FIRST / FOLLOW sets attributed to true owning rule even
      // though `number()` calls `.labeled('expr')`.
      final exprFirst = analysis.firstSet(exprKey);
      check(exprFirst).isNotEmpty;
      final digitTerminal = exprFirst.firstWhere(
        (t) => t.owningRule == numberKey,
      );
      check(digitTerminal.span).isNotNull();

      final termFollow = analysis.followSet(termKey);
      check(termFollow).isNotEmpty;
    });

    test(
      'OptimizerDiff classifies all upstream rules behaviorally, preserves '
      'rule wrappers, never mutates original graph, and reports Dart spans',
      () async {
        // Verify behavioral probing classifies all 9 default rules cleanly.
        final classified = {
          for (final rule in allOptimizerRules)
            OptimizerDiff.classifyOptimizeRule(rule),
        };
        check(classified).contains(OptimizerRewriteKind.characterRepeater);
        check(classified).contains(OptimizerRewriteKind.flattenChoice);
        check(classified).contains(OptimizerRewriteKind.mergeCharacterChoice);
        check(classified).contains(OptimizerRewriteKind.mergeStringSequence);
        check(classified).contains(OptimizerRewriteKind.pruneChoice);
        check(classified).contains(OptimizerRewriteKind.removeDelegate);
        check(classified).contains(OptimizerRewriteKind.removeDuplicate);
        check(classified)
            .contains(OptimizerRewriteKind.removeUnnecessaryFlatten);
        check(classified).contains(OptimizerRewriteKind.simplifyCombinators);
        check(classified.contains(OptimizerRewriteKind.other)).isFalse;

        final units = await _resolveFiles(tempDir, {
          'opt.dart': r'''
import 'package:petitparser/petitparser.dart';

class OptGrammar extends GrammarDefinition<Object?> {
  @override
  Parser<Object?> start() => (ref0(num) | ref0(ops) | ref0(lit)).end();

  Parser<String> num() => digit().plus().flatten();

  Parser<String> ops() => [char('+'), char('-')].toChoiceParser();

  Parser<String> lit() =>
      seq2(char('a'), string('bc')).flatten(message: 'abc').skip();
}
''',
        });

        final eval = SymbolicParserEvaluator.evaluate(units.single.unit);
        final grammar = eval.grammars.single;
        final beforeStartNodeCount = allParser(grammar.startParser!).length;

        final diff = OptimizerDiff.computeGrammar(grammar);

        // Original graph must NOT be mutated!
        check(allParser(grammar.startParser!).length)
            .equals(beforeStartNodeCount);

        // Optimization reduces node count and preserves all rule wrappers.
        check(diff.afterNodeCount).isLessThan(diff.beforeNodeCount);
        check(diff.reductionPercent).isGreaterThan(0);
        check(diff.rewrites).isNotEmpty;
        check(diff.rewrites.any((r) => r.span != null)).isTrue;
        check(diff.optimizedRules.length).equals(grammar.rules.length);
        check(diff.ruleSummaries.length).equals(grammar.rules.length);

        final kinds = {for (final r in diff.rewrites) r.kind};
        check(kinds).contains(OptimizerRewriteKind.characterRepeater);
        check(kinds).contains(OptimizerRewriteKind.mergeCharacterChoice);
        check(kinds).contains(OptimizerRewriteKind.mergeStringSequence);
        check(kinds).contains(OptimizerRewriteKind.simplifyCombinators);
      },
    );

    test(
      'RailroadSvgRenderer renders directly from Parser with zero inline hex '
      'colors, identity rule boundaries, origin IDs, and deduplicated styles',
      () async {
        final units = await _resolveFiles(tempDir, {
          'rr.dart': r'''
import 'package:petitparser/petitparser.dart';

class RrGrammar extends GrammarDefinition<Object?> {
  @override
  Parser<Object?> start() =>
      seq3(ref0(item).plusSeparated(char(',')), char(';').optional(), char('!').not()).end();

  Parser<String> item() =>
      (digit().plusString() | string('nil')).trim().labeled('start');
}
''',
        });

        final eval = SymbolicParserEvaluator.evaluate(units.single.unit);
        final grammar = eval.grammars.single;
        final startKey = grammar.startRuleKey!;

        final single = RailroadSvgRenderer.renderRule(
          grammar,
          startKey,
          idPrefix: 'test-rr',
        );
        check(single.svg).contains('data-rule="item"');
        check(single.svg).contains('data-origin-id="test-rr-');
        check(single.originSpans).isNotEmpty;
        // Zero inline hex colors outside `<style>`!
        final singleMarkup = _stripStyleBlocks(single.svg);
        check(RegExp(r'#[0-9a-fA-F]{3,6}').hasMatch(singleMarkup)).isFalse;

        // `item()` calls `.labeled('start')` — user label must NOT be rendered
        // as a non-terminal box for `start`!
        final itemKey = grammar.rules.keys.firstWhere((k) => k.name == 'item');
        final itemSvg = RailroadSvgRenderer.renderRule(
          grammar,
          itemKey,
          includeStyles: false,
        );
        check(itemSvg.svg.contains('<style>')).isFalse;
        check(itemSvg.svg.contains('data-rule="start"')).isFalse;

        // All-rules stacked SVG has exactly one deduplicated `<style>` block.
        final all = RailroadSvgRenderer.renderGrammar(grammar);
        check('<style>'.allMatches(all.svg).length).equals(1);
        check(RegExp(r'#[0-9a-fA-F]{3,6}').hasMatch(_stripStyleBlocks(all.svg)))
            .isFalse;

        // Direct anonymous cycle terminates cleanly without stack overflow.
        final anon = undefined<Object?>();
        anon.set(seq2(char('a'), anon));
        final anonSvg = RailroadSvgRenderer.renderParser(anon);
        check(anonSvg.svg).contains('↺');
      },
    );

    test(
      'DependencyGraphModel computes Tarjan SCCs, ±hop neighborhood scope, '
      'all 4 theme-aware SVG layouts (zero inline hex), DOT, and Mermaid',
      () async {
        final units = await _resolveFiles(tempDir, {
          'dep.dart': r'''
import 'package:petitparser/petitparser.dart';

class DepGrammar extends GrammarDefinition<Object?> {
  @override
  Parser<Object?> start() => ref0(a).end();
  Parser<Object?> a() => seq2(char('a'), ref0(b));
  Parser<Object?> b() => seq2(char('b'), ref0(c)) | ref0(d);
  Parser<Object?> c() => seq2(char('c'), ref0(a));
  Parser<Object?> d() => seq2(char('d'), ref0(e));
  Parser<Object?> e() => char('e');
  Parser<Object?> orphan() => char('z');
}
''',
        });

        final eval = SymbolicParserEvaluator.evaluate(units.single.unit);
        final grammar = eval.grammars.single;
        final model = DependencyGraphModel.fromGrammar(grammar);

        RuleKey keyOf(String n) =>
            grammar.rules.keys.firstWhere((k) => k.name == n);

        // SCC cycles: {a, b, c} is cyclic; d, e, start, orphan are acyclic.
        check(model.nodes[keyOf('a')]!.isCyclic).isTrue;
        check(model.nodes[keyOf('b')]!.isCyclic).isTrue;
        check(model.nodes[keyOf('c')]!.isCyclic).isTrue;
        check(model.nodes[keyOf('d')]!.isCyclic).isFalse;
        check(model.nodes[keyOf('orphan')]!.isReachable).isFalse;

        // ±1 hop neighborhood around `d`: {b, d, e}.
        final scope1 = model.scope(keyOf('d'), hops: 1);
        check(scope1.nodes.keys.map((k) => k.name).toSet())
            .deepEquals({'b', 'd', 'e'});

        // ±2 hop neighborhood around `d`: {a, b, c, d, e}.
        final scope2 = model.scope(keyOf('d'), hops: 2);
        check(scope2.nodes.keys.map((k) => k.name).toSet())
            .deepEquals({'a', 'b', 'c', 'd', 'e'});

        // All 4 layouts render cleanly with zero inline hex colors and
        // namespaced marker IDs.
        for (final layoutKind in DependencyGraphLayoutKind.values) {
          final svgResult = model.renderSvg(
            layoutKind: layoutKind,
            idPrefix: 'dg-${layoutKind.name}',
          );
          check(svgResult.width).isGreaterThan(0);
          check(svgResult.height).isGreaterThan(0);
          check(svgResult.svg.contains('NaN')).isFalse;
          check(svgResult.svg).contains('id="dg-${layoutKind.name}-arrow"');
          check(svgResult.svg)
              .contains('id="dg-${layoutKind.name}-arrow-cycle"');
          check(svgResult.originSpans).isNotEmpty;
          check(
            RegExp(r'#[0-9a-fA-F]{3,6}')
                .hasMatch(_stripStyleBlocks(svgResult.svg)),
          ).isFalse;
        }

        // DOT & Mermaid exports.
        final dot = model.toDot();
        check(dot).contains('digraph "DepGrammar"');
        check(dot).contains('color="crimson"');
        check(dot).contains('dashed');

        final mermaid = model.toMermaid();
        check(mermaid).contains('flowchart TD');
        check(mermaid).contains('==>');
        check(mermaid).contains('classDef cycleNode');
        check(mermaid).contains('classDef unreachableNode');
      },
    );

    test('FastLayeredLayout scales cleanly on a 220-rule cyclic graph', () {
      final keys = [for (var i = 0; i < 220; i++) RuleKey(name: 'rule_$i')];
      final nodes = <RuleKey, DependencyGraphNode>{
        for (var i = 0; i < keys.length; i++)
          keys[i]: DependencyGraphNode(
            key: keys[i],
            isStart: i == 0,
            isReachable: true,
            isCyclic: i % 15 == 0,
            isNullable: false,
            hasOpaque: false,
          ),
      };
      final edges = <DependencyGraphEdge>[
        for (var i = 0; i < keys.length - 1; i++) ...[
          DependencyGraphEdge(
            from: keys[i],
            to: keys[i + 1],
            isCycleEdge: false,
          ),
          if (i + 5 < keys.length)
            DependencyGraphEdge(
              from: keys[i],
              to: keys[i + 5],
              isCycleEdge: false,
            ),
          if (i > 0 && i % 20 == 0)
            DependencyGraphEdge(
              from: keys[i],
              to: keys[i - 10],
              isCycleEdge: true,
            ),
        ],
      ];
      final model = DependencyGraphModel(
        grammarName: 'LargeGrammar',
        nodes: nodes,
        edges: edges,
        stronglyConnectedComponents: const [],
        startRuleKey: keys.first,
      );

      final sw = Stopwatch()..start();
      final result = model.renderSvg(
        layoutKind: DependencyGraphLayoutKind.layered,
      );
      sw.stop();

      check(result.svg.contains('NaN')).isFalse;
      check(result.svg).contains('data-rule="rule_0"');
      check(result.svg).contains('data-rule="rule_219"');
      check(sw.elapsedMilliseconds).isLessThan(1000);
    });

    test('RailroadSvgRenderer renders SkipParser with skip annotation boxes '
        'and symmetric loop arcs', () {
      final skipped = char('a').skip(before: char('['), after: char(']'));
      final skipSvg = RailroadSvgRenderer.renderParser(skipped);
      check(skipSvg.svg).contains('pp-rr-skip-box');
      check(skipSvg.svg).contains('>skip</text>');
      check(skipSvg.svg.contains('NaN')).isFalse;

      final looped = char('a').plus();
      final loopSvg = RailroadSvgRenderer.renderParser(looped);
      check(loopSvg.svg).contains('1+');
      check(loopSvg.svg.contains('NaN')).isFalse;
    });

    test('OptimizerDiff does not fabricate PruneChoice rewrites on mixins '
        'without start() that contain nullable rules', () async {
      final units = await _resolveFiles(tempDir, {
        'mixin_opt.dart': r'''
import 'package:petitparser/petitparser.dart';

mixin MyMixin on GrammarDefinition<Object?> {
  Parser<String?> optRule() => char('a').optional();

  Parser<String> otherRule() => char('b');
}
''',
      });

      final eval = SymbolicParserEvaluator.evaluate(units.single.unit);
      final mixinGrammar = eval.grammars.single;
      final diff = OptimizerDiff.computeGrammar(mixinGrammar);

      check(diff.nodesRemoved).equals(0);
      check(diff.rewrites).isEmpty;
      check(diff.optimizedRules.length).equals(2);
    });

    test('DependencyGraphModel escapes DOT and Mermaid reserved keywords in '
        'node IDs', () {
      const startKey = RuleKey(name: 'start');
      const nodeKey = RuleKey(name: 'node');
      const endKey = RuleKey(name: 'end');
      final model = DependencyGraphModel(
        grammarName: 'KwGrammar',
        nodes: {
          startKey: const DependencyGraphNode(
            key: startKey,
            isStart: true,
            isReachable: true,
            isCyclic: false,
            isNullable: false,
            hasOpaque: false,
          ),
          nodeKey: const DependencyGraphNode(
            key: nodeKey,
            isStart: false,
            isReachable: true,
            isCyclic: false,
            isNullable: false,
            hasOpaque: false,
          ),
          endKey: const DependencyGraphNode(
            key: endKey,
            isStart: false,
            isReachable: true,
            isCyclic: false,
            isNullable: false,
            hasOpaque: false,
          ),
        },
        edges: const [
          DependencyGraphEdge(from: startKey, to: nodeKey, isCycleEdge: false),
          DependencyGraphEdge(from: nodeKey, to: endKey, isCycleEdge: false),
        ],
        stronglyConnectedComponents: const [],
        startRuleKey: startKey,
      );

      final dot = model.toDot();
      check(dot).contains('r_node [label="node"');
      check(dot).contains('r_end [label="end"');
      check(dot).contains('start -> r_node;');
      check(dot).contains('r_node -> r_end;');

      final mermaid = model.toMermaid();
      check(mermaid).contains('r_node["node"]');
      check(mermaid).contains('r_end["end"]');
      check(mermaid).contains('r_node --> r_end');
      check(RegExp(r'^\s+end\b', multiLine: true).hasMatch(mermaid)).isFalse;
    });

    test('RuleAnalysis.lookupByName prefers subclass override over super rule '
        'and deduplicates availableRules', () async {
      final units = await _resolveFiles(tempDir, {
        'inherit.dart': r'''
import 'package:petitparser/petitparser.dart';

class BaseGrammar extends GrammarDefinition<Object?> {
  @override
  Parser<Object?> start() => ref0(expr).end();

  Parser<Object?> expr() => char('a');
}

class SubGrammar extends BaseGrammar {
  @override
  Parser<Object?> expr() => ref0(super.expr) | char('b');
}
''',
      });

      final eval = SymbolicParserEvaluator.evaluate(units.single.unit);
      final sub = eval.grammars.firstWhere((g) => g.name == 'SubGrammar');
      final analysis = RuleAnalysis(sub);

      final found = analysis.lookupByName('expr');
      check(found).isA<RuleLookupFound>();
      check((found as RuleLookupFound).key.enclosingName).equals('SubGrammar');

      final missing = analysis.lookupByName('missing') as RuleLookupNotFound;
      check(missing.availableRules.toSet().length)
          .equals(missing.availableRules.length);
    });
  });
}
