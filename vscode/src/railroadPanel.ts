import * as path from 'node:path';
import * as vscode from 'vscode';

import { revealSpan } from './navigation';
import { buildRailroadHtml } from './panelTemplates';
import {
  canShowAllRailroadParsers,
  RailroadPanelState,
  reconcileRailroadState,
  resolveRailroadOpenState,
} from './railroadCore';
import { PetitParserServerClient } from './serverClient';
import {
  InspectGrammarResult,
  ParserTarget,
  RailroadSvgResult,
  SpanPayload,
} from './types';
import { createNonce } from './webviewHtml';

export { buildRailroadHtml } from './panelTemplates';
export type { RailroadPanelState } from './railroadCore';

type IncomingRailroadMessage =
  | { type: 'ready' }
  | { type: 'jumpToSpan'; span: SpanPayload }
  | {
      type: 'jumpToParser';
      ruleName: string;
      grammarName?: string;
      fallbackSpan?: SpanPayload;
    };

export class RailroadPanelManager implements vscode.Disposable {
  private panel: vscode.WebviewPanel | null = null;
  private state: RailroadPanelState = {
    filePath: '',
    allRules: false,
    pinned: false,
  };
  private lastInspect: InspectGrammarResult | null = null;
  private lastRailroad: RailroadSvgResult | null = null;
  private renderCounter = 0;
  private webviewReady = false;
  private onParserSelected?: (target: ParserTarget) => void;

  constructor(
    private readonly context: vscode.ExtensionContext,
    private readonly serverClient: PetitParserServerClient,
  ) {}

  setOnParserSelected(handler: (target: ParserTarget) => void): void {
    this.onParserSelected = handler;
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

  async open(target: ParserTarget): Promise<void> {
    this.state = resolveRailroadOpenState(this.state, target);

    if (this.panel) {
      this.panel.reveal(vscode.ViewColumn.Beside, true);
    } else {
      this.webviewReady = false;
      const panel = vscode.window.createWebviewPanel(
        'petitparser.railroad',
        'Railroad',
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
        this.panel = null;
        this.webviewReady = false;
        this.serverClient.decrementActiveViews();
        this.syncContextKeys();
      });

      panel.onDidChangeViewState(() => {
        this.syncContextKeys();
      });

      panel.webview.onDidReceiveMessage((msg: IncomingRailroadMessage) => {
        void this.handleMessage(msg);
      });

      const nonce = createNonce();
      const scriptUri = panel.webview
        .asWebviewUri(
          vscode.Uri.joinPath(
            this.context.extensionUri,
            'dist',
            'webview',
            'railroad.js',
          ),
        )
        .toString();

      panel.webview.html = buildRailroadHtml({
        cspSource: panel.webview.cspSource,
        nonce,
        scriptUri,
      });
    }

    this.updateTitle();
    this.syncContextKeys();
    if (this.webviewReady) {
      await this.refresh();
    }
  }

  setPinned(pinned: boolean): void {
    this.state.pinned = pinned;
    this.syncContextKeys();
    this.updateTitle();
  }

  async setAllRules(allRules: boolean): Promise<void> {
    if (allRules && this.state.parserName) {
      this.state = {
        ...this.state,
        grammarName: undefined,
        ruleName: undefined,
        parserName: undefined,
        allRules: true,
      };
      this.syncContextKeys();
      await this.refresh();
      return;
    }
    if (this.state.allRules === allRules) return;
    this.state.allRules = allRules;
    this.syncContextKeys();
    await this.refresh();
  }

  async exportSvg(): Promise<void> {
    await this.handleExportSvg();
  }

  resetZoom(): void {
    if (!this.panel) return;
    void this.panel.webview.postMessage({ type: 'resetZoom' });
  }

