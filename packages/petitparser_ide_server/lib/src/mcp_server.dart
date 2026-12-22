import 'dart:async';
import 'dart:convert';

import 'package:dart_mcp/server.dart';
import 'package:stream_channel/stream_channel.dart';

import 'ide_service.dart';
import 'idle_monitor.dart';
import 'live_dart_runner.dart';
import 'worker_isolate.dart';

/// Thin MCP stdio server delegating directly to [PetitParserIdeService].
///
/// Exposes read-only static grammar introspection, program-wide parser
/// discovery + dependency resolution + recommendations, FIRST/FOLLOW rule sets,
/// dependency graph exports, optimizer diff, and safe Static Mode sample
/// execution by default (never executing arbitrary user Dart code unless
/// explicitly opted in via [allowLiveDart] / `--allow-live-dart`).
final class PetitParserMcpServer extends MCPServer with ToolsSupport {
  PetitParserMcpServer.fromStreamChannel(
    super.channel, {
    PetitParserIdeService? service,
    Duration? idleTimeout,
    this.ownsService = true,
    this.allowLiveDart = false,
    super.protocolLogSink,
  }) : service = service ?? PetitParserIdeService(),
       super.fromStreamChannel(
         implementation: Implementation(
           name: 'petitparser-tools',
           version: '0.1.0',
         ),
         instructions:
             'Static PetitParser grammar analysis, program-wide parser '
             'discovery, dependency resolution, recommendations, FIRST/FOLLOW '
             'inspection, dependency graphs, optimizer diffs, and safe Static '
             'Mode sample execution over standard Dart files'
             '${allowLiveDart ? ' (Live Dart Mode enabled via --allow-live-dart).' : '.'}',
       ) {
    _idleMonitor = IdleMonitor(
      timeout: idleTimeout,
      onIdle: () => unawaited(shutdown()),
    );
  }

  /// Shared analysis, discovery, graph, and playground service.
  final PetitParserIdeService service;

  /// Whether [shutdown] should also dispose [service].
  final bool ownsService;

  /// Whether `petitparser_run_sample` permits `mode: "live"` execution (must
  /// only be enabled via explicit `--allow-live-dart` in a trusted workspace).
  final bool allowLiveDart;

  late final IdleMonitor _idleMonitor;
  bool _shutdownStarted = false;

  @override
  FutureOr<InitializeResult> initialize(InitializeRequest request) async {
    _idleMonitor.touch();
    _registerAllTools();
    return super.initialize(request);
  }

  @override
  Future<void> shutdown() async {
    if (_shutdownStarted) return;
    _shutdownStarted = true;
    _idleMonitor.dispose();
    await super.shutdown();
    if (ownsService) {
      await service.dispose();
    }
  }

