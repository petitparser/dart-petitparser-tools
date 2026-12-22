import 'package:analyzer/source/line_info.dart';
import 'package:path/path.dart' as p;
import 'package:petitparser/petitparser.dart';
import 'package:petitparser/reflection.dart';
import 'package:petitparser_static_analysis/petitparser_static_analysis.dart';

import 'worker_isolate.dart';
import 'workspace_manager.dart';

/// Shared analysis, parser discovery, visualization, optimizer diff, and
/// Static Mode Playground service layer used by **both** [PetitParserRpcServer]
/// (VS Code / IDE JSON-RPC) and [PetitParserMcpServer] (AI agent MCP tools).
final class PetitParserIdeService {
  PetitParserIdeService({
    WorkspaceAnalysisManager? workspace,
    CancelableWorkerPool? workerPool,
  }) : workspace = workspace ?? WorkspaceAnalysisManager(),
       workerPool = workerPool ?? CancelableWorkerPool();

  final WorkspaceAnalysisManager workspace;
  final CancelableWorkerPool workerPool;

  /// Updates an unsaved in-memory buffer overlay.
  Future<Map<String, Object?>> setOverlay({
    required String filePath,
    required String content,
  }) async {
    await workspace.setOverlay(filePath, content);
    return {'ok': true, 'filePath': filePath};
  }

  /// Removes an unsaved in-memory buffer overlay (reverting to disk).
  Future<Map<String, Object?>> removeOverlay({required String filePath}) async {
    await workspace.removeOverlay(filePath);
    return {'ok': true, 'filePath': filePath};
  }

  /// Discovers ALL independent and inline-instantiated parsers in a Dart file
  /// or directory/package, resolves their dependencies (intra-file &
  /// cross-file), groups independent clusters, and produces prioritized
  /// recommendations.
  Future<Map<String, Object?>> discoverParsers({
    String? filePath,
    String? directoryPath,
    bool includeDependencies = true,
    bool includeOptimizerRecommendations = true,
    bool includeSharedSubparserRecommendations = true,
  }) async {
    final (:report, :lineInfos) = await workspace.discoverParsers(
      filePath: filePath,
      directoryPath: directoryPath,
      includeDependencies: includeDependencies,
      includeOptimizerRecommendations: includeOptimizerRecommendations,
      includeSharedSubparserRecommendations:
          includeSharedSubparserRecommendations,
    );

    Map<String, Object?> serializeSpan(AstSpan span) =>
        _serializeSpanWithLineInfos(span, lineInfos);

    final byKind = <String, int>{};
    for (final p in report.parsers) {
      byKind[p.kind.name] = (byKind[p.kind.name] ?? 0) + 1;
    }

    final bySeverity = <String, int>{};
    for (final r in report.recommendations) {
      bySeverity[r.severity.name] = (bySeverity[r.severity.name] ?? 0) + 1;
    }

    return {
      'summary': {
        'parserCount': report.parsers.length,
        'clusterCount': report.clusters.length,
        'dependencyCount': report.dependencies.length,
        'recommendationCount': report.recommendations.length,
        'byKind': byKind,
        'recommendationsBySeverity': bySeverity,
      },
      'parsers': [
        for (final p in report.parsers)
          {
            'id': p.id,
            'name': p.name,
            'displayName': p.displayName,
            'kind': p.kind.name,
            if (p.enclosingName != null) 'enclosingName': p.enclosingName,
            'filePath': p.filePath,
            'span': serializeSpan(p.span),
            'nodeCount': p.nodeCount,
            'ruleCount': p.ruleCount,
            'isInsideLoop': p.isInsideLoop,
            'isRebuiltPerCall': p.isRebuiltPerCall,
            'hasOpaque': p.hasOpaque,
            'hasExternalMixin': p.hasExternalMixin,
            'skippedActionKinds': p.skippedActionKinds.toList()..sort(),
          },
      ],
      'dependencies': [
        for (final edge in report.dependencies)
          {
            'fromId': edge.fromId,
            if (edge.toId != null) 'toId': edge.toId,
            'kind': edge.kind.name,
            'isExternal': edge.isExternal,
            if (edge.externalTargetName != null)
              'externalTargetName': edge.externalTargetName,
            if (edge.span != null) 'span': serializeSpan(edge.span!),
          },
      ],
      'clusters': [
        for (final c in report.clusters)
          {
            'id': c.id,
            'memberIds': c.memberIds,
            'entryPointIds': c.entryPointIds,
            'hasCycles': c.hasCycles,
            'recommendationCount': c.recommendationCount,
          },
      ],
      'stronglyConnectedComponents': report.stronglyConnectedComponents,
      'topologicalOrder': report.topologicalOrder,
      'recommendations': [
        for (final r in report.recommendations)
          {
            'code': r.code,
            'category': r.category.name,
            'severity': r.severity.name,
            'parserId': r.parserId,
            'parserName': r.parserName,
            'message': r.message,
            'suggestion': r.suggestion,
            if (r.span != null) 'span': serializeSpan(r.span!),
            'relatedSpans': [for (final s in r.relatedSpans) serializeSpan(s)],
          },
      ],
    };
  }

