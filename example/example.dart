/// Demonstrates programmatic static analysis, Railroad SVG rendering, and
/// Static Mode execution using `petitparser_tools`.
///
/// To enable the analyzer plugin in your Dart project, add it to your root
/// `analysis_options.yaml`:
///
/// ```yaml
/// plugins:
///   petitparser_tools: ^0.1.0
/// ```
///
/// To install the CLI (`init`, `configure`, `doctor`, `upgrade`, `remove`,
/// `import`) and standalone MCP server:
///
/// ```sh
/// dart pub global activate petitparser_tools
/// petitparser_tools init
/// ```
library;

import 'package:petitparser/petitparser.dart';
import 'package:petitparser_tools/petitparser_tools.dart';

void main() {
  final identifier = seq2(
    letter(),
    word().star(),
  ).flatten(message: 'identifier expected');

  final origins = ParserOriginMap();
  final standalone = EvaluatedStandaloneParser(
    name: 'identifier',
    filePath: 'example/example.dart',
    origin: const AstSpan(
      filePath: 'example/example.dart',
      offset: 0,
      length: 0,
    ),
    parser: identifier,
    skipUnnecessaryResolvable: false,
    unresolvedUserSettables: const [],
    skippedActionKinds: const {},
  );
  final evaluation = SymbolicEvaluationResult(
    grammars: const [],
    standaloneParsers: [standalone],
    origins: origins,
  );
  final issues = GraphCorrectnessLinter.lint(evaluation);
  print('Correctness warnings: ${issues.length}');

  final railroad = RailroadSvgRenderer.renderParser(
    identifier,
    origins: origins,
  );
  print(
    'Railroad SVG: ${railroad.width.round()}x${railroad.height.round()} '
    '(${railroad.svg.length} bytes)',
  );

  final result = StaticRunner.runStandalone(
    standalone,
    'hello42',
    origins: origins,
  );
  print(
    'Static run: success=${result.isSuccess}, '
    'steps=${result.totalSteps}, '
    'value=${result.valuePreview}',
  );
}
