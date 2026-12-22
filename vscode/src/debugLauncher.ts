import * as path from 'node:path';
import * as vscode from 'vscode';

import { buildDartDebugLaunchConfiguration } from './debugLaunchConfig';
import {
  canConfigureFactoryForReason,
  evaluateLiveDartAccess,
  sanitizeLiveDartFactories,
} from './liveDartPolicy';
import { PetitParserServerClient } from './serverClient';
import { VisualizerTarget } from './types';

export interface DebugInDartRequest {
  target: VisualizerTarget;
  input?: string;
  optimized?: boolean;
  /**
   * When `true` (default for CodeLens / Command Palette invocations where no
   * explicit sample input was passed), prompts the user for the sample input
   * pre-filled with `defaultInput`.
   */
  promptForInput?: boolean;
  defaultInput?: string;
}

export interface DebugLauncherHooks {
  isSessionLiveDartApproved: () => boolean;
  approveSessionLiveDart: () => void;
  configureFactory: (target: VisualizerTarget) => Promise<boolean>;
}

/**
 * Level 2 native Dart breakpoint debugger launcher (`Debug in Dart`).
 *
 * Reuses `LiveDartEligibilityChecker`, Workspace Trust + opt-in gating, and
 * `petitparser.liveDart.factories` to generate an ephemeral
 * `.dart_tool/petitparser_ide/debug_<hash>.dart` harness pre-loaded with the
 * target parser, rule, and sample input, then hands off to `Dart-Code` via
 * `vscode.debug.startDebugging` and auto-prunes scripts on session end/disposal.
 */
export class PetitParserDebugLauncher implements vscode.Disposable {
  private readonly activeHarnesses = new Set<string>();
  private readonly disposables: vscode.Disposable[] = [];

  constructor(
    private readonly serverClient: PetitParserServerClient,
    private readonly hooks: DebugLauncherHooks,
  ) {
    this.disposables.push(
      vscode.debug.onDidTerminateDebugSession((session) => {
        const harnessPath = session.configuration?.petitparserHarnessPath;
        if (typeof harnessPath === 'string' && this.activeHarnesses.has(harnessPath)) {
          this.activeHarnesses.delete(harnessPath);
          void this.cleanupHarnessQuietly(harnessPath);
        }
      }),
    );
  }

