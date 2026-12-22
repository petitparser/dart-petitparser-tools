import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/source/line_info.dart';
import 'package:path/path.dart' as p;
import 'package:petitparser/petitparser.dart';
import 'package:petitparser/reflection.dart';
import 'package:petitparser_static_analysis/petitparser_static_analysis.dart';
import 'package:yaml/yaml.dart';

import 'live_dart_debug_harness.dart';
import 'live_dart_eligibility.dart';
import 'live_dart_runner.dart';
import 'worker_isolate.dart';
import 'workspace_manager.dart';

/// Shared analysis, parser discovery, visualization, optimizer diff, sample
/// generation, unit-test emission, and Static Mode Playground service layer
/// used by **both** [PetitParserRpcServer] (VS Code / IDE JSON-RPC) and
/// [PetitParserMcpServer] (AI agent MCP tools).
final class PetitParserIdeService {
  /// Monotonic JSON-RPC protocol version advertised in `petitparser/ping` so
  /// TypeScript clients can verify wire compatibility with cached or external
  /// IDE server snapshots.
  static const int protocolVersion = 2;

  /// Capability tokens advertised in `petitparser/ping`.
  static const List<String> capabilities = [
    'discoverParsers',
    'inspectGrammar',
    'ruleSets',
    'railroadSvg',
    'dependencyGraph',
    'optimizerDiff',
    'runPlayground',
    'generateSamples',
    'emitSampleTest',
    'checkLiveDartEligibility',
    'liveDartMode',
    'timeTravelDebugger',
    'prepareDebugHarness',
    'codeLens',
    'diagnostics',
  ];

  PetitParserIdeService({
    WorkspaceAnalysisManager? workspace,
    CancelableWorkerPool? workerPool,
    LiveDartRunnerPool? liveDartPool,
    LiveDartDebugHarnessManager? debugHarnessManager,
  }) : workspace = workspace ?? WorkspaceAnalysisManager(),
       workerPool = workerPool ?? CancelableWorkerPool(),
       liveDartPool = liveDartPool ?? LiveDartRunnerPool(),
       debugHarnessManager =
           debugHarnessManager ?? LiveDartDebugHarnessManager();

  final WorkspaceAnalysisManager workspace;
  final CancelableWorkerPool workerPool;
  final LiveDartRunnerPool liveDartPool;
  final LiveDartDebugHarnessManager debugHarnessManager;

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

