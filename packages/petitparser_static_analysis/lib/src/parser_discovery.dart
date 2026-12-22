import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:more/graph.dart' show StorageStrategy, tarjanStronglyConnected;
import 'package:petitparser/petitparser.dart';
import 'package:petitparser/reflection.dart';

import 'graph_linter.dart';
import 'opaque_parser.dart';
import 'optimizer_diff.dart';
import 'parser_origin_map.dart';
import 'symbolic_evaluator.dart';
import 'type_checker.dart';

/// Kind of parser entity discovered in a Dart library or program.
enum DiscoveredParserKind {
  grammarClass,
  grammarMixin,
  topLevelVariable,
  topLevelFunction,
  classField,
  classMethod,
  localVariable,
  inlineInvocation,
  grammarBuildCall,
}

/// Relationship between two discovered parsers (or an external dependency).
enum ParserDependencyKind {
  extendsGrammar,
  mixesInGrammar,
  mixinConstraint,
  instantiatesGrammar,
  composesParser,
  referencesRule,
}

/// High-level category for a [ParserRecommendation].
enum RecommendationCategory {
  correctness,
  performance,
  architecture,
  verification,
}

/// Severity level for a [ParserRecommendation].
enum RecommendationSeverity { error, warning, info }

/// A single discovered parser entity (a `GrammarDefinition`, a `mixin`, a
/// standalone declaration, or an inline code-instantiated parser).
final class DiscoveredParser {
  const DiscoveredParser({
    required this.id,
    required this.name,
    required this.displayName,
    required this.kind,
    required this.filePath,
    required this.span,
    required this.nodeCount,
    required this.ruleCount,
    required this.isInsideLoop,
    required this.isRebuiltPerCall,
    required this.hasOpaque,
    required this.hasExternalMixin,
    required this.skippedActionKinds,
    this.enclosingName,
    this.grammar,
    this.standalone,
  });

  /// Stable identifier within the discovery report.
  final String id;

  /// Unqualified symbol or call label.
  final String name;

  /// Qualified display label (e.g., `MyService.parse.digit()` or `JsonGrammar`).
  final String displayName;

  /// Declaration or instantiation kind.
  final DiscoveredParserKind kind;

  /// Enclosing class/function/method name, if any.
  final String? enclosingName;

  /// Source file path.
  final String filePath;

  /// Exact UTF-16 declaration or invocation span.
  final AstSpan span;

  /// Total distinct parser nodes reachable in this parser's evaluated graph.
  final int nodeCount;

  /// Number of non-parameterized productions (`0` for standalone/inline).
  final int ruleCount;

  /// `true` if constructed or built inside a `for`/`while`/`do` loop.
  final bool isInsideLoop;

  /// `true` if constructed freshly on every call to an imperative function or
  /// method instead of being cached.
  final bool isRebuiltPerCall;

  /// `true` if any reachable node is an [OpaqueParser].
  final bool hasOpaque;

  /// `true` if this grammar inherits an unresolved external mixin/superclass.
  final bool hasExternalMixin;

  /// Skipped runtime action kinds (`.where`, `.map`, `.callCC`, etc.).
  final Set<String> skippedActionKinds;

  /// Backing [EvaluatedGrammar], when [kind] is grammarClass/grammarMixin.
  final EvaluatedGrammar? grammar;

  /// Backing [EvaluatedStandaloneParser], when standalone/inline.
  final EvaluatedStandaloneParser? standalone;
}

/// Directed dependency edge between two discovered parsers (or to an unresolved
/// external library symbol).
final class ParserDependencyEdge {
  const ParserDependencyEdge({
    required this.fromId,
    required this.kind,
    this.toId,
    this.externalTargetName,
    this.span,
  });

  /// Source [DiscoveredParser.id].
  final String fromId;

  /// Target [DiscoveredParser.id], or `null` when [isExternal] is `true`.
  final String? toId;

  /// Dependency relationship kind.
  final ParserDependencyKind kind;

  /// Human-readable symbol name for external/unresolved targets.
  final String? externalTargetName;

  /// Source span of the dependency reference, if available.
  final AstSpan? span;

  /// `true` when the dependency points outside the discovered parser set.
  bool get isExternal => toId == null;
}

/// An independent connected component (cluster) of related parsers in a library
/// or program.
final class ParserCluster {
  const ParserCluster({
    required this.id,
    required this.memberIds,
    required this.entryPointIds,
    required this.hasCycles,
    required this.recommendationCount,
  });

  final String id;
  final List<String> memberIds;
  final List<String> entryPointIds;
  final bool hasCycles;
  final int recommendationCount;
}

/// Actionable recommendation targeting a discovered parser (or spanning
/// multiple parsers, e.g., cross-parser shared sub-parser deduplication).
final class ParserRecommendation {
  const ParserRecommendation({
    required this.code,
    required this.category,
    required this.severity,
    required this.parserId,
    required this.parserName,
    required this.message,
    required this.suggestion,
    this.span,
    this.relatedSpans = const [],
  });

  final String code;
  final RecommendationCategory category;
  final RecommendationSeverity severity;
  final String parserId;
  final String parserName;
  final String message;
  final String suggestion;
  final AstSpan? span;
  final List<AstSpan> relatedSpans;
}

/// Complete program/library-wide parser discovery, dependency resolution, and
/// recommendation report.
final class ParserDiscoveryReport {
  const ParserDiscoveryReport({
    required this.evaluation,
    required this.parsers,
    required this.dependencies,
    required this.clusters,
    required this.stronglyConnectedComponents,
    required this.topologicalOrder,
    required this.recommendations,
  });

  /// Underlying symbolic evaluation (including inline code parsers).
  final SymbolicEvaluationResult evaluation;

  /// All discovered parsers (grammars, mixins, standalone, and inline).
  final List<DiscoveredParser> parsers;

  /// All resolved inter-parser and external dependency edges.
  final List<ParserDependencyEdge> dependencies;

  /// Independent connected parser clusters across the analyzed units.
  final List<ParserCluster> clusters;

  /// Tarjan SCCs over internal parser dependencies (length > 1 or self-cycle
  /// indicates cyclic dependencies).
  final List<List<String>> stronglyConnectedComponents;

  /// Dependency-respecting order of discovered parser IDs (dependencies first).
  final List<String> topologicalOrder;

