import * as path from 'node:path';
import * as vscode from 'vscode';

import {
  JsonRpcProcessClient,
  RpcRequestHandle,
} from './rpcTransport';
import {
  buildServerLaunchSpec,
  DartResolutionHints,
  DartSdkInfo,
  resolveDartSdk,
  resolveServerLocation,
  ServerLaunchSpec,
} from './sdkResolver';
import {
  CleanupDebugHarnessResult,
  CodeLensResult,
  DependencyGraphResult,
  DiscoverParsersResult,
  EmitSampleTestResult,
  EXPECTED_IDE_PROTOCOL_VERSION,
  GenerateSamplesResult,
  InspectGrammarResult,
  LiveDartEligibilityResult,
  looksLikePetitParserDart,
  OptimizerDiffResult,
  PingResult,
  PlaygroundMode,
  PlaygroundResult,
  PrepareDebugHarnessResult,
  RailroadSvgResult,
  RuleSetsResult,
} from './types';

interface DartCodeExports {
  sdks?: {
    dart?: string;
    flutter?: string;
  };
  onSdksChanged?: vscode.Event<unknown>;
}

/**
 * Lazily spawns and manages the companion `petitparser_ide_server` process
 * over stdio JSON-RPC, synchronizing unsaved Dart overlays and idle client
 * state with automatic respawn after idle shutdown or crashes.
 */
export class PetitParserServerClient implements vscode.Disposable {
  private rpcClient: JsonRpcProcessClient | null = null;
  private startPromise: Promise<JsonRpcProcessClient> | null = null;
  private cachedDartSdk: DartSdkInfo | null = null;
  private readonly syncedOverlays = new Map<string, string>();
  private readonly disposables: vscode.Disposable[] = [];
  private activeViews = 0;
  private hasActiveEditor = false;
  private disposed = false;

  private readonly onDidRestartEmitter = new vscode.EventEmitter<void>();
  public readonly onDidRestart = this.onDidRestartEmitter.event;

  constructor(
    private readonly context: vscode.ExtensionContext,
    public readonly output: vscode.OutputChannel,
  ) {
    this.hookDartCodeSdkChanges();
  }

  get isRunning(): boolean {
    return this.rpcClient !== null && !this.rpcClient.isClosed;
  }

  /**
   * Resolves the current Dart SDK (using `Dart-Code` if available).
   */
  async getDartSdk(forceRefresh = false): Promise<DartSdkInfo> {
    if (this.cachedDartSdk && !forceRefresh) {
      return this.cachedDartSdk;
    }
    const hints = this.collectDartHints();
    const sdk = await resolveDartSdk(hints);
    this.cachedDartSdk = sdk;
    return sdk;
  }

  /**
   * Builds a launch specification for either `petitparser_ide_server` or
   * `petitparser_mcp_server` (reusing cached kernel snapshots in
   * `globalStorageUri` when enabled).
   */
  async resolveLaunchSpec(
    binaryName: 'petitparser_ide_server' | 'petitparser_mcp_server',
    extraArgs: string[],
    options: { allowCompile?: boolean } = {},
  ): Promise<ServerLaunchSpec> {
    const config = vscode.workspace.getConfiguration('petitparser.server');
    const dartSdk = await this.getDartSdk();
    const serverLocation = resolveServerLocation({
      configuredPackagePath: config.get<string>('packagePath', ''),
      extensionPath: this.context.extensionPath,
      workspaceFolders: (vscode.workspace.workspaceFolders ?? []).map(
        (f) => f.uri.fsPath,
      ),
    });
    const extensionVersion =
      String(this.context.extension.packageJSON?.version ?? '0.3.0');
    const useCachedSnapshot = config.get<boolean>('useCachedSnapshot', true);

    return buildServerLaunchSpec({
      binaryName,
      extraArgs,
      dartSdk,
      serverLocation,
      extensionVersion,
      globalStorageDir: this.context.globalStorageUri.fsPath,
      useCachedSnapshot,
      allowCompile: options.allowCompile ?? true,
      log: (msg) => this.output.appendLine(`[snapshot] ${msg}`),
    });
  }

