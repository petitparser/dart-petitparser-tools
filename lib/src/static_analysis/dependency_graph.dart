import 'dart:math' as math;

import 'package:meta/meta.dart';
import 'package:more/graph.dart';

import 'parser_origin_map.dart';
import 'rule_analysis.dart';
import 'symbolic_evaluator.dart';

/// Supported 2D layout strategies for the grammar dependency graph.
enum DependencyGraphLayoutKind {
  /// Top-to-bottom Sugiyama-style layered hierarchy.
  layered,

  /// Compact force/stress-minimized layout.
  stress,

  /// Spanning-tree hierarchy rooted at `start()`.
  tree,

  /// Concentric radial layout radiating from `start()` or the focused rule.
  radial,
}

/// A vertex in a grammar's rule dependency graph.
final class DependencyGraphNode {
  /// Creates a [DependencyGraphNode].
  const DependencyGraphNode({
    required this.key,
    required this.isStart,
    required this.isReachable,
    required this.isCyclic,
    required this.isNullable,
    required this.hasOpaque,
    this.definitionSpan,
  });

  /// Rule identifier for this vertex.
  final RuleKey key;

  /// Whether this node is the grammar's `start` rule.
  final bool isStart;

  /// Whether this node is reachable from `start` (or part of a mixin).
  final bool isReachable;

  /// Whether this node participates in a direct or mutual recursion cycle.
  final bool isCyclic;

  /// Whether this rule can match empty input.
  final bool isNullable;

  /// Whether this rule's body contains an [OpaqueParser].
  final bool hasOpaque;

  /// Source span of the rule declaration, if known.
  final AstSpan? definitionSpan;

  /// Unqualified rule name (`key.name`).
  String get name => key.name;
}

/// A directed `caller -> callee` reference edge in the dependency graph.
final class DependencyGraphEdge {
  /// Creates a [DependencyGraphEdge].
  const DependencyGraphEdge({
    required this.from,
    required this.to,
    required this.isCycleEdge,
  });

  /// Calling rule key.
  final RuleKey from;

  /// Called rule key.
  final RuleKey to;

  /// Whether both endpoints belong to the same cyclic SCC (or form a self-loop).
  final bool isCycleEdge;
}

/// Rendered Dependency Graph SVG with intrinsic dimensions and click-to-jump
/// origin spans.
final class DependencyGraphSvgResult {
  /// Creates a [DependencyGraphSvgResult].
  const DependencyGraphSvgResult({
    required this.svg,
    required this.width,
    required this.height,
    required this.originSpans,
  });

  /// Self-contained theme-aware SVG markup.
  final String svg;

  /// Intrinsic diagram width in pixels.
  final double width;

  /// Intrinsic diagram height in pixels.
  final double height;

  /// Map from SVG `data-origin-id` attributes to Dart [AstSpan]s.
  final Map<String, AstSpan> originSpans;
}

/// Rule-to-rule dependency graph with Tarjan SCC cycle analysis, `±k`-hop
/// neighborhood scoping, scalable layout rendering, and DOT/Mermaid export.
final class DependencyGraphModel {
  /// Creates a [DependencyGraphModel].
  const DependencyGraphModel({
    required this.grammarName,
    required this.nodes,
    required this.edges,
    required this.stronglyConnectedComponents,
    required this.startRuleKey,
    this.focusRuleKey,
  });

  /// Extracts the full dependency graph for [grammar] using [RuleAnalysis] and
  /// Tarjan's SCC algorithm (`package:more/graph.dart`).
  factory DependencyGraphModel.fromGrammar(
    EvaluatedGrammar grammar, {
    RuleAnalysis? ruleAnalysis,
  }) {
    final analysis = ruleAnalysis ?? RuleAnalysis(grammar);
    final keys = grammar.rules.keys.toList(growable: false);

    final sccs = tarjanStronglyConnected<RuleKey>(
      keys,
      successorsOf: analysis.directCallees,
      vertexStrategy: StorageStrategy.defaultStrategy(),
    ).toList(growable: false);

    final sccIndexByRule = <RuleKey, int>{};
    final cyclicKeys = <RuleKey>{};
    for (var i = 0; i < sccs.length; i++) {
      final scc = sccs[i];
      for (final key in scc) {
        sccIndexByRule[key] = i;
      }
      if (scc.length > 1) {
        cyclicKeys.addAll(scc);
      } else if (scc.length == 1) {
        final single = scc.single;
        if (analysis.directCallees(single).contains(single)) {
          cyclicKeys.add(single);
        }
      }
    }

    final nodes = <RuleKey, DependencyGraphNode>{};
    final edges = <DependencyGraphEdge>[];
    for (final key in keys) {
      nodes[key] = DependencyGraphNode(
        key: key,
        isStart: key == grammar.startRuleKey,
        isReachable:
            grammar.isMixin ||
            grammar.startRuleKey == null ||
            analysis.isReachableFromStart(key),
        isCyclic: cyclicKeys.contains(key),
        isNullable: analysis.isRuleNullable(key),
        hasOpaque: analysis.hasOpaque(key),
        definitionSpan: grammar.origins.ruleDefinitions[key],
      );
      for (final callee in analysis.directCallees(key)) {
        if (!grammar.rules.containsKey(callee)) continue;
        final isCycleEdge =
            cyclicKeys.contains(key) &&
            cyclicKeys.contains(callee) &&
            sccIndexByRule[key] == sccIndexByRule[callee];
        edges.add(
          DependencyGraphEdge(from: key, to: callee, isCycleEdge: isCycleEdge),
        );
      }
    }

    return DependencyGraphModel(
      grammarName: grammar.name,
      nodes: Map.unmodifiable(nodes),
      edges: List.unmodifiable(edges),
      stronglyConnectedComponents: List.unmodifiable(
        sccs.map(Set<RuleKey>.unmodifiable),
      ),
      startRuleKey: grammar.startRuleKey,
    );
  }

