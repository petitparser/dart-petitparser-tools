import * as path from 'node:path';
import * as vscode from 'vscode';

import {
  clampMaxDebugSteps,
  DEFAULT_MAX_DEBUG_STEPS,
  formatDebugStepAnnotation,
} from './debugLaunchConfig';
import {
  canConfigureFactoryForReason,
  evaluateLiveDartAccess,
  sanitizeLiveDartFactories,
} from './liveDartPolicy';
import {
  clearDebugHighlight,
  highlightDebugSpan,
  revealSpan,
} from './navigation';
import {
  JsonRpcError,
  RPC_ERROR_CANCELLED,
  RpcRequestHandle,
} from './rpcTransport';
import { PetitParserServerClient } from './serverClient';
import {
  EmitSampleTestResult,
  GenerateSamplesResult,
  InspectGrammarResult,
  LiveDartEligibilityResult,
  PlaygroundDebugStepOutcome,
  PlaygroundDebugStepPhase,
  PlaygroundMode,
  PlaygroundResult,
  SpanPayload,
  VisualizerTarget,
} from './types';
import { createNonce, renderWebviewShell } from './webviewHtml';

interface PlaygroundTargetState {
  filePath: string;
  grammarName?: string;
  ruleName?: string;
  parserName?: string;
  mode: PlaygroundMode;
  optimized: boolean;
  labeledOnly: boolean;
  input: string;
}

type IncomingPlaygroundMessage =
  | { type: 'ready' }
  | {
      type: 'run';
      input: string;
      grammarName?: string;
      ruleName?: string;
      parserName?: string;
      mode?: PlaygroundMode;
      optimized?: boolean;
      labeledOnly?: boolean;
    }
  | { type: 'setMode'; mode: PlaygroundMode }
  | { type: 'configureFactory' }
  | { type: 'manageWorkspaceTrust' }
  | { type: 'saveAndRefresh' }
  | { type: 'generateSample' }
  | { type: 'selectGeneratedSample'; index: number }
  | { type: 'saveAsTest'; input?: string }
  | { type: 'debugInDart'; input?: string }
  | {
      type: 'debugStepChanged';
      span?: SpanPayload;
      stepIndex: number;
      totalSteps: number;
      label: string;
      phase: PlaygroundDebugStepPhase;
      outcome: PlaygroundDebugStepOutcome;
      startPosition: number;
      endPosition: number;
      position: number;
      failureMessage?: string;
      valuePreview?: string;
    }
  | { type: 'debugClear' }
  | { type: 'jumpToSpan'; span: SpanPayload };

export type PlaygroundDebugInDartHandler = (req: {
  target: VisualizerTarget;
  input: string;
  optimized: boolean;
}) => Promise<void>;

export class PlaygroundPanelManager implements vscode.Disposable {
  private panel: vscode.WebviewPanel | null = null;
  private state: PlaygroundTargetState = {
    filePath: '',
    mode: 'static',
    optimized: false,
    labeledOnly: true,
    input: '',
  };
  private lastInspect: InspectGrammarResult | null = null;
  private lastResult: PlaygroundResult | null = null;
  private lastGenerated: GenerateSamplesResult | null = null;
  private lastEligibility: LiveDartEligibilityResult | null = null;
  private readonly dirtyWatchedFiles = new Set<string>();
  private sessionLiveDartApproved = false;
  private activeRunHandle: RpcRequestHandle<PlaygroundResult> | null = null;
  private activeGenerateHandle: RpcRequestHandle<GenerateSamplesResult> | null =
    null;
  private runCounter = 0;
  private generateCounter = 0;
  private sampleSeed = 42;
  private webviewReady = false;
  private pendingGenerateAfterReady = false;
  private debugInDartHandler: PlaygroundDebugInDartHandler | null = null;

  constructor(
    private readonly context: vscode.ExtensionContext,
    private readonly serverClient: PetitParserServerClient,
  ) {}

  setDebugInDartHandler(handler: PlaygroundDebugInDartHandler): void {
    this.debugInDartHandler = handler;
  }

  get isSessionLiveDartApproved(): boolean {
    return this.sessionLiveDartApproved;
  }

  approveSessionLiveDart(): void {
    this.sessionLiveDartApproved = true;
  }

  get currentInput(): string {
    return this.state.input;
  }

  get currentOptimized(): boolean {
    return this.state.optimized;
  }

  get isOpen(): boolean {
    return this.panel !== null;
  }

  get currentFilePath(): string {
    return this.state.filePath;
  }

  async open(target: VisualizerTarget): Promise<void> {
    const fileChanged =
      path.resolve(this.state.filePath || '') !== path.resolve(target.filePath);
    const targetChanged =
      fileChanged ||
      this.state.grammarName !== target.grammarName ||
      this.state.ruleName !== target.ruleName ||
      this.state.parserName !== target.parserName;
    if (targetChanged) {
      this.lastResult = null;
      this.lastGenerated = null;
      this.lastEligibility = null;
      this.dirtyWatchedFiles.clear();
    }
    this.state = {
      ...this.state,
      filePath: target.filePath,
      grammarName: target.grammarName,
      ruleName: target.ruleName,
      parserName: target.parserName,
      input: fileChanged ? '' : this.state.input,
    };

    if (this.panel) {
      this.panel.reveal(vscode.ViewColumn.Beside, true);
    } else {
      this.webviewReady = false;
      const panel = vscode.window.createWebviewPanel(
        'petitparser.playground',
        'PetitParser Playground',
        { viewColumn: vscode.ViewColumn.Beside, preserveFocus: true },
        {
          enableScripts: true,
          retainContextWhenHidden: true,
          localResourceRoots: [
            vscode.Uri.joinPath(this.context.extensionUri, 'dist', 'webview'),
          ],
        },
      );
      this.panel = panel;
      this.serverClient.incrementActiveViews();

      panel.onDidDispose(() => {
        this.activeRunHandle?.cancel();
        this.activeRunHandle = null;
        this.activeGenerateHandle?.cancel();
        this.activeGenerateHandle = null;
        clearDebugHighlight();
        this.panel = null;
        this.webviewReady = false;
        this.pendingGenerateAfterReady = false;
        this.serverClient.decrementActiveViews();
      });

      panel.webview.onDidReceiveMessage((msg: IncomingPlaygroundMessage) => {
        void this.handleMessage(msg);
      });

      panel.webview.html = this.buildHtml(panel.webview);
    }

    this.updateTitle();
    if (this.webviewReady) {
      await this.refreshInspectAndRun();
    }
  }

  async openWithGeneratedSample(target: VisualizerTarget): Promise<void> {
    this.pendingGenerateAfterReady = true;
    await this.open(target);
    if (this.webviewReady && this.pendingGenerateAfterReady) {
      this.pendingGenerateAfterReady = false;
      await this.generateSamplesForCurrentTarget();
    }
  }