  /// Prioritized, actionable recommendations across all discovered parsers.
  final List<ParserRecommendation> recommendations;

  /// Lookup map from [DiscoveredParser.id] to [DiscoveredParser].
  Map<String, DiscoveredParser> get parsersById => {
    for (final p in parsers) p.id: p,
  };
}

/// Discovers all independent and inline-instantiated PetitParser instances
/// across one or more resolved Dart compilation units, resolves their
/// dependencies, groups independent clusters, and generates actionable
/// recommendations.
abstract final class ParserDiscovery {
  /// Analyzes [primaryUnits] (with optional [supplementaryUnits] from imported
  /// libraries for full cross-library resolution).
  static ParserDiscoveryReport discover(
    List<CompilationUnit> primaryUnits, {
    Iterable<CompilationUnit> supplementaryUnits = const [],
    bool includeOptimizerRecommendations = true,
    bool includeSharedSubparserRecommendations = true,
  }) {
    if (primaryUnits.isEmpty) {
      return ParserDiscoveryReport(
        evaluation: SymbolicEvaluationResult(
          grammars: const [],
          standaloneParsers: const [],
          origins: ParserOriginMap(),
        ),
        parsers: const [],
        dependencies: const [],
        clusters: const [],
        stronglyConnectedComponents: const [],
        topologicalOrder: const [],
        recommendations: const [],
      );
    }

    final evaluation = SymbolicParserEvaluator.evaluate(
      primaryUnits.first,
      allUnits: primaryUnits,
      supplementaryUnits: supplementaryUnits,
      includeInlineCodeParsers: true,
    );

    final parsers = <DiscoveredParser>[];
    final grammarAnalyses = <EvaluatedGrammar, GrammarGraphAnalysis>{};
    final standaloneAnalyzers = <EvaluatedStandaloneParser, Analyzer>{};

    // Map Dart elements & spans to discovered parser IDs for dependency
    // resolution.
    final idByGrammarNameAndPath = <(String, String), String>{};
    final idBySpan = <AstSpan, String>{};
    final grammarIdByObj = Map<EvaluatedGrammar, String>.identity();
    final standaloneIdByObj = Map<EvaluatedStandaloneParser, String>.identity();

    for (final grammar in evaluation.grammars) {
      final analysis = GrammarGraphAnalysis.build(grammar);
      grammarAnalyses[grammar] = analysis;

      final uniqueNodes = Set<Parser<dynamic>>.identity();
      var hasOpaque = false;
      for (final wrapper in grammar.rules.values) {
        final analyzer = analysis.analyzerForRule(
          grammar.origins.ruleKeyOf(wrapper) ??
              RuleKey(name: wrapper.label, enclosingName: grammar.name),
        );
        final nodes = analyzer?.parsers ?? allParser(wrapper);
        for (final node in nodes) {
          if (uniqueNodes.add(node) && node is OpaqueParser) {
            hasOpaque = true;
          }
        }
      }

      final id =
          '${grammar.filePath}::${grammar.isMixin ? 'mixin' : 'grammar'}::${grammar.name}@${grammar.declarationSpan.offset}';
      grammarIdByObj[grammar] = id;
      idByGrammarNameAndPath[(grammar.name, grammar.filePath)] = id;
      idBySpan[grammar.declarationSpan] = id;

      parsers.add(
        DiscoveredParser(
          id: id,
          name: grammar.name,
          displayName: grammar.name,
          kind: grammar.isMixin
              ? DiscoveredParserKind.grammarMixin
              : DiscoveredParserKind.grammarClass,
          filePath: grammar.filePath,
          span: grammar.declarationSpan,
          nodeCount: uniqueNodes.length,
          ruleCount: grammar.rules.length,
          isInsideLoop: false,
          isRebuiltPerCall: false,
          hasOpaque: hasOpaque,
          hasExternalMixin: grammar.hasExternalMixin,
          skippedActionKinds: grammar.skippedActionKinds,
          grammar: grammar,
        ),
      );
    }

    for (final standalone in evaluation.standaloneParsers) {
      final analyzer = Analyzer(standalone.parser);
      standaloneAnalyzers[standalone] = analyzer;

      var hasOpaque = false;
      for (final node in analyzer.parsers) {
        if (node is OpaqueParser) {
          hasOpaque = true;
          break;
        }
      }

      final kind = _mapStandaloneKind(standalone.kind);
      final displayName = standalone.enclosingName == null
          ? standalone.name
          : standalone.name.startsWith('${standalone.enclosingName}.')
          ? standalone.name
          : '${standalone.enclosingName}.${standalone.name}';
      final id =
          '${standalone.filePath}::${kind.name}::$displayName@${standalone.origin.offset}';
      standaloneIdByObj[standalone] = id;
      idBySpan[standalone.origin] = id;

      parsers.add(
        DiscoveredParser(
          id: id,
          name: standalone.name,
          displayName: displayName,
          kind: kind,
          enclosingName: standalone.enclosingName,
          filePath: standalone.filePath,
          span: standalone.origin,
          nodeCount: analyzer.parsers.length,
          ruleCount: 0,
          isInsideLoop: standalone.isInsideLoop,
          isRebuiltPerCall: standalone.isRebuiltPerCall,
          hasOpaque: hasOpaque,
          hasExternalMixin: false,
          skippedActionKinds: standalone.skippedActionKinds,
          standalone: standalone,
        ),
      );
    }

    // Resolve dependencies across primary units (and flag external deps).
    final dependencies = _resolveDependencies(
      primaryUnits: primaryUnits,
      idBySpan: idBySpan,
      idByGrammarNameAndPath: idByGrammarNameAndPath,
    );

    // Build recommendations.
    final recommendations = _buildRecommendations(
      evaluation: evaluation,
      parsers: parsers,
      grammarAnalyses: grammarAnalyses,
      standaloneAnalyzers: standaloneAnalyzers,
      grammarIdByObj: grammarIdByObj,
      standaloneIdByObj: standaloneIdByObj,
      includeOptimizerRecommendations: includeOptimizerRecommendations,
      includeSharedSubparserRecommendations:
          includeSharedSubparserRecommendations,
    );

    // Compute SCCs, topological order, and independent clusters.
    final allIds = [for (final p in parsers) p.id];
    final outgoing = <String, List<String>>{
      for (final id in allIds) id: <String>[],
    };
    final incoming = <String, List<String>>{
      for (final id in allIds) id: <String>[],
    };
    final undirected = <String, Set<String>>{
      for (final id in allIds) id: <String>{},
    };

    for (final edge in dependencies) {
      final to = edge.toId;
      if (to == null) continue;
      if (!outgoing.containsKey(edge.fromId) || !outgoing.containsKey(to)) {
        continue;
      }
      if (!outgoing[edge.fromId]!.contains(to)) {
        outgoing[edge.fromId]!.add(to);
      }
      if (!incoming[to]!.contains(edge.fromId)) {
        incoming[to]!.add(edge.fromId);
      }
      undirected[edge.fromId]!.add(to);
      undirected[to]!.add(edge.fromId);
    }

    final sccs = tarjanStronglyConnected<String>(
      allIds,
      successorsOf: (id) => outgoing[id] ?? const [],
      vertexStrategy: StorageStrategy.defaultStrategy(),
    ).map(List<String>.unmodifiable).toList(growable: false);

    final cyclicIds = <String>{};
    for (final scc in sccs) {
      if (scc.length > 1) {
        cyclicIds.addAll(scc);
      } else if (scc.length == 1) {
        final single = scc.single;
        if (outgoing[single]?.contains(single) ?? false) {
          cyclicIds.add(single);
        }
      }
    }

    // Tarjan emits components in reverse topological order (dependencies first).
    final topologicalOrder = <String>[for (final scc in sccs) ...scc];

    final recsByParser = <String, int>{};
    for (final rec in recommendations) {
      recsByParser[rec.parserId] = (recsByParser[rec.parserId] ?? 0) + 1;
    }

    // Weakly connected components -> independent parser clusters.
    final visited = <String>{};
    final clusters = <ParserCluster>[];
    var clusterIdx = 1;
    for (final id in allIds) {
      if (!visited.add(id)) continue;
      final members = <String>[id];
      for (var i = 0; i < members.length; i++) {
        for (final neighbor in undirected[members[i]] ?? const <String>{}) {
          if (visited.add(neighbor)) {
            members.add(neighbor);
          }
        }
      }
      final entryPoints = <String>[
        for (final m in members)
          if ((incoming[m] ?? const []).isEmpty) m,
      ];
      final hasCycles = members.any(cyclicIds.contains);
      var recCount = 0;
      for (final m in members) {
        recCount += recsByParser[m] ?? 0;
      }
      clusters.add(
        ParserCluster(
          id: 'cluster-${clusterIdx++}',
          memberIds: List.unmodifiable(members),
          entryPointIds: List.unmodifiable(
            entryPoints.isEmpty ? [members.first] : entryPoints,
          ),
          hasCycles: hasCycles,
          recommendationCount: recCount,
        ),
      );
    }

    return ParserDiscoveryReport(
      evaluation: evaluation,
      parsers: List.unmodifiable(parsers),
      dependencies: List.unmodifiable(dependencies),
      clusters: List.unmodifiable(clusters),
      stronglyConnectedComponents: List.unmodifiable(sccs),
      topologicalOrder: List.unmodifiable(topologicalOrder),
      recommendations: List.unmodifiable(recommendations),
    );
  }