  /// Inspects all grammars (and standalone parsers) in [filePath], returning
  /// rule metadata (nullability, reachability, cycles, left-recursion, opaque,
  /// parameterized macros, callers/callees, spans) with full cross-library
  /// mixin resolution.
  Future<Map<String, Object?>> inspectGrammar({
    required String filePath,
    String? grammarName,
  }) async {
    final bundle = await workspace.resolveLibrary(filePath);
    final grammars = grammarName == null
        ? bundle.evaluation.grammars
        : [
            for (final g in bundle.evaluation.grammars)
              if (g.name == grammarName) g,
          ];

    if (grammarName != null && grammars.isEmpty) {
      throw ArgumentError.value(
        grammarName,
        'grammarName',
        "Grammar '$grammarName' not found in '$filePath'. Available grammars: "
            '${bundle.evaluation.grammars.map((g) => g.name).join(', ')}.',
      );
    }

    return {
      'libraryPath': bundle.libraryPath,
      'contextRoot': bundle.contextRoot,
      'resolvedDependencies': bundle.resolvedDependencyPaths,
      'grammars': [
        for (final grammar in grammars) _serializeGrammar(grammar, bundle),
      ],
      'standaloneParsers': [
        for (final s in bundle.evaluation.standaloneParsers)
          {
            'name': s.name,
            'kind': s.kind.name,
            if (s.enclosingName != null) 'enclosingName': s.enclosingName,
            'filePath': s.filePath,
            'span': bundle.serializeSpan(s.origin),
            'nodeCount': Analyzer(s.parser).parsers.length,
            'hasOpaque': Analyzer(s.parser).parsers
                .any((n) => n is OpaqueParser),
            'skippedActionKinds': s.skippedActionKinds.toList()..sort(),
          },
      ],
    };
  }

  /// Returns attributed FIRST/FOLLOW sets, nullability, left-recursion cycle
  /// chain, callers, callees, and `refN` call-site spans for [ruleName].
  ///
  /// Explicitly returns a structured error for parameterized macros or unknown
  /// rule names rather than silently falling back to `start()`.
  Future<Map<String, Object?>> ruleSets({
    required String filePath,
    required String ruleName,
    String? grammarName,
  }) async {
    final bundle = await workspace.resolveLibrary(filePath);
    final grammar = _selectGrammar(bundle, grammarName);
    final analysis = bundle.ruleAnalyses[grammar]!;

    final lookup = analysis.lookupByName(ruleName);
    switch (lookup) {
      case RuleLookupParameterized(
        :final key,
        :final parameterCount,
        :final callSiteCount,
        :final message,
      ):
        return {
          'ok': false,
          'errorKind': 'parameterized_macro',
          'message': message,
          'grammarName': grammar.name,
          'ruleName': key.name,
          'parameterCount': parameterCount,
          'callSiteCount': callSiteCount,
          'callSites': [
            for (final span in analysis.callSitesOf(key))
              bundle.serializeSpan(span),
          ],
        };
      case RuleLookupNotFound(:final availableRules, :final message):
        return {
          'ok': false,
          'errorKind': 'rule_not_found',
          'message': message,
          'grammarName': grammar.name,
          'requestedName': ruleName,
          'availableRules': availableRules,
        };
      case RuleLookupFound(:final key):
        final summary = analysis.summaryFor(key)!;
        final first = analysis.firstSet(key);
        final follow = analysis.followSet(key);
        final leftCycle = analysis.leftRecursionCycle(key);
        final callSites = analysis.callSitesOf(key);

        return {
          'ok': true,
          'grammarName': grammar.name,
          'ruleName': key.name,
          'displayName': key.displayName,
          if (summary.definitionSpan != null)
            'definitionSpan': bundle.serializeSpan(summary.definitionSpan!),
          'isNullable': summary.isNullable,
          'isReachableFromStart': summary.isReachableFromStart,
          'isCyclic': summary.isCyclic,
          'isLeftRecursive': summary.isLeftRecursive,
          'leftRecursionCycle': [for (final c in leftCycle) c.name],
          'hasOpaque': summary.hasOpaque,
          'callees': [for (final c in summary.callees) c.name],
          'callers': [for (final c in summary.callers) c.name],
          'callSites': [for (final s in callSites) bundle.serializeSpan(s)],
          'firstSet': [
            for (final term in first)
              {
                'label': term.label,
                'isEpsilon': term.isEpsilon,
                if (term.owningRule != null)
                  'owningRule': term.owningRule!.name,
                if (term.span != null) 'span': bundle.serializeSpan(term.span!),
              },
          ],
          'followSet': [
            for (final term in follow)
              {
                'label': term.label,
                'isEpsilon': term.isEpsilon,
                if (term.owningRule != null)
                  'owningRule': term.owningRule!.name,
                if (term.span != null) 'span': bundle.serializeSpan(term.span!),
              },
          ],
        };
    }
  }