  /// Name of the grammar represented by this graph.
  final String grammarName;

  /// Vertices indexed by their [RuleKey].
  final Map<RuleKey, DependencyGraphNode> nodes;

  /// Directed caller-to-callee edges between rules in [nodes].
  final List<DependencyGraphEdge> edges;

  /// Tarjan strongly connected components of the rule dependency graph.
  final List<Set<RuleKey>> stronglyConnectedComponents;

  /// Key of the grammar's `start` rule, if present.
  final RuleKey? startRuleKey;

  /// Focused rule key when this model was scoped via [scope], or `null`.
  final RuleKey? focusRuleKey;

  /// Returns the induced subgraph within [hops] (`1` or `2`) undirected steps
  /// (callers and callees) of [focusRule]. If [hops] is `null` or `<= 0`, or
  /// [focusRule] is not in [nodes], returns `this`.
  DependencyGraphModel scope(RuleKey focusRule, {int? hops}) {
    if (hops == null || hops <= 0 || !nodes.containsKey(focusRule)) {
      return this;
    }

    final outgoing = <RuleKey, List<RuleKey>>{};
    final incoming = <RuleKey, List<RuleKey>>{};
    for (final edge in edges) {
      (outgoing[edge.from] ??= []).add(edge.to);
      (incoming[edge.to] ??= []).add(edge.from);
    }

    final kept = <RuleKey>{focusRule};
    var frontier = <RuleKey>{focusRule};
    for (var step = 0; step < hops && frontier.isNotEmpty; step++) {
      final next = <RuleKey>{};
      for (final current in frontier) {
        for (final neighbor in outgoing[current] ?? const <RuleKey>[]) {
          if (kept.add(neighbor)) next.add(neighbor);
        }
        for (final neighbor in incoming[current] ?? const <RuleKey>[]) {
          if (kept.add(neighbor)) next.add(neighbor);
        }
      }
      frontier = next;
    }

    return DependencyGraphModel(
      grammarName: grammarName,
      nodes: Map.unmodifiable({for (final key in kept) key: ?nodes[key]}),
      edges: List.unmodifiable([
        for (final edge in edges)
          if (kept.contains(edge.from) && kept.contains(edge.to)) edge,
      ]),
      stronglyConnectedComponents: List.unmodifiable([
        for (final scc in stronglyConnectedComponents)
          if (scc.any(kept.contains))
            Set<RuleKey>.unmodifiable(scc.where(kept.contains)),
      ]),
      startRuleKey: kept.contains(startRuleKey) ? startRuleKey : null,
      focusRuleKey: focusRule,
    );
  }

  /// Exports this dependency graph in Graphviz DOT syntax.
  String toDot() {
    final buf = StringBuffer()
      ..writeln('digraph ${_dotQuote(grammarName)} {')
      ..writeln('  rankdir=TB;')
      ..writeln('  node [shape=box, style="rounded"];');

    final idByKey = _stableNodeIds();
    for (final entry in nodes.entries) {
      final key = entry.key;
      final node = entry.value;
      final id = idByKey[key]!;
      final attrs = <String>['label=${_dotQuote(node.name)}'];
      final styles = <String>['rounded'];
      if (node.isStart) {
        attrs.add('peripheries=2');
      }
      if (!node.isReachable) {
        styles.add('dashed');
      }
      if (node.isCyclic) {
        attrs.add('color="crimson"');
      }
      if (key == focusRuleKey) {
        attrs.add('penwidth=2.5');
      }
      attrs.add('style=${_dotQuote(styles.join(','))}');
      buf.writeln('  $id [${attrs.join(', ')}];');
    }

    for (final edge in edges) {
      final fromId = idByKey[edge.from];
      final toId = idByKey[edge.to];
      if (fromId == null || toId == null) continue;
      if (edge.isCycleEdge) {
        buf.writeln('  $fromId -> $toId [color="crimson"];');
      } else {
        buf.writeln('  $fromId -> $toId;');
      }
    }

    buf.writeln('}');
    return buf.toString();
  }

  /// Exports this dependency graph in Mermaid `flowchart TD` syntax.
  String toMermaid() {
    final buf = StringBuffer()..writeln('flowchart TD');
    final idByKey = _stableNodeIds();

    for (final entry in nodes.entries) {
      final key = entry.key;
      final node = entry.value;
      final id = idByKey[key]!;
      final escapedLabel = node.name.replaceAll('"', '#quot;');
      final shape = node.isStart
          ? '$id(["$escapedLabel"])'
          : '$id["$escapedLabel"]';
      buf.writeln('  $shape');
    }

    final cycleEdgeIndices = <int>[];
    var edgeIdx = 0;
    for (final edge in edges) {
      final fromId = idByKey[edge.from];
      final toId = idByKey[edge.to];
      if (fromId == null || toId == null) continue;
      if (edge.isCycleEdge) {
        cycleEdgeIndices.add(edgeIdx);
      }
      final arrow = edge.isCycleEdge ? '==>' : '-->';
      buf.writeln('  $fromId $arrow $toId');
      edgeIdx++;
    }

    final startIds = <String>[];
    final cycleIds = <String>[];
    final unreachableIds = <String>[];
    for (final entry in nodes.entries) {
      final id = idByKey[entry.key]!;
      final node = entry.value;
      if (node.isStart) startIds.add(id);
      if (node.isCyclic) cycleIds.add(id);
      if (!node.isReachable) unreachableIds.add(id);
    }

    if (startIds.isNotEmpty) {
      buf
        ..writeln('  classDef startNode stroke-width:2.5px;')
        ..writeln('  class ${startIds.join(',')} startNode;');
    }
    if (cycleIds.isNotEmpty) {
      buf
        ..writeln('  classDef cycleNode stroke:#dc2626,stroke-width:2px;')
        ..writeln('  class ${cycleIds.join(',')} cycleNode;');
    }
    if (unreachableIds.isNotEmpty) {
      buf
        ..writeln('  classDef unreachableNode stroke-dasharray: 4 3;')
        ..writeln('  class ${unreachableIds.join(',')} unreachableNode;');
    }
    if (cycleEdgeIndices.isNotEmpty) {
      buf.writeln('  linkStyle ${cycleEdgeIndices.join(',')} stroke:#dc2626;');
    }

    return buf.toString();
  }