  void _registerAllTools() {
    registerTool(
      Tool(
        name: 'petitparser_discover_parsers',
        description:
            'Discover all GrammarDefinitions, mixins, standalone parsers, and '
            'inline code-instantiated parsers (including local variables, '
            'loops, closures, and .parse()/.build() calls) in a Dart file or '
            'directory, resolve their dependencies and independent clusters, '
            'and return prioritized correctness/performance/architecture '
            'recommendations.',
        inputSchema: Schema.object(
          properties: {
            'filePath': Schema.string(
              description:
                  'Absolute path to a single .dart file to inspect (mutually '
                  'optional with directoryPath).',
            ),
            'directoryPath': Schema.string(
              description:
                  'Absolute path to a directory or Dart package to scan for '
                  'all PetitParser-using libraries.',
            ),
            'includeDependencies': Schema.bool(
              description:
                  'Resolve imported cross-library mixins and helper parsers '
                  '(default true).',
            ),
            'includeOptimizerRecommendations': Schema.bool(
              description:
                  'Run OptimizerDiff to report node-count savings '
                  '(default true).',
            ),
            'includeSharedSubparserRecommendations': Schema.bool(
              description:
                  'Detect identical composite sub-parsers duplicated across '
                  'independent parsers (default true).',
            ),
          },
        ),
      ),
      (request) => _runTool(() {
        final args = request.arguments ?? const <String, Object?>{};
        return service.discoverParsers(
          filePath: args['filePath'] as String?,
          directoryPath: args['directoryPath'] as String?,
          includeDependencies: args['includeDependencies'] as bool? ?? true,
          includeOptimizerRecommendations:
              args['includeOptimizerRecommendations'] as bool? ?? true,
          includeSharedSubparserRecommendations:
              args['includeSharedSubparserRecommendations'] as bool? ?? true,
        );
      }),
    );

    registerTool(
      Tool(
        name: 'petitparser_inspect_grammar',
        description:
            'Inspect GrammarDefinition classes, mixins (with full async '
            'cross-library mixin resolution), rules, nullability, cycles, '
            'unreachable rules, parameterized macros, standalone parsers, and '
            'opaque/skipped-action sites for a .dart file.',
        inputSchema: Schema.object(
          properties: {
            'filePath': Schema.string(
              description: 'Absolute path to the .dart file.',
            ),
            'grammarName': Schema.string(
              description:
                  'Optional GrammarDefinition/mixin class name to filter to.',
            ),
          },
          required: ['filePath'],
        ),
      ),
      (request) => _runTool(() {
        final args = request.arguments ?? const <String, Object?>{};
        return service.inspectGrammar(
          filePath: args['filePath'] as String,
          grammarName: args['grammarName'] as String?,
        );
      }),
    );

    registerTool(
      Tool(
        name: 'petitparser_rule_sets',
        description:
            'Compute attributed FIRST and FOLLOW sets (with owning Dart '
            'production names and source spans), callers, callees, and refN '
            'call-site spans for a specific production rule.',
        inputSchema: Schema.object(
          properties: {
            'filePath': Schema.string(
              description: 'Absolute path to the .dart file.',
            ),
            'ruleName': Schema.string(
              description: 'Unqualified production method name to inspect.',
            ),
            'grammarName': Schema.string(
              description: 'Optional GrammarDefinition/mixin class name.',
            ),
          },
          required: ['filePath', 'ruleName'],
        ),
      ),
      (request) => _runTool(() {
        final args = request.arguments ?? const <String, Object?>{};
        return service.ruleSets(
          filePath: args['filePath'] as String,
          ruleName: args['ruleName'] as String,
          grammarName: args['grammarName'] as String?,
        );
      }),
    );

    registerTool(
      Tool(
        name: 'petitparser_dependency_graph',
        description:
            'Extract a grammar rule dependency graph with Tarjan SCC cycles, '
            'optional ±hop neighborhood scoping around a focusRule, and '
            'JSON / Mermaid / DOT / SVG outputs.',
        inputSchema: Schema.object(
          properties: {
            'filePath': Schema.string(
              description: 'Absolute path to the .dart file.',
            ),
            'grammarName': Schema.string(
              description: 'Optional GrammarDefinition/mixin class name.',
            ),
            'focusRule': Schema.string(
              description: 'Optional rule name for ±hop neighborhood scoping.',
            ),
            'maxHops': Schema.int(
              description: 'Hop radius when focusRule is provided (default 1).',
            ),
            'layout': Schema.string(
              description:
                  'Layout strategy: layered, stress, tree, or radial '
                  '(default layered).',
            ),
            'format': Schema.string(
              description:
                  'Output format: json, mermaid, dot, svg, or all '
                  '(default mermaid).',
            ),
          },
          required: ['filePath'],
        ),
      ),
      (request) => _runTool(() {
        final args = request.arguments ?? const <String, Object?>{};
        return service.dependencyGraph(
          filePath: args['filePath'] as String,
          grammarName: args['grammarName'] as String?,
          focusRule: args['focusRule'] as String?,
          maxHops: args['maxHops'] as int?,
          layout: args['layout'] as String? ?? 'layered',
          format: args['format'] as String? ?? 'mermaid',
        );
      }),
    );

    registerTool(
      Tool(
        name: 'petitparser_optimizer_diff',
        description:
            'Run label-preserving PetitParser optimization in a cancelable '
            'worker isolate and report node-count savings, rewrite categories, '
            'and Dart source spans.',
        inputSchema: Schema.object(
          properties: {
            'filePath': Schema.string(
              description: 'Absolute path to the .dart file.',
            ),
            'grammarName': Schema.string(
              description: 'Optional GrammarDefinition/mixin class name.',
            ),
            'parserName': Schema.string(
              description: 'Optional standalone parser name.',
            ),
          },
          required: ['filePath'],
        ),
      ),
      (request) => _runTool(() {
        final args = request.arguments ?? const <String, Object?>{};
        return service.optimizerDiff(
          filePath: args['filePath'] as String,
          grammarName: args['grammarName'] as String?,
          parserName: args['parserName'] as String?,
        );
      }),
    );

    registerTool(
      Tool(
        name: 'petitparser_run_sample',
        description:
            'Run an input string against a PetitParser grammar or standalone '
            'parser. Runs in safe Static Mode by default (zero arbitrary user '
            'Dart code execution). Pass mode="live" only when the MCP server '
            'was launched with --allow-live-dart in a trusted workspace to '
            'execute real .map/.where/custom Parser code and live '
            'Analyzer(liveParser) reflection.',
        inputSchema: Schema.object(
          properties: {
            'filePath': Schema.string(
              description: 'Absolute path to the .dart file.',
            ),
            'input': Schema.string(description: 'Sample input text to parse.'),
            'grammarName': Schema.string(
              description: 'Optional GrammarDefinition/mixin class name.',
            ),
            'ruleName': Schema.string(
              description: 'Optional non-parameterized production rule name.',
            ),
            'parserName': Schema.string(
              description: 'Optional standalone parser name.',
            ),
            'mode': Schema.string(
              description:
                  'Execution mode: "static" (default, safe zero-code-execution) '
                  'or "live" (requires --allow-live-dart).',
            ),
            'factoryExpression': Schema.string(
              description:
                  'Optional Dart factory expression for mode="live" (e.g. '
                  '"MyGrammar(strict: true)").',
            ),
            'optimized': Schema.bool(
              description:
                  'Run against a label-preserving optimized clone '
                  '(default false).',
            ),
            'labeledOnly': Schema.bool(
              description:
                  'Focus trace/profile on production boundaries while keeping '
                  'leaf-level farthest failures (default true).',
            ),
            'maxSteps': Schema.int(
              description: 'Hard parser step budget cap (default 100000).',
            ),
            'maxDebugSteps': Schema.int(
              description:
                  'Maximum chronological time-travel debugger step events to '
                  'include (default 0 to keep agent payloads compact; set > 0 '
                  'to return debugSteps and debugSpans).',
            ),
          },
          required: ['filePath', 'input'],
        ),
      ),
      (request) => _runTool(() {
        final args = request.arguments ?? const <String, Object?>{};
        final mode = (args['mode'] as String? ?? 'static').toLowerCase();
        if (mode == 'live' && !allowLiveDart) {
          throw StateError(
            'Live Dart Mode is disabled in petitparser_mcp_server. Launch the '
            'MCP server with --allow-live-dart in a trusted workspace to '
            'enable mode="live".',
          );
        }
        return service.runPlayground(
          filePath: args['filePath'] as String,
          input: args['input'] as String,
          grammarName: args['grammarName'] as String?,
          ruleName: args['ruleName'] as String?,
          parserName: args['parserName'] as String?,
          mode: mode,
          allowLiveDart: allowLiveDart && mode == 'live',
          factoryExpression: args['factoryExpression'] as String?,
          optimized: args['optimized'] as bool? ?? false,
          labeledOnly: args['labeledOnly'] as bool? ?? true,
          maxSteps: args['maxSteps'] as int? ?? 100000,
          maxDebugSteps: args['maxDebugSteps'] as int? ?? 0,
        );
      }),
    );

    registerTool(
      Tool(
        name: 'petitparser_generate_samples',
        description:
            'Synthesize verified valid sample input strings for a non-parameterized '
            'GrammarDefinition production rule or standalone Parser using '
            'min-depth dynamic programming in safe Static Mode (zero arbitrary '
            'user Dart code execution).',
        inputSchema: Schema.object(
          properties: {
            'filePath': Schema.string(
              description: 'Absolute path to the .dart file.',
            ),
            'grammarName': Schema.string(
              description: 'Optional GrammarDefinition/mixin class name.',
            ),
            'ruleName': Schema.string(
              description: 'Optional non-parameterized production rule name.',
            ),
            'parserName': Schema.string(
              description: 'Optional standalone parser name.',
            ),
            'count': Schema.int(
              description: 'Maximum number of distinct samples to synthesize (default 5, max 50).',
            ),
            'seed': Schema.int(
              description: 'Deterministic PRNG seed (default 42).',
            ),
            'maxDepth': Schema.int(
              description: 'Maximum recursion depth before forcing minimum-depth termination (default 6).',
            ),
            'maxRepeat': Schema.int(
              description: 'Maximum repetition count for unbounded repeaters (default 4).',
            ),
          },
          required: ['filePath'],
        ),
      ),
      (request) => _runTool(() {
        final args = request.arguments ?? const <String, Object?>{};
        return service.generateSamples(
          filePath: args['filePath'] as String,
          grammarName: args['grammarName'] as String?,
          ruleName: args['ruleName'] as String?,
          parserName: args['parserName'] as String?,
          count: args['count'] as int? ?? 5,
          seed: args['seed'] as int? ?? 42,
          maxDepth: args['maxDepth'] as int? ?? 6,
          maxRepeat: args['maxRepeat'] as int? ?? 4,
        );
      }),
    );
  }