  async saveCurrentSampleAsTest(
    overrideStyle: 'auto' | 'checks' | 'test' = 'auto',
  ): Promise<void> {
    if (!this.state.filePath) {
      void vscode.window.showInformationMessage(
        'Open the PetitParser Playground with a grammar or parser first.',
      );
      return;
    }
    if (!this.lastResult) {
      await this.executeRun();
    }
    const result = this.lastResult;
    if (!result) {
      void vscode.window.showWarningMessage(
        'Cannot save unit test because the current Playground run did not complete.',
      );
      return;
    }
    if (result.fatalErrors.length > 0) {
      void vscode.window.showWarningMessage(
        'Cannot save unit test while fatal grammar errors (e.g. left recursion or nullable repeater) block execution.',
      );
      return;
    }
    if (result.abortedByStepBudget) {
      void vscode.window.showWarningMessage(
        'Cannot save unit test from a run that aborted at the step budget.',
      );
      return;
    }
    if (result.runtimeError) {
      void vscode.window.showWarningMessage(
        'Cannot save unit test from a Live Dart run that threw an uncaught runtime exception.',
      );
      return;
    }

    const requestEmit = async (
      targetTestFilePath?: string,
      existingTestFileContent?: string,
    ): Promise<EmitSampleTestResult> =>
      this.serverClient.emitSampleTest({
        filePath: this.state.filePath,
        input: this.state.input,
        expectedSuccess: result.isSuccess,
        grammarName: this.state.grammarName,
        ruleName: this.state.ruleName,
        parserName: this.state.parserName,
        isFullMatch: result.isFullMatch,
        matchedPosition: result.matchedPosition,
        failurePosition: result.failurePosition,
        failureMessage: result.failureMessage,
        assertionStyle: overrideStyle,
        targetTestFilePath,
        existingTestFileContent,
      });

    try {
      await this.serverClient.syncDirtyDocuments();
      let emitted = await requestEmit();
      let computedAgainstContent: string | undefined;

      // If the destination test file is already open in VS Code (e.g. with
      // unsaved edits), recompute surgical offsets against the live editor buffer.
      const openDoc = vscode.workspace.textDocuments.find(
        (d) =>
          d.uri.scheme === 'file' &&
          path.resolve(d.uri.fsPath) === path.resolve(emitted.targetTestFilePath),
      );
      if (openDoc && openDoc.isDirty) {
        computedAgainstContent = openDoc.getText();
        emitted = await requestEmit(
          emitted.targetTestFilePath,
          computedAgainstContent,
        );
      }

      await this.promptAndApplyEmittedTest(
        emitted,
        computedAgainstContent,
        requestEmit,
      );
    } catch (err) {
      void vscode.window.showErrorMessage(
        `Failed to emit unit test: ${err instanceof Error ? err.message : String(err)}`,
      );
    }
  }

  isWatchingFile(filePath: string): boolean {
    if (!this.panel || !this.state.filePath) return false;
    const resolved = path.resolve(filePath);
    if (path.resolve(this.state.filePath) === resolved) {
      return true;
    }
    if (
      this.lastInspect?.resolvedDependencies.some(
        (dep) => path.resolve(dep) === resolved,
      )
    ) {
      return true;
    }
    if (
      this.lastEligibility?.watchedFiles?.some(
        (watched) => path.resolve(watched) === resolved,
      )
    ) {
      return true;
    }
    if (this.dirtyWatchedFiles.has(resolved)) {
      return true;
    }
    return false;
  }

  async refreshIfShowing(filePath: string): Promise<void> {
    if (!this.isWatchingFile(filePath)) {
      return;
    }
    await this.refreshInspectAndRun();
  }

  async notifyDocumentSaved(filePath: string): Promise<void> {
    if (!this.isWatchingFile(filePath)) return;
    this.dirtyWatchedFiles.delete(path.resolve(filePath));
    await this.refreshInspectAndRun();
  }

  async notifyDocumentChanged(filePath: string): Promise<void> {
    if (!this.panel || !this.state.filePath) return;
    if (this.state.mode === 'live') {
      // Live Dart Mode compiles saved files from disk; instead of re-running
      // stale disk code on every keystroke, record the dirty watched file and
      // show the explicit save reminder.
      if (this.isWatchingFile(filePath)) {
        this.dirtyWatchedFiles.add(path.resolve(filePath));
        void this.panel.webview.postMessage({
          type: 'dirtyNotice',
          hasUnsavedChanges: true,
          unsavedFiles: [...this.dirtyWatchedFiles],
        });
      }
      return;
    }
    await this.refreshIfShowing(filePath);
  }

  notifyWorkspaceTrustChanged(): void {
    if (!this.panel) return;
    void this.panel.webview.postMessage({
      type: 'modeNotice',
      notice: null,
      mode: this.state.mode,
    });
  }

  async notifyConfigurationChanged(): Promise<void> {
    if (!this.panel || !this.state.filePath) return;
    const allowSetting = this.isLiveDartSettingAllowed();
    if (!allowSetting && !this.sessionLiveDartApproved && this.state.mode === 'live') {
      this.state.mode = 'static';
      await this.executeRun();
      return;
    }
    await this.executeRun();
  }

  async configureLiveDartFactory(
    targetOverride?: VisualizerTarget,
    options: { switchPlaygroundToLive?: boolean } = {},
  ): Promise<boolean> {
    if (!vscode.workspace.isTrusted) {
      void vscode.window.showWarningMessage(
        'Workspace Trust is required to configure petitparser.liveDart.factories.',
      );
      return false;
    }

    const filePath = targetOverride?.filePath ?? this.state.filePath;
    if (!filePath) {
      void vscode.window.showInformationMessage(
        'Open a PetitParser Dart file or the Playground first to configure a Live Dart factory.',
      );
      return false;
    }

    try {
      await this.serverClient.syncDirtyDocuments();
      const factories = this.getLiveDartFactories();
      const eligibility = await this.serverClient.checkLiveDartEligibility({
        filePath,
        grammarName: targetOverride?.grammarName ?? this.state.grammarName,
        ruleName: targetOverride?.ruleName ?? this.state.ruleName,
        parserName: targetOverride?.parserName ?? this.state.parserName,
        factories,
      });
      this.lastEligibility = eligibility;

      const existingExpr = factories[eligibility.factoryKey];
      const items: Array<vscode.QuickPickItem & { value?: string; action: string }> = [
        ...eligibility.suggestedFactories.map((expr) => ({
          label: `$(symbol-constructor) ${expr}`,
          description: 'Suggested factory expression',
          value: expr,
          action: 'set',
        })),
        {
          label: '$(edit) Enter custom Dart factory expression...',
          description: eligibility.factoryKey,
          detail:
            'Expression returning a GrammarDefinition or Parser (e.g. MyGrammar(strict: true))',
          action: 'custom',
        },
      ];
      if (existingExpr) {
        items.push({
          label: '$(trash) Remove configured factory',
          description: existingExpr,
          action: 'remove',
        });
      }

      const picked = await vscode.window.showQuickPick(items, {
        title: `Configure Live Dart Factory (${eligibility.targetLabel})`,
        placeHolder: `Choose or enter a Dart expression for ${eligibility.factoryKey}`,
      });
      if (!picked) return false;

      const updated: Record<string, string> = { ...factories };
      let savedFactory = false;
      if (picked.action === 'remove') {
        delete updated[eligibility.factoryKey];
      } else {
        let expr = picked.value;
        if (picked.action === 'custom' || (expr && expr.includes('/*'))) {
          expr = await vscode.window.showInputBox({
            title: `Live Dart Factory for ${eligibility.targetLabel}`,
            prompt: `Dart expression returning a GrammarDefinition or Parser (key: ${eligibility.factoryKey})`,
            value: expr ?? existingExpr ?? '',
            validateInput: (v) =>
              v.trim().length === 0
                ? 'Factory expression cannot be empty.'
                : null,
          });
          if (!expr) return false;
        }
        if (!expr) return false;
        updated[eligibility.factoryKey] = expr.trim();
        savedFactory = true;
      }

      const config = vscode.workspace.getConfiguration('petitparser.liveDart');
      const targetScope =
        vscode.workspace.workspaceFolders &&
        vscode.workspace.workspaceFolders.length > 0
          ? vscode.ConfigurationTarget.Workspace
          : vscode.ConfigurationTarget.Global;
      await config.update('factories', updated, targetScope);
      void vscode.window.showInformationMessage(
        picked.action === 'remove'
          ? `Removed Live Dart factory for ${eligibility.factoryKey}.`
          : `Saved Live Dart factory for ${eligibility.factoryKey}.`,
      );

      if (
        (options.switchPlaygroundToLive ?? true) &&
        this.panel &&
        path.resolve(this.state.filePath) === path.resolve(filePath)
      ) {
        await this.requestSwitchMode('live');
      }
      return savedFactory;
    } catch (err) {
      void vscode.window.showErrorMessage(
        `Failed to configure Live Dart factory: ${err instanceof Error ? err.message : String(err)}`,
      );
      return false;
    }
  }

