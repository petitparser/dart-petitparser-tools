import * as fs from 'node:fs';
import * as path from 'node:path';
import * as vscode from 'vscode';

import {
  addIncludeToNested,
  addVsCodeRecommendation,
  ANALYZER_LINT_RULES,
  compareSemver,
  configureDiagnostics,
  CRITICAL_WARNING_RULES,
  DEFAULT_PLUGIN_VERSION,
  DiagnosticSeverityValue,
  enablePlugin,
  findShadowingNestedOptions,
  inspectPluginConfig,
  MIN_DART_SDK,
  PLUGIN_PACKAGE_NAME,
  RECOMMENDED_LINT_RULES,
  removePlugin,
  removeVsCodeRecommendation,
  resolveTargetRoots,
  ShadowingOptionsFile,
  TargetRoot,
  VSCODE_EXTENSION_ID,
} from './onboardingCore';
import { PetitParserServerClient } from './serverClient';

const PROMPT_DISMISSED_KEY = 'petitparser.onboarding.promptDismissed';

export class OnboardingManager {
  private promptShownThisSession = false;

  constructor(
    private readonly context: vscode.ExtensionContext,
    private readonly serverClient: PetitParserServerClient,
  ) {}

  /**
   * Non-nagging, Workspace-Trust-gated onboarding check invoked lazily when a
   * Dart PetitParser project is opened.
   */
  async maybePromptForOnboarding(): Promise<void> {
    if (this.promptShownThisSession) return;
    if (!vscode.workspace.isTrusted) return;

    const config = vscode.workspace.getConfiguration('petitparser.onboarding');
    if (!config.get<boolean>('promptToEnableAnalyzerPlugin', true)) return;
    if (this.context.workspaceState.get<boolean>(PROMPT_DISMISSED_KEY, false)) {
      return;
    }

    const roots = this.discoverWorkspaceTargets();
    if (roots.length === 0) return;

    const unconfigured = roots.filter((root) => {
      const content = readFileIfExists(root.analysisOptionsPath);
      const info = inspectPluginConfig(content);
      return !info.isConfigured || !info.hasValidSource;
    });
    if (unconfigured.length === 0) return;

    this.promptShownThisSession = true;
    const choice = await vscode.window.showInformationMessage(
      'This project uses PetitParser. Enable the PetitParser Analyzer Plugin for live grammar diagnostics, quick fixes, and CI checks?',
      'Enable in Project',
      'Enable + Recommend for Team',
      'Not Now',
      "Don't Ask Again",
    );

    if (choice === 'Enable in Project') {
      await this.enableInProject({ recommendForTeam: false });
    } else if (choice === 'Enable + Recommend for Team') {
      await this.enableInProject({ recommendForTeam: true });
    } else if (choice === "Don't Ask Again") {
      await this.context.workspaceState.update(PROMPT_DISMISSED_KEY, true);
    }
  }

  /**
   * Command: `PetitParser: Enable in Project` (and `With Team Recommendation`).
   */
  async enableInProject(options: { recommendForTeam: boolean }): Promise<void> {
    if (!this.requireTrustedWorkspace('enabling the PetitParser Analyzer Plugin')) {
      return;
    }
    if (!(await this.checkDartSdkFloor())) {
      return;
    }

    const selectedRoots = await this.pickTargetRoots(
      'Select PetitParser project root(s) to enable petitparser_tools',
    );
    if (!selectedRoots || selectedRoots.length === 0) return;

    const pluginVersion = vscode.workspace
      .getConfiguration('petitparser.onboarding')
      .get<string>('pluginVersion', DEFAULT_PLUGIN_VERSION);

    let anyModified = false;
    const warnings: string[] = [];
    const shadowingFiles: ShadowingOptionsFile[] = [];

    for (const root of selectedRoots) {
      try {
        const existing = readFileIfExists(root.analysisOptionsPath);
        const result = enablePlugin(existing, {
          pluginVersion,
          recommended: false,
          baseDir: root.rootDir,
        });
        warnings.push(...result.warnings);

        if (result.changed) {
          fs.writeFileSync(root.analysisOptionsPath, result.updatedContent, 'utf8');
          anyModified = true;
        }

        if (options.recommendForTeam) {
          const extJsonPath = path.join(root.rootDir, '.vscode', 'extensions.json');
          const extContent = readFileIfExists(extJsonPath);
          const extPatch = addVsCodeRecommendation(extContent, VSCODE_EXTENSION_ID);
          if (extPatch.changed) {
            fs.mkdirSync(path.dirname(extJsonPath), { recursive: true });
            fs.writeFileSync(extJsonPath, extPatch.updatedContent, 'utf8');
          }
        }

        shadowingFiles.push(...findShadowingNestedOptions(root.rootDir));
      } catch (err) {
        void vscode.window.showErrorMessage(
          `PetitParser: Failed to update ${root.analysisOptionsPath}: ${err instanceof Error ? err.message : String(err)}`,
        );
      }
    }

    for (const warning of warnings) {
      void vscode.window.showWarningMessage(`PetitParser: ${warning}`);
    }

    if (shadowingFiles.length > 0) {
      const patchedNested =
        await this.handleShadowingNestedOptions(shadowingFiles);
      if (patchedNested) {
        anyModified = true;
      }
    }

    if (anyModified) {
      await this.restartDartAnalysisServer(
        `Enabled ${PLUGIN_PACKAGE_NAME} in analysis_options.yaml.`,
      );
    } else {
      const action = await vscode.window.showInformationMessage(
        `${PLUGIN_PACKAGE_NAME} is already configured in this project.`,
        'Configure Analyzer Lints',
      );
      if (action === 'Configure Analyzer Lints') {
        await this.configureAnalyzerLints();
      }
    }
  }