  static DiscoveredParserKind _mapStandaloneKind(StandaloneParserKind kind) =>
      switch (kind) {
        StandaloneParserKind.topLevelVariable =>
          DiscoveredParserKind.topLevelVariable,
        StandaloneParserKind.topLevelFunction =>
          DiscoveredParserKind.topLevelFunction,
        StandaloneParserKind.classField => DiscoveredParserKind.classField,
        StandaloneParserKind.classMethod => DiscoveredParserKind.classMethod,
        StandaloneParserKind.localVariable =>
          DiscoveredParserKind.localVariable,
        StandaloneParserKind.inlineInvocation =>
          DiscoveredParserKind.inlineInvocation,
        StandaloneParserKind.grammarBuildCall =>
          DiscoveredParserKind.grammarBuildCall,
      };

  static List<ParserDependencyEdge> _resolveDependencies({
    required List<CompilationUnit> primaryUnits,
    required Map<AstSpan, String> idBySpan,
    required Map<(String, String), String> idByGrammarNameAndPath,
  }) {
    // Index declared Dart elements in primary units to discovered parser IDs.
    final idByElement = <Element, String>{};
    final declNodeById = <String, (AstNode, String)>{};

    for (final unit in primaryUnits) {
      final path = unit.declaredFragment?.source.fullName ?? '';
      unit.accept(
        _ElementToParserIdIndexer(
          filePath: path,
          idBySpan: idBySpan,
          idByElement: idByElement,
          declNodeById: declNodeById,
        ),
      );
    }

    final edges = <ParserDependencyEdge>[];
    final dedup = <String>{};

    void addEdge(ParserDependencyEdge edge) {
      final key =
          '${edge.fromId}|${edge.toId ?? edge.externalTargetName}|${edge.kind.name}';
      if (dedup.add(key)) {
        edges.add(edge);
      }
    }

    for (final entry in declNodeById.entries) {
      final fromId = entry.key;
      final (node, filePath) = entry.value;

      if (node is ClassDeclaration) {
        final classEl = node.declaredFragment?.element;
        if (classEl != null &&
            PetitParserTypeChecker.isGrammarDefinitionSubtype(classEl)) {
          final sup = classEl.supertype?.element;
          if (sup != null &&
              !PetitParserTypeChecker.isGrammarDefinitionClass(sup) &&
              sup.name != 'Object') {
            final toId =
                idByElement[sup] ??
                idByGrammarNameAndPath[(
                  sup.name ?? '',
                  sup.firstFragment.libraryFragment.source.fullName,
                )];
            addEdge(
              ParserDependencyEdge(
                fromId: fromId,
                toId: toId,
                kind: ParserDependencyKind.extendsGrammar,
                externalTargetName: toId == null ? _formatElement(sup) : null,
                span: AstSpan.fromEntity(filePath, node.namePart.typeName),
              ),
            );
          }
          for (final mixinType in classEl.mixins) {
            final mixinEl = mixinType.element;
            final toId =
                idByElement[mixinEl] ??
                idByGrammarNameAndPath[(
                  mixinEl.name ?? '',
                  mixinEl.firstFragment.libraryFragment.source.fullName,
                )];
            addEdge(
              ParserDependencyEdge(
                fromId: fromId,
                toId: toId,
                kind: ParserDependencyKind.mixesInGrammar,
                externalTargetName: toId == null
                    ? _formatElement(mixinEl)
                    : null,
                span: AstSpan.fromEntity(filePath, node.namePart.typeName),
              ),
            );
          }
        }
      } else if (node is MixinDeclaration) {
        final mixinEl = node.declaredFragment?.element;
        if (mixinEl != null &&
            PetitParserTypeChecker.isGrammarDefinitionSubtype(mixinEl)) {
          for (final constraint in mixinEl.superclassConstraints) {
            final target = constraint.element;
            if (PetitParserTypeChecker.isGrammarDefinitionClass(target)) {
              continue;
            }
            final toId =
                idByElement[target] ??
                idByGrammarNameAndPath[(
                  target.name ?? '',
                  target.firstFragment.libraryFragment.source.fullName,
                )];
            addEdge(
              ParserDependencyEdge(
                fromId: fromId,
                toId: toId,
                kind: ParserDependencyKind.mixinConstraint,
                externalTargetName: toId == null
                    ? _formatElement(target)
                    : null,
                span: AstSpan.fromEntity(filePath, node.name),
              ),
            );
          }
        }
      }

      // Scan AST body/initializer for references to other discovered parsers,
      // `GrammarDefinition` instantiations, or external parser declarations.
      node.accept(
        _DependencyRefScanner(
          fromId: fromId,
          filePath: filePath,
          idByElement: idByElement,
          onEdge: addEdge,
        ),
      );
    }

    return edges;
  }

