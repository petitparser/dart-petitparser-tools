import * as path from 'node:path';
import * as vscode from 'vscode';

import { revealSpan } from './navigation';
import {
  JsonRpcError,
  RPC_ERROR_CANCELLED,
  RpcRequestHandle,
} from './rpcTransport';
import { PetitParserServerClient } from './serverClient';
import {
  DependencyGraphResult,
  InspectGrammarResult,
  OptimizerDiffResult,
  RailroadSvgResult,
  SpanPayload,
  VisualizerTab,
  VisualizerTarget,
} from './types';
import { createNonce, renderWebviewShell } from './webviewHtml';

interface VisualizerState {
  tab: VisualizerTab;
  filePath: string;
  grammarName?: string;
  ruleName?: string;
  parserName?: string;
  allRules: boolean;
  optimized: boolean;
  layout: 'layered' | 'stress' | 'tree' | 'radial';
  hops: 'all' | '1' | '2';
}

type IncomingVisualizerMessage =
  | { type: 'ready' }
  | { type: 'setTab'; tab: VisualizerTab }
  | {
      type: 'setOptions';
      grammarName?: string;
      ruleName?: string;
      parserName?: string;
      allRules?: boolean;
      optimized?: boolean;
      layout?: 'layered' | 'stress' | 'tree' | 'radial';
      hops?: 'all' | '1' | '2';
    }
  | { type: 'jumpToSpan'; span: SpanPayload }
  | { type: 'jumpToRule'; ruleName: string; fallbackSpan?: SpanPayload }
  | {
      type: 'export';
      format: 'svg' | 'dot' | 'mermaid';
      variant?: 'before' | 'after';
    };

export class VisualizerPanelManager implements vscode.Disposable {
  private panel: vscode.WebviewPanel | null = null;
  private state: VisualizerState = {
    tab: 'railroad',
    filePath: '',
    allRules: false,
    optimized: false,
    layout: 'layered',
    hops: 'all',
  };
  private lastInspect: InspectGrammarResult | null = null;
  private lastRailroad: RailroadSvgResult | null = null;
  private lastDepGraph: DependencyGraphResult | null = null;
  private lastOptimizer: OptimizerDiffResult | null = null;
  private activeOptimizerHandle: RpcRequestHandle<OptimizerDiffResult> | null =
    null;
  private renderCounter = 0;
  private webviewReady = false;

  constructor(
    private readonly context: vscode.ExtensionContext,
    private readonly serverClient: PetitParserServerClient,
  ) {}

  get isOpen(): boolean {
    return this.panel !== null;
  }

  get currentFilePath(): string {
    return this.state.filePath;
  }

  async open(target: VisualizerTarget, tab?: VisualizerTab): Promise<void> {
    this.state = {
      ...this.state,
      filePath: target.filePath,
      grammarName: target.grammarName,
      ruleName: target.ruleName,
      parserName: target.parserName,
      tab: tab ?? this.state.tab,
      allRules: target.ruleName ? false : this.state.allRules,
    };

    if (this.panel) {
      this.panel.reveal(vscode.ViewColumn.Beside, true);
    } else {
      this.webviewReady = false;
      const panel = vscode.window.createWebviewPanel(
        'petitparser.visualizer',
        'PetitParser Visualizer',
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
        this.activeOptimizerHandle?.cancel();
        this.activeOptimizerHandle = null;
        this.panel = null;
        this.webviewReady = false;
        this.serverClient.decrementActiveViews();
      });

      panel.webview.onDidReceiveMessage((msg: IncomingVisualizerMessage) => {
        void this.handleMessage(msg);
      });

      panel.webview.html = this.buildHtml(panel.webview);
    }