  /// Purely static `ClassElement` / `LibraryElement` eligibility check for Live
  /// Dart Mode (executes zero user Dart code).
  Future<Map<String, Object?>> checkLiveDartEligibility({
    required String filePath,
    String? grammarName,
    String? ruleName,
    String? parserName,
    String? factoryExpression,
    Map<String, String>? factories,
  }) async {
    final bundle = await workspace.resolveLibrary(filePath);
    final eligibility = LiveDartEligibilityChecker.check(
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

  /// Stops and removes all warm resident Live Dart runners.
  Future<Map<String, Object?>> disposeLiveDartRunners() async {
    await liveDartPool.disposeAll();
    return {'ok': true};
  }

  /// Generates an ephemeral `.dart_tool/petitparser_ide/debug_<hash>.dart`
  /// harness for native `Dart-Code` breakpoint debugging (`Debug in Dart`),
  /// reusing [LiveDartEligibilityChecker] and `petitparser.liveDart.factories`.
  ///
  /// Requires [allowLiveDart] == `true` (enforced alongside VS Code Workspace
  /// Trust and user opt-in on the client).
  Future<Map<String, Object?>> prepareDebugHarness({
    required String filePath,
    required String input,
    String? grammarName,
    String? ruleName,
    String? parserName,
    bool allowLiveDart = false,
    String? factoryExpression,
    Map<String, String>? factories,
    bool optimized = false,
  }) async {
    if (!allowLiveDart) {
      throw ArgumentError(
        'Debug in Dart is disabled. Pass allowLiveDart: true in a trusted '
        'workspace to generate and execute a Dart debug harness.',
      );
    }
    final bundle = await workspace.resolveLibrary(filePath);
    final eligibility = LiveDartEligibilityChecker.check(
      bundle: bundle,
      workspace: workspace,
      grammarName: grammarName,
      ruleName: ruleName,
      parserName: parserName,
      factoryExpression: factoryExpression,
      factories: factories,
    );
    final prepared = debugHarnessManager.prepare(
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
    final removed = debugHarnessManager.cleanup(scriptPath: scriptPath);
    return {'ok': true, 'removed': removed};
  }

  /// Executes the fused single-pass Playground in either safe **Static Mode**
  /// (default, zero arbitrary user Dart code execution) or opt-in **Live Dart
  /// Mode** (requiring [allowLiveDart] == `true` in a trusted workspace).
  Future<Map<String, Object?>> runPlayground({
    required String filePath,
    required String input,
    String? grammarName,
    String? ruleName,
    String? parserName,
    String mode = 'static',
    bool allowLiveDart = false,
    String? factoryExpression,
    Map<String, String>? factories,
    bool optimized = false,
    bool labeledOnly = true,
    int maxSteps = 100000,
    int maxTraceNodes = 4000,
    int maxProgressPoints = 360,
    int maxDebugSteps = 20000,
    Duration? timeout,
    CancellationToken? cancelToken,
  }) async {
    final effectiveMaxDebugSteps = maxDebugSteps < 0 ? 0 : maxDebugSteps;
    final normalizedMode = mode.toLowerCase();
    if (normalizedMode != 'static' && normalizedMode != 'live') {
      throw ArgumentError.value(
        mode,
        'mode',
        'Unsupported playground mode "$mode". Expected "static" or "live".',
      );
    }

    if (normalizedMode == 'live') {
      if (!allowLiveDart) {
        throw ArgumentError(
          'Live Dart Mode is disabled. Pass allowLiveDart: true in a trusted '
          'workspace to execute project Dart code.',
        );
      }
      return _runLiveDartPlayground(
        filePath: filePath,
        input: input,
        grammarName: grammarName,
        ruleName: ruleName,
        parserName: parserName,
        factoryExpression: factoryExpression,
        factories: factories,
        optimized: optimized,
        labeledOnly: labeledOnly,
        maxSteps: maxSteps,
        maxTraceNodes: maxTraceNodes,
        maxProgressPoints: maxProgressPoints,
        maxDebugSteps: effectiveMaxDebugSteps,
        timeout: timeout,
        cancelToken: cancelToken,
      );
    }

    final bundle = await workspace.resolveLibrary(filePath);
    final config = StaticPlaygroundConfig(
      maxSteps: maxSteps,
      labeledOnly: labeledOnly,
      optimized: optimized,
      maxTraceNodes: maxTraceNodes,
      maxProgressPoints: maxProgressPoints,
      maxDebugSteps: effectiveMaxDebugSteps,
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

  Future<Map<String, Object?>> _runLiveDartPlayground({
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
    final eligibility = LiveDartEligibilityChecker.check(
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
            'Target is not eligible for Live Dart Mode (${eligibility.reasonKind}).',
      );
    }

    final output = await liveDartPool.run(
      eligibility: eligibility,
      input: input,
      grammarName: grammarName,
      ruleName: eligibility.isGrammarTarget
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

    // Map production rule names (or standalone declaration span) back to exact
    // Dart definition spans for clickable Trace / Diagnose / Profile /
    // Backtrack jump buttons and live editor debugger decorations.
    final ruleSpans = <String, Map<String, Object?>>{};
    Map<String, Object?>? fallbackSpan;
    if (eligibility.isGrammarTarget && bundle.evaluation.grammars.isNotEmpty) {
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
    } else if (!eligibility.isGrammarTarget &&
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
    payload.putIfAbsent('debugStepsTruncated', () => false);

    // Render the identical theme-aware Progress SVG chart in Dart.
    final rawProgress = payload['progress'] as List<Object?>? ?? const [];
    final progressPoints = <PlaygroundProgressPoint>[
      for (final item in rawProgress)
        if (item is Map)
          PlaygroundProgressPoint(
            step: (item['step'] as num?)?.toInt() ?? 0,
            position: (item['position'] as num?)?.toInt() ?? 0,
            isSuccess: item['isSuccess'] == true,
            ruleLabel: item['ruleLabel'] as String? ?? '',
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
    if (debugSteps is List) {
      for (final item in debugSteps) {
        if (item is! Map) continue;
        Map<String, Object?>? resolved;
        final ruleName = item['ruleName'];
        if (ruleName is String && ruleSpans.containsKey(ruleName)) {
          resolved = ruleSpans[ruleName];
        } else {
          final stack = item['ruleStack'];
          if (stack is List && stack.isNotEmpty) {
            final top = stack.last;
            if (top is String && ruleSpans.containsKey(top)) {
              resolved = ruleSpans[top];
            }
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

  /// Synthesizes verified sample input strings using min-depth DP directly over
  /// the evaluated parser graph inside the cancelable worker isolate.
  Future<Map<String, Object?>> generateSamples({
    required String filePath,
    String? grammarName,
    String? ruleName,
    String? parserName,
    int count = 5,
    int seed = 42,
    int maxDepth = 6,
    int maxRepeat = 4,
    int maxLookaheadRetries = 16,
    int maxVerificationSteps = 50000,
    Duration? timeout,
    CancellationToken? cancelToken,
  }) async {
    final bundle = await workspace.resolveLibrary(filePath);
    final config = SampleGenerationConfig(
      count: count.clamp(0, 50),
      seed: seed,
      maxDepth: maxDepth.clamp(1, 20),
      maxRepeat: maxRepeat.clamp(0, 20),
      maxLookaheadRetries: maxLookaheadRetries.clamp(1, 64),
      maxVerificationSteps: maxVerificationSteps.clamp(100, 200000),
    );

    final SampleGenerationResult result;
    final String targetKind;
    String? resolvedGrammarName;
    String? resolvedRuleName;
    String? resolvedParserName;

    if (parserName != null ||
        (grammarName == null &&
            ruleName == null &&
            bundle.evaluation.grammars.isEmpty &&
            bundle.evaluation.standaloneParsers.isNotEmpty)) {
      final standalone = _selectStandalone(bundle, parserName);
      targetKind = 'standalone';
      resolvedParserName = standalone.enclosingName != null
          ? '${standalone.enclosingName}.${standalone.name}'
          : standalone.name;
      result = await workerPool.runStandaloneSampleGeneration(
        standalone: standalone,
        config: config,
        timeout: timeout,
        cancelToken: cancelToken,
      );
    } else {
      final grammar = _selectGrammar(bundle, grammarName);
      resolvedGrammarName = grammar.name;
      if (ruleName != null) {
        final lookup = bundle.ruleAnalyses[grammar]!.lookupByName(ruleName);
        if (lookup is RuleLookupParameterized) {
          throw ArgumentError.value(ruleName, 'ruleName', lookup.message);
        } else if (lookup is RuleLookupNotFound) {
          throw ArgumentError.value(ruleName, 'ruleName', lookup.message);
        }
        targetKind = 'rule';
        resolvedRuleName = ruleName;
      } else {
        targetKind = 'grammar';
        resolvedRuleName = grammar.startRuleKey?.name;
      }
      result = await workerPool.runGrammarSampleGeneration(
        grammar: grammar,
        ruleName: ruleName,
        config: config,
        timeout: timeout,
        cancelToken: cancelToken,
      );
    }

    return {
      'targetKind': targetKind,
      'targetLabel': result.targetLabel,
      'grammarName': ?resolvedGrammarName,
      'ruleName': ?resolvedRuleName,
      'parserName': ?resolvedParserName,
      'hasOpaque': result.hasOpaque,
      'skippedActionKinds': result.skippedActionKinds.toList()..sort(),
      'uninhabited': result.uninhabited,
      if (result.reason != null) 'reason': result.reason,
      'samples': [
        for (final s in result.samples)
          {
            'text': s.text,
            'verified': s.verified,
            'seed': s.seed,
            'attempts': s.attempts,
            'length': s.length,
          },
      ],
    };
  }

  /// Emits a Dart unit test (`package:checks` or `package:test` auto-detected
  /// from `pubspec.yaml`) for a Playground sample input, along with surgical
  /// append edits if the destination test file already exists.
  Future<Map<String, Object?>> emitSampleTest({
    required String filePath,
    required String input,
    required bool expectedSuccess,
    String? grammarName,
    String? ruleName,
    String? parserName,
    bool isFullMatch = true,
    int? matchedPosition,
    int? failurePosition,
    String? failureMessage,
    String? testName,
    String assertionStyle = 'auto',
    String? targetTestFilePath,
    String? existingTestFileContent,
  }) async {
    final normalizedPath = p.normalize(p.absolute(filePath));
    final bundle = await workspace.resolveLibrary(normalizedPath);

    final pkgRoot = _findNearestPackageRoot(normalizedPath, bundle.contextRoot);
    final pubspecFile = File(p.join(pkgRoot, 'pubspec.yaml'));
    final pubspecContent = pubspecFile.existsSync()
        ? pubspecFile.readAsStringSync()
        : null;
    final packageName = _readPackageName(pubspecContent);

    final style = switch (assertionStyle.toLowerCase()) {
      'checks' => AssertionStyle.checks,
      'test' => AssertionStyle.test,
      'auto' => UnitTestEmitter.detectAssertionStyleFromPubspec(pubspecContent),
      _ => throw ArgumentError.value(
        assertionStyle,
        'assertionStyle',
        'Unsupported assertionStyle "$assertionStyle". Expected auto, checks, or test.',
      ),
    };

    final suggestedTestFilePath = _suggestTestFilePath(
      libraryPath: bundle.libraryPath,
      packageRoot: pkgRoot,
    );
    final effectiveTestFilePath = targetTestFilePath != null
        ? p.normalize(p.absolute(targetTestFilePath))
        : suggestedTestFilePath;

    final importUri = _computeImportUri(
      libraryPath: bundle.libraryPath,
      packageRoot: pkgRoot,
      packageName: packageName,
      testFilePath: effectiveTestFilePath,
    );

    final UnitTestTargetKind targetKind;
    String? resolvedGrammarName;
    String? resolvedRuleName;
    String? resolvedParserName;
    String? enclosingName;
    var isStaticMember = true;

    final isExternalLibrary =
        p.normalize(p.absolute(effectiveTestFilePath)) !=
        p.normalize(p.absolute(bundle.libraryPath));

    if (parserName != null ||
        (grammarName == null &&
            ruleName == null &&
            bundle.evaluation.grammars.isEmpty &&
            bundle.evaluation.standaloneParsers.isNotEmpty)) {
      final standalone = _selectStandalone(bundle, parserName);
      final classified = _classifyStandaloneForTest(
        bundle,
        standalone,
        isExternalLibrary: isExternalLibrary,
      );
      resolvedParserName = standalone.name;
      enclosingName = standalone.enclosingName;
      isStaticMember = classified.isStatic;
      targetKind = classified.targetKind;
    } else {
      final grammar = _selectGrammar(bundle, grammarName);
      if (grammar.isMixin || grammar.isAbstract) {
        throw ArgumentError(
          "Cannot directly instantiate ${grammar.isMixin ? 'mixin' : 'abstract class'} "
          "'${grammar.name}' in a unit test. Select a concrete GrammarDefinition subclass.",
        );
      }
      if (isExternalLibrary && grammar.name.startsWith('_')) {
        throw ArgumentError(
          "Cannot import library-private grammar '${grammar.name}' into "
          'an external unit test file.',
        );
      }
      resolvedGrammarName = grammar.name;
      if (ruleName != null && ruleName != grammar.startRuleKey?.name) {
        final lookup = bundle.ruleAnalyses[grammar]!.lookupByName(ruleName);
        if (lookup is RuleLookupParameterized) {
          throw ArgumentError.value(ruleName, 'ruleName', lookup.message);
        } else if (lookup is RuleLookupNotFound) {
          throw ArgumentError.value(ruleName, 'ruleName', lookup.message);
        }
        if (isExternalLibrary && ruleName.startsWith('_')) {
          throw ArgumentError(
            "Cannot invoke library-private production '$ruleName' on "
            "'${grammar.name}' from an external unit test file.",
          );
        }
        targetKind = UnitTestTargetKind.grammarRule;
        resolvedRuleName = ruleName;
      } else {
        targetKind = UnitTestTargetKind.grammarStart;
        resolvedRuleName = grammar.startRuleKey?.name;
      }
    }

    final existingFile = File(effectiveTestFilePath);
    final overlayContent = workspace.getOverlayContent(effectiveTestFilePath);
    final existingContent =
        existingTestFileContent ??
        overlayContent ??
        (existingFile.existsSync() ? existingFile.readAsStringSync() : null);
    final targetFileExists = existingContent != null;

    final emitted = UnitTestEmitter.emit(
      UnitTestSpec(
        targetKind: targetKind,
        grammarName: resolvedGrammarName,
        ruleName: resolvedRuleName,
        parserName: resolvedParserName,
        enclosingName: enclosingName,
        isStaticMember: isStaticMember,
        input: input,
        expectedSuccess: expectedSuccess,
        isFullMatch: isFullMatch,
        matchedPosition: matchedPosition,
        failurePosition: failurePosition,
        failureMessage: failureMessage,
        testName: testName,
        importUri: importUri,
        assertionStyle: style,
      ),
      existingFileContent: existingContent,
    );

    final existingLineInfo = existingContent == null
        ? null
        : LineInfo.fromContent(existingContent);

    return {
      'assertionStyle': emitted.assertionStyle.name,
      'suggestedTestFilePath': suggestedTestFilePath,
      'targetTestFilePath': effectiveTestFilePath,
      'targetFileExists': targetFileExists,
      'importUri': importUri,
      'groupName': emitted.groupName,
      'testName': emitted.testName,
      'testCode': emitted.testBlock,
      'fullFileContent': emitted.fullFileContent,
      'missingImports': emitted.missingImports,
      'appendEdits': [
        for (final edit in emitted.appendEdits)
          () {
            final loc = existingLineInfo?.getLocation(edit.offset);
            return {
              'offset': edit.offset,
              'length': edit.length,
              'newText': edit.newText,
              if (loc != null) 'line': loc.lineNumber,
              if (loc != null) 'column': loc.columnNumber,
            };
          }(),
      ],
    };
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

  /// Disposes workspace analysis contexts, worker isolates, warm Live Dart
  /// runners, and ephemeral debug harnesses.
  Future<void> dispose() async {
    debugHarnessManager.dispose();
    await liveDartPool.dispose();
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
      'mode': 'static',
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
      ..._serializeDebugSteps(r.debugSteps, r.debugStepsTruncated, bundle),
    };
  }

  static Map<String, Object?> _serializeDebugSteps(
    List<PlaygroundDebugStep> steps,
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

    final serializedSteps = <Map<String, Object?>>[
      for (final s in steps)
        {
          'index': s.index,
          'step': s.step,
          if (s.traceId != null) 'traceId': s.traceId,
          'phase': s.phase.name,
          'label': s.label,
          if (s.ruleKey != null) 'ruleName': s.ruleKey!.name,
          'isRule': s.isRule,
          'startPosition': s.startPosition,
          'endPosition': s.endPosition,
          'position': s.position,
          'outcome': s.outcome.name,
          'ruleStack': s.ruleStack,
          'visitCount': s.visitCount,
          if (s.durationMicros != null) 'durationMicros': s.durationMicros,
          if (s.valuePreview != null) 'valuePreview': s.valuePreview,
          if (s.failureMessage != null) 'failureMessage': s.failureMessage,
          if (s.originSpan != null) 'spanId': intern(s.originSpan!),
        },
    ];

    return {
      'debugSteps': serializedSteps,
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

  static String _findNearestPackageRoot(String filePath, String fallbackRoot) {
    var current = p.dirname(p.normalize(p.absolute(filePath)));
    final limit = p.normalize(p.absolute(fallbackRoot));
    while (true) {
      if (File(p.join(current, 'pubspec.yaml')).existsSync()) {
        return current;
      }
      if (current == limit) break;
      final parent = p.dirname(current);
      if (parent == current) break;
      current = parent;
    }
    return limit;
  }

  static String? _readPackageName(String? pubspecContent) {
    if (pubspecContent == null || pubspecContent.isEmpty) return null;
    try {
      final doc = loadYaml(pubspecContent);
      if (doc is YamlMap && doc['name'] is String) {
        return doc['name'] as String;
      }
    } catch (_) {
      // Ignore malformed pubspec.yaml; fall back to relative import.
    }
    return null;
  }

  static String _suggestTestFilePath({
    required String libraryPath,
    required String packageRoot,
  }) {
    final normalizedLib = p.normalize(p.absolute(libraryPath));
    final libDir = p.join(packageRoot, 'lib');
    if (p.isWithin(libDir, normalizedLib)) {
      final rel = p.relative(normalizedLib, from: libDir);
      final withoutExt = rel.endsWith('.dart')
          ? rel.substring(0, rel.length - 5)
          : rel;
      return p.normalize(
        p.join(packageRoot, 'test', '${withoutExt}_test.dart'),
      );
    }
    final base = p.basenameWithoutExtension(normalizedLib);
    return p.normalize(p.join(packageRoot, 'test', '${base}_test.dart'));
  }

  static String _computeImportUri({
    required String libraryPath,
    required String packageRoot,
    required String? packageName,
    required String testFilePath,
  }) {
    final normalizedLib = p.normalize(p.absolute(libraryPath));
    final libDir = p.join(packageRoot, 'lib');
    if (packageName != null &&
        packageName.isNotEmpty &&
        p.isWithin(libDir, normalizedLib)) {
      final rel = p.posix.joinAll(
        p.split(p.relative(normalizedLib, from: libDir)),
      );
      return 'package:$packageName/$rel';
    }
    final rel = p.relative(normalizedLib, from: p.dirname(testFilePath));
    return p.posix.joinAll(p.split(rel));
  }

  static ({UnitTestTargetKind targetKind, bool isStatic})
  _classifyStandaloneForTest(
    ResolvedGrammarBundle bundle,
    EvaluatedStandaloneParser standalone, {
    required bool isExternalLibrary,
  }) {
    if (standalone.kind == StandaloneParserKind.localVariable ||
        standalone.kind == StandaloneParserKind.inlineInvocation ||
        standalone.kind == StandaloneParserKind.grammarBuildCall) {
      throw ArgumentError(
        'Cannot emit a direct unit test for ${standalone.kind.name} '
        "'${standalone.name}' because it is not a top-level or member declaration. "
        'Extract it to a top-level declaration or GrammarDefinition first.',
      );
    }

    if (isExternalLibrary) {
      if (standalone.name.startsWith('_')) {
        throw ArgumentError(
          "Cannot import library-private parser '${standalone.name}' into "
          'an external unit test file.',
        );
      }
      if (standalone.enclosingName != null &&
          standalone.enclosingName!.startsWith('_')) {
        throw ArgumentError(
          "Cannot access member '${standalone.name}' on library-private "
          "declaration '${standalone.enclosingName}' from an external unit test file.",
        );
      }
    }

    if (standalone.kind == StandaloneParserKind.topLevelVariable) {
      return (
        targetKind: UnitTestTargetKind.standaloneVariable,
        isStatic: true,
      );
    }

    if (standalone.kind == StandaloneParserKind.topLevelFunction) {
      for (final unit in bundle.primaryUnits) {
        for (final decl in unit.declarations) {
          if (decl is FunctionDeclaration &&
              decl.name.lexeme == standalone.name) {
            return (
              targetKind: decl.isGetter
                  ? UnitTestTargetKind.standaloneVariable
                  : UnitTestTargetKind.standaloneFunction,
              isStatic: true,
            );
          }
        }
      }
      return (
        targetKind: UnitTestTargetKind.standaloneFunction,
        isStatic: true,
      );
    }

    // classField or classMethod (inside class, mixin, or extension).
    for (final unit in bundle.primaryUnits) {
      for (final decl in unit.declarations) {
        final String? ownerName;
        final List<ClassMember>? members;
        final bool instantiable;
        if (decl is ClassDeclaration) {
          ownerName = decl.namePart.typeName.lexeme;
          final body = decl.body;
          members = body is BlockClassBody ? body.members : null;
          instantiable = decl.abstractKeyword == null;
        } else if (decl is MixinDeclaration) {
          ownerName = decl.name.lexeme;
          members = decl.body.members;
          instantiable = false;
        } else if (decl is ExtensionDeclaration) {
          ownerName = decl.name?.lexeme;
          members = decl.body.members;
          instantiable = false;
        } else {
          continue;
        }
        if (ownerName != standalone.enclosingName || members == null) continue;

        for (final member in members) {
          if (member is FieldDeclaration) {
            for (final v in member.fields.variables) {
              if (v.name.lexeme == standalone.name) {
                if (!member.isStatic && !instantiable) {
                  throw ArgumentError(
                    "Cannot instantiate non-instantiable '$ownerName' to access "
                    "instance field '${standalone.name}' in a unit test.",
                  );
                }
                return (
                  targetKind: UnitTestTargetKind.classField,
                  isStatic: member.isStatic,
                );
              }
            }
          } else if (member is MethodDeclaration &&
              member.name.lexeme == standalone.name) {
            if (!member.isStatic && !instantiable) {
              throw ArgumentError(
                "Cannot instantiate non-instantiable '$ownerName' to access "
                "instance member '${standalone.name}' in a unit test.",
              );
            }
            return (
              targetKind: member.isGetter
                  ? UnitTestTargetKind.classField
                  : UnitTestTargetKind.classMethod,
              isStatic: member.isStatic,
            );
          }
        }
      }
    }

    return (
      targetKind: standalone.kind == StandaloneParserKind.classMethod
          ? UnitTestTargetKind.classMethod
          : UnitTestTargetKind.classField,
      isStatic: true,
    );
  }
}