  static List<ParserRecommendation> _buildRecommendations({
    required SymbolicEvaluationResult evaluation,
    required List<DiscoveredParser> parsers,
    required Map<EvaluatedGrammar, GrammarGraphAnalysis> grammarAnalyses,
    required Map<EvaluatedStandaloneParser, Analyzer> standaloneAnalyzers,
    required Map<EvaluatedGrammar, String> grammarIdByObj,
    required Map<EvaluatedStandaloneParser, String> standaloneIdByObj,
    required bool includeOptimizerRecommendations,
    required bool includeSharedSubparserRecommendations,
  }) {
    final recs = <ParserRecommendation>[];
    final byId = {for (final p in parsers) p.id: p};

    // 1. Correctness & performance graph lints from GraphCorrectnessLinter.
    final warningIssues = GraphCorrectnessLinter.lint(
      evaluation,
      grammarAnalyses: grammarAnalyses,
      standaloneAnalyzers: standaloneAnalyzers,
    );
    final perfIssues = GraphCorrectnessLinter.lintPerformance(
      evaluation,
      grammarAnalyses: grammarAnalyses,
      standaloneAnalyzers: standaloneAnalyzers,
    );

    String resolveIssueParserId(GraphIssue issue) {
      final span = issue.primarySpan;
      // 1. Prefer exact parser-object membership so two files defining classes
      // with the same name never cross-attribute issues.
      for (final entry in standaloneAnalyzers.entries) {
        if (entry.value.parsers.contains(issue.parser)) {
          return standaloneIdByObj[entry.key]!;
        }
      }
      for (final entry in grammarAnalyses.entries) {
        if (entry.value.startAnalyzer?.parsers.contains(issue.parser) ??
            false) {
          return grammarIdByObj[entry.key]!;
        }
        for (final scoped in entry.value.scopedAnalyzers.values) {
          if (scoped.parsers.contains(issue.parser)) {
            return grammarIdByObj[entry.key]!;
          }
        }
      }
      // 2. Fall back to matching owning rule name + source file path.
      if (issue.owningRule?.enclosingName != null) {
        final targetName = issue.owningRule!.enclosingName;
        if (span != null) {
          for (final entry in grammarIdByObj.entries) {
            if (entry.key.name == targetName &&
                entry.key.filePath == span.filePath) {
              return entry.value;
            }
          }
        }
        for (final entry in grammarIdByObj.entries) {
          if (entry.key.name == targetName) {
            return entry.value;
          }
        }
      }
      return parsers.isNotEmpty ? parsers.first.id : 'unknown';
    }

    for (final issue in [...warningIssues, ...perfIssues]) {
      final parserId = resolveIssueParserId(issue);
      final parserName = byId[parserId]?.displayName ?? parserId;
      final isFatal =
          issue.kind == GraphIssueKind.leftRecursion ||
          issue.kind == GraphIssueKind.nullableRepeater;
      final category = issue.kind.tier == GraphIssueTier.warning
          ? RecommendationCategory.correctness
          : RecommendationCategory.performance;
      final severity = isFatal
          ? RecommendationSeverity.error
          : issue.kind.tier == GraphIssueTier.warning
          ? RecommendationSeverity.warning
          : RecommendationSeverity.info;
      recs.add(
        ParserRecommendation(
          code: issue.kind.ruleName,
          category: category,
          severity: severity,
          parserId: parserId,
          parserName: parserName,
          message: issue.message,
          suggestion: _suggestionForGraphIssue(issue.kind),
          span: issue.primarySpan,
          relatedSpans: [for (final loc in issue.relatedLocations) loc.span],
        ),
      );
    }

    // 2. Per-parser structural, caching, optimizer, end-of-input & opaque
    // recommendations.
    for (final discovered in parsers) {
      // 2a. Rebuilt inside a loop or on every call to imperative code.
      if (discovered.isInsideLoop) {
        final isBuild =
            discovered.kind == DiscoveredParserKind.grammarBuildCall;
        recs.add(
          ParserRecommendation(
            code: isBuild ? 'cache_grammar_build' : 'cache_parser_instance',
            category: RecommendationCategory.performance,
            severity: RecommendationSeverity.warning,
            parserId: discovered.id,
            parserName: discovered.displayName,
            message: isBuild
                ? "GrammarDefinition '.build()' is invoked inside a loop in '${discovered.enclosingName ?? discovered.name}', rebuilding and resolving the entire parser graph on every iteration."
                : "Inline parser '${discovered.displayName}' is reconstructed on every loop iteration.",
            suggestion: 'Hoist the parser construction outside the loop into a `final` local variable, `static final` field, or top-level `final` constant.',
            span: discovered.span,
          ),
        );
      } else if (discovered.isRebuiltPerCall &&
          (discovered.kind == DiscoveredParserKind.grammarBuildCall ||
              discovered.nodeCount >= 3)) {
        final isBuild =
            discovered.kind == DiscoveredParserKind.grammarBuildCall;
        recs.add(
          ParserRecommendation(
            code: isBuild ? 'cache_grammar_build' : 'cache_parser_instance',
            category: RecommendationCategory.performance,
            severity: RecommendationSeverity.info,
            parserId: discovered.id,
            parserName: discovered.displayName,
            message: isBuild
                ? "GrammarDefinition '.build()' is executed inside '${discovered.enclosingName ?? discovered.name}' on every call."
                : "Parser '${discovered.displayName}' (${discovered.nodeCount} nodes) is built freshly on every call to '${discovered.enclosingName ?? discovered.name}'.",
            suggestion: 'Cache the built parser in a `static final` field or top-level `final` variable so combinator construction and `resolve()` run once.',
            span: discovered.span,
          ),
        );
      }

      // 2b. Missing `.end()` on concrete `GrammarDefinition.start()` or inline
      // `.parse(...)` entry parsers.
      if (discovered.grammar != null &&
          !discovered.grammar!.isMixin &&
          !discovered.grammar!.isAbstract &&
          discovered.grammar!.startParser != null) {
        final startAnalyzer =
            grammarAnalyses[discovered.grammar!]?.startAnalyzer;
        final hasEnd =
            startAnalyzer?.parsers.any((p) => p is EndOfInputParser) ?? false;
        if (!hasEnd && !discovered.hasOpaque && discovered.nodeCount > 0) {
          recs.add(
            ParserRecommendation(
              code: 'add_end_matcher',
              category: RecommendationCategory.correctness,
              severity: RecommendationSeverity.info,
              parserId: discovered.id,
              parserName: discovered.displayName,
              message:
                  "Concrete grammar '${discovered.name}' has a `start()` production without `.end()`, so trailing unparsed input will silently succeed.",
              suggestion: 'Append `.end()` to `start()` unless prefix/streaming parsing is intentional.',
              span:
                  discovered.grammar!.origins.ruleDefinitions[discovered
                      .grammar!
                      .startRuleKey] ??
                  discovered.span,
            ),
          );
        }
      } else if (discovered.standalone != null &&
          discovered.kind == DiscoveredParserKind.inlineInvocation &&
          !discovered.hasOpaque &&
          discovered.nodeCount >= 2) {
        final analyzer = standaloneAnalyzers[discovered.standalone!];
        final hasEnd =
            analyzer?.parsers.any((p) => p is EndOfInputParser) ?? false;
        if (!hasEnd) {
          recs.add(
            ParserRecommendation(
              code: 'add_end_matcher',
              category: RecommendationCategory.correctness,
              severity: RecommendationSeverity.info,
              parserId: discovered.id,
              parserName: discovered.displayName,
              message:
                  "Inline parser '${discovered.displayName}' does not call `.end()`, so partial prefixes will report success.",
              suggestion: 'Add `.end()` if the entire input string must match.',
              span: discovered.span,
            ),
          );
        }
      }

      // 2c. Promote complex standalone/inline parser to GrammarDefinition.
      if (discovered.standalone != null &&
          discovered.kind != DiscoveredParserKind.grammarBuildCall) {
        final analyzer = standaloneAnalyzers[discovered.standalone!];
        final hasSettable =
            analyzer?.parsers.any((p) => p is SettableParser) ?? false;
        final isRecursive =
            hasSettable ||
            (analyzer != null &&
                _hasParserGraphCycle(discovered.standalone!.parser));
        if (discovered.nodeCount >= 15 || isRecursive) {
          recs.add(
            ParserRecommendation(
              code: 'extract_grammar_definition',
              category: RecommendationCategory.architecture,
              severity: RecommendationSeverity.info,
              parserId: discovered.id,
              parserName: discovered.displayName,
              message: isRecursive
                  ? "Standalone parser '${discovered.displayName}' is recursive (using manual `undefined()`/`set()`/`resolve()` wiring, ${discovered.nodeCount} nodes)."
                  : "Standalone parser '${discovered.displayName}' has grown complex (${discovered.nodeCount} parser nodes).",
              suggestion: 'Extract into a `GrammarDefinition` subclass with named productions and `ref0(...)` references for clearer structure, lazy resolution, and full visualizer support.',
              span: discovered.span,
            ),
          );
        }
      }

      // 2d. OptimizerDiff reduction opportunities.
      if (includeOptimizerRecommendations && discovered.nodeCount >= 3) {
        final OptimizerDiffResult? diff;
        if (discovered.grammar != null &&
            discovered.grammar!.rules.isNotEmpty) {
          diff = OptimizerDiff.computeGrammar(discovered.grammar!);
        } else if (discovered.standalone != null &&
            discovered.kind != DiscoveredParserKind.grammarBuildCall) {
          diff = OptimizerDiff.computeParser(
            discovered.standalone!.parser,
            origins: evaluation.origins,
          );
        } else {
          diff = null;
        }
        if (diff != null && diff.nodesRemoved > 0) {
          final rewriteKinds = {for (final rw in diff.rewrites) rw.kind.title}
              .take(3)
              .join(', ');
          recs.add(
            ParserRecommendation(
              code: 'apply_optimize',
              category: RecommendationCategory.performance,
              severity: RecommendationSeverity.info,
              parserId: discovered.id,
              parserName: discovered.displayName,
              message:
                  "Optimizing '${discovered.displayName}' reduces its parser graph from ${diff.beforeNodeCount} to ${diff.afterNodeCount} nodes (${diff.reductionPercent.toStringAsFixed(1)}% reduction${rewriteKinds.isEmpty ? '' : ': $rewriteKinds'}).",
              suggestion: 'Apply `optimize(parser)` (from `package:petitparser/reflection.dart`) when building the parser, or simplify the flagged combinators directly in source.',
              span: discovered.span,
            ),
          );
        }
      }

      // 2e. Opaque / skipped action transparency notice.
      if (discovered.hasOpaque || discovered.skippedActionKinds.isNotEmpty) {
        final details = <String>[
          if (discovered.hasOpaque) 'opaque/dynamic expressions',
          if (discovered.skippedActionKinds.isNotEmpty)
            'runtime actions (${(discovered.skippedActionKinds.toList()..sort()).join(', ')})',
        ];
        recs.add(
          ParserRecommendation(
            code: 'verify_with_live_mode',
            category: RecommendationCategory.verification,
            severity: RecommendationSeverity.info,
            parserId: discovered.id,
            parserName: discovered.displayName,
            message:
                "Parser '${discovered.displayName}' contains ${details.join(' and ')} that static evaluation approximates conservatively.",
            suggestion: 'Validate runtime semantics (predicates, AST mappings, custom subclasses) with unit tests or Live Dart Mode.',
            span: discovered.span,
          ),
        );
      }
    }

    // 3. Cross-parser shared sub-parser deduplication (detecting identical
    // non-trivial composite sub-parsers repeated across distinct independent
    // parsers in the same library/program).
    if (includeSharedSubparserRecommendations && parsers.length >= 2) {
      recs.addAll(
        _findSharedSubparsersAcrossParsers(
          parsers: parsers,
          evaluation: evaluation,
          grammarAnalyses: grammarAnalyses,
          standaloneAnalyzers: standaloneAnalyzers,
        ),
      );
    }

    // Sort by severity (error -> warning -> info), then category, then parser.
    recs.sort((a, b) {
      final bySev = a.severity.index.compareTo(b.severity.index);
      if (bySev != 0) return bySev;
      final byCat = a.category.index.compareTo(b.category.index);
      if (byCat != 0) return byCat;
      return a.parserName.compareTo(b.parserName);
    });
    return recs;
  }

