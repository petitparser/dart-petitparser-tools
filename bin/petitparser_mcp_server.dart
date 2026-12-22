import 'dart:io';

import 'package:args/args.dart';
import 'package:dart_mcp/stdio.dart';
import 'package:petitparser_tools/src/server/mcp_server.dart';
import 'package:petitparser_tools/src/server/rpc_framing.dart';

Future<void> main(List<String> args) async {
  final parser = ArgParser()
    ..addOption(
      'idle-timeout',
      defaultsTo: '0',
      help:
          'Optional idle shutdown timeout in seconds (0 disables automatic '
          'shutdown, recommended for long-lived MCP hosts).',
    )
    ..addFlag(
      'allow-live-dart',
      negatable: false,
      help:
          'Opt-in flag allowing mode="live" in petitparser_run_sample '
          '(trusted workspaces only; compiles and executes user Dart parsers).',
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
      ..writeln('Usage: petitparser_mcp_server [options]')
      ..writeln()
      ..writeln(parser.usage);
    return;
  }

  final idleSeconds = int.tryParse(results.option('idle-timeout') ?? '0');
  if (idleSeconds == null || idleSeconds < 0) {
    stderr.writeln('Error: --idle-timeout must be a non-negative integer.');
    exitCode = 64;
    return;
  }
  final idleTimeout = idleSeconds == 0 ? null : Duration(seconds: idleSeconds);

  final safeOut = safeByteSink(stdout, onFlush: stdout.flush);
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
