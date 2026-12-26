/// Static analysis, analyzer plugin, IDE/MCP server, and CLI for PetitParser.
library;

export 'src/cli/cli_runner.dart' show CliOutput, runPetitParserTools;
export 'src/cli/constants.dart';
export 'src/grammar/grammar.dart';
export 'src/plugin/plugin.dart' show PetitParserPlugin;
export 'src/server/ide_service.dart';
export 'src/server/live_eligibility.dart';
export 'src/server/live_runner.dart';
export 'src/server/mcp_server.dart';
export 'src/server/rpc_server.dart';
export 'src/server/worker_isolate.dart';
export 'src/server/workspace_manager.dart';
export 'src/static_analysis/static_analysis.dart'
    hide
        ConstantEval,
        FastLayeredLayout,
        UnitGraphCache,
        buildRunValueTree,
        renderProgressSvg;