  /// Finds non-trivial composite sub-parsers (`>= 3` reachable nodes) that are
  /// structurally identical across two or more distinct discovered parsers.
  static List<ParserRecommendation> _findSharedSubparsersAcrossParsers({
    required List<DiscoveredParser> parsers,
    required SymbolicEvaluationResult evaluation,
    required Map<EvaluatedGrammar, GrammarGraphAnalysis> grammarAnalyses,
    required Map<EvaluatedStandaloneParser, Analyzer> standaloneAnalyzers,
  }) {
    final origins = evaluation.origins;
    // Bucket candidate sub-parsers by shallow structural key so cross-parser
    // comparison stays near-linear.
    final buckets =
        <Object, List<(DiscoveredParser, Parser<dynamic>, int, AstSpan)>>{};
    final subNodeCountCache = Map<Parser<dynamic>, int>.identity();

    int subSize(Parser<dynamic> p) => subNodeCountCache.putIfAbsent(p, () {
      var count = 0;
      for (final node in allParser(p)) {
        if (node is OpaqueParser) return -1;
        count++;
        if (count > 200) break;
      }
      return count;
    });

    for (final discovered in parsers) {
      if (discovered.kind == DiscoveredParserKind.grammarBuildCall) continue;
      final Iterable<Parser<dynamic>> nodes;
      if (discovered.grammar != null) {
        final ga = grammarAnalyses[discovered.grammar!];
        final set = Set<Parser<dynamic>>.identity();
        if (ga?.startAnalyzer != null) {
          set.addAll(ga!.startAnalyzer!.parsers);
        }
        for (final scoped in ga?.scopedAnalyzers.values ?? const <Analyzer>[]) {
          set.addAll(scoped.parsers);
        }
        nodes = set;
      } else if (discovered.standalone != null) {
        nodes =
            standaloneAnalyzers[discovered.standalone!]?.parsers ?? const [];
      } else {
        continue;
      }

      for (final node in nodes) {
        // Skip rule wrappers, leaves, opaque nodes, and synthetic adapters.
        if (origins.isRuleWrapper(node) || origins.isSynthetic(node)) continue;
        if (node.children.isEmpty || node is OpaqueParser) continue;
        final size = subSize(node);
        if (size < 3) continue;
        final span = origins.findSpanOrDescendant(node) ?? discovered.span;
        final key = _shallowBucketKey(node, size);
        (buckets[key] ??= []).add((discovered, node, size, span));
      }
    }

    final recs = <ParserRecommendation>[];
    final reportedParserPairs = <String>{};

    // Prefer largest duplicated sub-parsers first so we don't also spam every
    // child of an already-reported duplicated parent!
    final allGroups =
        <List<(DiscoveredParser, Parser<dynamic>, int, AstSpan)>>[];
    for (final bucket in buckets.values) {
      if (bucket.length < 2) continue;
      final distinctOwners = {for (final item in bucket) item.$1.id};
      if (distinctOwners.length < 2) continue;

      final visited = List<bool>.filled(bucket.length, false);
      for (var i = 0; i < bucket.length; i++) {
        if (visited[i]) continue;
        final (ownerI, parserI, _, spanI) = bucket[i];
        final group = <(DiscoveredParser, Parser<dynamic>, int, AstSpan)>[
          bucket[i],
        ];
        final ownersInGroup = <String>{ownerI.id};
        final spansInGroup = <AstSpan>{spanI};
        for (var j = i + 1; j < bucket.length; j++) {
          if (visited[j]) continue;
          final (ownerJ, parserJ, _, spanJ) = bucket[j];
          if (ownerJ.id == ownerI.id) continue;
          // Ignore sub-parsers that already share the exact same AST source
          // span (e.g., inherited via mixin/superclass or reused via a
          // top-level variable/helper reference).
          if (identical(parserI, parserJ) || spansInGroup.contains(spanJ)) {
            continue;
          }
          if (parserI.isEqualTo(parserJ)) {
            visited[j] = true;
            if (ownersInGroup.add(ownerJ.id)) {
              spansInGroup.add(spanJ);
              group.add(bucket[j]);
            }
          }
        }
        if (group.length >= 2) {
          allGroups.add(group);
        }
      }
    }

    // Largest shared sub-parsers first.
    allGroups.sort((a, b) => b.first.$3.compareTo(a.first.$3));

    for (final group in allGroups) {
      final ownerIds = group.map((g) => g.$1.id).toList()..sort();
      final pairKey = ownerIds.join('|');
      if (!reportedParserPairs.add(pairKey)) continue;

      final primary = group.first;
      final otherNames = group.skip(1).map((g) => g.$1.displayName).join(', ');
      final primarySpan = primary.$4;
      final relatedSpans = <AstSpan>[
        for (final other in group.skip(1)) other.$4,
      ];

      recs.add(
        ParserRecommendation(
          code: 'deduplicate_shared_parser',
          category: RecommendationCategory.architecture,
          severity: RecommendationSeverity.info,
          parserId: primary.$1.id,
          parserName: primary.$1.displayName,
          message:
              "Composite sub-parser (${primary.$3} nodes) in '${primary.$1.displayName}' is duplicated verbatim in $otherNames.",
          suggestion: 'Extract the shared sub-parser into a reusable top-level `final` parser, helper function, or shared `mixin ... on GrammarDefinition`.',
          span: primarySpan,
          relatedSpans: relatedSpans,
        ),
      );
    }

    return recs;
  }