  /// Renders a theme-aware Railroad Diagram SVG (zero inline hex colors) for
  /// a single production rule, all rules in a grammar, or a standalone parser.
  Future<Map<String, Object?>> railroadSvg({
    required String filePath,
    String? grammarName,
    String? ruleName,
    String? parserName,
    bool allRules = false,
    bool optimized = false,
    bool includeStyles = true,
    String idPrefix = 'pp-rr',
  }) async {
    final bundle = await workspace.resolveLibrary(filePath);

    if (parserName != null ||
        (bundle.evaluation.grammars.isEmpty &&
            bundle.evaluation.standaloneParsers.isNotEmpty)) {
      final standalone = _selectStandalone(bundle, parserName);
      var target = standalone.parser;
      var origins = bundle.evaluation.origins;
      if (optimized) {
        final diff = OptimizerDiff.computeParser(target, origins: origins);
        target = diff.optimizedRoot;
        origins = diff.optimizedOrigins;
      }
      final rendered = RailroadSvgRenderer.renderParser(
        target,
        origins: origins,
        includeStyles: includeStyles,
        idPrefix: idPrefix,
      );
      return {
        'targetKind': 'standalone',
        'targetName': standalone.name,
        'optimized': optimized,
        'svg': rendered.svg,
        'width': rendered.width,
        'height': rendered.height,
        'originSpans': {
          for (final e in rendered.originSpans.entries)
            e.key: bundle.serializeSpan(e.value),
        },
      };
    }

    final grammar = _selectGrammar(bundle, grammarName);
    final analysis = bundle.ruleAnalyses[grammar]!;

    if (allRules) {
      final rendered = RailroadSvgRenderer.renderGrammar(
        grammar,
        includeStyles: includeStyles,
        idPrefix: idPrefix,
      );
      return {
        'targetKind': 'grammar',
        'grammarName': grammar.name,
        'allRules': true,
        'optimized': false,
        'svg': rendered.svg,
        'width': rendered.width,
        'height': rendered.height,
        'originSpans': {
          for (final e in rendered.originSpans.entries)
            e.key: bundle.serializeSpan(e.value),
        },
      };
    }

    final RuleKey resolvedKey;
    if (ruleName != null) {
      final lookup = analysis.lookupByName(ruleName);
      switch (lookup) {
        case RuleLookupFound(:final key):
          resolvedKey = key;
        case RuleLookupParameterized(:final message):
          throw ArgumentError.value(ruleName, 'ruleName', message);
        case RuleLookupNotFound(:final message):
          throw ArgumentError.value(ruleName, 'ruleName', message);
      }
    } else if (grammar.startRuleKey != null) {
      resolvedKey = grammar.startRuleKey!;
    } else if (grammar.rules.isNotEmpty) {
      resolvedKey = grammar.rules.keys.first;
    } else {
      throw ArgumentError(
        "Grammar '${grammar.name}' has no non-parameterized rules to render.",
      );
    }

    final RailroadSvgResult rendered;
    if (optimized) {
      final diff = OptimizerDiff.computeGrammar(grammar);
      final optWrapper = diff.optimizedRules[resolvedKey];
      final Parser<dynamic> body = optWrapper is LabelParser<dynamic>
          ? optWrapper.delegate
          : (optWrapper ?? grammar.rules[resolvedKey]!);
      rendered = RailroadSvgRenderer.renderParser(
        body,
        origins: diff.optimizedOrigins,
        rootRuleKey: resolvedKey,
        includeStyles: includeStyles,
        idPrefix: idPrefix,
      );
    } else {
      rendered = RailroadSvgRenderer.renderRule(
        grammar,
        resolvedKey,
        includeStyles: includeStyles,
        idPrefix: idPrefix,
      );
    }

    return {
      'targetKind': 'rule',
      'grammarName': grammar.name,
      'ruleName': resolvedKey.name,
      'optimized': optimized,
      'svg': rendered.svg,
      'width': rendered.width,
      'height': rendered.height,
      'originSpans': {
        for (final e in rendered.originSpans.entries)
          e.key: bundle.serializeSpan(e.value),
      },
    };
  }

