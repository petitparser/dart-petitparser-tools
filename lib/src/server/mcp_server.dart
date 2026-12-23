import 'dart:async';
import 'dart:convert';

import 'package:dart_mcp/server.dart';
import 'package:stream_channel/stream_channel.dart';

import 'ide_service.dart';
import 'idle_monitor.dart';
import 'live_runner.dart';
import 'worker_isolate.dart';

/// Thin MCP stdio server delegating directly to [PetitParserIdeService].
///
/// Exposes read-only static grammar introspection, program-wide parser
/// discovery + dependency resolution + recommendations, production inspection,
/// dependency graph exports, and safe Static Mode execution by default (never
/// executing arbitrary user Dart code unless explicitly opted in via
/// [allowLive] / `--allow-live`).
final class PetitParserMcpServer extends MCPServer with ToolsSupport {
  PetitParserMcpServer.fromStreamChannel(
    super.channel, {
    PetitParserIdeService? service,
    Duration? idleTimeout,
    this.ownsService = true,
    this.allowLive = false,
    super.protocolLogSink,
  }) : service = service ?? PetitParserIdeService(),
       super.fromStreamChannel(
         implementation: Implementation(
           name: 'petitparser-tools',
           version: '0.1.0',
         ),
         instructions:
             'Static PetitParser grammar analysis, program-wide parser '
             'discovery, dependency resolution, recommendations, production '
             'inspection, dependency graphs, safe Static Mode execution over '
             'standard Dart files, and importing external grammars (ANTLR4, '
             'ABNF, Yacc/Bison, Tree-sitter) via petitparser_import_grammar'
             '${allowLive ? ' (Live mode enabled via --allow-live).' : '.'}',
       ) {
    _idleMonitor = IdleMonitor(
      timeout: idleTimeout,
      onIdle: () => unawaited(shutdown()),
    );
  }

  /// Shared analysis, discovery, graph, and run service.
  final PetitParserIdeService service;

  /// Whether [shutdown] should also dispose [service].
  final bool ownsService;