  /// Renders this dependency graph as a theme-aware SVG using [layoutKind].
  DependencyGraphSvgResult renderSvg({
    DependencyGraphLayoutKind layoutKind = DependencyGraphLayoutKind.layered,
    bool includeStyles = true,
    String idPrefix = 'pp-dg',
  }) => DependencyGraphSvgRenderer.render(
    this,
    layoutKind: layoutKind,
    includeStyles: includeStyles,
    idPrefix: idPrefix,
  );

  static const Set<String> _reservedExportIds = {
    // Graphviz DOT reserved keywords (case-insensitive).
    'node',
    'edge',
    'graph',
    'digraph',
    'subgraph',
    'strict',
    // Mermaid flowchart reserved keywords (case-insensitive).
    'end',
    'class',
    'classdef',
    'style',
    'linkstyle',
    'click',
    'call',
    'direction',
    'default',
  };

  Map<RuleKey, String> _stableNodeIds() {
    final used = <String>{};
    final result = <RuleKey, String>{};
    for (final key in nodes.keys) {
      var base = key.name.replaceAll(RegExp(r'[^A-Za-z0-9_]'), '_');
      if (base.isEmpty ||
          RegExp(r'^[0-9]').hasMatch(base) ||
          _reservedExportIds.contains(base.toLowerCase())) {
        base = 'r_$base';
      }
      var candidate = base;
      var suffix = 2;
      while (!used.add(candidate)) {
        candidate = '${base}_${suffix++}';
      }
      result[key] = candidate;
    }
    return result;
  }

  static String _dotQuote(String s) =>
      '"${s.replaceAll(r'\', r'\\').replaceAll('"', r'\"')}"';
}

/// Scalable layered graph layout using bounded barycenter sweeps instead of
/// super-cubic Sugiyama adjacent-transposition crossing reduction.
///
/// - **Dummy node cap:** `maxDummyNodes = 2000`
/// - **Barycenter sweeps:** `6` above 300 nodes, `12` otherwise
///   (`O(sweeps * (N log N + E))`)
/// - **Overlap removal cutoff:** `overlapRemovalCutoff = 150` vertices
@internal
final class FastLayeredLayout<V> extends GraphLayout<V> {
  static const int defaultOverlapRemovalCutoff = 150;

  const FastLayeredLayout({
    this.maxDummyNodes = 2000,
    this.overlapRemovalCutoff = defaultOverlapRemovalCutoff,
    this.layerDistance = 56.0,
    this.vertexDistance = 28.0,
    this.preferredRoot,
  });

  final int maxDummyNodes;
  final int overlapRemovalCutoff;
  final double layerDistance;
  final double vertexDistance;
  final V? preferredRoot;

