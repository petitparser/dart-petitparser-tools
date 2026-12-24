# Development

Guide for building, testing, and publishing **PetitParser Tools** (`petitparser_tools` and the `vscode/` extension).

See [DESIGN.md](DESIGN.md) for the technical architecture and soundness invariants, and [AGENTS.md](AGENTS.md) for coding and testing conventions.

## Architecture & Repository Layout

All Dart components live in one `petitparser_tools` package at the repository root alongside the TypeScript VS Code extension in `vscode/`:

```text
                    ┌──────────────────────────────────────────┐
                    │       petitparser_tools (Dart root)      │
                    │  • lib/main.dart (analysis_server_plugin)│
                    │  • lib/src/static_analysis/ (core engine)│
                    │  • lib/src/plugin/ (rules/fixes/assists) │
                    │  • lib/src/server/ (IDE RPC & MCP server)│
                    │  • lib/src/cli/ (init/configure/doctor)  │
                    └─────────────┬──────────────┬─────────────┘
                                  │              │ (bundled in VSIX
                                  ▼              │  + cached .dill)
                       dart analyze / IDEs ┌─────▼───────────────────────┐
                      (plugins: in root    │ vscode/ (PetitParser Tools) │
                       analysis_options)   │ Railroad · Dependencies ·   │
                                           │ Run · Debugger · CodeLens   │
                                           └─────────────────────────────┘
```

| Path | Purpose |
| :--- | :--- |
| `pubspec.yaml`, `lib/`, `bin/`, `test/` | Unified `petitparser_tools` Dart package exposing the analyzer plugin (`lib/main.dart`), static analysis core, IDE/MCP servers (`petitparser_ide_server`, `petitparser_mcp_server`), and CLI (`petitparser_tools`). |
| [`vscode/`](vscode/README.md) | Universal VS Code extension bundling `petitparser_tools` into `vscode/server/petitparser_tools/` (executed via the workspace Dart SDK with cached `.dill` snapshots in `globalStorageUri`). |
| [`DESIGN.md`](DESIGN.md) | Technical design, soundness invariants, and architecture reference. |
| [`AGENTS.md`](AGENTS.md) | Development charter and coding/testing conventions for Dart and TypeScript. |

## Corpus Validation