  static bool _hasParserGraphCycle(Parser<dynamic> root) {
    final visiting = Set<Parser<dynamic>>.identity();
    final visited = Set<Parser<dynamic>>.identity();
    bool dfs(Parser<dynamic> node) {
      if (!visiting.add(node)) return true;
      for (final child in node.children) {
        if (visiting.contains(child)) return true;
        if (!visited.contains(child) && dfs(child)) return true;
      }
      visiting.remove(node);
      visited.add(node);
      return false;
    }

    return dfs(root);
  }

  static Object _shallowBucketKey(Parser<dynamic> parser, int size) {
    final firstChild = parser.children.isEmpty ? null : parser.children.first;
    return Object.hash(
      parser.runtimeType,
      parser.children.length,
      size,
      firstChild?.runtimeType,
      switch (parser) {
        StringParser(:final message) => message,
        RepeatingParser(:final min, :final max) => Object.hash(min, max),
        _ => null,
      },
    );
  }

  static String _formatElement(Element element) {
    final libUri = element.library?.uri.toString();
    final name = element.name ?? '<unnamed>';
    return libUri == null ? name : '$libUri::$name';
  }

  static String _suggestionForGraphIssue(GraphIssueKind kind) => switch (kind) {
    GraphIssueKind.leftRecursion => 'Refactor the cycle into right-recursion or iteration (e.g. `ExpressionBuilder` or `.plusSeparated(...)`).',
    GraphIssueKind.nullableRepeater => 'Ensure the repeated parser/separator/trimmer consumes at least one character on every iteration.',
    GraphIssueKind.unresolvedSettable => 'Call `.set(...)` on the `undefined()` parser before using or resolving it.',
    GraphIssueKind.unnecessaryResolvable => 'Wrap the parser graph in `resolve(...)` (or move into a `GrammarDefinition`) to eliminate runtime indirection.',
    GraphIssueKind.unreachableChoice => 'Remove dead branches after the nullable alternative or make the earlier branch non-nullable.',
    GraphIssueKind.shadowedChoice => 'Order more specific/longer branches before more general/shorter prefixes.',
    GraphIssueKind.repeatedChoice =>
      'Remove the duplicate alternative from the choice.',
    GraphIssueKind.nullableLimit =>
      'Use a non-nullable limit parser with `.lazy(limit)` / `.greedy(limit)`.',
    GraphIssueKind.nullableLookahead => 'Remove the always-succeeding `.and()` or always-failing `.not()` lookahead.',
    GraphIssueKind.unreachableOptional =>
      'Unwrap the redundant `.optional()` around the already-nullable parser.',
    GraphIssueKind.unusedProduction =>
      'Remove the unreachable production or reference it via `ref0(...)`.',
    GraphIssueKind.unnecessaryFlatten =>
      'Remove `.flatten()` around a parser that already produces a `String`.',
    GraphIssueKind.nestedChoice =>
      'Flatten the nested choice directly into the outer choice list.',
    GraphIssueKind.unmergedCharacterChoice => 'Merge adjacent character parsers into a single `anyOf(...)` or `pattern(...)`.',
    GraphIssueKind.mergeStringSequence => 'Collapse consecutive character/string literals followed by `.flatten()` into `string(...)`.',
    GraphIssueKind.unusedResult => 'Remove the discarded `.map`/`.where`/`.token` inside `.flatten()`/`.trim()`/`.skip()`.',
    GraphIssueKind.redundantSkipOrTrim =>
      'Remove the no-op `.skip()` or redundant nested `.trim()`.',
    GraphIssueKind.duplicateParser =>
      'Share the identical parser instance or run `optimize(parser)`.',
    GraphIssueKind.overlappingChoice =>
      'Factor out the common prefix shared by these choice alternatives.',
  };
}