  /**
   * Updates active Webview count and whether a PetitParser Dart editor is
   * currently focused so the server's idle monitor pauses/resumes accurately.
   */
  setClientState(state: {
    activeViews?: number;
    hasActiveEditor?: boolean;
  }): void {
    if (state.activeViews !== undefined) {
      this.activeViews = Math.max(0, state.activeViews);
    }
    if (state.hasActiveEditor !== undefined) {
      this.hasActiveEditor = state.hasActiveEditor;
    }
    if (this.rpcClient && !this.rpcClient.isClosed) {
      void this.rpcClient
        .sendRequest('petitparser/setActiveClientState', {
          activeViews: this.activeViews,
          hasActiveEditor: this.hasActiveEditor,
        })
        .catch(() => undefined);
    }
  }

  incrementActiveViews(): void {
    this.setClientState({ activeViews: this.activeViews + 1 });
  }

  decrementActiveViews(): void {
    this.setClientState({ activeViews: Math.max(0, this.activeViews - 1) });
  }

  /**
   * Pushes an unsaved editor overlay to the server (only when the server is
   * already running, or stores it locally to replay upon lazy startup).
   */
  async syncOverlay(filePath: string, content: string): Promise<void> {
    const normalized = path.resolve(filePath);
    this.syncedOverlays.set(normalized, content);
    if (this.rpcClient && !this.rpcClient.isClosed) {
      await this.rpcClient.sendRequest('petitparser/setOverlay', {
        filePath: normalized,
        content,
      });
    }
  }

  /**
   * Clears an unsaved overlay when a document is saved or closed.
   */
  async removeOverlay(filePath: string): Promise<void> {
    const normalized = path.resolve(filePath);
    this.syncedOverlays.delete(normalized);
    if (this.rpcClient && !this.rpcClient.isClosed) {
      await this.rpcClient
        .sendRequest('petitparser/removeOverlay', { filePath: normalized })
        .catch(() => undefined);
    }
  }

  /**
   * Ensures all currently dirty PetitParser Dart documents are registered as
   * overlays before executing an analysis query.
   */
  async syncDirtyDocuments(): Promise<void> {
    for (const doc of vscode.workspace.textDocuments) {
      if (
        doc.languageId === 'dart' &&
        doc.uri.scheme === 'file' &&
        doc.isDirty &&
        looksLikePetitParserDart(doc.getText())
      ) {
        await this.syncOverlay(doc.uri.fsPath, doc.getText());
      }
    }
  }

  async discoverParsers(params: {
    filePath?: string;
    directoryPath?: string;
    includeDependencies?: boolean;
    includeOptimizerRecommendations?: boolean;
    includeSharedSubparserRecommendations?: boolean;
  }): Promise<DiscoverParsersResult> {
    return this.request<DiscoverParsersResult>(
      'petitparser/discoverParsers',
      params,
    );
  }

  async inspectGrammar(params: {
    filePath: string;
    grammarName?: string;
  }): Promise<InspectGrammarResult> {
    return this.request<InspectGrammarResult>(
      'petitparser/inspectGrammar',
      params,
    );
  }

  async ruleSets(params: {
    filePath: string;
    ruleName: string;
    grammarName?: string;
  }): Promise<RuleSetsResult> {
    return this.request<RuleSetsResult>('petitparser/ruleSets', params);
  }

  async railroadSvg(params: {
    filePath: string;
    grammarName?: string;
    ruleName?: string;
    parserName?: string;
    allRules?: boolean;
    optimized?: boolean;
    includeStyles?: boolean;
    idPrefix?: string;
  }): Promise<RailroadSvgResult> {
    return this.request<RailroadSvgResult>('petitparser/railroadSvg', params);
  }

  async dependencyGraph(params: {
    filePath: string;
    grammarName?: string;
    layout?: string;
    focusRule?: string;
    maxHops?: number;
    format?: 'svg' | 'dot' | 'mermaid' | 'all' | 'json';
    includeStyles?: boolean;
    idPrefix?: string;
  }): Promise<DependencyGraphResult> {
    return this.request<DependencyGraphResult>(
      'petitparser/dependencyGraph',
      params,
    );
  }

  async optimizerDiffCancelable(params: {
    filePath: string;
    grammarName?: string;
    parserName?: string;
    ruleName?: string;
    includeBeforeAfterSvg?: boolean;
    timeoutMs?: number;
  }): Promise<RpcRequestHandle<OptimizerDiffResult>> {
    const client = await this.ensureStarted();
    return client.sendCancelableRequest<OptimizerDiffResult>(
      'petitparser/optimizerDiff',
      params,
    );
  }

  async checkLiveDartEligibility(params: {
    filePath: string;
    grammarName?: string;
    ruleName?: string;
    parserName?: string;
    factoryExpression?: string;
    factories?: Record<string, string>;
  }): Promise<LiveDartEligibilityResult> {
    return this.request<LiveDartEligibilityResult>(
      'petitparser/checkLiveDartEligibility',
      params,
    );
  }