  @override
  LayoutResult<V> layoutComponent(LayoutInput<V> input) {
    final vertices = input.vertices;
    if (vertices.isEmpty) return LayoutResult.empty<V>();
    if (vertices.length == 1) {
      final v = vertices.single;
      return LayoutResult<V>(
        positions: {v: const LayoutPoint(0, 0)},
        vertexSizes: {v: input.sizeOf(v)},
      );
    }

    final indexByVertex = <V, int>{
      for (var i = 0; i < vertices.length; i++) vertices[i]: i,
    };
    final n = vertices.length;

    // 1. Build adjacency lists and break cycles via DFS back-edge reversal.
    final rawEdges = <(int, int)>[];
    final adj = List<List<int>>.generate(n, (_) => <int>[]);
    for (var u = 0; u < n; u++) {
      for (final next in input.successorsOf(vertices[u])) {
        final v = indexByVertex[next];
        if (v == null || v == u) continue;
        rawEdges.add((u, v));
        adj[u].add(v);
      }
    }

    final dagOut = List<List<int>>.generate(n, (_) => <int>[]);
    final inDegree = List<int>.filled(n, 0);
    final state = List<int>.filled(n, 0); // 0=unvisited, 1=visiting, 2=done

    final rootOrder = <int>[
      if (preferredRoot != null && indexByVertex.containsKey(preferredRoot))
        indexByVertex[preferredRoot]!,
      for (var i = 0; i < n; i++)
        if (preferredRoot == null || indexByVertex[preferredRoot] != i) i,
    ];

    void dfs(int start) {
      final stack = <(int, int)>[(start, 0)];
      state[start] = 1;
      while (stack.isNotEmpty) {
        final (u, idx) = stack.last;
        if (idx >= adj[u].length) {
          state[u] = 2;
          stack.removeLast();
          continue;
        }
        stack[stack.length - 1] = (u, idx + 1);
        final v = adj[u][idx];
        if (state[v] == 0) {
          dagOut[u].add(v);
          inDegree[v]++;
          state[v] = 1;
          stack.add((v, 0));
        } else if (state[v] == 1) {
          // Back-edge: reverse in working DAG to preserve acyclic layering.
          dagOut[v].add(u);
          inDegree[u]++;
        } else {
          dagOut[u].add(v);
          inDegree[v]++;
        }
      }
    }

    for (final u in rootOrder) {
      if (state[u] == 0) dfs(u);
    }

    // 2. Longest-path topological layer assignment (O(V + E)).
    final layer = List<int>.filled(n, 0);
    final queue = <int>[
      for (var i = 0; i < n; i++)
        if (inDegree[i] == 0) i,
    ];
    for (var head = 0; head < queue.length; head++) {
      final u = queue[head];
      for (final v in dagOut[u]) {
        if (layer[u] + 1 > layer[v]) {
          layer[v] = layer[u] + 1;
        }
        inDegree[v]--;
        if (inDegree[v] == 0) queue.add(v);
      }
    }

    var maxLayer = 0;
    for (final l in layer) {
      if (l > maxLayer) maxLayer = l;
    }

    // 3. Insert dummy nodes for multi-layer edges up to `maxDummyNodes`.
    final layerNodes = List<List<int>>.generate(maxLayer + 1, (_) => <int>[]);
    for (var u = 0; u < n; u++) {
      layerNodes[layer[u]].add(u);
    }

    var nextNodeId = n;
    final nodeLayer = <int>[...layer];
    final dummyChains = <(int, int), List<int>>{};
    final outNeighbors = <int, List<int>>{
      for (var u = 0; u < n; u++) u: <int>[],
    };
    final inNeighbors = <int, List<int>>{
      for (var u = 0; u < n; u++) u: <int>[],
    };

    var dummiesCreated = 0;
    for (final (origU, origV) in rawEdges) {
      final lu = layer[origU];
      final lv = layer[origV];
      final span = (lv - lu).abs();
      if (span <= 1 || dummiesCreated + (span - 1) > maxDummyNodes) {
        outNeighbors[origU]!.add(origV);
        inNeighbors[origV]!.add(origU);
        continue;
      }

      final step = lv > lu ? 1 : -1;
      final chain = <int>[];
      var prev = origU;
      for (var l = lu + step; l != lv; l += step) {
        final dummy = nextNodeId++;
        dummiesCreated++;
        nodeLayer.add(l);
        layerNodes[l].add(dummy);
        outNeighbors[dummy] = <int>[];
        inNeighbors[dummy] = <int>[];
        outNeighbors[prev]!.add(dummy);
        inNeighbors[dummy]!.add(prev);
        chain.add(dummy);
        prev = dummy;
      }
      outNeighbors[prev]!.add(origV);
      inNeighbors[origV]!.add(prev);
      dummyChains[(origU, origV)] = chain;
    }

    // 4. Bounded barycenter sweeps for crossing reduction.
    final totalNodes = nextNodeId;
    final sweeps = totalNodes > 300 ? 6 : 12;
    final orderIndex = List<int>.filled(totalNodes, 0);

    void refreshIndices(int l) {
      final list = layerNodes[l];
      for (var i = 0; i < list.length; i++) {
        orderIndex[list[i]] = i;
      }
    }

    for (var l = 0; l <= maxLayer; l++) {
      refreshIndices(l);
    }

    final bary = List<double>.filled(totalNodes, 0.0);
    for (var sweep = 0; sweep < sweeps; sweep++) {
      // Top-down pass: average adjacent neighbors strictly on layer `l - 1`
      // (checking both incoming forward edges and outgoing back-edges).
      for (var l = 1; l <= maxLayer; l++) {
        final list = layerNodes[l];
        for (final node in list) {
          var sum = 0.0;
          var count = 0;
          for (final p in inNeighbors[node] ?? const <int>[]) {
            if (nodeLayer[p] == l - 1) {
              sum += orderIndex[p];
              count++;
            }
          }
          for (final s in outNeighbors[node] ?? const <int>[]) {
            if (nodeLayer[s] == l - 1) {
              sum += orderIndex[s];
              count++;
            }
          }
          bary[node] = count == 0 ? orderIndex[node].toDouble() : sum / count;
        }
        list.sort((a, b) => bary[a].compareTo(bary[b]));
        refreshIndices(l);
      }

      // Bottom-up pass: average adjacent neighbors strictly on layer `l + 1`
      // (checking both outgoing forward edges and incoming back-edges).
      for (var l = maxLayer - 1; l >= 0; l--) {
        final list = layerNodes[l];
        for (final node in list) {
          var sum = 0.0;
          var count = 0;
          for (final s in outNeighbors[node] ?? const <int>[]) {
            if (nodeLayer[s] == l + 1) {
              sum += orderIndex[s];
              count++;
            }
          }
          for (final p in inNeighbors[node] ?? const <int>[]) {
            if (nodeLayer[p] == l + 1) {
              sum += orderIndex[p];
              count++;
            }
          }
          bary[node] = count == 0 ? orderIndex[node].toDouble() : sum / count;
        }
        list.sort((a, b) => bary[a].compareTo(bary[b]));
        refreshIndices(l);
      }
    }

    // 5. Assign centered 2D coordinates per layer.
    final sizes = <V, LayoutSize>{for (final v in vertices) v: input.sizeOf(v)};
    final nodePositions = List<LayoutPoint>.filled(
      totalNodes,
      const LayoutPoint(0, 0),
    );
    var currentY = 0.0;

    for (var l = 0; l <= maxLayer; l++) {
      final list = layerNodes[l];
      if (list.isEmpty) continue;

      var rowWidth = 0.0;
      var maxHeight = 20.0;
      for (var i = 0; i < list.length; i++) {
        final node = list[i];
        final w = node < n ? sizes[vertices[node]]!.width : 12.0;
        final h = node < n ? sizes[vertices[node]]!.height : 12.0;
        rowWidth += w;
        if (i > 0) rowWidth += vertexDistance;
        if (h > maxHeight) maxHeight = h;
      }

      var cursorX = -rowWidth / 2.0;
      final centerY = currentY + maxHeight / 2.0;
      for (final node in list) {
        final w = node < n ? sizes[vertices[node]]!.width : 12.0;
        nodePositions[node] = LayoutPoint(cursorX + w / 2.0, centerY);
        cursorX += w + vertexDistance;
      }
      currentY += maxHeight + layerDistance;
    }

    final positions = <V, LayoutPoint>{
      for (var u = 0; u < n; u++) vertices[u]: nodePositions[u],
    };

    final edgeRoutes = <(V, V), List<LayoutPoint>>{};
    for (final entry in dummyChains.entries) {
      final (u, v) = entry.key;
      final chain = entry.value;
      edgeRoutes[(vertices[u], vertices[v])] = [
        nodePositions[u],
        for (final dummy in chain) nodePositions[dummy],
        nodePositions[v],
      ];
    }

    return LayoutResult<V>(
      positions: positions,
      edgeRoutes: edgeRoutes,
      vertexSizes: sizes,
    );
  }
}