Audited against all **24 real-world grammar configurations across 17 language families** from [`dart-petitparser-examples`](https://github.com/petitparser/dart-petitparser-examples) (`bibtex`, `json`, `lisp`, `math`, `pascal`, `prolog`, `regexp`, `smalltalk`, `tabular`, `uri`, `gedcom`, `workbench` PEG/ABNF/ANTLR, `markdown`, `dart`, `python`):

- **0 crashes** across symbolic evaluation, `RuleAnalysis`, Railroad SVG, Dependency Graph, and Static Mode Run.
- **0 false-positive warnings** and **0 false-positive fatal errors** across all 24 configurations.
- Full cross-library evaluation resolves **0/245 opaque productions** on `DartGrammarDefinition`, while single-library analyzer plugin evaluation runs in `1–5 ms` (`0–2 µs` warm cache hit).

## Testing the Latest Code Locally

All commands below assume you start from the **repository root**.

### 1. Test the VS Code Extension Live (Dev Mode)

Build once, then launch an **Extension Development Host** pointed at any Dart project using `petitparser` (for example `../PetitParserExamples`):

```bash
dart pub get
npm --prefix vscode ci
npm --prefix vscode run build
code --extensionDevelopmentPath="$PWD/vscode" ../PetitParserExamples
```

*(Or open the `vscode/` folder in VS Code and press **`F5`** using `vscode/.vscode/launch.json`.)*

In dev mode, `sdkResolver.ts` runs `bin/petitparser_ide_server.dart` directly from your repository checkout and rebuilds the cached `.dill` snapshot whenever Dart sources change.

What to try once VS Code opens:

1. Open a grammar file (e.g. `lib/src/json/definition.dart`, `lib/src/uri/uri.dart`, or `lib/src/dart/grammar.dart`).
2. Click the **PetitParser** icon in the Activity Bar to inspect **Parsers** and **Parser Inspector** (`First consumers`, `Following consumers`, `Incoming references`, `Outgoing references`).
3. Click CodeLens actions (`Run`, `Debug`, `Inspect`, `Railroad`, `Dependencies`) above any production.
4. In **Run**, type input, switch between **Static** and **Live** (in a trusted workspace), toggle **Text**/**Tree** result views, scrub the time-travel **Debug** bar, or click **Debug in Dart** with a breakpoint inside a `.map(...)` callback.
5. **Edit-and-reload loop:**
   - After editing TypeScript in `vscode/`: run `npm --prefix vscode run build` and press **`Cmd+R`** / run **`Developer: Reload Window`** in the Extension Development Host.
   - After editing Dart in `lib/` or `bin/`: run **`PetitParser: Restart IDE Server`** from the Command Palette.

### 2. Test the Exact Packaged `.vsix`

To test the standalone universal `.vsix` artifact users receive from the Marketplace (with the bundled `server/petitparser_tools/` copy):

```bash
npm --prefix vscode run vscode:prepublish
npm --prefix vscode run package
code --install-extension vscode/petitparser-tools-*.vsix --force
```

Reload VS Code and open any PetitParser project. Remove it later with:

```bash
code --uninstall-extension lukas-renggli.petitparser-tools
```

### 3. Test the Analyzer Plugin Live (`dart analyze` & Quick Fixes)

In any Dart 3.14+ project, point its root `analysis_options.yaml` at your local checkout (adjust the relative path as needed):

```yaml
plugins:
  petitparser_tools:
    path: ../PetitParserTools
    diagnostics:
      character_repeater: true
      prefer_typed_sequence: true
```

Then run `dart analyze` in that project (or run **`Dart: Restart Analysis Server`** in VS Code) to exercise live warnings, lints, quick fixes, and assists against your local edits.

### 4. Test the CLI & MCP Server Locally

```bash
# Run directly from your local checkout
dart run bin/petitparser_tools.dart doctor --path ../PetitParserExamples
dart run bin/petitparser_tools.dart init --dry-run --path ../PetitParserExamples
dart run bin/petitparser_mcp_server.dart --help

# Or globally activate your local checkout to test `petitparser_tools` and `petitparser_mcp_server` on PATH
dart pub global activate --source path .
```

### 5. Run All Automated Dart & VS Code Test Suites

```bash
# Dart: resolve dependencies, verify formatting, static analysis, tests, and pub.dev metadata
dart pub get
dart format --output=none --set-exit-if-changed .
dart analyze --fatal-infos .
dart test
dart pub publish --dry-run

# VS Code extension: install dependencies, typecheck, build production bundle + server stage, and test
npm --prefix vscode ci
npm --prefix vscode run typecheck
npm --prefix vscode run vscode:prepublish
npm --prefix vscode test
```

> If [`dart-petitparser-examples`](https://github.com/petitparser/dart-petitparser-examples) is checked out as a sibling directory (`../PetitParserExamples`), `dart test` automatically runs the 24-configuration corpus audit (`test/static_analysis/corpus_validation_test.dart`).

## Publishing

### Publishing `petitparser_tools` to `pub.dev`

1. Update `version:` in `pubspec.yaml` and add release notes to `CHANGELOG.md`.
2. Run the full verification suite:

   ```bash
   dart pub get
   dart format --output=none --set-exit-if-changed .
   dart analyze --fatal-infos .
   dart test
   dart pub publish --dry-run
   ```

3. Verify the file list printed by `dart pub publish --dry-run` (`.pubignore` excludes `vscode/`, `docs/`, `DESIGN.md`, `AGENTS.md`, `DEVELOPMENT.md`, `.github/`, `coverage/`, `doc/api/`, and `analysis_options.yaml`).
4. Publish and tag:

   ```bash
   dart pub publish
   git tag v<version>
   git push origin v<version>
   ```

### Publishing the VS Code Extension (`vscode/`)

The extension is packaged as a single universal `.vsix` bundling `petitparser_tools` (`bin/` and `lib/`).

#### Option A: Automated Release via GitHub Actions (Recommended)

Visual Studio Marketplace publishing uses **OIDC Trusted Publishing** — no `VSCE_PAT` secret or Azure DevOps organization is required. Under publisher `lukas-renggli` at [marketplace.visualstudio.com/manage](https://marketplace.visualstudio.com/manage), a Trusted Publishing policy authorizes `petitparser/dart-petitparser-tools` workflow `release.yml`.

Optionally configure a repository secret in GitHub Settings → Secrets and variables → Actions:

- `OVSX_PAT` *(optional)* — Access token from [open-vsx.org](https://open-vsx.org/) to mirror releases to Open VSX (for Cursor, Windsurf, VSCodium, etc.).

Then bump `version` in `vscode/package.json` and `vscode/CHANGELOG.md`, commit, and push a tag matching `vscode-v*`:

```bash
git tag vscode-v0.1.0
git push origin vscode-v0.1.0
```

[`.github/workflows/release.yml`](.github/workflows/release.yml) runs `typecheck`, `vscode:prepublish`, `npm test`, packages the universal `.vsix`, publishes to Visual Studio Marketplace via `--oidc` (and Open VSX if `OVSX_PAT` is set), and attaches the `.vsix` to a GitHub Release. You can also trigger the workflow manually from the Actions tab (`workflow_dispatch`).

#### Option B: Manual Local Publish

1. Validate, build, test, and package the universal `.vsix`:

   ```bash
   npm --prefix vscode ci
   npm --prefix vscode run typecheck
   npm --prefix vscode run vscode:prepublish
   npm --prefix vscode test
   npm --prefix vscode run package
   ```

2. Upload `vscode/petitparser-tools-*.vsix` directly in the browser under publisher `lukas-renggli` at [marketplace.visualstudio.com/manage](https://marketplace.visualstudio.com/manage) (**+ New extension → Visual Studio Code** for the first release, or **... → Update** for subsequent versions).

3. *(Optional)* Publish the same `.vsix` to Open VSX:

   ```bash
   npx --yes ovsx publish vscode/petitparser-tools-*.vsix -p "$OVSX_PAT"
   ```

## Upstream `petitparser` Notes

Documentation and reflection proposals for [`petitparser/dart-petitparser`](https://github.com/petitparser/dart-petitparser) are maintained in:

- [docs/petitparser-readme-snippet.md](docs/petitparser-readme-snippet.md) — `Install in VS Code` badge and quick onboarding section for `package:petitparser`'s README.
- [docs/upstream-petitparser-proposal.md](docs/upstream-petitparser-proposal.md) — Structured `LinterIssue` metadata, bucketed `O(N)` `DuplicateParser` / `RemoveDuplicate`, optional labeling during reference resolution (`resolve()` / `GrammarDefinition.build()`), `DuplicateParser` subtree-size threshold & maximal-subtree suppression, PEG-aware `OverlappingChoice`, and `UnusedResult` / `UnnecessaryFlatten` boundary respect.
