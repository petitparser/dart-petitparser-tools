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
import { buildPlayHtml } from './panelTemplates';
import {
  JsonRpcError,
  RPC_ERROR_CANCELLED,
  RpcRequestHandle,
} from './rpcTransport';
import { PetitParserServerClient } from './serverClient';
import {
  GenerateSamplesResult,
  InspectGrammarResult,
  LiveDartEligibilityResult,
  ParserTarget,
  PlayDebugStepOutcome,
  PlayDebugStepPhase,
  PlayMode,
  PlayResult,
  SpanPayload,
} from './types';
import { createNonce } from './webviewHtml';

export { buildPlayHtml } from './panelTemplates';

interface PlayTargetState {
  filePath: string;
  grammarName?: string;
  ruleName?: string;
  parserName?: string;
  mode: PlayMode;
  labeledOnly: boolean;
  pinned: boolean;
  input: string;
}

type IncomingPlayMessage =
  | { type: 'ready' }
  | {
      type: 'run';
      input: string;
      mode?: PlayMode;
      labeledOnly?: boolean;
    }
  | { type: 'setMode'; mode: PlayMode }
  | { type: 'setLabeledOnly'; labeledOnly: boolean }
  | { type: 'configureFactory' }
  | { type: 'manageWorkspaceTrust' }
  | { type: 'saveAndRefresh' }
  | { type: 'generateSample' }
  | { type: 'selectGeneratedSample'; index: number }
  | { type: 'debugInDart'; input?: string }
  | {
      type: 'debugStepChanged';
      span?: SpanPayload;
      stepIndex: number;
      totalSteps: number;
      label: string;
      phase: PlayDebugStepPhase;
      outcome: PlayDebugStepOutcome;
      startPosition: number;
      endPosition: number;
      position: number;
      failureMessage?: string;
      valuePreview?: string;
    }
  | { type: 'debugClear' }
  | { type: 'jumpToSpan'; span: SpanPayload };

export type PlayDebugInDartHandler = (req: {
  target: ParserTarget;
  input: string;
  optimized: boolean;
}) => Promise<void>;

export class PlayPanelManager implements vscode.Disposable {
  private panel: vscode.WebviewPanel | null = null;
  private state: PlayTargetState = {
    filePath: '',
    mode: 'static',
    labeledOnly: true,
    pinned: true,
    input: '',
  };
  private lastInspect: InspectGrammarResult | null = null;
  private lastResult: PlayResult | null = null;
  private lastGenerated: GenerateSamplesResult | null = null;
  private lastEligibility: LiveDartEligibilityResult | null = null;
  private readonly dirtyWatchedFiles = new Set<string>();
  private sessionLiveDartApproved = false;
  private activeRunHandle: RpcRequestHandle<PlayResult> | null = null;
  private activeGenerateHandle: RpcRequestHandle<GenerateSamplesResult> | null =
    null;
  private runCounter = 0;
  private inspectCounter = 0;
  private generateCounter = 0;
  private sampleSeed = 42;
  private webviewReady = false;
  private pendingGenerateAfterReady = false;
  private debugInDartHandler: PlayDebugInDartHandler | null = null;

  constructor(
    private readonly context: vscode.ExtensionContext,
    private readonly serverClient: PetitParserServerClient,
  ) {}

  setDebugInDartHandler(handler: PlayDebugInDartHandler): void {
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

  get isOpen(): boolean {
    return this.panel !== null;
  }

  get isPinned(): boolean {
    return this.state.pinned;
  }

  get currentFilePath(): string {
    return this.state.filePath;
  }

  setPinned(pinned: boolean): void {
    this.state.pinned = pinned;
    this.syncContextKeys();
    this.updateTitle();
  }

  syncContextKeys(): void {
    void vscode.commands.executeCommand(
      'setContext',
      'petitparser.play.pinned',
      this.state.pinned,
    );
  }

  async open(target: ParserTarget): Promise<void> {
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
        'petitparser.play',
        'Play',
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
        this.syncContextKeys();
      });

      panel.onDidChangeViewState(() => {
        this.syncContextKeys();
      });

      panel.webview.onDidReceiveMessage((msg: IncomingPlayMessage) => {
        void this.handleMessage(msg);
      });

      const nonce = createNonce();
      const scriptUri = panel.webview
        .asWebviewUri(
          vscode.Uri.joinPath(
            this.context.extensionUri,
            'dist',
            'webview',
            'play.js',
          ),
        )
        .toString();

