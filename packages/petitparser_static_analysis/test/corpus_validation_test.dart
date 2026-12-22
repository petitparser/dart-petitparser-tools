import 'dart:io';

import 'package:analyzer/dart/analysis/analysis_context_collection.dart';
import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:checks/checks.dart';
import 'package:petitparser_static_analysis/petitparser_static_analysis.dart';
import 'package:test/test.dart';

/// All 24 grammar/parser configurations across all 17 families in
/// `../PetitParserExamples`.
const List<String> _corpusRelativePaths = [
  'lib/src/bibtex/definition.dart',
  'lib/src/bibtex/normalize.dart',
  'lib/src/json/definition.dart',
  'lib/src/lisp/parser.dart',
  'lib/src/math/parser.dart',
  'lib/src/pascal/parser.dart',
  'lib/src/prolog/parser.dart',
  'lib/src/regexp/parser.dart',
  'lib/src/smalltalk/parser.dart',
  'lib/src/tabular/definition.dart',
  'lib/src/uri/uri.dart',
  'lib/src/uri/authority.dart',
  'lib/src/uri/query.dart',
  'lib/src/gedcom/grammar.dart',
  'lib/src/gedcom/line.dart',
  'lib/src/gedcom/date.dart',
  'lib/src/gedcom/name.dart',
  'lib/src/gedcom/parser.dart',
  'lib/src/workbench/peg/peg_grammar.dart',
  'lib/src/workbench/abnf_importer.dart',
  'lib/src/workbench/antlr_importer.dart',
  'lib/src/markdown/grammar.dart',
  'lib/src/dart/grammar.dart',
  'lib/src/python/grammar.dart',
];

String _joinPath(String a, String b) {
  final sep = Platform.pathSeparator;
  final left = a.endsWith(sep) ? a.substring(0, a.length - 1) : a;
  final right = b.replaceAll('/', sep);
  return '$left$sep$right';
}

String? _locateExamplesDir() {
  var dir = Directory.current.absolute;
  for (var i = 0; i < 5; i++) {
    final sibling = Directory(
      _joinPath(dir.parent.path, 'PetitParserExamples'),
    );
    if (sibling.existsSync() &&
        File(_joinPath(sibling.path, 'pubspec.yaml')).existsSync()) {
      return sibling.resolveSymbolicLinksSync();
    }
    if (dir.parent.path == dir.path) break;
    dir = dir.parent;
  }
  return null;
}