    this.updateTitle();
    if (this.webviewReady) {
      await this.refresh();
    }
  }

  /**
   * Syncs the active rule when the user moves the cursor in the matching Dart
   * editor without stealing focus or disrupting manual All-Rules view.
   */
  async syncCursorRule(
    filePath: string,
    grammarName: string,
    ruleName: string,
  ): Promise<void> {
    if (!this.panel || path.resolve(this.state.filePath) !== path.resolve(filePath)) {
      return;
    }
    if (
      this.state.grammarName === grammarName &&
      this.state.ruleName === ruleName &&
      !this.state.parserName
    ) {
      return;
    }
    this.state.grammarName = grammarName;
    this.state.ruleName = ruleName;
    this.state.parserName = undefined;

    if (this.state.tab === 'railroad' && this.state.allRules) {
      // Highlight and scroll to the active rule inside All-Rules SVG without re-rendering.
      void this.panel.webview.postMessage({
        type: 'highlightRule',
        ruleName,
      });
      return;
    }
    await this.refresh();
  }

  async refreshIfShowing(filePath: string): Promise<void> {
    if (!this.panel || path.resolve(this.state.filePath) !== path.resolve(filePath)) {
      return;
    }
    await this.refresh();
  }

  dispose(): void {
    this.activeOptimizerHandle?.cancel();
    this.panel?.dispose();
    this.panel = null;
  }

  private async handleMessage(msg: IncomingVisualizerMessage): Promise<void> {
    switch (msg.type) {
      case 'ready':
        this.webviewReady = true;
        await this.refresh();
        break;
      case 'setTab':
        this.state.tab = msg.tab;
        await this.refresh();
        break;
      case 'setOptions': {
        const prevGrammar = this.state.grammarName;
        if (msg.grammarName !== undefined) {
          this.state.grammarName = msg.grammarName || undefined;
          if (msg.grammarName) this.state.parserName = undefined;
          if (
            this.state.grammarName !== prevGrammar &&
            msg.ruleName === undefined
          ) {
            this.state.ruleName = undefined;
          }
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
        if (msg.allRules !== undefined) this.state.allRules = msg.allRules;
        if (msg.optimized !== undefined) this.state.optimized = msg.optimized;
        if (msg.layout !== undefined) this.state.layout = msg.layout;
        if (msg.hops !== undefined) this.state.hops = msg.hops;
        await this.refresh();
        break;
      }
      case 'jumpToSpan':
        await revealSpan(msg.span);
        break;
      case 'jumpToRule': {
        const span = this.findRuleSpan(msg.ruleName) ?? msg.fallbackSpan;
        if (span) {
          await revealSpan(span);
        }
        this.state.ruleName = msg.ruleName;
        if (
          (this.state.tab === 'railroad' && !this.state.allRules) ||
          (this.state.tab === 'dependency' && this.state.hops !== 'all') ||
          this.state.tab === 'optimizer'
        ) {
          await this.refresh();
        }
        break;
      }
      case 'export':
        await this.handleExport(msg.format, msg.variant);
        break;
    }
  }

  private async refresh(): Promise<void> {
    if (!this.panel || !this.state.filePath) return;
    const reqId = ++this.renderCounter;
    this.updateTitle();

    void this.panel.webview.postMessage({
      type: 'loading',
      tab: this.state.tab,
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

      if (this.state.tab === 'railroad') {
        const railroad = await this.serverClient.railroadSvg({
          filePath: this.state.filePath,
          grammarName: this.state.grammarName,
          ruleName: this.state.allRules ? undefined : this.state.ruleName,
          parserName: this.state.parserName,
          allRules: this.state.allRules,
          optimized: this.state.optimized,
          includeStyles: true,
          idPrefix: 'pp-rr',
        });
        if (reqId !== this.renderCounter || !this.panel) return;
        this.lastRailroad = railroad;
        void this.panel.webview.postMessage({
          type: 'data',
          tab: 'railroad',
          state: this.state,
          inspect,
          railroad,
        });
      } else if (this.state.tab === 'dependency') {
        if (inspect.grammars.length === 0) {
          void this.panel.webview.postMessage({
            type: 'error',
            tab: 'dependency',
            state: this.state,
            inspect,
            message:
              'Dependency Graph requires a GrammarDefinition or mixin in this file.',
          });
          return;
        }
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
          tab: 'dependency',
          state: this.state,
          inspect,
          dependency: depGraph,
        });
      } else if (this.state.tab === 'optimizer') {
        this.activeOptimizerHandle?.cancel();
        const handle = await this.serverClient.optimizerDiffCancelable({
          filePath: this.state.filePath,
          grammarName: this.state.grammarName,
          parserName: this.state.parserName,
          ruleName: this.state.ruleName,
          includeBeforeAfterSvg: true,
        });
        this.activeOptimizerHandle = handle;
        const diff = await handle.promise;
        if (reqId !== this.renderCounter || !this.panel) return;
        this.lastOptimizer = diff;
        void this.panel.webview.postMessage({
          type: 'data',
          tab: 'optimizer',
          state: this.state,
          inspect,
          optimizer: diff,
        });
      }
    } catch (err) {
      if (err instanceof JsonRpcError && err.code === RPC_ERROR_CANCELLED) {
        return;
      }
      if (reqId !== this.renderCounter || !this.panel) return;
      void this.panel.webview.postMessage({
        type: 'error',
        tab: this.state.tab,
        state: this.state,
        inspect: this.lastInspect,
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

  private findRuleSpan(ruleName: string): SpanPayload | undefined {
    if (!this.lastInspect) return undefined;
    const grammar =
      this.lastInspect.grammars.find((g) => g.name === this.state.grammarName) ??
      this.lastInspect.grammars[0];
    if (!grammar) return undefined;
    return (
      grammar.rules.find((r) => r.name === ruleName)?.definitionSpan ??
      grammar.parameterizedMacros.find((m) => m.name === ruleName)?.definitionSpan
    );
  }

  private async handleExport(
    format: 'svg' | 'dot' | 'mermaid',
    variant?: 'before' | 'after',
  ): Promise<void> {
    if (!this.state.filePath) return;

    let content: string | undefined;
    let defaultExt: string = format;
    let suffix = '';
    if (format === 'svg') {
      if (this.state.tab === 'railroad') {
        content = this.lastRailroad?.svg;
      } else if (this.state.tab === 'dependency') {
        content = this.lastDepGraph?.svg;
      } else if (this.state.tab === 'optimizer') {
        const chosen = variant ?? 'after';
        content =
          chosen === 'before'
            ? (this.lastOptimizer?.beforeSvg ?? this.lastOptimizer?.afterSvg)
            : (this.lastOptimizer?.afterSvg ?? this.lastOptimizer?.beforeSvg);
        suffix = `-${chosen}`;
      }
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

    const base = this.state.grammarName ?? this.state.parserName ?? 'grammar';
    const uri = await vscode.window.showSaveDialog({
      defaultUri: vscode.Uri.file(
        path.join(
          path.dirname(this.state.filePath),
          `${base}${suffix}.${defaultExt}`,
        ),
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
    const base = path.basename(this.state.filePath || 'Visualizer');
    this.panel.title = `Visualizer: ${base}`;
  }

  private buildHtml(webview: vscode.Webview): string {
    const nonce = createNonce();
    const scriptUri = webview
      .asWebviewUri(
        vscode.Uri.joinPath(
          this.context.extensionUri,
          'dist',
          'webview',
          'visualizer.js',
        ),
      )
      .toString();

    const extraCss = `
.pp-opt-metrics {
  display: flex;
  flex-wrap: wrap;
  gap: 12px;
  padding: 10px 12px;
  border-bottom: 1px solid var(--pp-border);
  background: var(--pp-panel-bg);
}
.pp-metric {
  display: flex;
  flex-direction: column;
  gap: 2px;
}
.pp-metric-label {
  font-size: 11px;
  color: var(--pp-muted-fg);
}
.pp-metric-value {
  font-size: 15px;
  font-weight: 600;
}
.pp-opt-svg-toggle {
  display: flex;
  align-items: center;
  gap: 8px;
  margin: 10px 0 6px;
}
.pp-opt-svg-box {
  border: 1px solid var(--pp-border);
  border-radius: 4px;
  padding: 10px;
  overflow: auto;
  max-height: 280px;
  margin-bottom: 12px;
}
`;

    const bodyHtml = `
<header class="pp-header">
  <div class="pp-title-row">
    <h1 id="viz-heading">PetitParser Grammar Visualizer</h1>
    <div class="pp-toolbar" role="toolbar" aria-label="Zoom and export controls">
      <button type="button" id="btn-zoom-out" aria-label="Zoom out">-</button>
      <span id="zoom-label" class="pp-mono" aria-live="polite">100%</span>
      <button type="button" id="btn-zoom-in" aria-label="Zoom in">+</button>
      <button type="button" id="btn-zoom-fit">Fit</button>
      <button type="button" id="btn-zoom-100">100%</button>
      <button type="button" id="btn-export-svg">Export SVG</button>
      <button type="button" id="btn-export-dot" hidden>Export DOT</button>
      <button type="button" id="btn-export-mmd" hidden>Export Mermaid</button>
    </div>
  </div>

  <div class="pp-toolbar" aria-label="Target selection">
    <span class="pp-field">
      <label for="sel-target">Target</label>
      <select id="sel-target"></select>
    </span>
    <span class="pp-field" id="wrap-rule">
      <label for="sel-rule">Rule</label>
      <select id="sel-rule"></select>
    </span>
    <span class="pp-field" id="wrap-all-rules">
      <input type="checkbox" id="chk-all-rules">
      <label for="chk-all-rules">All rules</label>
    </span>
    <span class="pp-field" id="wrap-optimized">
      <input type="checkbox" id="chk-optimized">
      <label for="chk-optimized">Optimized</label>
    </span>
    <span class="pp-field" id="wrap-layout" hidden>
      <label for="sel-layout">Layout</label>
      <select id="sel-layout">
        <option value="layered">Layered</option>
        <option value="stress">Stress</option>
        <option value="tree">Tree</option>
        <option value="radial">Radial</option>
      </select>
    </span>
    <span class="pp-field" id="wrap-hops" hidden>
      <label for="sel-hops">Focus</label>
      <select id="sel-hops">
        <option value="all">All rules</option>
        <option value="1">±1 hop</option>
        <option value="2">±2 hops</option>
      </select>
    </span>
  </div>

  <div class="pp-tablist" role="tablist" aria-label="Visualizer views" id="viz-tablist">
    <button type="button" role="tab" id="tab-railroad" data-tab="railroad" aria-selected="true" tabindex="0">Railroad Diagram</button>
    <button type="button" role="tab" id="tab-dependency" data-tab="dependency" aria-selected="false" tabindex="-1">Dependency Graph</button>
    <button type="button" role="tab" id="tab-optimizer" data-tab="optimizer" aria-selected="false" tabindex="-1">Optimizer Diff</button>
  </div>
</header>

<div id="viz-error" class="pp-banner pp-banner-error" role="alert" hidden></div>

<main class="pp-main">
  <div role="tabpanel" id="panel-railroad" aria-labelledby="tab-railroad" tabindex="0">
    <div class="pp-canvas-viewport" id="canvas-railroad"></div>
  </div>
  <div role="tabpanel" id="panel-dependency" aria-labelledby="tab-dependency" hidden>
    <div class="pp-canvas-viewport" id="canvas-dependency"></div>
  </div>
  <div role="tabpanel" id="panel-optimizer" aria-labelledby="tab-optimizer" hidden>
    <div class="pp-opt-metrics" id="opt-metrics"></div>
    <div class="pp-panel-scroll" id="opt-content"></div>
  </div>
</main>

<footer class="pp-status-bar">
  <span id="viz-status" aria-live="polite">Ready</span>
  <span>Ctrl/Cmd + Wheel to zoom · Drag to pan · Click node to jump to Dart</span>
</footer>
`;

    return renderWebviewShell({
      title: 'PetitParser Grammar Visualizer',
      cspSource: webview.cspSource,
      nonce,
      scriptUri,
      extraCss,
      bodyHtml,
    });
  }
}