  syncContextKeys(): void {
    void vscode.commands.executeCommand(
      'setContext',
      'petitparser.railroad.pinned',
      this.state.pinned,
    );
    void vscode.commands.executeCommand(
      'setContext',
      'petitparser.railroad.allParsers',
      this.state.allRules,
    );
    void vscode.commands.executeCommand(
      'setContext',
      'petitparser.railroad.canShowAllParsers',
      canShowAllRailroadParsers(this.state, this.lastInspect),
    );
  }

  /**
   * Follows editor/sidebar selection automatically across files, grammars,
   * parsers, and standalone parsers unless the panel is pinned.
   */
  async followSelection(target: ParserTarget): Promise<void> {
    if (!this.panel || this.state.pinned) return;

    const sameFile =
      Boolean(this.state.filePath) &&
      path.resolve(this.state.filePath) === path.resolve(target.filePath);

    if (
      sameFile &&
      this.state.allRules &&
      !this.state.grammarName &&
      !this.state.parserName
    ) {
      if (target.ruleName) {
        this.state = {
          ...this.state,
          ruleName: target.ruleName,
        };
        this.updateTitle();
        void this.panel.webview.postMessage({
          type: 'highlightParser',
          grammarName: target.grammarName,
          ruleName: target.ruleName,
          state: this.state,
        });
      }
      return;
    }

    if (target.parserName) {
      if (sameFile && this.state.parserName === target.parserName) {
        return;
      }
      this.state = {
        ...this.state,
        filePath: target.filePath,
        grammarName: undefined,
        ruleName: undefined,
        parserName: target.parserName,
      };
      await this.refresh();
      return;
    }

    if (
      sameFile &&
      !this.state.parserName &&
      this.state.grammarName === target.grammarName &&
      this.state.ruleName === target.ruleName
    ) {
      return;
    }

    const sameGrammar =
      sameFile &&
      !this.state.parserName &&
      Boolean(target.grammarName) &&
      this.state.grammarName === target.grammarName;

    this.state = {
      ...this.state,
      filePath: target.filePath,
      grammarName: target.grammarName,
      ruleName: target.ruleName,
      parserName: undefined,
    };

    if (sameGrammar && this.state.allRules && target.ruleName) {
      this.updateTitle();
      void this.panel.webview.postMessage({
        type: 'highlightParser',
        grammarName: target.grammarName,
        ruleName: target.ruleName,
        state: this.state,
      });
      return;
    }

    await this.refresh();
  }

  async refreshIfShowing(filePath: string): Promise<void> {
    if (
      !this.panel ||
      !this.state.filePath ||
      path.resolve(this.state.filePath) !== path.resolve(filePath)
    ) {
      return;
    }
    await this.refresh();
  }

  dispose(): void {
    this.panel?.dispose();
    this.panel = null;
  }

  private async handleMessage(msg: IncomingRailroadMessage): Promise<void> {
    switch (msg.type) {
      case 'ready':
        this.webviewReady = true;
        await this.refresh();
        break;
      case 'jumpToSpan':
        await revealSpan(msg.span);
        break;
      case 'jumpToParser': {
        const effectiveGrammar = msg.grammarName ?? this.state.grammarName;
        const span =
          this.findParserSpan(msg.ruleName, effectiveGrammar) ??
          msg.fallbackSpan;
        if (span) {
          await revealSpan(span);
        }
        this.state.ruleName = msg.ruleName;
        if (this.state.allRules) {
          this.updateTitle();
          this.onParserSelected?.({
            filePath: this.state.filePath,
            grammarName: effectiveGrammar,
            ruleName: msg.ruleName,
          });
          void this.panel?.webview.postMessage({
            type: 'highlightParser',
            grammarName: effectiveGrammar,
            ruleName: msg.ruleName,
            state: this.state,
          });
        } else {
          if (msg.grammarName) {
            this.state.grammarName = msg.grammarName;
          }
          this.onParserSelected?.({
            filePath: this.state.filePath,
            grammarName: this.state.grammarName,
            ruleName: msg.ruleName,
          });
          await this.refresh();
        }
        break;
      }
    }
  }

