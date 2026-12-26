import 'dart:io';

import 'package:analyzer/source/line_info.dart';
import 'package:path/path.dart' as p;
import 'package:petitparser/reflection.dart';

import '../grammar/dart_exporter.dart' show toUpperCamelClassName;
import '../grammar/grammar.dart' as grammar;
import '../static_analysis/static_analysis.dart';
import 'grammar_file_loader.dart';
import 'live_debug_harness.dart';
import 'live_eligibility.dart';
import 'live_runner.dart';
import 'worker_isolate.dart';
import 'workspace_manager.dart';

/// Shared analysis, parser discovery, visualization, and
/// Static / Live runner service layer used by **both** [PetitParserRpcServer]
/// (VS Code / IDE JSON-RPC) and [PetitParserMcpServer] (AI agent MCP tools).
final class PetitParserIdeService {
  /// Monotonic JSON-RPC protocol version advertised in `petitparser/ping` so
  /// TypeScript clients can verify wire compatibility with cached or external
  /// IDE server snapshots.
  static const int protocolVersion = 6;

  /// Capability tokens advertised in `petitparser/ping`.
  static const List<String> capabilities = [
    'discoverParsers',
    'inspectGrammar',
    'ruleSets',
    'railroadSvg',
    'dependencyGraph',
    'run',
    'checkLiveEligibility',
    'liveMode',
    'timeTravelDebugger',
    'prepareDebugHarness',
    'codeLens',
    'diagnostics',
    'importGrammar',
  ];

  /// Creates a [PetitParserIdeService] backed by optional custom pools.
  PetitParserIdeService({
    WorkspaceAnalysisManager? workspace,
    CancelableWorkerPool? workerPool,
    LiveRunnerPool? livePool,
    Duration debugHarnessMaxAge = const Duration(hours: 2),
  }) : workspace = workspace ?? WorkspaceAnalysisManager(),
       workerPool = workerPool ?? CancelableWorkerPool(),
       livePool = livePool ?? LiveRunnerPool(),
       _debugHarnessManager = LiveDebugHarnessManager(
         staleScriptMaxAge: debugHarnessMaxAge,
       );

  /// Scoped Dart workspace analyzer and overlay manager.
  final WorkspaceAnalysisManager workspace;

  /// Cancelable background worker isolate pool for Static Mode runs.
  final CancelableWorkerPool workerPool;

  /// Warm resident Dart process pool for opt-in Live Mode runs.
  final LiveRunnerPool livePool;

