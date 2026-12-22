import 'dart:io';

import 'package:petitparser_tools/src/cli/cli_runner.dart';

Future<void> main(List<String> args) async {
  exitCode = await runPetitParserTools(args);
}