  dispose(): void {
    this.activeRunHandle?.cancel();
    this.activeGenerateHandle?.cancel();
    clearDebugHighlight();
    this.panel?.dispose();
    this.panel = null;
  }

  private async handleMessage(msg: IncomingPlaygroundMessage): Promise<void> {
    switch (msg.type) {
      case 'ready':
        this.webviewReady = true;
        await this.refreshInspectAndRun();
        break;
      case 'run': {
        this.state.input = msg.input;
        const prevGrammar = this.state.grammarName;
        const prevRule = this.state.ruleName;
        const prevParser = this.state.parserName;
        if (msg.grammarName !== undefined) {
          this.state.grammarName = msg.grammarName || undefined;
          if (msg.grammarName) this.state.parserName = undefined;
        }
        if (msg.ruleName !== undefined) {
          this.state.ruleName = msg.ruleName || undefined;
        }
        if (msg.parserName !== undefined) {
          this.state.parserName = msg.parserName || undefined;
          if (msg.parserName) {
            this.state.grammarName = undefined;
            this.state.ruleName = undefined;
          }
        }
        if (msg.optimized !== undefined) this.state.optimized = msg.optimized;
        if (msg.labeledOnly !== undefined) {
          this.state.labeledOnly = msg.labeledOnly;
        }

        const targetSwitched =
          this.state.grammarName !== prevGrammar ||
          this.state.parserName !== prevParser;
        const ruleSwitched = this.state.ruleName !== prevRule;
        if (targetSwitched || ruleSwitched) {
          this.lastGenerated = null;
          this.lastEligibility = null;
        }
        this.lastResult = null;
        if (this.lastInspect) {
          if (targetSwitched && !msg.ruleName) {
            this.state.ruleName = undefined;
          }
          this.reconcileTargetWithInspect(this.lastInspect);
          if ((targetSwitched || ruleSwitched) && this.panel) {
            void this.panel.webview.postMessage({
              type: 'targets',
              state: this.state,
              inspect: this.lastInspect,
              clearGenerated: true,
            });
          }
        }
        if (msg.mode && msg.mode !== this.state.mode) {
          await this.requestSwitchMode(msg.mode);
        } else {
          await this.executeRun();
        }
        break;
      }
      case 'setMode':
        await this.requestSwitchMode(msg.mode);
        break;
      case 'configureFactory':
        await this.configureLiveDartFactory();
        break;
      case 'manageWorkspaceTrust':
        await vscode.commands.executeCommand('workbench.trust.manage');
        break;
      case 'saveAndRefresh':
        await this.saveDirtyTargetFilesAndRefresh();
        break;
      case 'generateSample':
        await this.generateSamplesForCurrentTarget();
        break;
      case 'selectGeneratedSample': {
        const chosen = this.lastGenerated?.samples[msg.index];
        if (chosen) {
          this.state.input = chosen.text;
          this.lastResult = null;
          await this.executeRun();
        }
        break;
      }
      case 'saveAsTest':
        if (msg.input !== undefined && msg.input !== this.state.input) {
          this.state.input = msg.input;
          this.lastResult = null;
          await this.executeRun();
        }
        await this.saveCurrentSampleAsTest();
        break;
      case 'debugInDart':
        if (msg.input !== undefined) {
          this.state.input = msg.input;
        }
        if (this.debugInDartHandler && this.state.filePath) {
          await this.debugInDartHandler({
            target: {
              filePath: this.state.filePath,
              grammarName: this.state.grammarName,
              ruleName: this.state.ruleName,
              parserName: this.state.parserName,
            },
            input: this.state.input,
            optimized: this.state.optimized,
          });
        }
        break;
      case 'debugStepChanged':
        if (msg.span) {
          const annotation = formatDebugStepAnnotation({
            stepIndex: msg.stepIndex,
            totalSteps: msg.totalSteps,
            label: msg.label,
            phase: msg.phase,
            outcome: msg.outcome,
            startPosition: msg.startPosition,
            endPosition: msg.endPosition,
            position: msg.position,
            failureMessage: msg.failureMessage,
            valuePreview: msg.valuePreview,
          });
          await highlightDebugSpan(msg.span, {
            outcome: msg.outcome,
            annotation,
            preserveFocus: true,
          }).catch(() => undefined);
        } else {
          clearDebugHighlight();
        }
        break;
      case 'debugClear':
        clearDebugHighlight();
        break;
      case 'jumpToSpan':
        await revealSpan(msg.span);
        break;
    }
  }

  private async refreshInspectAndRun(): Promise<void> {
    if (!this.panel || !this.state.filePath) return;
    try {
      await this.serverClient.syncDirtyDocuments();
      const inspect = await this.serverClient.inspectGrammar({
        filePath: this.state.filePath,
      });
      this.lastInspect = inspect;
      this.reconcileTargetWithInspect(inspect);
      void this.panel.webview.postMessage({
        type: 'targets',
        state: this.state,
        inspect,
        clearGenerated: this.lastGenerated === null,
      });
      if (this.pendingGenerateAfterReady) {
        this.pendingGenerateAfterReady = false;
        await this.generateSamplesForCurrentTarget();
      } else {
        await this.executeRun();
      }
    } catch (err) {
      this.pendingGenerateAfterReady = false;
      void this.panel.webview.postMessage({
        type: 'error',
        message: err instanceof Error ? err.message : String(err),
      });
    }
  }

