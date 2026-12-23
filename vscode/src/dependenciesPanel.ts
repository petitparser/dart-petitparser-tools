import * as path from 'node:path';
import * as vscode from 'vscode';

import { revealSpan } from './navigation';
import { buildDependenciesHtml } from './panelTemplates';
import { PetitParserServerClient } from './serverClient';
import {
  DependencyGraphResult,
  InspectGrammarResult,
  ParserTarget,
  SpanPayload,
} from './types';
import { createNonce } from './webviewHtml';

export { buildDependenciesHtml } from './panelTemplates';

export interface DependenciesPanelState {
  filePath: string;
  grammarName?: string;
  ruleName?: string;
  layout: 'layered' | 'stress' | 'tree' | 'radial';
  hops: 'all' | '1' | '2';
  pinned: boolean;
}

type IncomingDependenciesMessage =
  | { type: 'ready' }
  | { type: 'jumpToSpan'; span: SpanPayload }
  | { type: 'jumpToProduction'; ruleName: string; fallbackSpan?: SpanPayload };

export class DependenciesPanelManager implements vscode.Disposable {
  private panel: vscode.WebviewPanel | null = null;
  private state: DependenciesPanelState = {
    filePath: '',
    layout: 'layered',
    hops: 'all',
    pinned: false,
  };
  private lastInspect: InspectGrammarResult | null = null;
  private lastDepGraph: DependencyGraphResult | null = null;
  private renderCounter = 0;
  private webviewReady = false;
  private onProductionSelected?: (target: ParserTarget) => void;

  constructor(
    private readonly context: vscode.ExtensionContext,
    private readonly serverClient: PetitParserServerClient,
  ) {}

