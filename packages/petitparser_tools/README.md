# petitparser_tools

Lean, zero-analyzer-dependency CLI for onboarding, configuring, diagnosing, upgrading, and removing `petitparser_analyzer_plugin` across Dart and Flutter repositories.

## Install

```bash
dart pub global activate petitparser_tools
```

## Commands

```bash
# Enable petitparser_analyzer_plugin in root analysis_options.yaml
petitparser_tools init

# Enable plugin + curated opt-in lints + VS Code team recommendation
petitparser_tools init --recommended --vscode

# Enable plugin and install the VS Code extension via an available editor CLI
petitparser_tools init --install-vscode

# Automatically wire relative includes into shadowing nested analysis_options.yaml files
petitparser_tools init --fix-nested

# Preview changes without writing to disk
petitparser_tools init --dry-run

# Interactively toggle lint presets, rules, and severity overrides
petitparser_tools configure

# Apply a diagnostics preset or custom severities non-interactively
petitparser_tools configure --preset strict
petitparser_tools configure --enable duplicate_parser --severity unused_production=ignore
petitparser_tools configure --list

# Check pub.dev for the latest petitparser_analyzer_plugin release and update analysis_options.yaml
petitparser_tools upgrade
petitparser_tools upgrade --dry-run
petitparser_tools upgrade --to ^0.2.0

# Verify SDK floor, plugin placement, and nested shadowing
petitparser_tools doctor

# Cleanly remove plugin configuration (never leaving a bare empty `plugins:` key)
petitparser_tools remove --vscode
```