  /**
   * Command: `PetitParser: Configure Analyzer Lints`.
   */
  async configureAnalyzerLints(): Promise<void> {
    if (!this.requireTrustedWorkspace('configuring PetitParser analyzer lints')) {
      return;
    }

    const roots = await this.pickTargetRoots(
      'Select project root to configure PetitParser analyzer lints',
      { single: true },
    );
    if (!roots || roots.length === 0) return;
    const root = roots[0];

    const existing = readFileIfExists(root.analysisOptionsPath) ?? '';
    const inspection = inspectPluginConfig(existing);

    const mode = await vscode.window.showQuickPick(
      [
        {
          label: '$(check-all) Apply Recommended Lint Preset',
          description: `${RECOMMENDED_LINT_RULES.length} curated performance & idiomatic lints`,
          id: 'recommended',
        },
        {
          label: '$(checklist) Toggle Individual Opt-In Lint Rules',
          description: `${ANALYZER_LINT_RULES.length} configurable lint rules`,
          id: 'individual',
        },
        {
          label: '$(error) Promote Critical Warnings to Error (Strict CI)',
          description: `${CRITICAL_WARNING_RULES.length} crash/infinite-loop warnings -> error`,
          id: 'promote_errors',
        },
      ],
      {
        title: 'PetitParser: Configure Analyzer Lints',
        placeHolder: 'Choose how to configure diagnostics in analysis_options.yaml',
      },
    );
    if (!mode) return;

    const pluginVersion = vscode.workspace
      .getConfiguration('petitparser.onboarding')
      .get<string>('pluginVersion', DEFAULT_PLUGIN_VERSION);

    let updates: Record<string, DiagnosticSeverityValue | null> = {};

    if (mode.id === 'recommended') {
      for (const rule of RECOMMENDED_LINT_RULES) {
        updates[rule] = true;
      }
    } else if (mode.id === 'promote_errors') {
      for (const rule of CRITICAL_WARNING_RULES) {
        updates[rule] = 'error';
      }
    } else {
      interface RulePickItem extends vscode.QuickPickItem {
        ruleCode: string;
      }
      const items: RulePickItem[] = [...ANALYZER_LINT_RULES]
        .sort((a, b) => a.code.localeCompare(b.code))
        .map((rule) => {
        const current = inspection.diagnostics[rule.code];
        const enabled =
          current === true ||
          current === 'error' ||
          current === 'warning' ||
          current === 'info';
        const tags: string[] = [];
        if (rule.recommended) tags.push('recommended');
        if (rule.expensive) tags.push('opt-in');
        return {
          label: rule.code,
          description: tags.join(', '),
          detail: rule.summary,
          picked: enabled,
          ruleCode: rule.code,
        };
      });

      const picked = await vscode.window.showQuickPick(items, {
        title: 'Select Opt-In PetitParser Lint Rules',
        canPickMany: true,
        matchOnDescription: true,
        matchOnDetail: true,
      });
      if (!picked) return;

      const selectedSet = new Set(picked.map((p) => p.ruleCode));
      for (const rule of ANALYZER_LINT_RULES) {
        if (selectedSet.has(rule.code)) {
          const existingVal = inspection.diagnostics[rule.code];
          updates[rule.code] =
            existingVal === 'error' ||
            existingVal === 'warning' ||
            existingVal === 'info'
              ? existingVal
              : true;
        } else if (rule.code in inspection.diagnostics) {
          updates[rule.code] = null;
        }
      }
    }

    let result;
    try {
      result = configureDiagnostics(existing, updates, {
        pluginVersion,
        baseDir: root.rootDir,
      });
    } catch (err) {
      void vscode.window.showErrorMessage(
        `PetitParser: Failed to update ${root.analysisOptionsPath}: ${err instanceof Error ? err.message : String(err)}`,
      );
      return;
    }
    for (const warning of result.warnings) {
      void vscode.window.showWarningMessage(`PetitParser: ${warning}`);
    }

    if (result.changed) {
      try {
        fs.writeFileSync(root.analysisOptionsPath, result.updatedContent, 'utf8');
      } catch (err) {
        void vscode.window.showErrorMessage(
          `PetitParser: Failed to write ${root.analysisOptionsPath}: ${err instanceof Error ? err.message : String(err)}`,
        );
        return;
      }
      await this.restartDartAnalysisServer(
        'Updated PetitParser analyzer lints in analysis_options.yaml.',
      );
    } else {
      void vscode.window.showInformationMessage(
        'No changes were needed in analysis_options.yaml.',
      );
    }
  }