  setOnProductionSelected(handler: (target: ParserTarget) => void): void {
    this.onProductionSelected = handler;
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
    this.state = {
      ...this.state,
      filePath: target.filePath,
      grammarName: target.grammarName,
      ruleName: target.ruleName,
    };

    if (this.panel) {
      this.panel.reveal(vscode.ViewColumn.Beside, true);
    } else {
      this.webviewReady = false;
      const panel = vscode.window.createWebviewPanel(
        'petitparser.dependencies',
        'Dependencies',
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

      panel.webview.onDidReceiveMessage((msg: IncomingDependenciesMessage) => {
        void this.handleMessage(msg);
      });

      const nonce = createNonce();
      const scriptUri = panel.webview
        .asWebviewUri(
          vscode.Uri.joinPath(
            this.context.extensionUri,
            'dist',
            'webview',
            'dependencies.js',
          ),
        )
        .toString();

      panel.webview.html = buildDependenciesHtml({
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

  async setLayout(
    layout: 'layered' | 'stress' | 'tree' | 'radial',
  ): Promise<void> {
    if (this.state.layout === layout) return;
    this.state.layout = layout;
    this.syncContextKeys();
    await this.refresh();
  }

  async setHops(hops: 'all' | '1' | '2'): Promise<void> {
    if (this.state.hops === hops) return;
    this.state.hops = hops;
    this.syncContextKeys();
    await this.refresh();
  }

  async exportFormat(format: 'svg' | 'dot' | 'mermaid'): Promise<void> {
    await this.handleExport(format);
  }

  resetZoom(): void {
    if (!this.panel) return;
    void this.panel.webview.postMessage({ type: 'resetZoom' });
  }

  syncContextKeys(): void {
    void vscode.commands.executeCommand(
      'setContext',
      'petitparser.dependencies.pinned',
      this.state.pinned,
    );
    void vscode.commands.executeCommand(
      'setContext',
      'petitparser.dependencies.layout',
      this.state.layout,
    );
    void vscode.commands.executeCommand(
      'setContext',
      'petitparser.dependencies.hops',
      this.state.hops,
    );
  }

  /**
   * Follows editor/sidebar selection automatically across files, grammars, and
   * productions unless pinned.
   */
  async followSelection(target: ParserTarget): Promise<void> {
    if (!this.panel || this.state.pinned) return;
    // Standalone single parsers don't have a multi-production dependency graph;
    // preserve the current grammar graph when cursor touches a standalone parser.
    if (target.parserName && !target.grammarName) return;

    const sameFile =
      Boolean(this.state.filePath) &&
      path.resolve(this.state.filePath) === path.resolve(target.filePath);
    const sameGrammar =
      sameFile &&
      Boolean(target.grammarName) &&
      this.state.grammarName === target.grammarName;

    if (sameGrammar && this.state.ruleName === target.ruleName) {
      return;
    }

    this.state = {
      ...this.state,
      filePath: target.filePath,
      grammarName: target.grammarName,
      ruleName: target.ruleName,
    };

    if (sameGrammar && this.state.hops === 'all' && target.ruleName) {
      this.updateTitle();
      void this.panel.webview.postMessage({
        type: 'highlightProduction',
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

  private async handleMessage(msg: IncomingDependenciesMessage): Promise<void> {
    switch (msg.type) {
      case 'ready':
        this.webviewReady = true;
        await this.refresh();
        break;
      case 'jumpToSpan':
        await revealSpan(msg.span);
        break;
      case 'jumpToProduction': {
        const span = this.findProductionSpan(msg.ruleName) ?? msg.fallbackSpan;
        if (span) {
          await revealSpan(span);
        }
        this.state.ruleName = msg.ruleName;
        this.onProductionSelected?.({
          filePath: this.state.filePath,
          grammarName: this.state.grammarName,
          ruleName: msg.ruleName,
        });
        if (this.state.hops === 'all') {
          this.updateTitle();
          void this.panel?.webview.postMessage({
            type: 'highlightProduction',
            ruleName: msg.ruleName,
            state: this.state,
          });
        } else {
          await this.refresh();
        }
        break;
      }
    }
  }

  private async refresh(): Promise<void> {
    if (!this.panel || !this.state.filePath) return;
    const reqId = ++this.renderCounter;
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

      if (inspect.grammars.length === 0) {
        void this.panel.webview.postMessage({
          type: 'error',
          state: this.state,
          message:
            'Dependencies requires a GrammarDefinition, mixin, or multi-production parser in this file.',
        });
        return;
      }

      this.reconcileTargetWithInspect(inspect);
      this.updateTitle();

      const maxHops =
        this.state.hops === '1' ? 1 : this.state.hops === '2' ? 2 : undefined;
      const depGraph = await this.serverClient.dependencyGraph({
        filePath: this.state.filePath,
        grammarName: this.state.grammarName,
        layout: this.state.layout,
        focusRule: maxHops !== undefined ? this.state.ruleName : undefined,
        maxHops,
        format: 'svg',
        includeStyles: true,
        idPrefix: 'pp-dg',
      });
      if (reqId !== this.renderCounter || !this.panel) return;
      this.lastDepGraph = depGraph;
      void this.panel.webview.postMessage({
        type: 'data',
        state: this.state,
        dependency: depGraph,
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
  }

  private findProductionSpan(ruleName: string): SpanPayload | undefined {
    if (!this.lastInspect) return undefined;
    const grammar =
      this.lastInspect.grammars.find(
        (g) => g.name === this.state.grammarName,
      ) ?? this.lastInspect.grammars[0];
    if (!grammar) return undefined;
    return (
      grammar.rules.find((r) => r.name === ruleName)?.definitionSpan ??
      grammar.parametrizedProductions.find((m) => m.name === ruleName)
        ?.definitionSpan
    );
  }

  private async handleExport(
    format: 'svg' | 'dot' | 'mermaid',
  ): Promise<void> {
    if (!this.state.filePath) return;

    let content: string | undefined;
    let defaultExt: string = format;
    if (format === 'svg') {
      content = this.lastDepGraph?.svg;
    } else {
      const maxHops =
        this.state.hops === '1' ? 1 : this.state.hops === '2' ? 2 : undefined;
      const res = await this.serverClient.dependencyGraph({
        filePath: this.state.filePath,
        grammarName: this.state.grammarName,
        layout: this.state.layout,
        focusRule: maxHops !== undefined ? this.state.ruleName : undefined,
        maxHops,
        format,
      });
      content = format === 'dot' ? res.dot : res.mermaid;
      defaultExt = format === 'mermaid' ? 'mmd' : 'dot';
    }

    if (!content) {
      void vscode.window.showWarningMessage(
        `Nothing available to export as ${format.toUpperCase()}.`,
      );
      return;
    }

    const base = this.state.grammarName ?? 'dependencies';
    const uri = await vscode.window.showSaveDialog({
      defaultUri: vscode.Uri.file(
        path.join(path.dirname(this.state.filePath), `${base}.${defaultExt}`),
      ),
      filters:
        format === 'svg'
          ? { 'SVG Image': ['svg'] }
          : format === 'dot'
            ? { 'Graphviz DOT': ['dot'] }
            : { 'Mermaid Diagram': ['mmd', 'md'] },
    });
    if (!uri) return;
    await vscode.workspace.fs.writeFile(uri, Buffer.from(content, 'utf8'));
    void vscode.window.showInformationMessage(
      `Exported ${format.toUpperCase()} to ${path.basename(uri.fsPath)}.`,
    );
  }

  private updateTitle(): void {
    if (!this.panel) return;
    const label = this.state.grammarName
      ? this.state.hops !== 'all' && this.state.ruleName
        ? `${this.state.grammarName}.${this.state.ruleName}`
        : this.state.grammarName
      : path.basename(this.state.filePath || 'Dependencies');
    this.panel.title = `Dependencies: ${label}`;
  }
}