      panel.webview.html = buildPlayHtml({
        cspSource: panel.webview.cspSource,
        nonce,
        scriptUri,
      });
    }

    this.updateTitle();
    this.syncContextKeys();
    if (this.webviewReady) {
      await this.refreshInspectAndRun();
    }
  }

  /**
   * Follows editor/sidebar selection automatically across files, grammars,
   * productions, and standalone parsers when the Play panel is unpinned.
   */
  async followSelection(target: ParserTarget): Promise<void> {
    if (!this.panel || this.state.pinned) return;

    const sameFile =
      Boolean(this.state.filePath) &&
      path.resolve(this.state.filePath) === path.resolve(target.filePath);

    if (target.parserName) {
      if (sameFile && this.state.parserName === target.parserName) {
        return;
      }
      this.lastResult = null;
      this.lastGenerated = null;
      this.lastEligibility = null;
      this.dirtyWatchedFiles.clear();
      this.state = {
        ...this.state,
        filePath: target.filePath,
        grammarName: undefined,
        ruleName: undefined,
        parserName: target.parserName,
        input: sameFile ? this.state.input : '',
      };
      this.updateTitle();
      await this.refreshInspectAndRun();
      return;
    }

    const effectiveRuleName =
      target.ruleName ??
      this.lastInspect?.grammars.find((g) => g.name === target.grammarName)
        ?.startRule;
    if (
      sameFile &&
      !this.state.parserName &&
      this.state.grammarName === target.grammarName &&
      this.state.ruleName === effectiveRuleName
    ) {
      return;
    }

    this.lastResult = null;
    this.lastGenerated = null;
    this.lastEligibility = null;
    this.dirtyWatchedFiles.clear();
    this.state = {
      ...this.state,
      filePath: target.filePath,
      grammarName: target.grammarName,
      ruleName: target.ruleName,
      parserName: undefined,
      input: sameFile ? this.state.input : '',
    };
    this.updateTitle();
    await this.refreshInspectAndRun();
  }

  async openWithGeneratedSample(target: ParserTarget): Promise<void> {
    this.pendingGenerateAfterReady = true;
    await this.open(target);
    if (this.webviewReady && this.pendingGenerateAfterReady) {
      this.pendingGenerateAfterReady = false;
      await this.generateSamplesForCurrentTarget();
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
    if (
      !allowSetting &&
      !this.sessionLiveDartApproved &&
      this.state.mode === 'live'
    ) {
      this.state.mode = 'static';
      await this.executeRun();
      return;
    }
    await this.executeRun();
  }

  async configureLiveDartFactory(
    targetOverride?: ParserTarget,
    options: { switchPlayToLive?: boolean } = {},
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
        'Open a PetitParser Dart file or Play first to configure a Live Dart factory.',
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
      const items: Array<
        vscode.QuickPickItem & { value?: string; action: string }
      > = [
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
        (options.switchPlayToLive ?? true) &&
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

  private async handleMessage(msg: IncomingPlayMessage): Promise<void> {
    switch (msg.type) {
      case 'ready':
        this.webviewReady = true;
        await this.refreshInspectAndRun();
        break;
      case 'run': {
        this.state.input = msg.input;
        if (msg.labeledOnly !== undefined) {
          this.state.labeledOnly = msg.labeledOnly;
        }
        this.lastResult = null;
        if (msg.mode && msg.mode !== this.state.mode) {
          await this.requestSwitchMode(msg.mode);
        } else {
          await this.executeRun();
        }
        break;
      }
      case 'setLabeledOnly':
        this.state.labeledOnly = msg.labeledOnly;
        this.lastResult = null;
        await this.executeRun();
        break;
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
            optimized: false,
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
    const inspectId = ++this.inspectCounter;
    void this.panel.webview.postMessage({
      type: 'running',
      mode: this.state.mode,
    });
    try {
      await this.serverClient.syncDirtyDocuments();
      if (inspectId !== this.inspectCounter || !this.panel) return;
      const inspect = await this.serverClient.inspectGrammar({
        filePath: this.state.filePath,
      });
      if (inspectId !== this.inspectCounter || !this.panel) return;
      this.lastInspect = inspect;
      this.reconcileTargetWithInspect(inspect);
      this.updateTitle();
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
      if (inspectId !== this.inspectCounter || !this.panel) return;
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

  private isLiveDartSettingAllowed(): boolean {
    return vscode.workspace
      .getConfiguration('petitparser.play')
      .get<boolean>('allowLiveDart', false);
  }

  private getMaxDebugSteps(): number {
    const raw = vscode.workspace
      .getConfiguration('petitparser.play')
      .get<number>('maxDebugSteps', DEFAULT_MAX_DEBUG_STEPS);
    return clampMaxDebugSteps(raw);
  }

  private getLiveDartFactories(): Record<string, string> {
    const raw = vscode.workspace
      .getConfiguration('petitparser.liveDart')
      .get<unknown>('factories', {});
    return sanitizeLiveDartFactories(raw);
  }

  private async requestSwitchMode(requestedMode: PlayMode): Promise<void> {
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
          .getConfiguration('petitparser.play')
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
            kind:
              access.status === 'blocked_untrusted' ? 'untrusted' : 'opt_in',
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
      const factories =
        mode === 'live' ? this.getLiveDartFactories() : undefined;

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

      const handle = await this.serverClient.runPlayCancelable({
        filePath: this.state.filePath,
        input: this.state.input,
        grammarName: this.state.grammarName,
        ruleName: this.state.ruleName,
        parserName: this.state.parserName,
        mode,
        allowLiveDart: mode === 'live',
        factories,
        optimized: false,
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
          (s.enclosingName &&
            `${s.enclosingName}.${s.name}` === this.state.parserName),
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
    const label =
      this.state.parserName ??
      (this.state.grammarName
        ? this.state.ruleName
          ? `${this.state.grammarName}.${this.state.ruleName}`
          : this.state.grammarName
        : path.basename(this.state.filePath || 'Play'));
    this.panel.title = `Play: ${label}`;
  }
}
