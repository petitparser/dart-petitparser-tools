import 'dart:io';

import 'package:petitparser_tools/petitparser_tools.dart';

Future<void> main(List<String> args) async {
  exitCode = await runPetitParserTools(args);
}