void main() {
  final examplesRoot = _locateExamplesDir();
  final skipReason = examplesRoot == null
      ? 'Sibling ../PetitParserExamples repository not found'
      : null;

  group('PetitParserExamples 24-configuration corpus audit & benchmarks', () {
    late AnalysisContextCollection collection;

    setUpAll(() {
      if (examplesRoot == null) return;
      collection = AnalysisContextCollection(includedPaths: [examplesRoot]);
    });

    tearDownAll(() async {
      if (examplesRoot == null) return;
      await collection.dispose();
    });

    test('audits all 24 configurations for zero crashes, zero false positives, implicit uri productions, and Play readiness', () async {
      final root = examplesRoot!;
      final unexpectedWarnings = <String>[];
      final benchmarkRows = <String>[];
      final rssStartMb = ProcessInfo.currentRss / (1024 * 1024);

      for (final rel in _corpusRelativePaths) {
        final filePath = _joinPath(root, rel);
        check(File(filePath).existsSync()).isTrue;

        final context = collection.contextFor(filePath);
        final resolved = await context.currentSession.getResolvedLibrary(
          filePath,
        );
        check(resolved).isA<ResolvedLibraryResult>();
        final libResult = resolved as ResolvedLibraryResult;
        final definingUnit = libResult.units.first.unit;
        final allUnits = [for (final u in libResult.units) u.unit];

        final sw = Stopwatch()..start();
        final cache = UnitGraphCache.forUnit(definingUnit, allUnits: allUnits);
        sw.stop();

        // Warm cache lookup timing (should be sub-millisecond).
        final swWarm = Stopwatch()..start();
        final warmCache = UnitGraphCache.forUnit(
          definingUnit,
          allUnits: allUnits,
        );
        swWarm.stop();
        check(identical(cache, warmCache)).isTrue;

        // Record default-on Tier 2 warnings.
        for (final issue in cache.issues) {
          final label = '$rel :: ${issue.kind.name} (${issue.message})';
          // BibTeXDefinition.entry() is a genuine alternate entry point only
          // called from test/bibtex/definition_test.dart (not within lib/).
          final isKnownExternalEntry =
              rel == 'lib/src/bibtex/definition.dart' &&
              issue.kind == GraphIssueKind.unusedProduction &&
              issue.message.contains("'entry'");
          if (!isKnownExternalEntry) {
            unexpectedWarnings.add(label);
          }
        }

        // Exercise RuleAnalysis, RailroadSvgRenderer, DependencyGraphModel,
        // and StaticPlayRunner on every grammar & standalone parser.
        var totalPlayFatalErrors = 0;
        for (final grammar in cache.evaluation.grammars) {
          final graphAnalysis = cache.grammarAnalyses[grammar]!;
          final ruleAnalysis = RuleAnalysis(
            grammar,
            graphAnalysis: graphAnalysis,
          );
          final startKey =
              grammar.startRuleKey ??
              (grammar.rules.isNotEmpty ? grammar.rules.keys.first : null);
          if (startKey != null) {
            final lookup = ruleAnalysis.lookupByName(startKey.name);
            check(lookup).isA<RuleLookupFound>();
            ruleAnalysis.firstSet(startKey);
            ruleAnalysis.followSet(startKey);

            final rr = RailroadSvgRenderer.renderRule(grammar, startKey);
            check(rr.svg).contains('<svg');

            final dep = DependencyGraphModel.fromGrammar(
              grammar,
              ruleAnalysis: ruleAnalysis,
            );
            check(dep.nodes).isNotEmpty;

            final playResult = StaticPlayRunner.runGrammar(
              grammar,
              '',
              ruleName: startKey.name,
              config: const StaticPlayConfig(
                maxSteps: 5000,
                maxDebugSteps: 500,
              ),
            );
            totalPlayFatalErrors += playResult.fatalErrors.length;
          }
        }

        for (final standalone in cache.evaluation.standaloneParsers) {
          final rr = RailroadSvgRenderer.renderParser(
            standalone.parser,
            origins: cache.evaluation.origins,
          );
          check(rr.svg).contains('<svg');

          final playResult = StaticPlayRunner.runStandalone(
            standalone,
            '',
            origins: cache.evaluation.origins,
            config: const StaticPlayConfig(maxSteps: 5000, maxDebugSteps: 500),
          );
          totalPlayFatalErrors += playResult.fatalErrors.length;
        }

        // Zero false-positive PlayFatalErrors across the entire corpus!
        check(
          because: 'Unexpected PlayFatalError in $rel',
          totalPlayFatalErrors,
        ).equals(0);

        // Specific verification for uri.dart direct variable references.
        if (rel == 'lib/src/uri/uri.dart') {
          check(cache.evaluation.grammars).length.equals(1);
          final uriGrammar = cache.evaluation.grammars.single;
          check(uriGrammar.isImplicit).isTrue;
          final prodNames = {for (final k in uriGrammar.rules.keys) k.name};
          check(prodNames).contains('uri');
          check(prodNames).contains('_scheme');
          check(prodNames).contains('_authority');
          check(prodNames).contains('_path');
          check(prodNames).contains('_query');
          check(prodNames).contains('_fragment');
        }

        final grammarSummary = cache.evaluation.grammars
            .map(
              (g) =>
                  '${g.name}(${g.rules.length}p${g.isImplicit ? ",implicit" : ""}${g.hasExternalMixin ? ",extMixin" : ""})',
            )
            .join(', ');
        benchmarkRows.add(
          '  ${rel.padRight(42)} | eval=${sw.elapsedMilliseconds.toString().padLeft(4)}ms '
          '| warm=${swWarm.elapsedMicroseconds.toString().padLeft(3)}us '
          '| warn=${cache.issues.length} '
          '| grammars=[$grammarSummary] standalone=${cache.evaluation.standaloneParsers.length}',
        );
      }

      final rssEndMb = ProcessInfo.currentRss / (1024 * 1024);
      final maxRssMb = ProcessInfo.maxRss / (1024 * 1024);
      print('\n=== PetitParserExamples 24-Config Single-Library Audit ===');
      for (final row in benchmarkRows) {
        print(row);
      }
      print(
        'Memory: start=${rssStartMb.toStringAsFixed(1)} MB, '
        'end=${rssEndMb.toStringAsFixed(1)} MB, '
        'maxRss=${maxRssMb.toStringAsFixed(1)} MB\n',
      );

      check(
        because: 'Unexpected Tier 2 warnings: $unexpectedWarnings',
        unexpectedWarnings,
      ).isEmpty;
    });

    test('benchmarks cross-library mixin evaluation: synchronous session.getParsedUnit vs async getResolvedLibrary on Dart/Python/Markdown', () async {
      final root = examplesRoot!;
      final mixinGrammars = [
        'lib/src/markdown/grammar.dart',
        'lib/src/dart/grammar.dart',
        'lib/src/python/grammar.dart',
      ];

      print('\n=== Cross-Library Mixin Evaluation (Quote 3 Option A) ===');
      for (final rel in mixinGrammars) {
        final filePath = _joinPath(root, rel);
        final context = collection.contextFor(filePath);
        final session = context.currentSession;
        final resolved = await session.getResolvedLibrary(filePath);
        final libResult = resolved as ResolvedLibraryResult;
        final definingUnit = libResult.units.first.unit;
        final primaryUnits = [for (final u in libResult.units) u.unit];

        // Discover imported sibling mixin library paths via LibraryElement.
        final importedPaths = <String>[];
        final visited = <String>{filePath};
        final queue = <LibraryElement>[libResult.element];
        for (var i = 0; i < queue.length; i++) {
          final cur = queue[i];
          for (final frag in cur.fragments) {
            for (final imp in frag.libraryImports) {
              final target = imp.importedLibrary;
              if (target == null) continue;
              final uriStr = target.uri.toString();
              if (uriStr.startsWith('dart:') ||
                  uriStr.startsWith('package:petitparser/')) {
                continue;
              }
              final depPath = target.firstFragment.source.fullName;
              if (depPath.isEmpty || !visited.add(depPath)) continue;
              if (depPath.startsWith(root)) {
                importedPaths.add(depPath);
                queue.add(target);
              }
            }
          }
        }

        // Mode 1: Conservative single-library (current analyzer plugin default)
        final swSingle = Stopwatch()..start();
        final evalSingle = SymbolicParserEvaluator.evaluate(
          definingUnit,
          allUnits: primaryUnits,
        );
        final analysisSingle = {
          for (final g in evalSingle.grammars) g: GrammarGraphAnalysis.build(g),
        };
        final issuesSingle = GraphCorrectnessLinter.lint(
          evalSingle,
          grammarAnalyses: analysisSingle,
        );
        swSingle.stop();

        // Mode 2: Guarded synchronous `session.getParsedUnit(path)` prototype
        final swParsed = Stopwatch()..start();
        final parsedUnits = <CompilationUnit>[];
        for (final depPath in importedPaths) {
          final parsed = session.getParsedUnit(depPath);
          if (parsed is ParsedUnitResult) {
            parsedUnits.add(parsed.unit);
          }
        }
        final evalParsed = SymbolicParserEvaluator.evaluate(
          definingUnit,
          allUnits: primaryUnits,
          supplementaryUnits: parsedUnits,
        );
        final analysisParsed = {
          for (final g in evalParsed.grammars) g: GrammarGraphAnalysis.build(g),
        };
        final issuesParsed = GraphCorrectnessLinter.lint(
          evalParsed,
          grammarAnalyses: analysisParsed,
        );
        swParsed.stop();

        // Mode 3: Full async `session.getResolvedLibrary(path)` (IDE server)
        final swResolved = Stopwatch()..start();
        final resolvedDepUnits = <CompilationUnit>[];
        for (final depPath in importedPaths) {
          final depRes = await session.getResolvedLibrary(depPath);
          if (depRes is ResolvedLibraryResult) {
            for (final u in depRes.units) {
              resolvedDepUnits.add(u.unit);
            }
          }
        }
        final evalResolved = SymbolicParserEvaluator.evaluate(
          definingUnit,
          allUnits: primaryUnits,
          supplementaryUnits: resolvedDepUnits,
        );
        final analysisResolved = {
          for (final g in evalResolved.grammars)
            g: GrammarGraphAnalysis.build(g),
        };
        final issuesResolved = GraphCorrectnessLinter.lint(
          evalResolved,
          grammarAnalyses: analysisResolved,
        );
        swResolved.stop();

        int countOpaqueRules(EvaluatedGrammar g, GrammarGraphAnalysis ga) {
          final ra = RuleAnalysis(g, graphAnalysis: ga);
          return g.rules.keys.where(ra.hasOpaque).length;
        }

        final gSingle = evalSingle.grammars.first;
        final gParsed = evalParsed.grammars.first;
        final gResolved = evalResolved.grammars.first;

        print(
          '  $rel (${importedPaths.length} imported libs, ${gResolved.rules.length} productions):\n'
          '    [1] Single-library (OpaqueParser):  ${swSingle.elapsedMilliseconds} ms | '
          'opaque=${countOpaqueRules(gSingle, analysisSingle[gSingle]!)}/${gSingle.rules.length} | warnings=${issuesSingle.length}\n'
          '    [2] Sync getParsedUnit prototype:   ${swParsed.elapsedMilliseconds} ms | '
          'opaque=${countOpaqueRules(gParsed, analysisParsed[gParsed]!)}/${gParsed.rules.length} | warnings=${issuesParsed.length} '
          '(unresolved parsedUnits=${parsedUnits.where((u) => u.declaredFragment == null).length}/${parsedUnits.length})\n'
          '    [3] Async getResolvedLibrary (IDE): ${swResolved.elapsedMilliseconds} ms | '
          'opaque=${countOpaqueRules(gResolved, analysisResolved[gResolved]!)}/${gResolved.rules.length} | warnings=${issuesResolved.length}',
        );

        // Ensure zero crashes and zero false-positive warnings in all 3 modes.
        check(issuesSingle).isEmpty;
        check(issuesParsed).isEmpty;
        check(
          because:
              'Unexpected cross-library warnings on $rel: ${issuesResolved.map((i) => '${i.kind.name}: ${i.message}').toList()}',
          issuesResolved,
        ).isEmpty;
      }
    });
  }, skip: skipReason);
}
