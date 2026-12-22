# petitparser_tools

Lean, zero-analyzer-dependency CLI (`sdk: ^3.14.0`) for onboarding and managing `petitparser_analyzer_plugin` across Dart and Flutter repositories.

## Commands

```bash
# Enable petitparser_analyzer_plugin in root analysis_options.yaml
petitparser_tools init

# Enable plugin + curated opt-in lints + VS Code team recommendation
petitparser_tools init --recommended --vscode

# Automatically wire relative includes into shadowing nested analysis_options.yaml files
petitparser_tools init --fix-nested

# Preview changes without writing to disk
petitparser_tools init --dry-run

# Verify SDK floor (>= Dart 3.14), plugin placement, and nested shadowing
petitparser_tools doctor

# Cleanly remove plugin configuration (never leaving a bare empty `plugins:` key)
petitparser_tools remove --vscode
```