  final LiveDebugHarnessManager _debugHarnessManager;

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
    bool includeSharedSubparserRecommendations = true,
  }) async {
    final (:report, :lineInfos) = await workspace.discoverParsers(
      filePath: filePath,
      directoryPath: directoryPath,
      includeDependencies: includeDependencies,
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
  /// parametrized parsers, callers/callees, spans) with full cross-library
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
          _serializeStandaloneParser(s, bundle),
      ],
    };
  }

  /// Returns attributed FIRST/FOLLOW sets, nullability, left-recursion cycle
  /// chain, callers, callees, and `refN` call-site spans for [ruleName].
  ///
  /// Explicitly returns a structured error for parametrized parsers or
  /// unknown rule names rather than silently falling back to `start()`.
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
      case RuleLookupParametrized(
        :final key,
        :final parameterCount,
        :final callSiteCount,
        :final message,
      ):
        return {
          'ok': false,
          'errorKind': 'parametrized_parser',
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
          if (summary.returnType != null) 'returnType': summary.returnType,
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
  /// a single parser, all parsers in a grammar, or a standalone parser.
  Future<Map<String, Object?>> railroadSvg({
    required String filePath,
    String? grammarName,
    String? ruleName,
    String? parserName,
    bool allRules = false,
    bool includeStyles = true,
    String idPrefix = 'pp-rr',
  }) async {
    final bundle = await workspace.resolveLibrary(filePath);

    if (allRules && grammarName == null && parserName == null) {
      final rendered = RailroadSvgRenderer.renderEvaluation(
        bundle.evaluation,
        includeStyles: includeStyles,
        idPrefix: idPrefix,
      );
      final hasSingleOnlyGrammar =
          bundle.evaluation.grammars.length == 1 &&
          RailroadSvgRenderer.visibleStandaloneParsers(bundle.evaluation)
              .isEmpty;
      return {
        'targetKind': hasSingleOnlyGrammar ? 'grammar' : 'file',
        if (hasSingleOnlyGrammar)
          'grammarName': bundle.evaluation.grammars.single.name,
        'allRules': true,
        'svg': rendered.svg,
        'width': rendered.width,
        'height': rendered.height,
        'originSpans': {
          for (final e in rendered.originSpans.entries)
            e.key: bundle.serializeSpan(e.value),
        },
      };
    }

    if (parserName != null ||
        (bundle.evaluation.grammars.isEmpty &&
            bundle.evaluation.standaloneParsers.isNotEmpty)) {
      final standalone = _selectStandalone(bundle, parserName);
      final rendered = RailroadSvgRenderer.renderParser(
        standalone.parser,
        origins: bundle.evaluation.origins,
        includeStyles: includeStyles,
        idPrefix: idPrefix,
      );
      return {
        'targetKind': 'standalone',
        'targetName': standalone.name,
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
        case RuleLookupParametrized(:final message):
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
        "Grammar '${grammar.name}' has no non-parametrized parsers to render.",
      );
    }

    final rendered = RailroadSvgRenderer.renderRule(
      grammar,
      resolvedKey,
      includeStyles: includeStyles,
      idPrefix: idPrefix,
    );

    return {
      'targetKind': 'rule',
      'grammarName': grammar.name,
      'ruleName': resolvedKey.name,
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
        case RuleLookupParametrized(:final message):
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

  /// Purely static `ClassElement` / `LibraryElement` eligibility check for Live
  /// Dart Mode (executes zero user Dart code).
  Future<Map<String, Object?>> checkLiveEligibility({
    required String filePath,
    String? grammarName,
    String? ruleName,
    String? parserName,
    String? factoryExpression,
    Map<String, String>? factories,
  }) async {
    final bundle = await workspace.resolveLibrary(filePath);
    final eligibility = LiveEligibilityChecker.check(
      bundle: bundle,
      workspace: workspace,
      grammarName: grammarName,
      ruleName: ruleName,
      parserName: parserName,
      factoryExpression: factoryExpression,
      factories: factories,
    );
    return eligibility.toJson();
  }

  /// Stops and removes all warm resident Live runners.
  Future<Map<String, Object?>> disposeLiveRunners() async {
    await livePool.disposeAll();
    return {'ok': true};
  }

  /// Generates an ephemeral `.dart_tool/petitparser_ide/debug_<hash>.dart`
  /// harness for native `Dart-Code` breakpoint debugging (`Debug in Dart`),
  /// reusing [LiveEligibilityChecker] and `petitparser.live.factories`.
  ///
  /// Requires [allowLive] == `true` (enforced alongside VS Code Workspace
  /// Trust and user opt-in on the client).
  Future<Map<String, Object?>> prepareDebugHarness({
    required String filePath,
    required String input,
    String? grammarName,
    String? ruleName,
    String? parserName,
    bool allowLive = false,
    String? factoryExpression,
    Map<String, String>? factories,
    bool optimized = false,
  }) async {
    if (!allowLive) {
      throw ArgumentError(
        'Debug in Dart is disabled. Pass allowLive: true in a trusted '
        'workspace to generate and execute a Dart debug harness.',
      );
    }
    final bundle = await workspace.resolveLibrary(filePath);
    final eligibility = LiveEligibilityChecker.check(
      bundle: bundle,
      workspace: workspace,
      grammarName: grammarName,
      ruleName: ruleName,
      parserName: parserName,
      factoryExpression: factoryExpression,
      factories: factories,
    );
    final prepared = _debugHarnessManager.prepare(
      eligibility: eligibility,
      input: input,
      grammarName: grammarName,
      ruleName: ruleName,
      optimized: optimized,
    );
    return prepared.toJson();
  }

  /// Deletes a generated debug harness script (after its debug session ends)
  /// or all tracked debug scripts when [scriptPath] is omitted.
  Future<Map<String, Object?>> cleanupDebugHarness({String? scriptPath}) async {
    final removed = _debugHarnessManager.cleanup(scriptPath: scriptPath);
    return {'ok': true, 'removed': removed};
  }

  /// Executes the fused single-pass runner in either safe **Static Mode**
  /// (default, zero arbitrary user Dart code execution) or opt-in **Live
  /// Mode** (requiring [allowLive] == `true` in a trusted workspace).
  Future<Map<String, Object?>> runParser({
    required String filePath,
    required String input,
    String? grammarName,
    String? ruleName,
    String? parserName,
    String mode = 'static',
    bool allowLive = false,
    String? factoryExpression,
    Map<String, String>? factories,
    bool optimized = false,
    bool? labeledOnly,
    int maxSteps = 100000,
    int maxTraceNodes = 4000,
    int maxProgressPoints = 360,
    int maxDebugSteps = 100000,
    Duration? timeout,
    CancellationToken? cancelToken,
  }) async {
    final effectiveMaxDebugSteps = maxDebugSteps < 0 ? 0 : maxDebugSteps;
    final normalizedMode = mode.toLowerCase();
    if (normalizedMode != 'static' && normalizedMode != 'live') {
      throw ArgumentError.value(
        mode,
        'mode',
        'Unsupported run mode "$mode". Expected "static" or "live".',
      );
    }
    final effectiveLabeledOnly = labeledOnly ?? (normalizedMode != 'live');

    if (normalizedMode == 'live') {
      if (!allowLive) {
        throw ArgumentError(
          'Live mode is disabled. Pass allowLive: true in a trusted '
          'workspace to execute project Dart code.',
        );
      }
      return _runLiveParser(
        filePath: filePath,
        input: input,
        grammarName: grammarName,
        ruleName: ruleName,
        parserName: parserName,
        factoryExpression: factoryExpression,
        factories: factories,
        optimized: optimized,
        labeledOnly: effectiveLabeledOnly,
        maxSteps: maxSteps,
        maxTraceNodes: maxTraceNodes,
        maxProgressPoints: maxProgressPoints,
        maxDebugSteps: effectiveMaxDebugSteps,
        timeout: timeout,
        cancelToken: cancelToken,
      );
    }

    final bundle = await workspace.resolveLibrary(filePath);
    final config = StaticRunConfig(
      maxSteps: maxSteps,
      labeledOnly: effectiveLabeledOnly,
      optimized: optimized,
      maxTraceNodes: maxTraceNodes,
      maxProgressPoints: maxProgressPoints,
      maxDebugSteps: effectiveMaxDebugSteps,
    );

    final StaticRunResult result;
    if (parserName != null ||
        (bundle.evaluation.grammars.isEmpty &&
            bundle.evaluation.standaloneParsers.isNotEmpty)) {
      final standalone = _selectStandalone(bundle, parserName);
      result = await workerPool.runStandalone(
        standalone: standalone,
        origins: bundle.evaluation.origins,
        input: input,
        config: config,
        timeout: timeout,
        cancelToken: cancelToken,
      );
    } else {
      final grammar = _selectGrammar(bundle, grammarName);
      // Validate parser lookup upfront so parametrized/missing errors are
      // surfaced cleanly with exact structured details.
      if (ruleName != null) {
        final lookup = bundle.ruleAnalyses[grammar]!.lookupByName(ruleName);
        if (lookup is RuleLookupParametrized) {
          throw ArgumentError.value(ruleName, 'ruleName', lookup.message);
        } else if (lookup is RuleLookupNotFound) {
          throw ArgumentError.value(ruleName, 'ruleName', lookup.message);
        }
      }
      result = await workerPool.runGrammar(
        grammar: grammar,
        input: input,
        ruleName: ruleName,
        config: config,
        timeout: timeout,
        cancelToken: cancelToken,
      );
    }

    return _serializeRunResult(result, bundle);
  }

  Future<Map<String, Object?>> _runLiveParser({
    required String filePath,
    required String input,
    String? grammarName,
    String? ruleName,
    String? parserName,
    String? factoryExpression,
    Map<String, String>? factories,
    required bool optimized,
    required bool labeledOnly,
    required int maxSteps,
    required int maxTraceNodes,
    required int maxProgressPoints,
    required int maxDebugSteps,
    Duration? timeout,
    CancellationToken? cancelToken,
  }) async {
    final bundle = await workspace.resolveLibrary(filePath);
    final eligibility = LiveEligibilityChecker.check(
      bundle: bundle,
      workspace: workspace,
      grammarName: grammarName,
      ruleName: ruleName,
      parserName: parserName,
      factoryExpression: factoryExpression,
      factories: factories,
    );
    if (!eligibility.eligible) {
      throw ArgumentError(
        eligibility.message ??
            'Target is not eligible for Live Mode (${eligibility.reasonKind}).',
      );
    }

    final output = await livePool.run(
      eligibility: eligibility,
      input: input,
      grammarName: grammarName,
      ruleName: eligibility.isGrammarTarget || eligibility.isImplicitClassTarget
          ? eligibility.resolvedRuleName
          : null,
      optimized: optimized,
      labeledOnly: labeledOnly,
      maxSteps: maxSteps,
      maxTraceNodes: maxTraceNodes,
      maxProgressPoints: maxProgressPoints,
      maxDebugSteps: maxDebugSteps,
      timeout: timeout,
      cancelToken: cancelToken,
    );

    final payload = Map<String, Object?>.from(output.payload);

    // Map parser rule names (or standalone declaration span) back to exact
    // Dart definition spans for clickable Trace / Diagnose / Profile /
    // Backtrack jump buttons and live editor debugger decorations.
    final ruleSpans = <String, Map<String, Object?>>{};
    Map<String, Object?>? fallbackSpan;
    final isClassGrammar =
        eligibility.isGrammarTarget || eligibility.isImplicitClassTarget;
    if (isClassGrammar && bundle.evaluation.grammars.isNotEmpty) {
      try {
        final grammar = _selectGrammar(bundle, grammarName);
        fallbackSpan = bundle.serializeSpan(grammar.declarationSpan);
        for (final ruleKey in grammar.rules.keys) {
          final span = grammar.origins.ruleDefinitions[ruleKey];
          if (span != null) {
            ruleSpans[ruleKey.name] = bundle.serializeSpan(span);
          }
        }
      } catch (_) {
        // Fall back without rule span enrichment if grammar wasn't matched.
      }
    } else if (!isClassGrammar &&
        bundle.evaluation.standaloneParsers.isNotEmpty) {
      try {
        final standalone = _selectStandalone(bundle, parserName);
        fallbackSpan = bundle.serializeSpan(standalone.origin);
      } catch (_) {
        // Ignore if custom factory doesn't match a static standalone parser.
      }
    }

    final debugSpans = _attachSpansToLivePayload(
      payload,
      ruleSpans,
      fallbackSpan: fallbackSpan,
    );
    payload['debugSpans'] = debugSpans;
    payload.putIfAbsent('debugSteps', () => const <Object?>[]);
    payload.putIfAbsent('debugLabels', () => const <String>[]);
    payload.putIfAbsent('debugStepsTruncated', () => false);

    // Render the identical theme-aware Progress SVG chart in Dart.
    final rawProgress = payload['progress'] as List<Object?>? ?? const [];
    final progressPoints = <RunProgressPoint>[
      for (final item in rawProgress)
        if (item is Map)
          RunProgressPoint(
            step: (item['step'] as num?)?.toInt() ?? 0,
            position: (item['position'] as num?)?.toInt() ?? 0,
            isSuccess: item['isSuccess'] == true,
            ruleLabel: item['ruleLabel'] as String? ?? '',
            depth: (item['depth'] as num?)?.toInt() ?? 0,
          ),
    ];
    final totalSteps = (payload['totalSteps'] as num?)?.toInt() ?? 0;
    final progressSvg = renderProgressSvg(
      progressPoints,
      inputLength: input.length,
      totalSteps: totalSteps,
    );

    payload['mode'] = 'live';
    payload['warmRunnerReused'] = output.warmRunnerReused;
    payload['hasUnsavedChanges'] = eligibility.hasUnsavedChanges;
    payload['unsavedFiles'] = eligibility.unsavedFiles;
    payload['progressSvg'] = progressSvg;
    return payload;
  }

  static List<Map<String, Object?>> _attachSpansToLivePayload(
    Map<String, Object?> payload,
    Map<String, Map<String, Object?>> ruleSpans, {
    Map<String, Object?>? fallbackSpan,
  }) {
    void enrichTraceList(Object? list) {
      if (list is! List) return;
      for (final item in list) {
        if (item is! Map) continue;
        final ruleName = item['ruleName'];
        if (ruleName is String && ruleSpans.containsKey(ruleName)) {
          item['originSpan'] = ruleSpans[ruleName];
        } else if (fallbackSpan != null) {
          item['originSpan'] = fallbackSpan;
        }
        enrichTraceList(item['children']);
      }
    }

    if (ruleSpans.isNotEmpty || fallbackSpan != null) {
      enrichTraceList(payload['trace']);
    }

    final profile = payload['profile'];
    if (profile is List && ruleSpans.isNotEmpty) {
      for (final item in profile) {
        if (item is Map) {
          final ruleName = item['ruleName'];
          if (ruleName is String && ruleSpans.containsKey(ruleName)) {
            item['originSpan'] = ruleSpans[ruleName];
          }
        }
      }
    }

    final backtrack = payload['backtrackHotspots'];
    if (backtrack is List && ruleSpans.isNotEmpty) {
      for (final item in backtrack) {
        if (item is Map) {
          final ruleName = item['ruleName'];
          if (ruleName is String && ruleSpans.containsKey(ruleName)) {
            item['originSpan'] = ruleSpans[ruleName];
          }
        }
      }
    }

    final diagnose = payload['diagnose'];
    if (diagnose is List && ruleSpans.isNotEmpty) {
      for (final item in diagnose) {
        if (item is Map) {
          final stack = item['ruleStack'];
          if (stack is List && stack.isNotEmpty) {
            final top = stack.last;
            if (top is String && ruleSpans.containsKey(top)) {
              item['originSpan'] = ruleSpans[top];
            }
          }
        }
      }
    }

    final fatals = payload['fatalErrors'];
    if (fatals is List && ruleSpans.isNotEmpty) {
      for (final item in fatals) {
        if (item is Map) {
          final owner = item['owningRule'];
          if (owner is String && ruleSpans.containsKey(owner)) {
            item['span'] = ruleSpans[owner];
          }
        }
      }
    }

    // Deduplicate spans referenced by debugSteps into compact debugSpans table.
    final debugSpans = <Map<String, Object?>>[];
    final spanKeyToId = <String, int>{};
    int internSpan(Map<String, Object?> serialized) {
      final key =
          '${serialized['filePath']}|${serialized['offset']}|${serialized['length']}';
      return spanKeyToId.putIfAbsent(key, () {
        final id = debugSpans.length;
        debugSpans.add(serialized);
        return id;
      });
    }

    final debugSteps = payload['debugSteps'];
    final rawLabels = payload['debugLabels'];
    final labels = rawLabels is List ? rawLabels : const <Object?>[];
    String? labelAt(Object? id) {
      if (id is int && id >= 0 && id < labels.length) {
        final value = labels[id];
        if (value is String) return value;
      }
      return null;
    }

    if (debugSteps is List) {
      for (final item in debugSteps) {
        if (item is! Map) continue;
        Map<String, Object?>? resolved;
        final ruleName = labelAt(item['ruleNameId']);
        if (ruleName != null && ruleSpans.containsKey(ruleName)) {
          resolved = ruleSpans[ruleName];
        } else if (item['isRule'] == true) {
          final selfLabel = labelAt(item['labelId']);
          if (selfLabel != null && ruleSpans.containsKey(selfLabel)) {
            resolved = ruleSpans[selfLabel];
          }
        }
        if (resolved == null) {
          var parentIdx = item['parentIndex'];
          while (parentIdx is int &&
              parentIdx >= 0 &&
              parentIdx < debugSteps.length) {
            final parent = debugSteps[parentIdx];
            if (parent is! Map) break;
            final parentLabel = labelAt(parent['labelId']);
            if (parentLabel != null && ruleSpans.containsKey(parentLabel)) {
              resolved = ruleSpans[parentLabel];
              break;
            }
            final next = parent['parentIndex'];
            if (next is! int || next >= parentIdx) break;
            parentIdx = next;
          }
        }
        resolved ??= fallbackSpan;
        if (resolved != null) {
          item['spanId'] = internSpan(resolved);
        }
      }
    }

    return debugSpans;
  }

  /// Fast CodeLens metadata for [filePath]: grammars, mixins, individual
  /// parsers with lightweight nullability/cycle/parametrized/warning badges,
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
      if (!grammar.isImplicit && grammar.filePath == normalizedPath) {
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
          'kind': 'parser',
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
      for (final entry in grammar.parametrizedRules.entries) {
        final defSpan = grammar.origins.ruleDefinitions[entry.key];
        if (defSpan == null || defSpan.filePath != normalizedPath) continue;
        final callSiteCount = analysis.callSitesOf(entry.key).length;
        lenses.add({
          'kind': 'parametrizedParser',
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

  /// Disposes workspace analysis contexts, worker isolates, warm Live
  /// runners, and ephemeral debug harnesses.
  Future<void> dispose() async {
    _debugHarnessManager.dispose();
    await livePool.dispose();
    await workerPool.dispose();
    await workspace.dispose();
  }

  static Map<String, Object?> _serializeStandaloneParser(
    EvaluatedStandaloneParser s,
    ResolvedGrammarBundle bundle,
  ) {
    var nodeCount = 0;
    var hasOpaque = false;
    for (final node in allParser(s.parser)) {
      nodeCount++;
      if (node is OpaqueParser) hasOpaque = true;
    }
    return {
      'name': s.name,
      'kind': s.kind.name,
      if (s.enclosingName != null) 'enclosingName': s.enclosingName,
      'filePath': s.filePath,
      'span': bundle.serializeSpan(s.origin),
      'nodeCount': nodeCount,
      'hasOpaque': hasOpaque,
      'skippedActionKinds': s.skippedActionKinds.toList()..sort(),
    };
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
      'isImplicit': grammar.isImplicit,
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
      'parametrizedParsers': [
        for (final entry in grammar.parametrizedRules.entries)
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

  Map<String, Object?> _serializeRunResult(
    StaticRunResult r,
    ResolvedGrammarBundle bundle,
  ) {
    Map<String, Object?> serializeTrace(RunTraceNode node) => {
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
      'mode': 'static',
      'targetLabel': r.targetLabel,
      'inputLength': r.inputLength,
      'isSuccess': r.isSuccess,
      'isFullMatch': r.isFullMatch,
      'matchedPosition': r.matchedPosition,
      'trailingLength': r.trailingLength,
      if (r.valuePreview != null) 'valuePreview': r.valuePreview,
      if (r.valueType != null) 'valueType': r.valueType,
      if (r.valueTree != null) 'valueTree': r.valueTree,
      if (r.failureMessage != null) 'failureMessage': r.failureMessage,
      if (r.failurePosition != null) 'failurePosition': r.failurePosition,
      if (r.failureLine != null) 'failureLine': r.failureLine,
      if (r.failureColumn != null) 'failureColumn': r.failureColumn,
      'abortedByStepBudget': r.abortedByStepBudget,
      'totalSteps': r.totalSteps,
      'optimized': r.optimized,
      'labeledOnly': r.labeledOnly,
      'hasLabeledParsers': r.hasLabeledParsers,
      'hasOpaque': r.hasOpaque,
      'skippedActionKinds': r.skippedActionKinds.toList()..sort(),
      if (r.staticLimitations.isNotEmpty)
        'staticLimitations': [
          for (final lim in r.staticLimitations)
            {
              'kind': lim.kind,
              'label': lim.label,
              'count': lim.count,
              if (lim.span != null) 'span': bundle.serializeSpan(lim.span!),
            },
        ],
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
            'depth': pt.depth,
          },
      ],
      'progressSvg': r.progressSvg,
      ..._serializeDebugSteps(r.debugSteps, r.debugStepsTruncated, bundle),
    };
  }

  static Map<String, Object?> _serializeDebugSteps(
    List<RunDebugStep> steps,
    bool truncated,
    ResolvedGrammarBundle bundle,
  ) {
    final debugSpans = <Map<String, Object?>>[];
    final spanIds = <AstSpan, int>{};
    int intern(AstSpan span) => spanIds.putIfAbsent(span, () {
      final id = debugSpans.length;
      debugSpans.add(bundle.serializeSpan(span));
      return id;
    });

    final debugLabels = <String>[];
    final labelIds = <String, int>{};
    int internLabel(String text) => labelIds.putIfAbsent(text, () {
      final id = debugLabels.length;
      debugLabels.add(text);
      return id;
    });

    final serializedSteps = <Map<String, Object?>>[
      for (final s in steps)
        {
          'index': s.index,
          'step': s.step,
          if (s.traceId != null) 'traceId': s.traceId,
          'phase': s.phase.name,
          'labelId': internLabel(s.label),
          if (s.ruleKey != null) 'ruleNameId': internLabel(s.ruleKey!.name),
          'isRule': s.isRule,
          'startPosition': s.startPosition,
          'endPosition': s.endPosition,
          'position': s.position,
          'outcome': s.outcome.name,
          if (s.parentIndex != null) 'parentIndex': s.parentIndex,
          'visitCount': s.visitCount,
          if (s.durationMicros != null) 'durationMicros': s.durationMicros,
          if (s.valuePreview != null) 'valuePreview': s.valuePreview,
          if (s.failureMessage != null) 'failureMessage': s.failureMessage,
          if (s.originSpan != null) 'spanId': intern(s.originSpan!),
        },
    ];

    return {
      'debugSteps': serializedSteps,
      'debugLabels': debugLabels,
      'debugStepsTruncated': truncated,
      'debugSpans': debugSpans,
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

  /// Imports one or more external grammar sources into a [GrammarModel] and
  /// optionally exports Dart 3 code and static graph diagnostics.
  ///
  /// Runs inside [workerPool] so large grammars never block the IDE server
  /// isolate. File/parse errors are returned as structured `{ok: false,
  /// diagnostics: [...]}` responses rather than thrown exceptions.
  Future<Map<String, Object?>> importGrammar({
    String? format,
    List<String> filePaths = const [],
    List<Map<String, String>> sources = const [],
    List<String> searchPaths = const [],
    String? className,
    String? startRule,
    String triviaStrategy = 'trim',
    String namingConvention = 'camel',
    bool eliminateLeftRecursion = true,
    bool includeDartCode = true,
    bool includeModelJson = false,
    bool emitEndOnStart = true,
    bool runStaticAnalysis = false,
    Duration? timeout,
    CancellationToken? cancelToken,
  }) {
    if (filePaths.isEmpty && sources.isEmpty) {
      throw ArgumentError(
        'Provide at least one entry in "filePaths" or "sources".',
      );
    }
    final parsedFormat = _parseGrammarFormat(format);
    final parsedTrivia = _parseTriviaStrategy(triviaStrategy);
    final parsedNaming = _parseDartNaming(namingConvention);
    // Copy plain sendable data so the isolate closure never captures `this`.
    final pathList = List<String>.of(filePaths);
    final inlineSources = sources
        .map(
          (s) =>
              (content: s['content'] ?? '', name: s['name'], path: s['path']),
        )
        .toList(growable: false);
    final searchDirList = List<String>.of(searchPaths);

    return workerPool.execute<Map<String, Object?>>(
      () => _runImportGrammarJob(
        format: parsedFormat,
        filePaths: pathList,
        inlineSources: inlineSources,
        searchPaths: searchDirList,
        className: className,
        startRule: startRule,
        triviaStrategy: parsedTrivia,
        namingConvention: parsedNaming,
        eliminateLeftRecursion: eliminateLeftRecursion,
        includeDartCode: includeDartCode,
        includeModelJson: includeModelJson,
        emitEndOnStart: emitEndOnStart,
        runStaticAnalysis: runStaticAnalysis,
      ),
      timeout: timeout,
      cancelToken: cancelToken,
    );
  }

  static grammar.GrammarFormat? _parseGrammarFormat(String? raw) {
    if (raw == null || raw.isEmpty || raw.toLowerCase() == 'auto') return null;
    return switch (raw.toLowerCase()) {
      'antlr' || 'antlr4' || 'g4' => grammar.GrammarFormat.antlr,
      'abnf' => grammar.GrammarFormat.abnf,
      'yacc' || 'bison' => grammar.GrammarFormat.yacc,
      'tree-sitter' || 'treesitter' => grammar.GrammarFormat.treeSitter,
      'tree-sitter-json' ||
      'treesitterjson' => grammar.GrammarFormat.treeSitterJson,
      _ => throw ArgumentError.value(
        raw,
        'format',
        'Unsupported grammar format "$raw".',
      ),
    };
  }

  static grammar.TriviaStrategy _parseTriviaStrategy(String raw) =>
      switch (raw.toLowerCase()) {
        'trim' => grammar.TriviaStrategy.trim,
        'preserve' => grammar.TriviaStrategy.preserve,
        _ => throw ArgumentError.value(
          raw,
          'triviaStrategy',
          'Expected "trim" or "preserve".',
        ),
      };

  static grammar.DartNamingConvention _parseDartNaming(String raw) =>
      switch (raw.toLowerCase()) {
        'camel' ||
        'lowercamelcase' => grammar.DartNamingConvention.lowerCamelCase,
        'preserve' => grammar.DartNamingConvention.preserve,
        _ => throw ArgumentError.value(
          raw,
          'namingConvention',
          'Expected "camel" or "preserve".',
        ),
      };

  static Map<String, Object?> _runImportGrammarJob({
    required grammar.GrammarFormat? format,
    required List<String> filePaths,
    required List<({String content, String? name, String? path})> inlineSources,
    required List<String> searchPaths,
    required String? className,
    required String? startRule,
    required grammar.TriviaStrategy triviaStrategy,
    required grammar.DartNamingConvention namingConvention,
    required bool eliminateLeftRecursion,
    required bool includeDartCode,
    required bool includeModelJson,
    required bool emitEndOnStart,
    required bool runStaticAnalysis,
  }) {
    final allSources = <grammar.GrammarImportSource>[];
    final resolvedFiles = <String>[];
    if (filePaths.isNotEmpty) {
      final loaded = loadGrammarSourcesFromPaths(filePaths);
      if (loaded.errors.isNotEmpty) {
        return {
          'ok': false,
          'format': format?.name ?? 'unknown',
          'grammarName': '',
          'className': '',
          'startRule': '',
          'ruleCount': 0,
          'resolvedFiles': resolvedFiles,
          'diagnostics': loaded.errors.map((d) => d.toJson()).toList(),
        };
      }
      allSources.addAll(loaded.sources);
      for (final s in loaded.sources) {
        if (s.path != null) resolvedFiles.add(s.path!);
      }
    }
    for (final s in inlineSources) {
      allSources.add(
        grammar.GrammarImportSource(
          content: s.content,
          name: s.name,
          path: s.path,
        ),
      );
      if (s.path != null) resolvedFiles.add(s.path!);
    }

    final detectedFormat = format ?? grammar.detectGrammarFormat(allSources);
    if (detectedFormat == null) {
      return {
        'ok': false,
        'format': 'unknown',
        'grammarName': '',
        'className': '',
        'startRule': '',
        'ruleCount': 0,
        'resolvedFiles': resolvedFiles,
        'diagnostics': [
          const grammar.GrammarDiagnostic(
            severity: grammar.GrammarDiagnosticSeverity.error,
            message:
                'Unable to detect grammar format. Specify format explicitly.',
          ).toJson(),
        ],
      };
    }

    try {
      final baseResolver = createFileSystemGrammarSourceResolver(
        searchDirs: searchPaths,
      );
      grammar.GrammarImportSource? trackedResolver(
        String name, {
        String? fromPath,
      }) {
        final found = baseResolver(name, fromPath: fromPath);
        if (found?.path != null && !resolvedFiles.contains(found!.path)) {
          resolvedFiles.add(found.path!);
        }
        return found;
      }

      final model = grammar.importGrammar(
        allSources,
        format: detectedFormat,
        resolver: trackedResolver,
        options: grammar.GrammarImportOptions(
          startRule: startRule,
          triviaStrategy: triviaStrategy,
          eliminateLeftRecursion: eliminateLeftRecursion,
        ),
      );
      final effectiveClassName = toUpperCamelClassName(
        className ?? '${model.name}GrammarDefinition',
      );
      final dartCode = includeDartCode
          ? grammar.exportDartGrammar(
              model,
              options: grammar.DartExportOptions(
                className: effectiveClassName,
                naming: namingConvention,
                emitEndOnStart: emitEndOnStart,
              ),
            )
          : null;

      List<Map<String, Object?>>? staticAnalysis;
      if (runStaticAnalysis) {
        final compiled = grammar.compileGrammar(model);
        final evaluated = compileGrammarToEvaluatedGrammar(compiled);
        final issues = GraphCorrectnessLinter.lint(evaluated);
        staticAnalysis = issues
            .map(
              (issue) => <String, Object?>{
                'code': issue.kind.ruleName,
                'severity': issue.kind.tier.name,
                'message': issue.message,
              },
            )
            .toList(growable: false);
      }

      final hasErrors = model.diagnostics.any(
        (d) => d.severity == grammar.GrammarDiagnosticSeverity.error,
      );
      return {
        'ok': !hasErrors,
        'format': detectedFormat.name,
        'grammarName': model.name,
        'className': effectiveClassName,
        'startRule': model.startRule,
        'ruleCount': model.rules.length,
        'resolvedFiles': resolvedFiles,
        'diagnostics': model.diagnostics
            .map((d) => d.toJson())
            .toList(growable: false),
        'dartCode': ?dartCode,
        if (includeModelJson) 'modelJson': model.toJson(),
        'staticAnalysis': ?staticAnalysis,
      };
    } on FormatException catch (e) {
      return {
        'ok': false,
        'format': detectedFormat.name,
        'grammarName': '',
        'className': '',
        'startRule': '',
        'ruleCount': 0,
        'resolvedFiles': resolvedFiles,
        'diagnostics': [
          grammar.GrammarDiagnostic(
            severity: grammar.GrammarDiagnosticSeverity.error,
            message: e.message,
          ).toJson(),
        ],
      };
    } on FileSystemException catch (e) {
      return {
        'ok': false,
        'format': detectedFormat.name,
        'grammarName': '',
        'className': '',
        'startRule': '',
        'ruleCount': 0,
        'resolvedFiles': resolvedFiles,
        'diagnostics': [
          grammar.GrammarDiagnostic(
            severity: grammar.GrammarDiagnosticSeverity.error,
            message: e.message,
          ).toJson(),
        ],
      };
    } on UnsupportedError catch (e) {
      return {
        'ok': false,
        'format': detectedFormat.name,
        'grammarName': '',
        'className': '',
        'startRule': '',
        'ruleCount': 0,
        'resolvedFiles': resolvedFiles,
        'diagnostics': [
          grammar.GrammarDiagnostic(
            severity: grammar.GrammarDiagnosticSeverity.error,
            message: e.message ?? 'Unsupported grammar format.',
          ).toJson(),
        ],
      };
    }
  }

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