  private async generateSamplesForCurrentTarget(): Promise<void> {
    if (!this.panel || !this.state.filePath) return;
    this.activeGenerateHandle?.cancel();
    const genId = ++this.generateCounter;
    const seed = this.sampleSeed;
    this.sampleSeed += 37;

    void this.panel.webview.postMessage({
      type: 'generatingSample',
      busy: true,
    });

    try {
      await this.serverClient.syncDirtyDocuments();
      const handle = await this.serverClient.generateSamplesCancelable({
        filePath: this.state.filePath,
        grammarName: this.state.grammarName,
        ruleName: this.state.ruleName,
        parserName: this.state.parserName,
        count: 5,
        seed,
      });
      this.activeGenerateHandle = handle;
      const generated = await handle.promise;
      if (genId !== this.generateCounter || !this.panel) return;
      this.lastGenerated = generated;

      const selectedIndex = generated.samples.length > 0 ? 0 : -1;
      if (selectedIndex >= 0) {
        this.state.input = generated.samples[selectedIndex].text;
      }

      void this.panel.webview.postMessage({
        type: 'generatedSamples',
        state: this.state,
        result: generated,
        selectedIndex,
      });

      if (selectedIndex >= 0) {
        await this.executeRun();
      }
    } catch (err) {
      if (err instanceof JsonRpcError && err.code === RPC_ERROR_CANCELLED) {
        return;
      }
      if (genId !== this.generateCounter || !this.panel) return;
      void this.panel.webview.postMessage({
        type: 'error',
        message: err instanceof Error ? err.message : String(err),
      });
    } finally {
      if (genId === this.generateCounter && this.panel) {
        void this.panel.webview.postMessage({
          type: 'generatingSample',
          busy: false,
        });
      }
    }
  }

  private async promptAndApplyEmittedTest(
    emitted: EmitSampleTestResult,
    computedAgainstContent: string | undefined,
    requestEmit: (
      targetTestFilePath?: string,
      existingTestFileContent?: string,
    ) => Promise<EmitSampleTestResult>,
  ): Promise<void> {
    const styleLabel =
      emitted.assertionStyle === 'checks' ? 'package:checks' : 'package:test';
    const altStyle: 'checks' | 'test' =
      emitted.assertionStyle === 'checks' ? 'test' : 'checks';
    const altStyleLabel =
      altStyle === 'checks' ? 'package:checks' : 'package:test';
    const displayPath = vscode.workspace.asRelativePath(
      emitted.targetTestFilePath,
      false,
    );

    const items: Array<vscode.QuickPickItem & { action: string }> = [
      emitted.targetFileExists
        ? {
            label: `$(add) Append test to ${displayPath}`,
            description: `${styleLabel} (surgical edit)`,
            detail: `Inserts test('${emitted.testName}', ...) into ${displayPath}`,
            action: 'append',
          }
        : {
            label: `$(new-file) Create ${displayPath}`,
            description: `${styleLabel}`,
            detail: `Creates new Dart test file for ${emitted.groupName}`,
            action: 'create',
          },
      {
        label: '$(preview) Open preview in untitled Dart file',
        description: styleLabel,
        detail: 'Inspect or copy the generated test without modifying disk',
        action: 'preview',
      },
      {
        label: `$(sync) Switch assertion style to ${altStyleLabel}`,
        description: `Currently using ${styleLabel}`,
        action: 'switchStyle',
      },
    ];

    const picked = await vscode.window.showQuickPick(items, {
      title: `Save Sample as Unit Test (${styleLabel})`,
      placeHolder: `Choose where to save test '${emitted.testName}'`,
    });
    if (!picked) return;

    if (picked.action === 'switchStyle') {
      await this.saveCurrentSampleAsTest(altStyle);
      return;
    }

    if (picked.action === 'preview') {
      const doc = await vscode.workspace.openTextDocument({
        language: 'dart',
        content: emitted.fullFileContent,
      });
      await vscode.window.showTextDocument(doc, vscode.ViewColumn.One);
      return;
    }

    const targetUri = vscode.Uri.file(emitted.targetTestFilePath);
    if (picked.action === 'create') {
      await vscode.workspace.fs.createDirectory(
        vscode.Uri.file(path.dirname(emitted.targetTestFilePath)),
      );
      await vscode.workspace.fs.writeFile(
        targetUri,
        Buffer.from(emitted.fullFileContent, 'utf8'),
      );
      const doc = await vscode.workspace.openTextDocument(targetUri);
      await vscode.window.showTextDocument(doc, vscode.ViewColumn.One);
      void vscode.window.showInformationMessage(
        `Created ${displayPath} (${styleLabel}).`,
      );
      return;
    }

    if (picked.action === 'append') {
      const doc = await vscode.workspace.openTextDocument(targetUri);
      const wasDirty = doc.isDirty;
      const liveText = doc.getText();
      // Guarantee offsets match the exact live editor buffer even if the file
      // was modified while the QuickPick was open or opened dirty.
      const finalEmitted =
        computedAgainstContent !== liveText
          ? await requestEmit(emitted.targetTestFilePath, liveText)
          : emitted;

      const edit = new vscode.WorkspaceEdit();
      // Apply edits in descending offset order so earlier offsets stay valid.
      const sorted = [...finalEmitted.appendEdits].sort(
        (a, b) => b.offset - a.offset,
      );
      for (const e of sorted) {
        const startPos = doc.positionAt(e.offset);
        const endPos = doc.positionAt(e.offset + e.length);
        edit.replace(targetUri, new vscode.Range(startPos, endPos), e.newText);
      }
      const applied = await vscode.workspace.applyEdit(edit);
      if (!applied) {
        void vscode.window.showErrorMessage(
          `Could not apply edit to ${displayPath}.`,
        );
        return;
      }
      if (!wasDirty) {
        await doc.save();
      }
      const editor = await vscode.window.showTextDocument(
        doc,
        vscode.ViewColumn.One,
      );
      const lastEdit =
        finalEmitted.appendEdits[finalEmitted.appendEdits.length - 1];
      if (lastEdit) {
        let shiftedOffset = lastEdit.offset;
        for (const e of finalEmitted.appendEdits) {
          if (e !== lastEdit && e.offset <= lastEdit.offset) {
            shiftedOffset += e.newText.length - e.length;
          }
        }
        const revealPos = doc.positionAt(shiftedOffset);
        editor.selection = new vscode.Selection(revealPos, revealPos);
        editor.revealRange(
          new vscode.Range(revealPos, revealPos),
          vscode.TextEditorRevealType.InCenter,
        );
      }
      void vscode.window.showInformationMessage(
        wasDirty
          ? `Appended unit test to open unsaved buffer ${displayPath} (${styleLabel}).`
          : `Appended unit test to ${displayPath} (${styleLabel}).`,
      );
    }
  }

  private isLiveDartSettingAllowed(): boolean {
    return vscode.workspace
      .getConfiguration('petitparser.playground')
      .get<boolean>('allowLiveDart', false);
  }

