/// Static analysis, analyzer plugin, IDE/MCP server, and CLI for PetitParser.
library;

export 'main.dart' show plugin;
export 'src/cli/cli_runner.dart';
export 'src/cli/constants.dart';
export 'src/cli/doctor.dart';
export 'src/cli/options_patcher.dart';
export 'src/cli/pub_dev_client.dart';
export 'src/cli/root_resolver.dart';
export 'src/cli/vscode_helper.dart';
export 'src/grammar/grammar.dart';
export 'src/plugin/plugin.dart' show PetitParserPlugin;
export 'src/server/grammar_file_loader.dart';
export 'src/server/ide_service.dart';
export 'src/server/idle_monitor.dart';
export 'src/server/live_debug_harness.dart';
export 'src/server/live_eligibility.dart';
export 'src/server/live_runner.dart';
export 'src/server/mcp_server.dart';
export 'src/server/rpc_framing.dart';
export 'src/server/rpc_server.dart';
export 'src/server/worker_isolate.dart';
export 'src/server/workspace_manager.dart';
export 'src/static_analysis/static_analysis.dart';