  async launch(request: DebugInDartRequest): Promise<boolean> {
    const { target } = request;
    if (!target.filePath) {
      void vscode.window.showInformationMessage(
        'Open a Dart file importing package:petitparser first.',
      );
      return false;
    }

    // Enforce the exact same two-layer security gate as Live Dart Mode:
    // 1. Workspace Trust
    // 2. Explicit setting (`petitparser.playground.allowLiveDart`) or session opt-in.
    const settingAllowLiveDart = vscode.workspace
      .getConfiguration('petitparser.playground')
      .get<boolean>('allowLiveDart', false);
    const access = evaluateLiveDartAccess({
      isWorkspaceTrusted: vscode.workspace.isTrusted,
      settingAllowLiveDart,
      sessionApproved: this.hooks.isSessionLiveDartApproved(),
    });

    if (access.status === 'blocked_untrusted') {
      const picked = await vscode.window.showWarningMessage(
        'Debug in Dart requires a trusted workspace because it compiles and executes your project Dart parser under .dart_tool/petitparser_ide/.',
        'Manage Workspace Trust',
      );
      if (picked === 'Manage Workspace Trust') {
        await vscode.commands.executeCommand('workbench.trust.manage');
      }
      return false;
    }

    if (access.status === 'needs_opt_in') {
      const choice = await vscode.window.showInformationMessage(
        'Debug in Dart compiles and executes your project Dart parser under .dart_tool/petitparser_ide/ using Dart-Code. Allow Live Dart execution?',
        { modal: false },
        'Allow for This Session',
        'Always Allow in Workspace',
        'Cancel',
      );
      if (choice === 'Allow for This Session') {
        this.hooks.approveSessionLiveDart();
      } else if (choice === 'Always Allow in Workspace') {
        const scope =
          vscode.workspace.workspaceFolders &&
          vscode.workspace.workspaceFolders.length > 0
            ? vscode.ConfigurationTarget.Workspace
            : vscode.ConfigurationTarget.Global;
        await vscode.workspace
          .getConfiguration('petitparser.playground')
          .update('allowLiveDart', true, scope);
      } else {
        return false;
      }
    }

    // Determine sample input (prompt when invoked from CodeLens / Command Palette).
    let sampleInput = request.input;
    if (sampleInput === undefined || request.promptForInput) {
      const label =
        target.parserName ??
        (target.grammarName
          ? target.ruleName
            ? `${target.grammarName}.${target.ruleName}()`
            : target.grammarName
          : path.basename(target.filePath));
      const entered = await vscode.window.showInputBox({
        title: `Debug in Dart — ${label}`,
        prompt:
          'Enter sample input to pass to parser.parse(input) under the Dart debugger (leave empty for empty string)',
        value: sampleInput ?? request.defaultInput ?? '',
        placeHolder: 'Sample input...',
      });
      if (entered === undefined) {
        return false;
      }
      sampleInput = entered;
    }

    const factories = sanitizeLiveDartFactories(
      vscode.workspace
        .getConfiguration('petitparser.liveDart')
        .get<unknown>('factories', {}),
    );

    const prepareHarness = async () => {
      await this.serverClient.syncDirtyDocuments();
      return this.serverClient.prepareDebugHarness({
        filePath: target.filePath,
        input: sampleInput,
        grammarName: target.grammarName,
        ruleName: target.ruleName,
        parserName: target.parserName,
        allowLiveDart: true,
        factories,
        optimized: request.optimized ?? false,
      });
    };

    let pendingScriptPath: string | undefined;
    try {
      let prepared = await prepareHarness();
      pendingScriptPath = prepared.scriptPath;

      if (!prepared.eligible) {
        const reason = prepared.eligibility.reasonKind;
        const message =
          prepared.eligibility.message ??
          'Target is not eligible for native Dart debugging.';
        const actions: string[] = [];
        if (canConfigureFactoryForReason(reason)) {
          actions.push('Configure Factory...');
        }
        if (reason === 'unsaved_file') {
          actions.push('Save File & Retry');
        }
        const picked = await vscode.window.showWarningMessage(
          message,
          ...actions,
        );
        if (picked === 'Configure Factory...') {
          const saved = await this.hooks.configureFactory(target);
          if (saved) {
            return this.launch({
              ...request,
              input: sampleInput,
              promptForInput: false,
            });
          }
        } else if (picked === 'Save File & Retry') {
          await this.saveFiles([target.filePath, ...prepared.unsavedFiles]);
          return this.launch({
            ...request,
            input: sampleInput,
            promptForInput: false,
          });
        }
        return false;
      }

      if (prepared.hasUnsavedChanges) {
        const choice = await vscode.window.showInformationMessage(
          'Dart source files have unsaved changes. Native Dart debugging compiles saved files from disk.',
          'Save & Debug',
          'Debug Saved Version',
          'Cancel',
        );
        if (!choice || choice === 'Cancel') {
          if (pendingScriptPath) {
            void this.cleanupHarnessQuietly(pendingScriptPath);
            pendingScriptPath = undefined;
          }
          return false;
        }
        if (choice === 'Save & Debug') {
          if (pendingScriptPath) {
            void this.cleanupHarnessQuietly(pendingScriptPath);
            pendingScriptPath = undefined;
          }
          await this.saveFiles([
            target.filePath,
            ...prepared.unsavedFiles,
            ...(prepared.eligibility.watchedFiles ?? []).filter((f) =>
              f.endsWith('.dart'),
            ),
          ]);
          prepared = await prepareHarness();
          pendingScriptPath = prepared.scriptPath;
          if (!prepared.eligible) {
            void vscode.window.showWarningMessage(
              prepared.eligibility.message ??
                'Target is not eligible for native Dart debugging.',
            );
            return false;
          }
        }
      }

      const dartExt = vscode.extensions.getExtension('Dart-Code.dart-code');
      if (!dartExt) {
        void vscode.window.showWarningMessage(
          'The Dart-Code extension (Dart-Code.dart-code) is not installed. Attempting to launch a "dart" debug configuration anyway.',
        );
      }

      const launchConfig = buildDartDebugLaunchConfiguration(prepared);
      const folder = prepared.workingDirectory
        ? vscode.workspace.getWorkspaceFolder(
            vscode.Uri.file(prepared.workingDirectory),
          )
        : undefined;

      this.activeHarnesses.add(launchConfig.petitparserHarnessPath);
      const started = await vscode.debug.startDebugging(folder, launchConfig);
      if (!started) {
        this.activeHarnesses.delete(launchConfig.petitparserHarnessPath);
        void this.cleanupHarnessQuietly(launchConfig.petitparserHarnessPath);
        pendingScriptPath = undefined;
        void vscode.window.showWarningMessage(
          `Could not start Dart debug session for ${prepared.targetLabel}. Verify Dart-Code is enabled.`,
        );
        return false;
      }
      pendingScriptPath = undefined;
      return true;
    } catch (err) {
      if (pendingScriptPath) {
        this.activeHarnesses.delete(pendingScriptPath);
        void this.cleanupHarnessQuietly(pendingScriptPath);
      }
      void vscode.window.showErrorMessage(
        `Failed to launch Debug in Dart: ${err instanceof Error ? err.message : String(err)}`,
      );
      return false;
    }
  }

  dispose(): void {
    for (const d of this.disposables) {
      d.dispose();
    }
    this.disposables.length = 0;
    const toClean = [...this.activeHarnesses];
    this.activeHarnesses.clear();
    for (const scriptPath of toClean) {
      void this.cleanupHarnessQuietly(scriptPath);
    }
  }

  private async saveFiles(filePaths: string[]): Promise<void> {
    const resolvedSet = new Set(filePaths.map((f) => path.resolve(f)));
    for (const doc of vscode.workspace.textDocuments) {
      if (
        doc.uri.scheme === 'file' &&
        doc.isDirty &&
        resolvedSet.has(path.resolve(doc.uri.fsPath))
      ) {
        await doc.save();
        await this.serverClient.removeOverlay(doc.uri.fsPath);
      }
    }
  }

  private async cleanupHarnessQuietly(scriptPath: string): Promise<void> {
    if (!this.serverClient.isRunning) return;
    try {
      await this.serverClient.cleanupDebugHarness(scriptPath);
    } catch {
      // Best-effort cleanup of ephemeral debug script.
    }
  }
}
