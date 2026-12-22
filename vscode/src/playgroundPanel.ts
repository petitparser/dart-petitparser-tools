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
  InspectGrammarResult,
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
      optimized?: boolean;
      labeledOnly?: boolean;
    }
  | { type: 'jumpToSpan'; span: SpanPayload };

export class PlaygroundPanelManager implements vscode.Disposable {
  private panel: vscode.WebviewPanel | null = null;
  private state: PlaygroundTargetState = {
    filePath: '',
    optimized: false,
    labeledOnly: true,
    input: '',
  };
  private lastInspect: InspectGrammarResult | null = null;
  private activeRunHandle: RpcRequestHandle<PlaygroundResult> | null = null;
  private runCounter = 0;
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

  async open(target: VisualizerTarget): Promise<void> {
    const fileChanged =
      path.resolve(this.state.filePath || '') !== path.resolve(target.filePath);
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
        this.panel = null;
        this.webviewReady = false;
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

  async refreshIfShowing(filePath: string): Promise<void> {
    if (!this.panel || path.resolve(this.state.filePath) !== path.resolve(filePath)) {
      return;
    }
    await this.refreshInspectAndRun();
  }

  dispose(): void {
    this.activeRunHandle?.cancel();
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
        if (this.lastInspect) {
          if (targetSwitched && !msg.ruleName) {
            this.state.ruleName = undefined;
          }
          this.reconcileTargetWithInspect(this.lastInspect);
          if (targetSwitched && this.panel) {
            void this.panel.webview.postMessage({
              type: 'targets',
              state: this.state,
              inspect: this.lastInspect,
            });
          }
        }
        await this.executeRun();
        break;
      }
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
      });
      await this.executeRun();
    } catch (err) {
      void this.panel.webview.postMessage({
        type: 'error',
        message: err instanceof Error ? err.message : String(err),
      });
    }
  }

  private async executeRun(): Promise<void> {
    if (!this.panel || !this.state.filePath) return;
    this.activeRunHandle?.cancel();
    const runId = ++this.runCounter;

    void this.panel.webview.postMessage({ type: 'running' });

    try {
      await this.serverClient.syncDirtyDocuments();
      const handle = await this.serverClient.runPlaygroundCancelable({
        filePath: this.state.filePath,
        input: this.state.input,
        grammarName: this.state.grammarName,
        ruleName: this.state.ruleName,
        parserName: this.state.parserName,
        optimized: this.state.optimized,
        labeledOnly: this.state.labeledOnly,
      });
      this.activeRunHandle = handle;
      const result = await handle.promise;
      if (runId !== this.runCounter || !this.panel) return;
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
`;

    const bodyHtml = `
<header class="pp-header">
  <div class="pp-title-row">
    <h1 id="pg-heading">PetitParser Static Mode Playground</h1>
    <span class="pp-badge" title="Executes the symbolically evaluated parser graph without running arbitrary Dart code">Static Mode</span>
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
  </div>
</header>

<section class="pp-input-area" aria-label="Sample input">
  <div class="pp-input-header">
    <label for="pg-input">Sample input</label>
    <div class="pp-toolbar pp-input-toolbar">
      <span class="pp-field">
        <label for="pg-history">History</label>
        <select id="pg-history">
          <option value="">Recent samples...</option>
        </select>
      </span>
      <button type="button" id="pg-clear">Clear</button>
    </div>
  </div>
  <textarea id="pg-input" spellcheck="false" placeholder="Type sample input to parse immediately in Static Mode..."></textarea>
</section>

<div id="pg-transparency" class="pp-banner pp-banner-warning" hidden></div>
<div id="pg-error" class="pp-banner pp-banner-error" role="alert" hidden></div>
<div id="pg-summary" class="pp-summary-strip" aria-live="polite">Ready</div>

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
      title: 'PetitParser Static Mode Playground',
      cspSource: webview.cspSource,
      nonce,
      scriptUri,
      extraCss,
      bodyHtml,
    });
  }
}