  /// Computes a grammar's Dependency Graph (SCC cycles, ±hop neighborhood
  /// scoping, and SVG / DOT / Mermaid / JSON exports).
  Future<Map<String, Object?>> dependencyGraph({
    required String filePath,
    String? grammarName,
    String layout = 'layered',
    String? focusRule,
    int? maxHops,
    String format = 'svg',
    bool includeStyles = true,
    String idPrefix = 'pp-dg',
  }) async {
    final bundle = await workspace.resolveLibrary(filePath);
    final grammar = _selectGrammar(bundle, grammarName);
    final analysis = bundle.ruleAnalyses[grammar]!;

    var model = DependencyGraphModel.fromGrammar(
      grammar,
      ruleAnalysis: analysis,
    );

    if (focusRule != null) {
      final lookup = analysis.lookupByName(focusRule);
      switch (lookup) {
        case RuleLookupFound(:final key):
          model = model.scope(key, hops: maxHops ?? 1);
        case RuleLookupParameterized(:final message):
          throw ArgumentError.value(focusRule, 'focusRule', message);
        case RuleLookupNotFound(:final message):
          throw ArgumentError.value(focusRule, 'focusRule', message);
      }
    }

    final layoutKind = _parseLayoutKind(layout);
    final wantSvg = format == 'svg' || format == 'all';
    final wantDot = format == 'dot' || format == 'all';
    final wantMermaid = format == 'mermaid' || format == 'all';

    final svgResult = wantSvg
        ? model.renderSvg(
            layoutKind: layoutKind,
            includeStyles: includeStyles,
            idPrefix: idPrefix,
          )
        : null;

    return {
      'grammarName': grammar.name,
      'layout': layoutKind.name,
      'focusRule': ?focusRule,
      'maxHops': ?maxHops,
      'nodeCount': model.nodes.length,
      'edgeCount': model.edges.length,
      'stronglyConnectedComponents': [
        for (final scc in model.stronglyConnectedComponents)
          [for (final key in scc) key.name],
      ],
      'nodes': [
        for (final node in model.nodes.values)
          {
            'name': node.name,
            'displayName': node.key.displayName,
            'isStart': node.isStart,
            'isReachable': node.isReachable,
            'isCyclic': node.isCyclic,
            'isNullable': node.isNullable,
            'hasOpaque': node.hasOpaque,
            if (node.definitionSpan != null)
              'definitionSpan': bundle.serializeSpan(node.definitionSpan!),
          },
      ],
      'edges': [
        for (final edge in model.edges)
          {
            'from': edge.from.name,
            'to': edge.to.name,
            'isCycleEdge': edge.isCycleEdge,
          },
      ],
      if (svgResult != null) 'svg': svgResult.svg,
      if (svgResult != null) 'width': svgResult.width,
      if (svgResult != null) 'height': svgResult.height,
      if (svgResult != null)
        'originSpans': {
          for (final e in svgResult.originSpans.entries)
            e.key: bundle.serializeSpan(e.value),
        },
      if (wantDot) 'dot': model.toDot(),
      if (wantMermaid) 'mermaid': model.toMermaid(),
    };
  }

  /// Runs label-preserving [OptimizerDiff] inside the cancelable worker
  /// [Isolate].
  Future<Map<String, Object?>> optimizerDiff({
    required String filePath,
    String? grammarName,
    String? parserName,
    String? ruleName,
    bool includeBeforeAfterSvg = false,
    Duration? timeout,
    CancellationToken? cancelToken,
  }) async {
    final bundle = await workspace.resolveLibrary(filePath);
    final OptimizerDiffWorkerOutput output;
    final String targetName;

    if (parserName != null ||
        (bundle.evaluation.grammars.isEmpty &&
            bundle.evaluation.standaloneParsers.isNotEmpty)) {
      final standalone = _selectStandalone(bundle, parserName);
      targetName = standalone.name;
      output = await workerPool.runParserOptimizerDiff(
        parser: standalone.parser,
        origins: bundle.evaluation.origins,
        label: standalone.name,
        includeBeforeAfterSvg: includeBeforeAfterSvg,
        timeout: timeout,
        cancelToken: cancelToken,
      );
    } else {
      final grammar = _selectGrammar(bundle, grammarName);
      targetName = grammar.name;
      output = await workerPool.runGrammarOptimizerDiff(
        grammar: grammar,
        includeBeforeAfterSvg: includeBeforeAfterSvg,
        ruleName: ruleName,
        timeout: timeout,
        cancelToken: cancelToken,
      );
    }

    return {
      'targetName': targetName,
      'beforeNodeCount': output.beforeNodeCount,
      'afterNodeCount': output.afterNodeCount,
      'nodesRemoved': output.nodesRemoved,
      'reductionPercent': double.parse(
        output.reductionPercent.toStringAsFixed(2),
      ),
      'rewrites': [
        for (final rw in output.rewrites)
          {
            'kind': rw.kind.name,
            'title': rw.kind.title,
            if (rw.kind.relatedLintRule != null)
              'relatedLintRule': rw.kind.relatedLintRule,
            'description': rw.description,
            if (rw.owningRule != null) 'owningRule': rw.owningRule!.name,
            if (rw.span != null) 'span': bundle.serializeSpan(rw.span!),
          },
      ],
      'ruleSummaries': [
        for (final rs in output.ruleSummaries)
          {
            'ruleName': rs.ruleKey.name,
            'beforeNodeCount': rs.beforeNodeCount,
            'afterNodeCount': rs.afterNodeCount,
            'nodesRemoved': rs.nodesRemoved,
            'rewriteCount': rs.rewrites.length,
          },
      ],
      if (output.beforeSvg != null) 'beforeSvg': output.beforeSvg!.svg,
      if (output.afterSvg != null) 'afterSvg': output.afterSvg!.svg,
    };
  }