  private getMaxDebugSteps(): number {
    const raw = vscode.workspace
      .getConfiguration('petitparser.playground')
      .get<number>('maxDebugSteps', DEFAULT_MAX_DEBUG_STEPS);
    return clampMaxDebugSteps(raw);
  }

  private getLiveDartFactories(): Record<string, string> {
    const raw = vscode.workspace
      .getConfiguration('petitparser.liveDart')
      .get<unknown>('factories', {});
    return sanitizeLiveDartFactories(raw);
  }

  private async requestSwitchMode(requestedMode: PlaygroundMode): Promise<void> {
    if (!this.panel) return;
    if (requestedMode === 'static') {
      this.state.mode = 'static';
      void this.panel.webview.postMessage({
        type: 'modeNotice',
        mode: 'static',
        notice: null,
      });
      await this.executeRun();
      return;
    }

    // Enforce two-layer security gate: Workspace Trust + explicit user opt-in.
    const access = evaluateLiveDartAccess({
      isWorkspaceTrusted: vscode.workspace.isTrusted,
      settingAllowLiveDart: this.isLiveDartSettingAllowed(),
      sessionApproved: this.sessionLiveDartApproved,
    });

    if (access.status === 'blocked_untrusted') {
      this.state.mode = 'static';
      void this.panel.webview.postMessage({
        type: 'modeNotice',
        mode: 'static',
        notice: {
          kind: 'untrusted',
          message: access.message,
          canManageTrust: true,
        },
      });
      return;
    }

    if (access.status === 'needs_opt_in') {
      const choice = await vscode.window.showInformationMessage(
        access.message,
        { modal: false },
        'Enable for This Session',
        'Always Allow in Workspace',
        'Stay in Static Mode',
      );
      if (choice === 'Enable for This Session') {
        this.sessionLiveDartApproved = true;
      } else if (choice === 'Always Allow in Workspace') {
        const targetScope =
          vscode.workspace.workspaceFolders &&
          vscode.workspace.workspaceFolders.length > 0
            ? vscode.ConfigurationTarget.Workspace
            : vscode.ConfigurationTarget.Global;
        await vscode.workspace
          .getConfiguration('petitparser.playground')
          .update('allowLiveDart', true, targetScope);
      } else {
        this.state.mode = 'static';
        void this.panel.webview.postMessage({
          type: 'modeNotice',
          mode: 'static',
          notice: null,
        });
        return;
      }
    }

    // Run purely static ClassElement/LibraryElement eligibility checks upfront.
    try {
      await this.serverClient.syncDirtyDocuments();
      const eligibility = await this.serverClient.checkLiveDartEligibility({
        filePath: this.state.filePath,
        grammarName: this.state.grammarName,
        ruleName: this.state.ruleName,
        parserName: this.state.parserName,
        factories: this.getLiveDartFactories(),
      });
      this.lastEligibility = eligibility;

      if (!eligibility.eligible) {
        this.state.mode = 'static';
        void this.panel.webview.postMessage({
          type: 'modeNotice',
          mode: 'static',
          notice: {
            kind: 'ineligible',
            reasonKind: eligibility.reasonKind,
            message:
              eligibility.message ??
              'This target is not eligible for Live Dart Mode; staying in Static Mode.',
            canConfigureFactory: canConfigureFactoryForReason(
              eligibility.reasonKind,
            ),
            canSaveFile: eligibility.reasonKind === 'unsaved_file',
          },
        });
        return;
      }

      this.state.mode = 'live';
      void this.panel.webview.postMessage({
        type: 'modeNotice',
        mode: 'live',
        notice: null,
      });
      await this.executeRun({ skipEligibilityCheck: true });
    } catch (err) {
      this.state.mode = 'static';
      void this.panel.webview.postMessage({
        type: 'error',
        message: err instanceof Error ? err.message : String(err),
      });
    }
  }

  private async saveDirtyTargetFilesAndRefresh(): Promise<void> {
    if (!this.state.filePath) return;
    const pathsToSave = new Set<string>([
      path.resolve(this.state.filePath),
      ...this.dirtyWatchedFiles,
    ]);
    for (const f of this.lastResult?.unsavedFiles ?? []) {
      pathsToSave.add(path.resolve(f));
    }
    for (const f of this.lastEligibility?.unsavedFiles ?? []) {
      pathsToSave.add(path.resolve(f));
    }
    for (const f of this.lastEligibility?.watchedFiles ?? []) {
      if (f.endsWith('.dart')) {
        pathsToSave.add(path.resolve(f));
      }
    }
    for (const doc of vscode.workspace.textDocuments) {
      if (
        doc.uri.scheme === 'file' &&
        doc.isDirty &&
        pathsToSave.has(path.resolve(doc.uri.fsPath))
      ) {
        await doc.save();
        await this.serverClient.removeOverlay(doc.uri.fsPath);
        this.dirtyWatchedFiles.delete(path.resolve(doc.uri.fsPath));
      }
    }
    if (this.state.mode === 'live') {
      await this.executeRun();
    } else {
      await this.requestSwitchMode('live');
    }
  }

  private async executeRun(
    options: { skipEligibilityCheck?: boolean } = {},
  ): Promise<void> {
    if (!this.panel || !this.state.filePath) return;
    this.activeRunHandle?.cancel();
    this.lastResult = null;
    clearDebugHighlight();
    const runId = ++this.runCounter;

    // Enforce Workspace Trust & opt-in before every Live Dart execution.
    if (this.state.mode === 'live') {
      const access = evaluateLiveDartAccess({
        isWorkspaceTrusted: vscode.workspace.isTrusted,
        settingAllowLiveDart: this.isLiveDartSettingAllowed(),
        sessionApproved: this.sessionLiveDartApproved,
      });
      if (access.status !== 'allowed') {
        this.state.mode = 'static';
        void this.panel.webview.postMessage({
          type: 'modeNotice',
          mode: 'static',
          notice: {
            kind: access.status === 'blocked_untrusted' ? 'untrusted' : 'opt_in',
            message: access.message,
            canManageTrust: access.status === 'blocked_untrusted',
          },
        });
      }
    }

    const mode = this.state.mode;
    void this.panel.webview.postMessage({ type: 'running', mode });

    try {
      await this.serverClient.syncDirtyDocuments();
      const factories = mode === 'live' ? this.getLiveDartFactories() : undefined;

      // Re-check eligibility when switching targets/rules while in Live Dart Mode
      // so ineligible targets degrade gracefully back to Static Mode with an
      // actionable banner instead of a raw RPC error.
      if (mode === 'live' && !options.skipEligibilityCheck) {
        const eligibility = await this.serverClient.checkLiveDartEligibility({
          filePath: this.state.filePath,
          grammarName: this.state.grammarName,
          ruleName: this.state.ruleName,
          parserName: this.state.parserName,
          factories,
        });
        if (runId !== this.runCounter || !this.panel) return;
        this.lastEligibility = eligibility;
        if (!eligibility.eligible) {
          this.state.mode = 'static';
          void this.panel.webview.postMessage({
            type: 'modeNotice',
            mode: 'static',
            notice: {
              kind: 'ineligible',
              reasonKind: eligibility.reasonKind,
              message:
                eligibility.message ??
                'Selected target is not eligible for Live Dart Mode; switched to Static Mode.',
              canConfigureFactory: canConfigureFactoryForReason(
                eligibility.reasonKind,
              ),
              canSaveFile: eligibility.reasonKind === 'unsaved_file',
            },
          });
          await this.executeRun();
          return;
        }
      }

      const handle = await this.serverClient.runPlaygroundCancelable({
        filePath: this.state.filePath,
        input: this.state.input,
        grammarName: this.state.grammarName,
        ruleName: this.state.ruleName,
        parserName: this.state.parserName,
        mode,
        allowLiveDart: mode === 'live',
        factories,
        optimized: this.state.optimized,
        labeledOnly: this.state.labeledOnly,
        maxDebugSteps: this.getMaxDebugSteps(),
      });
      this.activeRunHandle = handle;
      const result = await handle.promise;
      if (runId !== this.runCounter || !this.panel) return;
      this.lastResult = result;
      void this.panel.webview.postMessage({
        type: 'result',
        state: this.state,
        inspect: this.lastInspect,
        result,
      });
    } catch (err) {
      if (err instanceof JsonRpcError && err.code === RPC_ERROR_CANCELLED) {
        return;
      }
      if (runId !== this.runCounter || !this.panel) return;
      void this.panel.webview.postMessage({
        type: 'error',
        message: err instanceof Error ? err.message : String(err),
      });
    }
  }