/// Compact stress-majorization layout tuned for rectangular parser labels.
///
/// Upstream [StressLayout] scales its step length by `avgExtent + vertexDistance`
/// multiplied by `sqrt(2 * n) / maxGraphDist`, which inflates distances for wide
/// rectangular rule nodes and low-diameter grammars. This wrapper preserves the
/// organic SMACOF geometry, rescales adjacent edge lengths to match the compact
/// density of [FastLayeredLayout], [TreeLayout], and [RadialLayout], and
/// resolves remaining box/edge overlaps with clean clearance.
final class _CompactStressLayout<V> extends GraphLayout<V> {
  const _CompactStressLayout({
    this.removeOverlaps = true,
    this.horizontalGap = 28.0,
    this.verticalCompression = 0.72,
    this.overlapPadding = 14.0,
  });

  final bool removeOverlaps;
  final double horizontalGap;
  final double verticalCompression;
  final double overlapPadding;

  @override
  LayoutResult<V> layoutComponent(LayoutInput<V> input) {
    final vertices = input.vertices;
    if (vertices.isEmpty) return LayoutResult.empty<V>();
    if (vertices.length == 1) {
      final v = vertices.single;
      return LayoutResult<V>(
        positions: {v: const LayoutPoint(0, 0)},
        vertexSizes: {v: input.sizeOf(v)},
      );
    }

    final raw = StressLayout<V>(vertexDistance: 16.0).layoutComponent(input);

    // Measure raw center-to-center lengths of all connected undirected edges.
    final indexByVertex = <V, int>{
      for (var i = 0; i < vertices.length; i++) vertices[i]: i,
    };
    final edgeLengths = <double>[];
    final seenEdges = <(int, int)>{};
    for (var ui = 0; ui < vertices.length; ui++) {
      final u = vertices[ui];
      final pu = raw.positions[u];
      if (pu == null) continue;
      for (final v in input.neighboursOf(u)) {
        final vi = indexByVertex[v];
        if (vi == null || vi == ui) continue;
        final pv = raw.positions[v];
        if (pv == null) continue;
        final pair = ui < vi ? (ui, vi) : (vi, ui);
        if (!seenEdges.add(pair)) continue;
        final dx = pv.x - pu.x;
        final dy = pv.y - pu.y;
        final dist = math.sqrt(dx * dx + dy * dy);
        if (dist > 1e-3) {
          edgeLengths.add(dist);
        }
      }
    }

    var scaled = raw;
    if (edgeLengths.isNotEmpty) {
      edgeLengths.sort();
      final medianLength = edgeLengths[edgeLengths.length ~/ 2];

      var totalW = 0.0;
      var totalH = 0.0;
      for (final v in vertices) {
        final sz = input.sizeOf(v);
        totalW += sz.width;
        totalH += sz.height;
      }
      final avgW = totalW / vertices.length;
      final avgH = totalH / vertices.length;
      // Target median center-to-center distance matching layered/tree density
      // for wide horizontal parser boxes.
      final targetLength = math.max(
        avgW * 0.72 + avgH * 0.28 + horizontalGap,
        92.0,
      );

      final scaleX = (targetLength / medianLength).clamp(0.05, 1.0);
      final scaleY = scaleX * verticalCompression;

      var cx = 0.0;
      var cy = 0.0;
      for (final pt in raw.positions.values) {
        cx += pt.x;
        cy += pt.y;
      }
      cx /= raw.positions.length;
      cy /= raw.positions.length;

      scaled = raw.transform(
        (_, pt) =>
            LayoutPoint(cx + (pt.x - cx) * scaleX, cy + (pt.y - cy) * scaleY),
      );
    }

    if (removeOverlaps) {
      scaled = scaled.removeOverlaps(input, padding: overlapPadding);
    } else {
      // Even above the full vertex-edge overlap cutoff, run fast O(N log N)
      // sweep-line vertex-vertex separation so rescaled large graphs never
      // stack boxes on top of each other.
      scaled = _removeVertexOverlaps(scaled, input, padding: overlapPadding);
    }
    return scaled;
  }