  /// Executes the fused single-pass Static Mode Playground inside the
  /// cancelable worker [Isolate] (zero arbitrary user Dart code execution).
  Future<Map<String, Object?>> runPlayground({
    required String filePath,
    required String input,
    String? grammarName,
    String? ruleName,
    String? parserName,
    bool optimized = false,
    bool labeledOnly = true,
    int maxSteps = 100000,
    int maxTraceNodes = 4000,
    int maxProgressPoints = 360,
    Duration? timeout,
    CancellationToken? cancelToken,
  }) async {
    final bundle = await workspace.resolveLibrary(filePath);
    final config = StaticPlaygroundConfig(
      maxSteps: maxSteps,
      labeledOnly: labeledOnly,
      optimized: optimized,
      maxTraceNodes: maxTraceNodes,
      maxProgressPoints: maxProgressPoints,
    );

    final StaticPlaygroundResult result;
    if (parserName != null ||
        (bundle.evaluation.grammars.isEmpty &&
            bundle.evaluation.standaloneParsers.isNotEmpty)) {
      final standalone = _selectStandalone(bundle, parserName);
      result = await workerPool.runStandalonePlayground(
        standalone: standalone,
        origins: bundle.evaluation.origins,
        input: input,
        config: config,
        timeout: timeout,
        cancelToken: cancelToken,
      );
    } else {
      final grammar = _selectGrammar(bundle, grammarName);
      // Validate rule lookup upfront so parameterized/missing errors are
      // surfaced cleanly with exact structured details.
      if (ruleName != null) {
        final lookup = bundle.ruleAnalyses[grammar]!.lookupByName(ruleName);
        if (lookup is RuleLookupParameterized) {
          throw ArgumentError.value(ruleName, 'ruleName', lookup.message);
        } else if (lookup is RuleLookupNotFound) {
          throw ArgumentError.value(ruleName, 'ruleName', lookup.message);
        }
      }
      result = await workerPool.runGrammarPlayground(
        grammar: grammar,
        input: input,
        ruleName: ruleName,
        config: config,
        timeout: timeout,
        cancelToken: cancelToken,
      );
    }

    return _serializePlaygroundResult(result, bundle);
  }

