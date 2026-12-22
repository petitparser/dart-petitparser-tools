## 0.1.0

* Initial release of the zero-analyzer-dependency onboarding and lifecycle CLI for PetitParser tooling.
* `init` command with comment-preserving `analysis_options.yaml` patching, Pub Workspace root resolution, shadowing nested options detection (`--fix-nested`), `--recommended`, `--vscode`, `--install-vscode`, `--all`, and `--dry-run`.
* `configure` command supporting interactive and non-interactive lint presets (`recommended`, `strict`, `minimal`), rule toggling, severity overrides, and `--list`.
* `upgrade` command checking `pub.dev` (or explicit `--to`) and updating version constraints while preserving comments and `diagnostics:`.
* `doctor` and `remove` commands for SDK/placement diagnostics and clean uninstall without leaving bare empty `plugins:` keys.
