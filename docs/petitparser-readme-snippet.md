# Ready-to-Apply Snippet for `petitparser/dart-petitparser` `README.md`

> **Note:** Apply these snippets to `petitparser/dart-petitparser` once the VS Code extension and `pub.dev` package (`petitparser_tools`) are published.

## 1. Header Badge

Add alongside the existing badges at the top of `README.md`:

```markdown
[![Install in VS Code](https://img.shields.io/badge/VS%20Code-Install%20PetitParser%20Tools-007ACC?logo=visualstudiocode&logoColor=white)](vscode:extension/lukas-renggli.petitparser-tools)
```

## 2. IDE & Static Analysis Tooling Section

Add near the Quick Start / Debugging sections of `README.md`:

```markdown
## 🛠️ IDE & Static Analysis Tooling

[PetitParser Tools](https://github.com/petitparser/dart-petitparser-tools) adds real-time grammar diagnostics, quick fixes, Railroad & Dependency visualizers, an interactive Play & time-travel debugger, and an MCP server — directly on your plain Dart `GrammarDefinition` and `Parser` code.

[![Install in VS Code](https://img.shields.io/badge/VS%20Code-Install%20Extension-007ACC?logo=visualstudiocode&logoColor=white)](vscode:extension/lukas-renggli.petitparser-tools)

- **VS Code:** Install **[PetitParser Tools](vscode:extension/lukas-renggli.petitparser-tools)** and run **`PetitParser: Enable in Project`** to enable the analyzer plugin automatically.
- **CLI (any Dart or Flutter project):**

  ```bash
  dart pub global activate petitparser_tools
  petitparser_tools init
  ```

- **CI / IntelliJ / Android Studio (`analysis_options.yaml`):**

  ```yaml
  plugins:
    petitparser_tools: ^0.1.0
  ```

  No `pubspec.yaml` changes or dependency version conflicts — `dart analyze` and `flutter analyze` resolve the plugin automatically.
```