  /// Fast CodeLens metadata for [filePath]: grammars, mixins, individual
  /// production rules with lightweight nullability/cycle/macro/warning badges,
  /// and standalone parsers.
  Future<Map<String, Object?>> codeLens({required String filePath}) async {
    final normalizedPath = p.normalize(p.absolute(filePath));
    final bundle = await workspace.resolveLibrary(normalizedPath);
    final warningIssues = GraphCorrectnessLinter.lint(
      bundle.evaluation,
      grammarAnalyses: bundle.grammarAnalyses,
    );
    final warningsByRule = <RuleKey, int>{};
    for (final issue in warningIssues) {
      final owner = issue.owningRule;
      if (owner != null) {
        warningsByRule[owner] = (warningsByRule[owner] ?? 0) + 1;
      }
    }

    final lenses = <Map<String, Object?>>[];
    for (final grammar in bundle.evaluation.grammars) {
      if (grammar.filePath == normalizedPath) {
        lenses.add({
          'kind': grammar.isMixin ? 'grammarMixin' : 'grammarClass',
          'grammarName': grammar.name,
          'span': bundle.serializeSpan(grammar.declarationSpan),
          'ruleCount': grammar.rules.length,
          'hasExternalMixin': grammar.hasExternalMixin,
        });
      }
      final analysis = bundle.ruleAnalyses[grammar]!;
      for (final key in grammar.rules.keys) {
        final defSpan = grammar.origins.ruleDefinitions[key];
        if (defSpan == null || defSpan.filePath != normalizedPath) continue;
        final isNullable = analysis.isRuleNullable(key);
        final isCyclic = analysis.isCyclic(key);
        final isLeftRecursive = analysis.isLeftRecursive(key);
        final warnings = warningsByRule[key] ?? 0;
        final incomingCount = analysis.directCallers(key).length;
        final outgoingCount = analysis.directCallees(key).length;
        final callSiteCount = analysis.callSitesOf(key).length;
        lenses.add({
          'kind': 'production',
          'grammarName': grammar.name,
          'ruleName': key.name,
          'span': bundle.serializeSpan(defSpan),
          'isNullable': isNullable,
          'isCyclic': isCyclic,
          'isLeftRecursive': isLeftRecursive,
          'warningCount': warnings,
          'incomingCount': incomingCount,
          'outgoingCount': outgoingCount,
          'callSiteCount': callSiteCount,
        });
      }
      for (final entry in grammar.parameterizedRules.entries) {
        final defSpan = grammar.origins.ruleDefinitions[entry.key];
        if (defSpan == null || defSpan.filePath != normalizedPath) continue;
        final callSiteCount = analysis.callSitesOf(entry.key).length;
        lenses.add({
          'kind': 'macro',
          'grammarName': grammar.name,
          'ruleName': entry.key.name,
          'parameterCount': entry.value,
          'incomingCount': callSiteCount,
          'callSiteCount': callSiteCount,
          'span': bundle.serializeSpan(defSpan),
        });
      }
    }

    for (final standalone in bundle.evaluation.standaloneParsers) {
      if (standalone.filePath != normalizedPath) continue;
      final qualifiedName = standalone.enclosingName != null
          ? '${standalone.enclosingName}.${standalone.name}'
          : standalone.name;
      lenses.add({
        'kind': 'standalone',
        'parserName': qualifiedName,
        'standaloneKind': standalone.kind.name,
        'span': bundle.serializeSpan(standalone.origin),
      });
    }

    return {'filePath': normalizedPath, 'lenses': lenses};
  }

  /// Returns Tier 2 graph diagnostics with exact spans and clickable
  /// `relatedLocations`.
  Future<Map<String, Object?>> diagnostics({
    required String filePath,
    bool includePerformanceLints = true,
    bool includeExpensiveLints = false,
  }) async {
    final bundle = await workspace.resolveLibrary(filePath);
    final standaloneAnalyzers = <EvaluatedStandaloneParser, Analyzer>{
      for (final s in bundle.evaluation.standaloneParsers)
        s: Analyzer(s.parser),
    };
    final issues = <GraphIssue>[
      ...GraphCorrectnessLinter.lint(
        bundle.evaluation,
        grammarAnalyses: bundle.grammarAnalyses,
        standaloneAnalyzers: standaloneAnalyzers,
      ),
      if (includePerformanceLints)
        ...GraphCorrectnessLinter.lintPerformance(
          bundle.evaluation,
          grammarAnalyses: bundle.grammarAnalyses,
          standaloneAnalyzers: standaloneAnalyzers,
        ),
      if (includeExpensiveLints) ...[
        ...GraphCorrectnessLinter.lintDuplicates(
          bundle.evaluation,
          grammarAnalyses: bundle.grammarAnalyses,
          standaloneAnalyzers: standaloneAnalyzers,
        ),
        ...GraphCorrectnessLinter.lintOverlappingChoices(
          bundle.evaluation,
          grammarAnalyses: bundle.grammarAnalyses,
          standaloneAnalyzers: standaloneAnalyzers,
        ),
      ],
    ];

    return {
      'libraryPath': bundle.libraryPath,
      'diagnostics': [
        for (final issue in issues)
          {
            'code': issue.kind.ruleName,
            'tier': issue.kind.tier.name,
            'message': issue.message,
            if (issue.owningRule != null) 'owningRule': issue.owningRule!.name,
            if (issue.primarySpan != null)
              'span': bundle.serializeSpan(issue.primarySpan!),
            'relatedLocations': [
              for (final loc in issue.relatedLocations)
                {
                  'message': loc.message,
                  'span': bundle.serializeSpan(loc.span),
                },
            ],
          },
      ],
    };
  }

  /// Disposes workspace analysis contexts and worker isolates.
  Future<void> dispose() async {
    await workerPool.dispose();
    await workspace.dispose();
  }