  private async refresh(): Promise<void> {
    if (!this.panel || !this.state.filePath) return;
    const reqId = ++this.renderCounter;
    this.syncContextKeys();
    this.updateTitle();

    void this.panel.webview.postMessage({
      type: 'loading',
      state: this.state,
    });

    try {
      await this.serverClient.syncDirtyDocuments();
      const inspect = await this.serverClient.inspectGrammar({
        filePath: this.state.filePath,
      });
      if (reqId !== this.renderCounter || !this.panel) return;
      this.lastInspect = inspect;
      this.reconcileTargetWithInspect(inspect);
      this.syncContextKeys();
      this.updateTitle();

      const railroad = await this.serverClient.railroadSvg({
        filePath: this.state.filePath,
        grammarName: this.state.grammarName,
        ruleName: this.state.allRules ? undefined : this.state.ruleName,
        parserName: this.state.parserName,
        allRules: this.state.allRules,
        includeStyles: true,
        idPrefix: 'pp-rr',
      });
      if (reqId !== this.renderCounter || !this.panel) return;
      this.lastRailroad = railroad;
      void this.panel.webview.postMessage({
        type: 'data',
        state: this.state,
        railroad,
      });
    } catch (err) {
      if (reqId !== this.renderCounter || !this.panel) return;
      void this.panel.webview.postMessage({
        type: 'error',
        state: this.state,
        message: err instanceof Error ? err.message : String(err),
      });
    }
  }

  private reconcileTargetWithInspect(inspect: InspectGrammarResult): void {
    this.state = reconcileRailroadState(this.state, inspect);
  }

  private findParserSpan(
    ruleName: string,
    grammarName?: string,
  ): SpanPayload | undefined {
    if (!this.lastInspect) return undefined;
    const preferredName = grammarName ?? this.state.grammarName;
    const preferred = preferredName
      ? this.lastInspect.grammars.find((g) => g.name === preferredName)
      : undefined;
    const candidates = preferred
      ? [
          preferred,
          ...this.lastInspect.grammars.filter((g) => g !== preferred),
        ]
      : this.lastInspect.grammars;
    for (const grammar of candidates) {
      const span =
        grammar.rules.find((r) => r.name === ruleName)?.definitionSpan ??
        grammar.parametrizedParsers.find((m) => m.name === ruleName)
          ?.definitionSpan;
      if (span) return span;
    }
    return undefined;
  }

  private async handleExportSvg(): Promise<void> {
    const content = this.lastRailroad?.svg;
    if (!content || !this.state.filePath) {
      void vscode.window.showWarningMessage(
        'Nothing available to export as SVG.',
      );
      return;
    }

    const base =
      this.state.parserName ??
      (this.state.grammarName && this.state.ruleName && !this.state.allRules
        ? `${this.state.grammarName}-${this.state.ruleName}`
        : (this.state.grammarName ??
          (path.basename(
            this.state.filePath,
            path.extname(this.state.filePath),
          ) ||
            'railroad')));
    const uri = await vscode.window.showSaveDialog({
      defaultUri: vscode.Uri.file(
        path.join(path.dirname(this.state.filePath), `${base}.svg`),
      ),
      filters: { 'SVG Image': ['svg'] },
    });
    if (!uri) return;
    await vscode.workspace.fs.writeFile(uri, Buffer.from(content, 'utf8'));
    void vscode.window.showInformationMessage(
      `Exported SVG to ${path.basename(uri.fsPath)}.`,
    );
  }

  private updateTitle(): void {
    if (!this.panel) return;
    const label =
      this.state.parserName ??
      (this.state.grammarName
        ? this.state.ruleName && !this.state.allRules
          ? `${this.state.grammarName}.${this.state.ruleName}`
          : this.state.grammarName
        : path.basename(this.state.filePath || 'Railroad'));
    this.panel.title = `Railroad: ${label}`;
  }
}
