# PetitParserTools

Clean-slate Dart tooling suite for [PetitParser](https://pub.dev/packages/petitparser) built directly on standard Dart source code (`GrammarDefinition`, mixins, `ExpressionBuilder`, and plain `Parser` expressions) with no separate `.peg` DSL.

See [DESIGN.md](DESIGN.md) for the full technical architecture and roadmap.

## Workspace Packages

| Package | Description |
| :--- | :--- |
| [`packages/petitparser_static_analysis`](packages/petitparser_static_analysis/README.md) | Shared pure-Dart static analysis core (`PetitParserTypeChecker`, `ConstantEval`, `PatternValidator`). Zero `analysis_server_plugin` or IDE dependencies. |
| [`packages/petitparser_analyzer_plugin`](packages/petitparser_analyzer_plugin/README.md) | First-party Dart 3.10+ `analysis_server_plugin` delivering static diagnostics, quick fixes ("Fix" & "Fix all in file"), and context-menu assists across IDEs, CI (`dart analyze` / `flutter analyze`), and `dart mcp-server`. |
| [`packages/petitparser_tools`](packages/petitparser_tools/README.md) | Zero-analyzer-dependency CLI (`init`, `doctor`, `remove`) for comment-preserving `analysis_options.yaml` setup, Pub Workspace root discovery, and shadowing nested options detection. |

## Development

```bash
# Resolve workspace dependencies
dart pub get

# Analyze all packages
dart analyze

# Run all test suites
dart test packages/petitparser_static_analysis packages/petitparser_analyzer_plugin packages/petitparser_tools
```