final class _ElementToParserIdIndexer extends GeneralizingAstVisitor<void> {
  _ElementToParserIdIndexer({
    required this.filePath,
    required this.idBySpan,
    required this.idByElement,
    required this.declNodeById,
  });

  final String filePath;
  final Map<AstSpan, String> idBySpan;
  final Map<Element, String> idByElement;
  final Map<String, (AstNode, String)> declNodeById;

  @override
  void visitClassDeclaration(ClassDeclaration node) {
    final span = AstSpan.fromEntity(filePath, node.namePart.typeName);
    final id = idBySpan[span];
    final el = node.declaredFragment?.element;
    if (id != null) {
      declNodeById[id] = (node, filePath);
      if (el != null) idByElement[el] = id;
    }
    super.visitClassDeclaration(node);
  }

  @override
  void visitMixinDeclaration(MixinDeclaration node) {
    final span = AstSpan.fromEntity(filePath, node.name);
    final id = idBySpan[span];
    final el = node.declaredFragment?.element;
    if (id != null) {
      declNodeById[id] = (node, filePath);
      if (el != null) idByElement[el] = id;
    }
    super.visitMixinDeclaration(node);
  }

  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    final span = AstSpan.fromEntity(filePath, node.name);
    final id = idBySpan[span];
    final el = node.declaredFragment?.element;
    if (id != null) {
      declNodeById[id] = (node.initializer ?? node, filePath);
      if (el != null) {
        idByElement[el] = id;
        if (el is PropertyInducingElement) {
          final getter = el.getter;
          if (getter != null) idByElement[getter] = id;
        }
      }
    }
    super.visitVariableDeclaration(node);
  }

  @override
  void visitFunctionDeclaration(FunctionDeclaration node) {
    final span = AstSpan.fromEntity(filePath, node.name);
    final id = idBySpan[span];
    final el = node.declaredFragment?.element;
    if (id != null) {
      declNodeById[id] = (node.functionExpression.body, filePath);
      if (el != null) idByElement[el] = id;
    }
    super.visitFunctionDeclaration(node);
  }

  @override
  void visitMethodDeclaration(MethodDeclaration node) {
    final span = AstSpan.fromEntity(filePath, node.name);
    final id = idBySpan[span];
    final el = node.declaredFragment?.element;
    if (id != null) {
      declNodeById[id] = (node.body, filePath);
      if (el != null) idByElement[el] = id;
    }
    super.visitMethodDeclaration(node);
  }

  @override
  void visitExpression(Expression node) {
    final span = AstSpan.fromEntity(filePath, node);
    final id = idBySpan[span];
    if (id != null && !declNodeById.containsKey(id)) {
      declNodeById[id] = (node, filePath);
    }
    super.visitExpression(node);
  }
}