  /// Whether `petitparser_run` permits `mode: "live"` execution (must
  /// only be enabled via explicit `--allow-live` in a trusted workspace).
  final bool allowLive;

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
          includeSharedSubparserRecommendations:
              args['includeSharedSubparserRecommendations'] as bool? ?? true,
        );
      }),
    );

    registerTool(
      Tool(
        name: 'petitparser_inspect_grammar',
        description:
            'Inspect GrammarDefinition classes, mixins, and implicit grammars '
            '(with full async cross-library mixin resolution), productions, '
            'nullability, cycles, unreachable productions, parametrized '
            'productions, standalone parsers, and opaque/skipped-action sites '
            'for a .dart file.',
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
            'Compute attributed first and following consumers (with owning '
            'Dart production names and source spans), calling and called '
            'productions, and call-site spans for a specific production.',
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
            'Extract a grammar production dependency graph with Tarjan SCC '
            'cycles, optional ±hop neighborhood scoping around a focusRule, '
            'and JSON / Mermaid / DOT / SVG outputs.',
        inputSchema: Schema.object(
          properties: {
            'filePath': Schema.string(
              description: 'Absolute path to the .dart file.',
            ),
            'grammarName': Schema.string(
              description: 'Optional GrammarDefinition/mixin class name.',
            ),
            'focusRule': Schema.string(
              description:
                  'Optional production name for ±hop neighborhood scoping.',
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
        name: 'petitparser_run',
        description:
            'Run an input string against a PetitParser grammar or standalone '
            'parser. Runs in safe Static Mode by default (zero arbitrary user '
            'Dart code execution). Pass mode="live" only when the MCP server '
            'was launched with --allow-live in a trusted workspace to '
            'execute real .map/.where/custom Parser code and live '
            'Analyzer(liveParser) reflection.',
        inputSchema: Schema.object(
          properties: {
            'filePath': Schema.string(
              description: 'Absolute path to the .dart file.',
            ),
            'input': Schema.string(description: 'Input text to parse.'),
            'grammarName': Schema.string(
              description: 'Optional GrammarDefinition/mixin class name.',
            ),
            'ruleName': Schema.string(
              description: 'Optional non-parametrized production name.',
            ),
            'parserName': Schema.string(
              description: 'Optional standalone parser name.',
            ),
            'mode': Schema.string(
              description:
                  'Execution mode: "static" (default, safe zero-code-execution) '
                  'or "live" (requires --allow-live).',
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
        if (mode == 'live' && !allowLive) {
          throw StateError(
            'Live mode is disabled in petitparser_mcp_server. Launch the '
            'MCP server with --allow-live in a trusted workspace to '
            'enable mode="live".',
          );
        }
        return service.runParser(
          filePath: args['filePath'] as String,
          input: args['input'] as String,
          grammarName: args['grammarName'] as String?,
          ruleName: args['ruleName'] as String?,
          parserName: args['parserName'] as String?,
          mode: mode,
          allowLive: allowLive && mode == 'live',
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
        name: 'petitparser_import_grammar',
        description:
            'Import external grammar definitions (ANTLR4 .g4 single or split '
            'lexer/parser, ABNF, Yacc/Bison, Tree-sitter grammar.js or '
            'grammar.json) into Dart 3 GrammarDefinition code and optional '
            'GrammarModel JSON IR.',
        inputSchema: Schema.object(
          properties: {
            'format': Schema.string(
              description:
                  'Optional format override: "auto", "antlr", "abnf", "yacc", '
                  '"tree-sitter", or "tree-sitter-json".',
            ),
            'filePaths': Schema.list(
              items: Schema.string(),
              description:
                  'Absolute paths to grammar files (pass multiple for split '
                  'ANTLR4 lexer/parser grammars).',
            ),
            'sources': Schema.list(
              items: Schema.object(
                properties: {
                  'content': Schema.string(description: 'Raw grammar text.'),
                  'name': Schema.string(description: 'Optional grammar name.'),
                  'path': Schema.string(description: 'Optional logical path.'),
                },
                required: ['content'],
              ),
              description: 'Inline grammar source objects.',
            ),
            'searchPaths': Schema.list(
              items: Schema.string(),
              description:
                  'Extra directories for resolving split ANTLR4 dependencies.',
            ),
            'className': Schema.string(
              description: 'Override generated GrammarDefinition class name.',
            ),
            'startRule': Schema.string(
              description: 'Override start production name.',
            ),
            'triviaStrategy': Schema.string(
              description: '"trim" (default) or "preserve".',
            ),
            'namingConvention': Schema.string(
              description: '"camel" (default) or "preserve".',
            ),
            'eliminateLeftRecursion': Schema.bool(
              description: 'Eliminate direct left recursion (default true).',
            ),
            'includeDartCode': Schema.bool(
              description: 'Include exported Dart code (default true).',
            ),
            'includeModelJson': Schema.bool(
              description: 'Include GrammarModel JSON IR (default false).',
            ),
            'emitEndOnStart': Schema.bool(
              description: 'Append .end() to effective start() (default true).',
            ),
            'runStaticAnalysis': Schema.bool(
              description:
                  'Run static graph lints on the model (default false).',
            ),
          },
        ),
      ),
      (request) => _runTool(() {
        final args = request.arguments ?? const <String, Object?>{};
        final filePaths =
            (args['filePaths'] as List?)?.cast<String>() ?? const [];
        final rawSources = args['sources'] as List?;
        final sources = rawSources == null
            ? const <Map<String, String>>[]
            : rawSources
                  .cast<Map<String, Object?>>()
                  .map(
                    (m) => <String, String>{
                      for (final e in m.entries)
                        if (e.value is String) e.key: e.value! as String,
                    },
                  )
                  .toList(growable: false);
        final searchPaths =
            (args['searchPaths'] as List?)?.cast<String>() ?? const [];
        return service.importGrammar(
          format: args['format'] as String?,
          filePaths: filePaths,
          sources: sources,
          searchPaths: searchPaths,
          className: args['className'] as String?,
          startRule: args['startRule'] as String?,
          triviaStrategy: args['triviaStrategy'] as String? ?? 'trim',
          namingConvention: args['namingConvention'] as String? ?? 'camel',
          eliminateLeftRecursion:
              args['eliminateLeftRecursion'] as bool? ?? true,
          includeDartCode: args['includeDartCode'] as bool? ?? true,
          includeModelJson: args['includeModelJson'] as bool? ?? false,
          emitEndOnStart: args['emitEndOnStart'] as bool? ?? true,
          runStaticAnalysis: args['runStaticAnalysis'] as bool? ?? false,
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
    } on LiveRunnerException catch (e) {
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
  bool allowLive = false,
}) => PetitParserMcpServer.fromStreamChannel(
  channel,
  service: service,
  idleTimeout: idleTimeout,
  ownsService: ownsService,
  allowLive: allowLive,
);