  private reconcileTargetWithInspect(inspect: InspectGrammarResult): void {
    if (this.state.parserName) {
      const exists = inspect.standaloneParsers.some(
        (s) =>
          s.name === this.state.parserName ||
          (s.enclosingName && `${s.enclosingName}.${s.name}` === this.state.parserName),
      );
      if (exists) return;
      this.state.parserName = undefined;
    }

    if (inspect.grammars.length > 0) {
      let grammar = inspect.grammars.find(
        (g) => g.name === this.state.grammarName,
      );
      if (!grammar) {
        grammar =
          inspect.grammars.find((g) => !g.isMixin && g.startRule) ??
          inspect.grammars[0];
        this.state.grammarName = grammar.name;
      }
      const hasRule = grammar.rules.some((r) => r.name === this.state.ruleName);
      if (!hasRule) {
        this.state.ruleName = grammar.startRule ?? grammar.rules[0]?.name;
      }
    } else if (inspect.standaloneParsers.length > 0) {
      const first = inspect.standaloneParsers[0];
      this.state.grammarName = undefined;
      this.state.ruleName = undefined;
      this.state.parserName = first.enclosingName
        ? `${first.enclosingName}.${first.name}`
        : first.name;
    }
  }

  private updateTitle(): void {
    if (!this.panel) return;
    const base = path.basename(this.state.filePath || 'Playground');
    this.panel.title = `Playground: ${base}`;
  }