  static LayoutResult<V> _removeVertexOverlaps<V>(
    LayoutResult<V> layout,
    LayoutInput<V> input, {
    required double padding,
    int maxPasses = 120,
  }) {
    if (layout.positions.length <= 1) return layout;
    final vertices = layout.positions.keys.toList();
    final n = vertices.length;
    final current = Map<V, LayoutPoint>.of(layout.positions);
    final sizes = <V, LayoutSize>{for (final v in vertices) v: input.sizeOf(v)};
    var maxW = 0.0;
    for (final sz in sizes.values) {
      if (sz.width > maxW) maxW = sz.width;
    }

    for (var pass = 0; pass < maxPasses; pass++) {
      var hadOverlap = false;
      vertices.sort((a, b) => current[a]!.x.compareTo(current[b]!.x));
      final snapX = [for (final v in vertices) current[v]!.x];
      for (var i = 0; i < n; i++) {
        final u = vertices[i];
        final szU = sizes[u]!;
        final maxReachX = (szU.width + maxW) / 2.0 + padding;
        for (var j = i + 1; j < n; j++) {
          if (snapX[j] - snapX[i] >= maxReachX) break;
          final v = vertices[j];
          final posU = current[u]!;
          final posV = current[v]!;
          final szV = sizes[v]!;
          final minDistX = (szU.width + szV.width) / 2.0 + padding;
          final dx = posV.x - posU.x;
          if (dx.abs() >= minDistX) continue;
          final minDistY = (szU.height + szV.height) / 2.0 + padding;
          final dy = posV.y - posU.y;
          if (dy.abs() < minDistY) {
            hadOverlap = true;
            final overlapX = minDistX - dx.abs();
            final overlapY = minDistY - dy.abs();
            if (overlapX < overlapY) {
              final shift = overlapX / 2.0 + 0.05;
              final sign = dx >= 0 ? 1.0 : -1.0;
              current[u] = posU.translate(-sign * shift, 0);
              current[v] = posV.translate(sign * shift, 0);
            } else {
              final shift = overlapY / 2.0 + 0.05;
              final sign = dy >= 0 ? 1.0 : -1.0;
              current[u] = posU.translate(0, -sign * shift);
              current[v] = posV.translate(0, sign * shift);
            }
          }
        }
      }
      if (!hadOverlap) break;
    }

    return LayoutResult<V>(
      positions: current,
      edgeRoutes: layout.edgeRoutes,
      vertexSizes: layout.vertexSizes,
    );
  }
}

/// Theme-aware SVG renderer for [DependencyGraphModel].
///
/// Zero inline hex colors are emitted anywhere in the SVG — including
/// `<marker>` arrowheads and empty states. All colors are driven by CSS
/// variables (`--pp-*`) with light-mode fallbacks inside `<style>`, and
/// `<marker>` IDs are namespaced by `idPrefix` so multiple SVGs never collide.
abstract final class DependencyGraphSvgRenderer {
  static const double _padding = 28.0;
  static const double _nodeHeight = 30.0;
  static const double _charWidth = 7.4;
  static const double _nodePadX = 14.0;
  static const int _overlapRemovalCutoff =
      FastLayeredLayout.defaultOverlapRemovalCutoff;

  /// Shared theme-aware CSS stylesheet for Dependency Graph SVGs.
  static const String sharedStyles = '''
.pp-dg-svg {
  font-family: var(--pp-font-mono, ui-monospace, SFMono-Regular, Menlo, Monaco, Consolas, monospace);
  font-size: 12px;
  user-select: none;
}
.pp-dg-edge {
  fill: none;
  stroke: var(--pp-edge, #64748b);
  stroke-width: 1.4;
}
.pp-dg-edge-cycle {
  fill: none;
  stroke: var(--pp-cycle, #d9534f);
  stroke-width: 1.8;
}
.pp-dg-arrow {
  fill: var(--pp-edge, #64748b);
}
.pp-dg-arrow-cycle {
  fill: var(--pp-cycle, #d9534f);
}
.pp-dg-node-box {
  fill: var(--pp-node-bg, #f1f5f9);
  stroke: var(--pp-node-border, #334155);
  stroke-width: 1.5;
  cursor: pointer;
}
.pp-dg-node-start {
  fill: var(--pp-start-bg, #dbeafe);
  stroke: var(--pp-start-border, #1d4ed8);
  stroke-width: 2.2;
  cursor: pointer;
}
.pp-dg-node-cycle {
  fill: var(--pp-cycle-bg, #fee2e2);
  stroke: var(--pp-cycle, #d9534f);
  stroke-width: 1.8;
  cursor: pointer;
}
.pp-dg-node-unreachable {
  fill: var(--pp-unreachable-bg, #f8fafc);
  stroke: var(--pp-unreachable-border, #94a3b8);
  stroke-width: 1.4;
  stroke-dasharray: 4 3;
  cursor: pointer;
}
.pp-dg-node-focus {
  stroke-width: 2.6;
}
.pp-dg-node-text {
  fill: var(--pp-node-fg, #0f172a);
  font-weight: 500;
  text-anchor: middle;
  dominant-baseline: central;
  pointer-events: none;
}
.pp-dg-empty-text {
  fill: var(--pp-muted-fg, #64748b);
  font-style: italic;
}
''';