  /**
   * Command: `PetitParser: Remove from Project`.
   */
  async removeFromProject(): Promise<void> {
    if (!this.requireTrustedWorkspace('removing PetitParser configuration')) {
      return;
    }

    const selectedRoots = await this.pickTargetRoots(
      'Select project root(s) to remove petitparser_tools',
    );
    if (!selectedRoots || selectedRoots.length === 0) return;

    let anyModified = false;
    for (const root of selectedRoots) {
      const existing = readFileIfExists(root.analysisOptionsPath);
      if (existing !== null) {
        const result = removePlugin(existing);
        if (result.changed) {
          if (result.updatedContent.trim().length === 0) {
            fs.rmSync(root.analysisOptionsPath, { force: true });
          } else {
            fs.writeFileSync(
              root.analysisOptionsPath,
              result.updatedContent,
              'utf8',
            );
          }
          anyModified = true;
        }
      }

      // Clean `.vscode/extensions.json` recommendation if present.
      const extJsonPath = path.join(root.rootDir, '.vscode', 'extensions.json');
      const extContent = readFileIfExists(extJsonPath);
      if (extContent !== null) {
        const extPatch = removeVsCodeRecommendation(
          extContent,
          VSCODE_EXTENSION_ID,
        );
        if (extPatch.changed) {
          if (extPatch.shouldDeleteFile) {
            fs.rmSync(extJsonPath, { force: true });
          } else {
            fs.writeFileSync(extJsonPath, extPatch.updatedContent, 'utf8');
          }
        }
      }

      // Clean ephemeral `.dart_tool/petitparser_ide/` runner artifacts if present.
      const ephemeralDir = path.join(root.rootDir, '.dart_tool', 'petitparser_ide');
      if (fs.existsSync(ephemeralDir)) {
        fs.rmSync(ephemeralDir, { recursive: true, force: true });
      }
    }

    if (anyModified) {
      await this.restartDartAnalysisServer(
        `Removed ${PLUGIN_PACKAGE_NAME} from analysis_options.yaml.`,
      );
    } else {
      void vscode.window.showInformationMessage(
        `${PLUGIN_PACKAGE_NAME} was not configured in the selected project root(s).`,
      );
    }
  }

  // ---------------------------------------------------------------------------
  // Internal helpers
  // ---------------------------------------------------------------------------

  private discoverWorkspaceTargets(): TargetRoot[] {
    const folderPaths = (vscode.workspace.workspaceFolders ?? []).map(
      (f) => f.uri.fsPath,
    );
    const activePath = vscode.window.activeTextEditor?.document.uri.fsPath;
    if (activePath && vscode.window.activeTextEditor?.document.uri.scheme === 'file') {
      folderPaths.push(path.dirname(activePath));
    }
    return resolveTargetRoots(folderPaths);
  }