  Map<String, Object?> _serializeGrammar(
    EvaluatedGrammar grammar,
    ResolvedGrammarBundle bundle,
  ) {
    final analysis = bundle.ruleAnalyses[grammar]!;
    return {
      'name': grammar.name,
      'filePath': grammar.filePath,
      'isMixin': grammar.isMixin,
      'isAbstract': grammar.isAbstract,
      'hasExternalMixin': grammar.hasExternalMixin,
      'declarationSpan': bundle.serializeSpan(grammar.declarationSpan),
      if (grammar.startRuleKey != null) 'startRule': grammar.startRuleKey!.name,
      'skippedActionKinds': grammar.skippedActionKinds.toList()..sort(),
      'rules': [
        for (final key in grammar.rules.keys)
          () {
            final summary = analysis.summaryFor(key)!;
            return {
              'name': key.name,
              'displayName': key.displayName,
              'isDeclaredHere': grammar.declaredRuleKeys.contains(key),
              'isOverride': grammar.overriddenRuleKeys.contains(key),
              'isNullable': summary.isNullable,
              'isReachableFromStart': summary.isReachableFromStart,
              'isCyclic': summary.isCyclic,
              'isLeftRecursive': summary.isLeftRecursive,
              'hasOpaque': summary.hasOpaque,
              'callees': [for (final c in summary.callees) c.name],
              'callers': [for (final c in summary.callers) c.name],
              if (summary.definitionSpan != null)
                'definitionSpan': bundle.serializeSpan(summary.definitionSpan!),
            };
          }(),
      ],
      'parameterizedMacros': [
        for (final entry in grammar.parameterizedRules.entries)
          {
            'name': entry.key.name,
            'parameterCount': entry.value,
            'callSiteCount': analysis.callSitesOf(entry.key).length,
            if (grammar.origins.ruleDefinitions[entry.key] != null)
              'definitionSpan': bundle.serializeSpan(
                grammar.origins.ruleDefinitions[entry.key]!,
              ),
          },
      ],
    };
  }

  Map<String, Object?> _serializePlaygroundResult(
    StaticPlaygroundResult r,
    ResolvedGrammarBundle bundle,
  ) {
    Map<String, Object?> serializeTrace(PlaygroundTraceNode node) => {
      'id': node.id,
      'label': node.label,
      if (node.ruleKey != null) 'ruleName': node.ruleKey!.name,
      'isRule': node.isRule,
      'startPosition': node.startPosition,
      'endPosition': node.endPosition,
      'isSuccess': node.isSuccess,
      'durationMicros': node.durationMicros,
      if (node.failureMessage != null) 'failureMessage': node.failureMessage,
      if (node.valuePreview != null) 'valuePreview': node.valuePreview,
      if (node.aborted) 'aborted': true,
      if (node.originSpan != null)
        'originSpan': bundle.serializeSpan(node.originSpan!),
      if (node.children.isNotEmpty)
        'children': [for (final c in node.children) serializeTrace(c)],
    };

    return {
      'targetLabel': r.targetLabel,
      'inputLength': r.inputLength,
      'isSuccess': r.isSuccess,
      'isFullMatch': r.isFullMatch,
      'matchedPosition': r.matchedPosition,
      'trailingLength': r.trailingLength,
      if (r.valuePreview != null) 'valuePreview': r.valuePreview,
      if (r.failureMessage != null) 'failureMessage': r.failureMessage,
      if (r.failurePosition != null) 'failurePosition': r.failurePosition,
      if (r.failureLine != null) 'failureLine': r.failureLine,
      if (r.failureColumn != null) 'failureColumn': r.failureColumn,
      'abortedByStepBudget': r.abortedByStepBudget,
      'totalSteps': r.totalSteps,
      'optimized': r.optimized,
      'labeledOnly': r.labeledOnly,
      'hasOpaque': r.hasOpaque,
      'skippedActionKinds': r.skippedActionKinds.toList()..sort(),
      if (r.durationMicros != null) 'durationMicros': r.durationMicros,
      'fatalErrors': [
        for (final e in r.fatalErrors)
          {
            'kind': e.kind,
            'message': e.message,
            if (e.owningRule != null) 'owningRule': e.owningRule!.name,
            if (e.span != null) 'span': bundle.serializeSpan(e.span!),
          },
      ],
      'trace': [for (final node in r.trace) serializeTrace(node)],
      'traceTruncated': r.traceTruncated,
      if (r.farthestFailurePosition != null)
        'farthestFailurePosition': r.farthestFailurePosition,
      'diagnose': [
        for (final d in r.diagnose)
          {
            'position': d.position,
            'line': d.line,
            'column': d.column,
            'message': d.message,
            'parserLabel': d.parserLabel,
            'ruleStack': d.ruleStack,
            if (d.originSpan != null)
              'originSpan': bundle.serializeSpan(d.originSpan!),
          },
      ],
      'profile': [
        for (final p in r.profile)
          {
            'label': p.label,
            if (p.ruleKey != null) 'ruleName': p.ruleKey!.name,
            'invocations': p.invocations,
            'successes': p.successes,
            'failures': p.failures,
            'inclusiveMicros': p.inclusiveMicros,
            if (p.originSpan != null)
              'originSpan': bundle.serializeSpan(p.originSpan!),
          },
      ],
      'backtrackHotspots': [
        for (final b in r.backtrackHotspots)
          {
            'label': b.label,
            if (b.ruleKey != null) 'ruleName': b.ruleKey!.name,
            'redundantVisits': b.redundantVisits,
            'maxVisitsAtSingleOffset': b.maxVisitsAtSingleOffset,
            'worstOffset': b.worstOffset,
            'totalInvocations': b.totalInvocations,
            if (b.originSpan != null)
              'originSpan': bundle.serializeSpan(b.originSpan!),
          },
      ],
      'heatmap': [
        for (final h in r.heatmap)
          {
            'start': h.start,
            'end': h.end,
            'intensity': h.intensity,
            'redundantVisits': h.redundantVisits,
          },
      ],
      'progress': [
        for (final pt in r.progress)
          {
            'step': pt.step,
            'position': pt.position,
            'isSuccess': pt.isSuccess,
            'ruleLabel': pt.ruleLabel,
          },
      ],
      'progressSvg': r.progressSvg,
    };
  }