  /// Renders [model] as a theme-aware SVG using the requested [layoutKind].
  static DependencyGraphSvgResult render(
    DependencyGraphModel model, {
    DependencyGraphLayoutKind layoutKind = DependencyGraphLayoutKind.layered,
    bool includeStyles = true,
    String idPrefix = 'pp-dg',
  }) {
    if (model.nodes.isEmpty) {
      return _emptySvg(
        "No parsers in '${model.grammarName}'",
        includeStyles: includeStyles,
        idPrefix: idPrefix,
      );
    }

    final graph = Graph<RuleKey, void>(isDirected: true);
    for (final key in model.nodes.keys) {
      graph.addVertex(key);
    }
    for (final edge in model.edges) {
      if (model.nodes.containsKey(edge.from) &&
          model.nodes.containsKey(edge.to)) {
        graph.addEdge(edge.from, edge.to);
      }
    }

    final sizes = <RuleKey, LayoutSize>{
      for (final entry in model.nodes.entries)
        entry.key: (
          width: math.max(
            60.0,
            _truncate(entry.value.name, 30).length * _charWidth + _nodePadX * 2,
          ),
          height: _nodeHeight,
        ),
    };

    final root = model.focusRuleKey ?? model.startRuleKey;
    final removeOverlaps =
        layoutKind != DependencyGraphLayoutKind.layered &&
        layoutKind != DependencyGraphLayoutKind.stress &&
        model.nodes.length <= _overlapRemovalCutoff;
    final GraphLayout<RuleKey> strategy = switch (layoutKind) {
      DependencyGraphLayoutKind.layered => FastLayeredLayout<RuleKey>(
        preferredRoot: root,
      ),
      DependencyGraphLayoutKind.stress => _CompactStressLayout<RuleKey>(
        removeOverlaps: model.nodes.length <= _overlapRemovalCutoff,
      ),
      DependencyGraphLayoutKind.tree => TreeLayout<RuleKey>(
        roots: root == null ? null : [root],
        layerDistance: 64.0,
        vertexDistance: 28.0,
      ),
      DependencyGraphLayoutKind.radial => RadialLayout<RuleKey>(
        root: root,
        layerDistance: 96.0,
        vertexDistance: 28.0,
      ),
    };

    final layoutResult = graph.layout(
      strategy,
      vertexSize: (v) => sizes[v]!,
      normalize: true,
      packComponents: true,
      removeOverlaps: removeOverlaps,
    );

    final bounds = layoutResult.bounds;
    final shiftX = _padding - bounds.left;
    final shiftY = _padding - bounds.top;
    // Leave extra right margin when self-loops exist.
    final hasSelfLoop = model.edges.any((e) => e.from == e.to);
    final totalWidth = math.max(
      180.0,
      bounds.width + _padding * 2 + (hasSelfLoop ? 26.0 : 0.0),
    );
    final totalHeight = math.max(100.0, bounds.height + _padding * 2);

    final arrowId = '${_esc(idPrefix)}-arrow';
    final cycleArrowId = '${_esc(idPrefix)}-arrow-cycle';

    final buf = StringBuffer()
      ..writeln(
        '<svg xmlns="http://www.w3.org/2000/svg" '
        'class="pp-dg-svg" '
        'data-vb-w="${_fmt(totalWidth)}" '
        'data-vb-h="${_fmt(totalHeight)}" '
        'viewBox="0 0 ${_fmt(totalWidth)} ${_fmt(totalHeight)}" '
        'width="${_fmt(totalWidth)}" '
        'height="${_fmt(totalHeight)}">',
      );
    if (includeStyles) {
      buf
        ..writeln('<style>')
        ..write(sharedStyles)
        ..writeln('</style>');
    }
    buf
      ..writeln('<defs>')
      ..writeln(
        '<marker id="$arrowId" viewBox="0 0 10 10" refX="9" refY="5" '
        'markerWidth="7" markerHeight="7" orient="auto-start-reverse">'
        '<path class="pp-dg-arrow" d="M0 1 L10 5 L0 9 z"/></marker>',
      )
      ..writeln(
        '<marker id="$cycleArrowId" viewBox="0 0 10 10" refX="9" refY="5" '
        'markerWidth="7" markerHeight="7" orient="auto-start-reverse">'
        '<path class="pp-dg-arrow-cycle" d="M0 1 L10 5 L0 9 z"/></marker>',
      )
      ..writeln('</defs>');

    // 1. Render edges first (underneath nodes).
    buf.writeln('<g class="pp-dg-edges">');
    for (final edge in model.edges) {
      final pFrom = layoutResult.positions[edge.from];
      final pTo = layoutResult.positions[edge.to];
      if (pFrom == null || pTo == null) continue;
      final sFrom = sizes[edge.from]!;
      final sTo = sizes[edge.to]!;
      final edgeClass = edge.isCycleEdge ? 'pp-dg-edge-cycle' : 'pp-dg-edge';
      final markerRef = edge.isCycleEdge ? cycleArrowId : arrowId;

      if (edge.from == edge.to) {
        final cx = pFrom.x + shiftX;
        final cy = pFrom.y + shiftY;
        final rx = sFrom.width / 2;
        final ry = sFrom.height / 2;
        buf.writeln(
          '<path class="$edgeClass" marker-end="url(#$markerRef)" '
          'd="M${_fmt(cx + rx)} ${_fmt(cy - ry * 0.4)} '
          'C${_fmt(cx + rx + 26)} ${_fmt(cy - ry - 10)}, '
          '${_fmt(cx + rx + 26)} ${_fmt(cy + ry + 10)}, '
          '${_fmt(cx + rx)} ${_fmt(cy + ry * 0.4)}"/>',
        );
        continue;
      }

      final route = layoutResult.edgeRoutes[(edge.from, edge.to)];
      if (route != null && route.length >= 3) {
        final shifted = [
          for (final pt in route) LayoutPoint(pt.x + shiftX, pt.y + shiftY),
        ];
        final start = _clipToRect(shifted[0], shifted[1], sFrom);
        final end = _clipToRect(shifted.last, shifted[shifted.length - 2], sTo);
        final pathBuf = StringBuffer()
          ..write('M${_fmt(start.x)} ${_fmt(start.y)}');
        for (var i = 1; i < shifted.length - 1; i++) {
          pathBuf.write(' L${_fmt(shifted[i].x)} ${_fmt(shifted[i].y)}');
        }
        pathBuf.write(' L${_fmt(end.x)} ${_fmt(end.y)}');
        buf.writeln(
          '<path class="$edgeClass" marker-end="url(#$markerRef)" '
          'd="$pathBuf"/>',
        );
      } else {
        final fromPt = LayoutPoint(pFrom.x + shiftX, pFrom.y + shiftY);
        final toPt = LayoutPoint(pTo.x + shiftX, pTo.y + shiftY);
        final start = _clipToRect(fromPt, toPt, sFrom);
        final end = _clipToRect(toPt, fromPt, sTo);
        buf.writeln(
          '<path class="$edgeClass" marker-end="url(#$markerRef)" '
          'd="M${_fmt(start.x)} ${_fmt(start.y)} '
          'L${_fmt(end.x)} ${_fmt(end.y)}"/>',
        );
      }
    }
    buf.writeln('</g>');

    // 2. Render nodes.
    final originSpans = <String, AstSpan>{};
    var originIdx = 0;
    buf.writeln('<g class="pp-dg-nodes">');
    for (final entry in model.nodes.entries) {
      final key = entry.key;
      final node = entry.value;
      final pos = layoutResult.positions[key];
      if (pos == null) continue;
      final sz = sizes[key]!;
      final cx = pos.x + shiftX;
      final cy = pos.y + shiftY;
      final x = cx - sz.width / 2;
      final y = cy - sz.height / 2;

      var rectClass = 'pp-dg-node-box';
      if (node.isCyclic) {
        rectClass = 'pp-dg-node-cycle';
      } else if (node.isStart) {
        rectClass = 'pp-dg-node-start';
      } else if (!node.isReachable) {
        rectClass = 'pp-dg-node-unreachable';
      }
      if (key == model.focusRuleKey) {
        rectClass = '$rectClass pp-dg-node-focus';
      }

      var originAttr = '';
      if (node.definitionSpan != null) {
        final id = '$idPrefix-n${originIdx++}';
        originSpans[id] = node.definitionSpan!;
        originAttr = ' data-origin-id="${_esc(id)}"';
      }
      final display = _truncate(node.name, 30);
      buf
        ..writeln('<g data-rule="${_esc(node.name)}"$originAttr>')
        ..writeln(
          '<rect class="$rectClass" x="${_fmt(x)}" y="${_fmt(y)}" '
          'width="${_fmt(sz.width)}" height="${_fmt(sz.height)}" '
          'rx="6" ry="6"/>',
        )
        ..writeln(
          '<text class="pp-dg-node-text" x="${_fmt(cx)}" y="${_fmt(cy)}">'
          '${_esc(display)}</text>',
        )
        ..writeln('</g>');
    }
    buf
      ..writeln('</g>')
      ..writeln('</svg>');

    return DependencyGraphSvgResult(
      svg: buf.toString(),
      width: totalWidth,
      height: totalHeight,
      originSpans: Map.unmodifiable(originSpans),
    );
  }