  async disposeLiveDartRunners(): Promise<{ ok: boolean }> {
    return this.request<{ ok: boolean }>('petitparser/disposeLiveDartRunners');
  }

  async prepareDebugHarness(params: {
    filePath: string;
    input: string;
    grammarName?: string;
    ruleName?: string;
    parserName?: string;
    allowLiveDart: boolean;
    factoryExpression?: string;
    factories?: Record<string, string>;
    optimized?: boolean;
  }): Promise<PrepareDebugHarnessResult> {
    return this.request<PrepareDebugHarnessResult>(
      'petitparser/prepareDebugHarness',
      params,
    );
  }

  async cleanupDebugHarness(
    scriptPath?: string,
  ): Promise<CleanupDebugHarnessResult> {
    return this.request<CleanupDebugHarnessResult>(
      'petitparser/cleanupDebugHarness',
      scriptPath ? { scriptPath } : {},
    );
  }

  async runPlaygroundCancelable(params: {
    filePath: string;
    input: string;
    grammarName?: string;
    ruleName?: string;
    parserName?: string;
    mode?: PlaygroundMode;
    allowLiveDart?: boolean;
    factoryExpression?: string;
    factories?: Record<string, string>;
    optimized?: boolean;
    labeledOnly?: boolean;
    maxSteps?: number;
    maxTraceNodes?: number;
    maxProgressPoints?: number;
    maxDebugSteps?: number;
    timeoutMs?: number;
  }): Promise<RpcRequestHandle<PlaygroundResult>> {
    const client = await this.ensureStarted();
    return client.sendCancelableRequest<PlaygroundResult>(
      'petitparser/runPlayground',
      params,
    );
  }

  async codeLens(filePath: string): Promise<CodeLensResult> {
    return this.request<CodeLensResult>('petitparser/codeLens', { filePath });
  }

  async generateSamplesCancelable(params: {
    filePath: string;
    grammarName?: string;
    ruleName?: string;
    parserName?: string;
    count?: number;
    seed?: number;
    maxDepth?: number;
    maxRepeat?: number;
    maxLookaheadRetries?: number;
    maxVerificationSteps?: number;
    timeoutMs?: number;
  }): Promise<RpcRequestHandle<GenerateSamplesResult>> {
    const client = await this.ensureStarted();
    return client.sendCancelableRequest<GenerateSamplesResult>(
      'petitparser/generateSamples',
      params,
    );
  }

  async generateSamples(params: {
    filePath: string;
    grammarName?: string;
    ruleName?: string;
    parserName?: string;
    count?: number;
    seed?: number;
    maxDepth?: number;
    maxRepeat?: number;
    timeoutMs?: number;
  }): Promise<GenerateSamplesResult> {
    return this.request<GenerateSamplesResult>(
      'petitparser/generateSamples',
      params,
    );
  }

  async emitSampleTest(params: {
    filePath: string;
    input: string;
    expectedSuccess: boolean;
    grammarName?: string;
    ruleName?: string;
    parserName?: string;
    isFullMatch?: boolean;
    matchedPosition?: number;
    failurePosition?: number;
    failureMessage?: string;
    testName?: string;
    assertionStyle?: 'auto' | 'checks' | 'test';
    targetTestFilePath?: string;
    existingTestFileContent?: string;
  }): Promise<EmitSampleTestResult> {
    return this.request<EmitSampleTestResult>(
      'petitparser/emitSampleTest',
      params,
    );
  }

  async restart(): Promise<void> {
    this.cachedDartSdk = null;
    await this.stop();
    await this.ensureStarted();
    this.onDidRestartEmitter.fire();
  }

  async stop(): Promise<void> {
    const current = this.rpcClient;
    this.rpcClient = null;
    this.startPromise = null;
    if (current) {
      await current.shutdown();
    }
  }

  dispose(): void {
    this.disposed = true;
    for (const d of this.disposables) {
      d.dispose();
    }
    this.disposables.length = 0;
    this.onDidRestartEmitter.dispose();
    if (this.rpcClient) {
      this.rpcClient.kill();
      this.rpcClient = null;
    }
  }

  private async request<T>(
    method: string,
    params?: Record<string, unknown>,
  ): Promise<T> {
    const client = await this.ensureStarted();
    return client.sendRequest<T>(method, params);
  }