  private buildHtml(webview: vscode.Webview): string {
    const nonce = createNonce();
    const scriptUri = webview
      .asWebviewUri(
        vscode.Uri.joinPath(
          this.context.extensionUri,
          'dist',
          'webview',
          'playground.js',
        ),
      )
      .toString();

    const extraCss = `
.pp-input-area {
  padding: 8px 12px;
  border-bottom: 1px solid var(--pp-border);
  background: var(--pp-surface-bg);
  display: flex;
  flex-direction: column;
  gap: 6px;
  flex: none;
}
.pp-input-header {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 8px;
  flex-wrap: wrap;
}
#pg-input {
  width: 100%;
  min-height: 68px;
  max-height: 180px;
  resize: vertical;
  font-family: var(--pp-font-mono);
  font-size: 12px;
  line-height: 1.45;
  padding: 6px 8px;
}
.pp-summary-strip {
  display: flex;
  align-items: center;
  gap: 10px;
  flex-wrap: wrap;
  padding: 6px 12px;
  border-bottom: 1px solid var(--pp-border);
  background: var(--pp-panel-bg);
  font-size: 12px;
  flex: none;
}
.pp-slice-box {
  font-family: var(--pp-font-mono);
  white-space: pre-wrap;
  word-break: break-word;
  padding: 8px;
  border: 1px solid var(--pp-border);
  border-radius: 4px;
  background: var(--pp-panel-bg);
  margin: 8px 0;
}
.pp-slice-matched {
  background: color-mix(in srgb, var(--pp-success) 20%, transparent);
  border-bottom: 2px solid var(--pp-success);
}
.pp-slice-trailing {
  background: color-mix(in srgb, var(--pp-warning) 20%, transparent);
  border-bottom: 2px dashed var(--pp-warning);
}
.pp-slice-fail-pos {
  background: color-mix(in srgb, var(--pp-danger) 28%, transparent);
  border-bottom: 2px solid var(--pp-danger);
}
.pp-trace-list {
  list-style: none;
  margin: 0;
  padding-left: 14px;
}
.pp-trace-list.pp-trace-root {
  padding-left: 0;
}
.pp-trace-row {
  display: flex;
  align-items: center;
  gap: 6px;
  padding: 2px 4px;
  border-radius: 3px;
  font-size: 12px;
}
.pp-trace-row:hover {
  background: var(--pp-panel-bg);
}
.pp-trace-toggle {
  min-width: 20px;
  min-height: 20px;
  padding: 0 4px;
  font-size: 10px;
}
.pp-heatmap-box {
  font-family: var(--pp-font-mono);
  white-space: pre-wrap;
  word-break: break-word;
  padding: 10px;
  border: 1px solid var(--pp-border);
  border-radius: 4px;
  margin-bottom: 12px;
  line-height: 1.6;
}
.pp-heat-1 { background: color-mix(in srgb, var(--pp-warning) 18%, transparent); }
.pp-heat-2 { background: color-mix(in srgb, var(--pp-warning) 35%, transparent); }
.pp-heat-3 { background: color-mix(in srgb, var(--pp-danger) 30%, transparent); }
.pp-heat-4 { background: color-mix(in srgb, var(--pp-danger) 50%, transparent); }
.pp-input-toolbar {
  padding-bottom: 0;
}
.pp-pg-tablist {
  background: var(--pp-panel-bg);
  border-bottom: 1px solid var(--pp-border);
  padding: 0 12px;
  flex: none;
}
.pp-progress-wrap {
  border: 1px solid var(--pp-border);
  border-radius: 4px;
  padding: 8px;
  overflow: auto;
}
.pp-progress-wrap svg {
  max-width: 100%;
  height: auto;
}
.pp-mode-switch {
  display: inline-flex;
  align-items: center;
  border: 1px solid var(--pp-border);
  border-radius: 4px;
  overflow: hidden;
  background: var(--pp-surface-bg);
}
.pp-mode-btn {
  border: none;
  border-radius: 0;
  background: transparent;
  color: var(--pp-muted-fg);
  padding: 2px 10px;
  min-height: 24px;
  font-size: 12px;
  font-weight: 500;
}
.pp-mode-btn[aria-checked="true"] {
  background: var(--vscode-button-background, var(--pp-accent));
  color: var(--vscode-button-foreground, #ffffff);
}
.pp-mode-controls {
  display: inline-flex;
  align-items: center;
  gap: 8px;
  flex-wrap: wrap;
}
.pp-banner-row {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 8px;
  flex-wrap: wrap;
}
.pp-banner-actions {
  display: inline-flex;
  align-items: center;
  gap: 6px;
  flex: none;
}
.pp-section-card {
  border: 1px solid var(--pp-border);
  border-radius: 4px;
  padding: 10px;
  margin-top: 10px;
  background: var(--pp-panel-bg);
}
.pp-section-heading {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 8px;
  margin: 0 0 8px 0;
  font-size: 12px;
  font-weight: 600;
  color: var(--pp-heading-fg);
}
.pp-chip-list {
  display: flex;
  flex-wrap: wrap;
  gap: 4px;
  margin: 4px 0 8px 0;
}
.pp-chip {
  font-family: var(--pp-font-mono);
  font-size: 11px;
  padding: 1px 6px;
  border: 1px solid var(--pp-border);
  border-radius: 3px;
  background: var(--pp-surface-bg);
}
.pp-ast-key {
  color: var(--pp-accent);
  font-weight: 600;
}
.pp-ast-type {
  color: var(--pp-muted-fg);
  font-size: 11px;
}
.pp-muted-label {
  color: var(--pp-muted-fg);
  font-size: 12px;
  margin-top: 6px;
}
.pp-dbg-bar {
  display: flex;
  flex-direction: column;
  gap: 6px;
  padding: 6px 12px;
  border-bottom: 1px solid var(--pp-border);
  background: var(--pp-surface-bg);
  font-size: 12px;
  flex: none;
}
.pp-dbg-row {
  display: flex;
  align-items: center;
  gap: 6px;
  flex-wrap: wrap;
}
.pp-dbg-slider {
  flex: 1 1 140px;
  min-width: 100px;
  accent-color: var(--pp-accent);
  cursor: pointer;
}
.pp-dbg-counter {
  font-family: var(--pp-font-mono);
  font-size: 11px;
  color: var(--pp-muted-fg);
  white-space: nowrap;
}
.pp-dbg-note {
  font-size: 11px;
  color: var(--pp-warning);
}
.pp-dbg-inspector {
  display: flex;
  flex-direction: column;
  gap: 6px;
  padding: 8px 12px;
  border-bottom: 1px solid var(--pp-border);
  background: var(--pp-panel-bg);
  font-size: 12px;
  flex: none;
}
.pp-dbg-meta-row {
  display: flex;
  align-items: center;
  gap: 8px;
  flex-wrap: wrap;
}
.pp-dbg-input-box {
  font-family: var(--pp-font-mono);
  font-size: 12px;
  white-space: pre-wrap;
  word-break: break-word;
  padding: 6px 8px;
  border: 1px solid var(--pp-border);
  border-radius: 4px;
  background: var(--pp-surface-bg);
  max-height: 92px;
  overflow: auto;
  line-height: 1.55;
}
.pp-dbg-cursor {
  display: inline-block;
  width: 2px;
  height: 1.15em;
  vertical-align: text-bottom;
  background: var(--pp-accent);
  margin: 0 1px 0 -1px;
  border-radius: 1px;
}
.pp-dbg-range-matched {
  outline: 1px solid var(--pp-success);
  border-bottom: 2px solid var(--pp-success);
}
.pp-dbg-range-matched:not([class*="pp-heat-"]) {
  background: color-mix(in srgb, var(--pp-success) 22%, transparent);
}
.pp-dbg-range-failed {
  outline: 1px solid var(--pp-danger);
  border-bottom: 2px solid var(--pp-danger);
}
.pp-dbg-range-failed:not([class*="pp-heat-"]) {
  background: color-mix(in srgb, var(--pp-danger) 24%, transparent);
}
.pp-dbg-range-active {
  border-bottom: 2px solid var(--pp-accent);
}
.pp-dbg-range-active:not([class*="pp-heat-"]) {
  background: color-mix(in srgb, var(--pp-accent) 20%, transparent);
}
.pp-dbg-stack {
  display: flex;
  align-items: center;
  flex-wrap: wrap;
  gap: 4px;
  font-size: 11px;
}
.pp-dbg-frame {
  font-family: var(--pp-font-mono);
  font-size: 11px;
  padding: 1px 6px;
  border: 1px solid var(--pp-border);
  border-radius: 3px;
  background: var(--pp-surface-bg);
  color: var(--pp-fg);
}
.pp-dbg-frame-top {
  border-color: var(--pp-accent);
  font-weight: 600;
}
.pp-dbg-frame-bp {
  border-color: var(--pp-danger);
}
.pp-dbg-bp-chip {
  font-family: var(--pp-font-mono);
  font-size: 11px;
  padding: 1px 6px;
  border: 1px solid var(--pp-danger);
  border-radius: 10px;
  background: color-mix(in srgb, var(--pp-danger) 14%, transparent);
  color: var(--pp-fg);
}
.pp-trace-row {
  cursor: pointer;
}
.pp-trace-row-active {
  background: color-mix(in srgb, var(--pp-accent) 22%, transparent);
  outline: 1px solid var(--pp-accent);
}
.pp-bp-dot {
  min-width: 16px;
  min-height: 16px;
  padding: 0;
  border-radius: 50%;
  border: 1px solid var(--pp-border);
  background: transparent;
  color: var(--pp-muted-fg);
  font-size: 9px;
  line-height: 1;
}
.pp-bp-dot-active {
  border-color: var(--pp-danger);
  background: var(--pp-danger);
  color: #ffffff;
}
.pp-progress-scrubbable {
  cursor: crosshair;
  touch-action: none;
}
.pp-dbg-fail-text {
  color: var(--pp-danger);
  font-family: var(--pp-font-mono);
}
.pp-dbg-val-text {
  color: var(--pp-muted-fg);
  font-family: var(--pp-font-mono);
}
`;

    const bodyHtml = `
<header class="pp-header">
  <div class="pp-title-row">
    <h1 id="pg-heading">PetitParser Playground</h1>
    <div class="pp-mode-controls">
      <div class="pp-mode-switch" role="radiogroup" aria-label="Playground execution mode">
        <button type="button" role="radio" id="pg-mode-static" class="pp-mode-btn" aria-checked="true" title="Safe instant Static Mode (zero arbitrary user Dart code execution)">Static Mode</button>
        <button type="button" role="radio" id="pg-mode-live" class="pp-mode-btn" aria-checked="false" title="Opt-in Live Dart Mode (executes real .map/.where/custom Parser code in a trusted workspace)">Live Dart</button>
      </div>
      <span id="pg-mode-badge" class="pp-badge" title="Active execution mode">Static Mode</span>
    </div>
  </div>

  <div class="pp-toolbar" aria-label="Playground target and execution options">
    <span class="pp-field">
      <label for="pg-target">Target</label>
      <select id="pg-target"></select>
    </span>
    <span class="pp-field" id="pg-rule-wrap">
      <label for="pg-rule">Rule</label>
      <select id="pg-rule"></select>
    </span>
    <span class="pp-field">
      <input type="checkbox" id="pg-optimized">
      <label for="pg-optimized">Optimized</label>
    </span>
    <span class="pp-field">
      <input type="checkbox" id="pg-labeled-only" checked>
      <label for="pg-labeled-only">Labeled rules only</label>
    </span>
    <button type="button" id="pg-run" class="pp-primary">Run</button>
    <button type="button" id="pg-debug-dart" title="Launch native Dart-Code breakpoint debugging in .dart_tool/petitparser_ide/ with the current target, rule, factory, and sample input">Debug in Dart</button>
  </div>
</header>

<section class="pp-input-area" aria-label="Sample input">
  <div class="pp-input-header">
    <label for="pg-input">Sample input</label>
    <div class="pp-toolbar pp-input-toolbar">
      <button type="button" id="pg-generate" title="Synthesize valid sample inputs using min-depth DP">Generate Sample</button>
      <span class="pp-field" id="pg-generated-wrap" hidden>
        <label for="pg-generated">Generated</label>
        <select id="pg-generated"></select>
      </span>
      <button type="button" id="pg-save-test" title="Emit a Dart unit test (auto-detecting package:checks or package:test)">Save as Unit Test</button>
      <span class="pp-field">
        <label for="pg-history">History</label>
        <select id="pg-history">
          <option value="">Recent samples...</option>
        </select>
      </span>
      <button type="button" id="pg-clear">Clear</button>
    </div>
  </div>
  <textarea id="pg-input" spellcheck="false" placeholder="Type sample input to parse immediately..."></textarea>
</section>

<div id="pg-live-notice" class="pp-banner pp-banner-warning pp-banner-row" hidden></div>
<div id="pg-transparency" class="pp-banner pp-banner-warning" hidden></div>
<div id="pg-error" class="pp-banner pp-banner-error" role="alert" hidden></div>
<div id="pg-summary" class="pp-summary-strip" aria-live="polite">Ready</div>

<section id="pg-dbg-bar" class="pp-dbg-bar" aria-label="Time-travel parser debugger" hidden>
  <div class="pp-dbg-row">
    <button type="button" id="pg-dbg-first" title="Jump to first recorded step">|◀</button>
    <button type="button" id="pg-dbg-prev" title="Step backward (Alt+Left)">◀</button>
    <input type="range" id="pg-dbg-slider" class="pp-dbg-slider" min="0" max="0" value="0" aria-label="Time-travel step scrubber">
    <button type="button" id="pg-dbg-next" title="Step forward (Alt+Right)">▶</button>
    <button type="button" id="pg-dbg-last" title="Jump to last recorded step">▶|</button>
    <span id="pg-dbg-counter" class="pp-dbg-counter">Scrub 0 steps</span>
    <button type="button" id="pg-dbg-farthest-fail" title="Jump to farthest failure step">Farthest Failure</button>
    <button type="button" id="pg-dbg-worst-cliff" title="Jump to worst backtracking cliff">Worst Cliff</button>
    <button type="button" id="pg-dbg-exit" title="Exit time-travel mode and clear Dart editor highlight" hidden>Exit</button>
  </div>
  <div class="pp-dbg-row">
    <span class="pp-field">
      <label for="pg-dbg-bp-rule">Break on rule</label>
      <select id="pg-dbg-bp-rule">
        <option value="">Select rule...</option>
      </select>
    </span>
    <button type="button" id="pg-dbg-bp-toggle" title="Toggle breakpoint on selected rule">Toggle Breakpoint</button>
    <button type="button" id="pg-dbg-bp-prev" title="Continue backward to previous rule breakpoint" disabled>◀● Prev BP</button>
    <button type="button" id="pg-dbg-bp-next" title="Continue forward to next rule breakpoint" disabled>Next BP ●▶</button>
    <div id="pg-dbg-bp-list" class="pp-chip-list"></div>
    <span id="pg-dbg-note" class="pp-dbg-note" hidden></span>
  </div>
</section>

<section id="pg-dbg-inspector" class="pp-dbg-inspector" aria-label="Time-travel step inspector" hidden>
  <div id="pg-dbg-meta" class="pp-dbg-meta-row"></div>
  <div id="pg-dbg-input" class="pp-dbg-input-box" aria-label="Synchronized input cursor, matched or failed range, and backtrack heatmap"></div>
  <div id="pg-dbg-stack" class="pp-dbg-stack" aria-label="Active rule call stack"></div>
</section>

<div class="pp-tablist pp-pg-tablist" role="tablist" aria-label="Playground diagnostics" id="pg-tablist">
  <button type="button" role="tab" id="pg-tab-result" data-tab="result" aria-selected="true" tabindex="0">Result</button>
  <button type="button" role="tab" id="pg-tab-trace" data-tab="trace" aria-selected="false" tabindex="-1">Trace</button>
  <button type="button" role="tab" id="pg-tab-diagnose" data-tab="diagnose" aria-selected="false" tabindex="-1">Diagnose</button>
  <button type="button" role="tab" id="pg-tab-profile" data-tab="profile" aria-selected="false" tabindex="-1">Profile</button>
  <button type="button" role="tab" id="pg-tab-backtrack" data-tab="backtrack" aria-selected="false" tabindex="-1">Backtrack &amp; Heatmap</button>
  <button type="button" role="tab" id="pg-tab-progress" data-tab="progress" aria-selected="false" tabindex="-1">Progress</button>
</div>

<main class="pp-main">
  <div role="tabpanel" id="pg-panel-result" aria-labelledby="pg-tab-result" tabindex="0">
    <div class="pp-panel-scroll" id="pg-content-result"></div>
  </div>
  <div role="tabpanel" id="pg-panel-trace" aria-labelledby="pg-tab-trace" hidden>
    <div class="pp-panel-scroll" id="pg-content-trace"></div>
  </div>
  <div role="tabpanel" id="pg-panel-diagnose" aria-labelledby="pg-tab-diagnose" hidden>
    <div class="pp-panel-scroll" id="pg-content-diagnose"></div>
  </div>
  <div role="tabpanel" id="pg-panel-profile" aria-labelledby="pg-tab-profile" hidden>
    <div class="pp-panel-scroll" id="pg-content-profile"></div>
  </div>
  <div role="tabpanel" id="pg-panel-backtrack" aria-labelledby="pg-tab-backtrack" hidden>
    <div class="pp-panel-scroll" id="pg-content-backtrack"></div>
  </div>
  <div role="tabpanel" id="pg-panel-progress" aria-labelledby="pg-tab-progress" hidden>
    <div class="pp-panel-scroll" id="pg-content-progress"></div>
  </div>
</main>
`;

    return renderWebviewShell({
      title: 'PetitParser Playground',
      cspSource: webview.cspSource,
      nonce,
      scriptUri,
      extraCss,
      bodyHtml,
    });
  }
}