  /// Clips the segment from rectangle center [center] toward [toward] to the
  /// rectangle boundary of [size].
  static LayoutPoint _clipToRect(
    LayoutPoint center,
    LayoutPoint toward,
    LayoutSize size,
  ) {
    final dx = toward.x - center.x;
    final dy = toward.y - center.y;
    if (dx.abs() < 1e-6 && dy.abs() < 1e-6) return center;
    final hw = size.width / 2;
    final hh = size.height / 2;
    final tx = dx.abs() < 1e-6 ? double.infinity : hw / dx.abs();
    final ty = dy.abs() < 1e-6 ? double.infinity : hh / dy.abs();
    final t = math.min(tx, ty);
    return LayoutPoint(center.x + dx * t, center.y + dy * t);
  }

  static DependencyGraphSvgResult _emptySvg(
    String message, {
    required bool includeStyles,
    required String idPrefix,
  }) {
    const width = 260.0;
    const height = 48.0;
    final buf = StringBuffer()
      ..writeln(
        '<svg xmlns="http://www.w3.org/2000/svg" '
        'class="pp-dg-svg" '
        'data-vb-w="${_fmt(width)}" '
        'data-vb-h="${_fmt(height)}" '
        'viewBox="0 0 ${_fmt(width)} ${_fmt(height)}" '
        'width="${_fmt(width)}" '
        'height="${_fmt(height)}">',
      );
    if (includeStyles) {
      buf
        ..writeln('<style>')
        ..write(sharedStyles)
        ..writeln('</style>');
    }
    buf
      ..writeln(
        '<text class="pp-dg-empty-text" x="14" y="28">${_esc(message)}</text>',
      )
      ..writeln('</svg>');
    return DependencyGraphSvgResult(
      svg: buf.toString(),
      width: width,
      height: height,
      originSpans: const {},
    );
  }

  static String _truncate(String s, int maxLen) =>
      s.length <= maxLen ? s : '${s.substring(0, maxLen - 1)}…';

  static String _fmt(double v) =>
      v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(1);

  static String _esc(String value) => value
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;')
      .replaceAll("'", '&#39;');
}