  Future<CallToolResult> _runTool(
    Future<Map<String, Object?>> Function() action,
  ) async {
    _idleMonitor.beginRequest();
    try {
      final result = await action();
      final text = const JsonEncoder.withIndent('  ').convert(result);
      return CallToolResult(content: [TextContent(text: text)]);
    } on ArgumentError catch (e) {
      return CallToolResult(isError: true, content: [TextContent(text: '$e')]);
    } on StateError catch (e) {
      return CallToolResult(isError: true, content: [TextContent(text: '$e')]);
    } on WorkerTimeoutException catch (e) {
      return CallToolResult(isError: true, content: [TextContent(text: '$e')]);
    } on WorkerCancelledException catch (e) {
      return CallToolResult(isError: true, content: [TextContent(text: '$e')]);
    } on LiveDartRunnerException catch (e) {
      return CallToolResult(
        isError: true,
        content: [TextContent(text: e.message)],
      );
    } finally {
      _idleMonitor.endRequest();
    }
  }
}

/// Convenience helper creating a [PetitParserMcpServer] wired to [channel].
PetitParserMcpServer createMcpServer(
  StreamChannel<String> channel, {
  PetitParserIdeService? service,
  Duration? idleTimeout,
  bool ownsService = true,
  bool allowLiveDart = false,
}) => PetitParserMcpServer.fromStreamChannel(
  channel,
  service: service,
  idleTimeout: idleTimeout,
  ownsService: ownsService,
  allowLiveDart: allowLiveDart,
);
