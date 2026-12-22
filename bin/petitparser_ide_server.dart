import 'dart:io';

import 'package:args/args.dart';
import 'package:dart_mcp/stdio.dart';
import 'package:petitparser_tools/src/server/mcp_server.dart';
import 'package:petitparser_tools/src/server/rpc_framing.dart';
import 'package:petitparser_tools/src/server/rpc_server.dart';

Future<void> main(List<String> args) async {
  final parser = ArgParser()
    ..addFlag(
      'mcp',
      negatable: false,
      help: 'Run in MCP stdio server mode instead of IDE JSON-RPC mode.',
    )
    ..addFlag(
      'allow-live-dart',
      negatable: false,
      help:
          'Allow mode="live" execution in --mcp mode (trusted workspaces '
          'only; compiles and executes user Dart parsers).',
    )
    ..addOption(
      'framing',
      allowed: const ['lsp', 'line'],
      defaultsTo: 'lsp',
      help:
          'JSON-RPC framing format for IDE mode (lsp Content-Length or line).',
    )
    ..addOption(
      'idle-timeout',
      defaultsTo: '600',
      help: 'Idle shutdown timeout in seconds (0 disables automatic shutdown).',
    )
    ..addFlag('help', abbr: 'h', negatable: false, help: 'Show usage.');

  late final ArgResults results;
  try {
    results = parser.parse(args);
  } on FormatException catch (e) {
    stderr
      ..writeln('Error: ${e.message}')
      ..writeln(parser.usage);
    exitCode = 64;
    return;
  }

  if (results.flag('help')) {
    stdout
      ..writeln('Usage: petitparser_ide_server [options]')
      ..writeln()
      ..writeln(parser.usage);
    return;
  }

  final idleSeconds = int.tryParse(results.option('idle-timeout') ?? '600');
  if (idleSeconds == null || idleSeconds < 0) {
    stderr.writeln('Error: --idle-timeout must be a non-negative integer.');
    exitCode = 64;
    return;
  }
  final idleTimeout = idleSeconds == 0 ? null : Duration(seconds: idleSeconds);

  final safeOut = safeByteSink(stdout, onFlush: stdout.flush);

  if (results.flag('mcp')) {
    final channel = stdioChannel(input: stdin, output: safeOut);
    final mcpServer = PetitParserMcpServer.fromStreamChannel(
      channel,
      idleTimeout: idleTimeout,
      allowLiveDart: results.flag('allow-live-dart'),
    );
    await mcpServer.done;
    await mcpServer.shutdown();
    await safeOut.close();
    exit(exitCode);
  }

  final framing = results.option('framing') == 'line'
      ? RpcFraming.line
      : RpcFraming.lsp;
  final channel = framing == RpcFraming.line
      ? lineFramedChannel(input: stdin, output: safeOut)
      : lspFramedChannel(input: stdin, output: safeOut);

  final rpcServer = PetitParserRpcServer(channel, idleTimeout: idleTimeout);
  await rpcServer.listen();
  await safeOut.close();
  exit(exitCode);
}