  EvaluatedGrammar _selectGrammar(
    ResolvedGrammarBundle bundle,
    String? grammarName,
  ) {
    final grammars = bundle.evaluation.grammars;
    if (grammars.isEmpty) {
      throw ArgumentError(
        "No GrammarDefinition or mixin found in '${bundle.libraryPath}'.",
      );
    }
    if (grammarName == null) {
      // Prefer first concrete GrammarDefinition with `start()` if multiple exist.
      for (final g in grammars) {
        if (!g.isMixin && g.startRuleKey != null) return g;
      }
      return grammars.first;
    }
    for (final g in grammars) {
      if (g.name == grammarName) return g;
    }
    throw ArgumentError.value(
      grammarName,
      'grammarName',
      "Grammar '$grammarName' not found. Available grammars: "
          '${grammars.map((g) => g.name).join(', ')}.',
    );
  }

  EvaluatedStandaloneParser _selectStandalone(
    ResolvedGrammarBundle bundle,
    String? parserName,
  ) {
    final standalones = bundle.evaluation.standaloneParsers;
    if (standalones.isEmpty) {
      throw ArgumentError(
        "No standalone Parser found in '${bundle.libraryPath}'.",
      );
    }
    if (parserName == null) return standalones.first;
    for (final s in standalones) {
      if (s.name == parserName ||
          (s.enclosingName != null &&
              '${s.enclosingName}.${s.name}' == parserName)) {
        return s;
      }
    }
    throw ArgumentError.value(
      parserName,
      'parserName',
      "Standalone parser '$parserName' not found. Available parsers: "
          '${standalones.map((s) => s.name).join(', ')}.',
    );
  }

  static DependencyGraphLayoutKind _parseLayoutKind(
    String layout,
  ) => switch (layout.toLowerCase()) {
    'layered' => DependencyGraphLayoutKind.layered,
    'stress' => DependencyGraphLayoutKind.stress,
    'tree' => DependencyGraphLayoutKind.tree,
    'radial' => DependencyGraphLayoutKind.radial,
    _ => throw ArgumentError.value(
      layout,
      'layout',
      'Unsupported layout "$layout". Expected one of: layered, stress, tree, radial.',
    ),
  };

  static Map<String, Object?> _serializeSpanWithLineInfos(
    AstSpan span,
    Map<String, LineInfo> lineInfos,
  ) {
    final lineInfo = lineInfos[span.filePath];
    final startLoc = lineInfo?.getLocation(span.offset);
    final endLoc = lineInfo?.getLocation(span.end);
    return {
      'filePath': span.filePath,
      'offset': span.offset,
      'length': span.length,
      if (startLoc != null) 'line': startLoc.lineNumber,
      if (startLoc != null) 'column': startLoc.columnNumber,
      if (endLoc != null) 'endLine': endLoc.lineNumber,
      if (endLoc != null) 'endColumn': endLoc.columnNumber,
      if (span.label != null) 'label': span.label,
    };
  }
}