  private async pickTargetRoots(
    placeHolder: string,
    options: { single?: boolean } = {},
  ): Promise<TargetRoot[] | undefined> {
    let roots = this.discoverWorkspaceTargets();

    // If no package explicitly depends on petitparser yet, fall back to
    // workspace folders so users can still opt in manually.
    if (roots.length === 0) {
      const folders = vscode.workspace.workspaceFolders ?? [];
      if (folders.length === 0) {
        void vscode.window.showWarningMessage(
          'Open a Dart or Flutter workspace folder first.',
        );
        return undefined;
      }
      roots = folders.map((f) => ({
        rootDir: f.uri.fsPath,
        isPubWorkspace: false,
        usesPetitParser: false,
        memberPackages: [],
        analysisOptionsPath: path.join(f.uri.fsPath, 'analysis_options.yaml'),
        pubspecPath: path.join(f.uri.fsPath, 'pubspec.yaml'),
      }));
    }

    if (roots.length === 1) {
      return roots;
    }

    interface RootPickItem extends vscode.QuickPickItem {
      root: TargetRoot;
    }

    const items: RootPickItem[] = roots.map((root) => {
      const info = inspectPluginConfig(readFileIfExists(root.analysisOptionsPath));
      return {
        label: path.basename(root.rootDir),
        description: root.isPubWorkspace ? 'Pub Workspace' : 'Dart Package',
        detail: `${root.rootDir}${info.isConfigured ? ' (already configured)' : ''}`,
        picked: !info.isConfigured,
        root,
      };
    });

    if (options.single) {
      const chosen = await vscode.window.showQuickPick(items, { placeHolder });
      return chosen ? [chosen.root] : undefined;
    }

    const chosen = await vscode.window.showQuickPick(items, {
      placeHolder,
      canPickMany: true,
    });
    return chosen?.map((item) => item.root);
  }

  private async handleShadowingNestedOptions(
    shadowingFiles: ShadowingOptionsFile[],
  ): Promise<boolean> {
    const fileList = shadowingFiles
      .map((s) => vscode.workspace.asRelativePath(s.filePath))
      .join(', ');
    const choice = await vscode.window.showWarningMessage(
      `Found ${shadowingFiles.length} nested analysis_options.yaml file(s) (${fileList}) that do not include the root analysis_options.yaml and will shadow PetitParser diagnostics. Patch them to include the root file?`,
      'Patch Nested Files',
      'Skip',
    );
    if (choice !== 'Patch Nested Files') return false;

    let anyPatched = false;
    for (const shadow of shadowingFiles) {
      try {
        const content = readFileIfExists(shadow.filePath) ?? '';
        const patched = addIncludeToNested(
          content,
          shadow.relativePathToRootOptions,
        );
        if (patched.changed) {
          fs.writeFileSync(shadow.filePath, patched.updatedContent, 'utf8');
          anyPatched = true;
        }
      } catch (err) {
        void vscode.window.showErrorMessage(
          `PetitParser: Failed to patch ${shadow.filePath}: ${err instanceof Error ? err.message : String(err)}`,
        );
      }
    }
    return anyPatched;
  }

  private async checkDartSdkFloor(): Promise<boolean> {
    try {
      const sdk = await this.serverClient.getDartSdk();
      if (sdk.version && compareSemver(sdk.version, MIN_DART_SDK) < 0) {
        void vscode.window.showErrorMessage(
          `PetitParser Analyzer Plugin requires Dart >= ${MIN_DART_SDK.join('.')} (Flutter >= 3.38.0), but detected Dart ${sdk.version.join('.')}.`,
        );
        return false;
      }
    } catch {
      // Allow patching analysis_options.yaml even if SDK probe fails.
    }
    return true;
  }

  private requireTrustedWorkspace(actionDescription: string): boolean {
    if (vscode.workspace.isTrusted) return true;
    void vscode.window.showWarningMessage(
      `Workspace Trust is required before ${actionDescription} (because analyzer plugins execute inside the Dart Analysis Server). You can still use Railroad, Dependencies, and Static mode Run safely without trusting this workspace.`,
    );
    return false;
  }

  private async restartDartAnalysisServer(prefixMessage: string): Promise<void> {
    const commands = await vscode.commands.getCommands(true);
    const canRestart = commands.includes('dart.restartAnalysisServer');
    const diagnosticsCmd = commands.includes('dart.openAnalyzerDiagnostics')
      ? 'dart.openAnalyzerDiagnostics'
      : undefined;

    if (canRestart) {
      await vscode.commands.executeCommand('dart.restartAnalysisServer');
      const buttons = diagnosticsCmd ? ['Open Analyzer Diagnostics'] : [];
      const clicked = await vscode.window.showInformationMessage(
        `${prefixMessage} Restarted Dart Analysis Server—resolving ${PLUGIN_PACKAGE_NAME} in the background…`,
        ...buttons,
      );
      if (clicked === 'Open Analyzer Diagnostics' && diagnosticsCmd) {
        await vscode.commands.executeCommand(diagnosticsCmd);
      }
    } else {
      const clicked = await vscode.window.showInformationMessage(
        `${prefixMessage} Restart the Dart Analysis Server (or reload VS Code) to activate the plugin.`,
        'Reload Window',
      );
      if (clicked === 'Reload Window') {
        await vscode.commands.executeCommand('workbench.action.reloadWindow');
      }
    }
  }
}

function readFileIfExists(filePath: string): string | null {
  try {
    return fs.readFileSync(filePath, 'utf8');
  } catch {
    return null;
  }
}