final class _DependencyRefScanner extends RecursiveAstVisitor<void> {
  _DependencyRefScanner({
    required this.fromId,
    required this.filePath,
    required this.idByElement,
    required this.onEdge,
  });

  final String fromId;
  final String filePath;
  final Map<Element, String> idByElement;
  final void Function(ParserDependencyEdge) onEdge;
  final Set<SimpleIdentifier> _handledRefIdentifiers =
      Set<SimpleIdentifier>.identity();

  @override
  void visitMethodInvocation(MethodInvocation node) {
    final methodEl = node.methodName.element;
    // Detect `MyGrammar().build(...)` / `def.buildFrom(...)`.
    if (PetitParserTypeChecker.isPetitParserMethod(
          methodEl,
          name: 'build',
          enclosingName: 'GrammarDefinition',
        ) ||
        PetitParserTypeChecker.isPetitParserMethod(
          methodEl,
          name: 'buildFrom',
          enclosingName: 'GrammarDefinition',
        )) {
      final targetType = node.realTarget?.staticType;
      final targetEl = targetType?.element;
      if (targetEl is InterfaceElement &&
          !PetitParserTypeChecker.isGrammarDefinitionClass(targetEl)) {
        final toId = idByElement[targetEl];
        if (toId != fromId) {
          onEdge(
            ParserDependencyEdge(
              fromId: fromId,
              toId: toId,
              kind: ParserDependencyKind.instantiatesGrammar,
              externalTargetName: toId == null
                  ? '${targetEl.library.uri}::${targetEl.name}'
                  : null,
              span: AstSpan.fromEntity(filePath, node),
            ),
          );
        }
      }
    }

    // Detect `ref0`..`ref9` referencing another discovered standalone function
    // or external grammar production.
    if (PetitParserTypeChecker.isTopLevelFunctionIn(
          methodEl,
          PetitParserTypeChecker.typedRefFunctions,
        ) ||
        PetitParserTypeChecker.isTopLevelFunction(methodEl, 'ref')) {
      final args = PetitParserTypeChecker.positionalArguments(
        node.argumentList,
      );
      if (args.isNotEmpty) {
        final target = PetitParserTypeChecker.unwrapParentheses(args.first);
        final SimpleIdentifier? targetIdent = switch (target) {
          final SimpleIdentifier id => id,
          PrefixedIdentifier(:final identifier) => identifier,
          PropertyAccess(:final propertyName) => propertyName,
          _ => null,
        };
        final targetEl = targetIdent?.element;
        if (targetEl != null) {
          final toId = idByElement[targetEl];
          if (toId != null && toId != fromId) {
            if (targetIdent != null) {
              _handledRefIdentifiers.add(targetIdent);
            }
            onEdge(
              ParserDependencyEdge(
                fromId: fromId,
                toId: toId,
                kind: ParserDependencyKind.referencesRule,
                span: AstSpan.fromEntity(filePath, node),
              ),
            );
          }
        }
      }
    }
    super.visitMethodInvocation(node);
  }

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    if (_handledRefIdentifiers.contains(node)) {
      super.visitSimpleIdentifier(node);
      return;
    }
    final el = node.element;
    if (el != null) {
      final toId =
          idByElement[el] ??
          (el is PropertyAccessorElement ? idByElement[el.variable] : null);
      if (toId != null && toId != fromId) {
        onEdge(
          ParserDependencyEdge(
            fromId: fromId,
            toId: toId,
            kind: el is InterfaceElement
                ? ParserDependencyKind.instantiatesGrammar
                : ParserDependencyKind.composesParser,
            span: AstSpan.fromEntity(filePath, node),
          ),
        );
      } else if (toId == null && _isExternalParserDeclaration(el)) {
        final libUri = el.library?.uri.toString();
        if (libUri != null &&
            !libUri.startsWith('dart:') &&
            !libUri.startsWith('package:petitparser/')) {
          onEdge(
            ParserDependencyEdge(
              fromId: fromId,
              toId: null,
              kind: el is InterfaceElement
                  ? ParserDependencyKind.instantiatesGrammar
                  : ParserDependencyKind.composesParser,
              externalTargetName: '$libUri::${el.name}',
              span: AstSpan.fromEntity(filePath, node),
            ),
          );
        }
      }
    }
    super.visitSimpleIdentifier(node);
  }

  static bool _isExternalParserDeclaration(Element el) {
    if (el is InterfaceElement &&
        PetitParserTypeChecker.isGrammarDefinitionSubtype(el) &&
        !PetitParserTypeChecker.isGrammarDefinitionClass(el)) {
      return true;
    }
    if (el is TopLevelFunctionElement &&
        PetitParserTypeChecker.isParserType(el.returnType)) {
      return true;
    }
    if (el is TopLevelVariableElement &&
        PetitParserTypeChecker.isParserType(el.type)) {
      return true;
    }
    if (el is GetterElement &&
        el.enclosingElement is LibraryElement &&
        PetitParserTypeChecker.isParserType(el.returnType)) {
      return true;
    }
    return false;
  }
}