  private async ensureStarted(): Promise<JsonRpcProcessClient> {
    if (this.disposed) {
      throw new Error('PetitParserServerClient has been disposed.');
    }
    if (this.rpcClient && !this.rpcClient.isClosed) {
      return this.rpcClient;
    }
    if (this.startPromise) {
      return this.startPromise;
    }

    this.startPromise = this.spawnServer().finally(() => {
      this.startPromise = null;
    });
    return this.startPromise;
  }

  private async spawnServer(): Promise<JsonRpcProcessClient> {
    const config = vscode.workspace.getConfiguration('petitparser.server');
    const idleTimeoutSeconds = Math.max(
      0,
      Math.floor(config.get<number>('idleTimeoutSeconds', 600)),
    );

    const spec = await this.resolveLaunchSpec('petitparser_ide_server', [
      '--framing=lsp',
      `--idle-timeout=${idleTimeoutSeconds}`,
    ]);

    this.output.appendLine(
      `[server] Starting petitparser_ide_server via ${spec.description}`,
    );

    const client = new JsonRpcProcessClient({
      command: spec.command,
      args: spec.args,
      cwd: spec.cwd,
      onStderr: (chunk) => {
        const trimmed = chunk.trimEnd();
        if (trimmed) {
          this.output.appendLine(`[server:stderr] ${trimmed}`);
        }
      },
    });

    client.on('exit', (code, signal) => {
      if (this.rpcClient === client) {
        this.rpcClient = null;
        this.output.appendLine(
          `[server] petitparser_ide_server exited (code=${code ?? 'null'}, signal=${signal ?? 'null'})`,
        );
      }
    });

    // Verify readiness and protocol compatibility with ping before exposing to callers.
    const ping = await client.sendRequest<PingResult>('petitparser/ping');
    if (ping.protocolVersion !== EXPECTED_IDE_PROTOCOL_VERSION) {
      const actual =
        ping.protocolVersion === undefined
          ? 'unversioned (legacy)'
          : `v${ping.protocolVersion}`;
      const msg =
        `PetitParser IDE server protocol version mismatch: expected v${EXPECTED_IDE_PROTOCOL_VERSION}, ` +
        `got ${actual}. Restart the server or update petitparser_ide_server.`;
      this.output.appendLine(`[server] WARNING: ${msg}`);
      void vscode.window.showWarningMessage(msg);
    } else {
      this.output.appendLine(
        `[server] Protocol v${ping.protocolVersion} (${ping.capabilities?.length ?? 0} capabilities).`,
      );
    }
    this.rpcClient = client;

    // Replay active client state and any dirty overlays.
    await client
      .sendRequest('petitparser/setActiveClientState', {
        activeViews: this.activeViews,
        hasActiveEditor: this.hasActiveEditor,
      })
      .catch(() => undefined);

    for (const [filePath, content] of this.syncedOverlays.entries()) {
      await client
        .sendRequest('petitparser/setOverlay', { filePath, content })
        .catch(() => undefined);
    }

    this.output.appendLine('[server] petitparser_ide_server ready.');
    return client;
  }

  private collectDartHints(): DartResolutionHints {
    const ppConfig = vscode.workspace.getConfiguration('petitparser.server');
    const dartConfig = vscode.workspace.getConfiguration('dart');
    const dartExt = vscode.extensions.getExtension<DartCodeExports>(
      'Dart-Code.dart-code',
    );
    const dartCodeSdkPath = dartExt?.isActive
      ? dartExt.exports?.sdks?.dart
      : undefined;

    return {
      configuredDartExecutable: ppConfig.get<string>('dartExecutable', ''),
      dartCodeSdkPath,
      dartSdkSettingPath: dartConfig.get<string>('sdkPath', ''),
      flutterSdkSettingPath: dartConfig.get<string>('flutterSdkPath', ''),
    };
  }

  private hookDartCodeSdkChanges(): void {
    const dartExt = vscode.extensions.getExtension<DartCodeExports>(
      'Dart-Code.dart-code',
    );
    if (dartExt?.isActive && dartExt.exports?.onSdksChanged) {
      this.disposables.push(
        dartExt.exports.onSdksChanged(() => {
          this.cachedDartSdk = null;
          if (this.isRunning) {
            this.output.appendLine(
              '[server] Dart-Code SDK changed; restarting petitparser_ide_server...',
            );
            void this.restart().catch((err) => {
              this.output.appendLine(
                `[server] Restart after SDK change failed: ${String(err)}`,
              );
            });
          }
        }),
      );
    }
  }
}
