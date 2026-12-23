import { renderWebviewShell } from './webviewHtml';

export interface PanelTemplateParams {
  cspSource: string;
  nonce: string;
  scriptUri: string;
}

export function buildRailroadHtml(params: PanelTemplateParams): string {
  const bodyHtml = `
<div id="rr-error" class="pp-banner pp-banner-error" role="alert" hidden></div>

<main class="pp-main">
  <div class="pp-canvas-viewport" id="canvas-railroad"></div>
</main>
`;

  return renderWebviewShell({
    title: 'Railroad',
    cspSource: params.cspSource,
    nonce: params.nonce,
    scriptUri: params.scriptUri,
    bodyHtml,
  });
}

export function buildDependenciesHtml(params: PanelTemplateParams): string {
  const bodyHtml = `
<div id="dep-error" class="pp-banner pp-banner-error" role="alert" hidden></div>

<main class="pp-main">
  <div class="pp-canvas-viewport" id="canvas-dependencies"></div>
</main>
`;

  return renderWebviewShell({
    title: 'Dependencies',
    cspSource: params.cspSource,
    nonce: params.nonce,
    scriptUri: params.scriptUri,
    bodyHtml,
  });
}

export function buildPlayHtml(params: PanelTemplateParams): string {
  const extraCss = `
body {
  overflow-y: auto;
}
main.pp-main {
  min-height: 200px;
}
header.pp-play-header {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 8px;
  flex-wrap: wrap;
  padding: 6px 12px;
  border-bottom: 1px solid var(--pp-border);
  background: var(--pp-panel-bg);
  flex: none;
}
.pp-play-header-group {
  display: inline-flex;
  align-items: center;
  gap: 8px;
  flex-wrap: wrap;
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
  padding: 2px 9px;
  min-height: 24px;
  font-size: 12px;
  font-weight: 500;
}
.pp-mode-btn:hover:not(:disabled) {
  color: var(--pp-fg);
  background: color-mix(in srgb, var(--pp-fg) 6%, transparent);
}
.pp-mode-btn[aria-checked="true"] {
  background: var(--vscode-button-background, var(--pp-accent));
  color: var(--vscode-button-foreground, #ffffff);
}
.pp-mode-btn[aria-checked="true"]:hover:not(:disabled) {
  background: var(--vscode-button-hoverBackground, var(--pp-accent));
  color: var(--vscode-button-foreground, #ffffff);
}
.pp-switch {
  display: inline-flex;
  align-items: center;
  gap: 6px;
  padding: 2px 6px;
  min-height: 24px;
  border: 1px solid transparent;
  border-radius: 4px;
  background: transparent;
  color: var(--pp-muted-fg);
  font-size: 12px;
  font-weight: 500;
}
.pp-switch:hover:not(:disabled) {
  color: var(--pp-fg);
  background: color-mix(in srgb, var(--pp-fg) 6%, transparent);
}
.pp-switch[aria-checked="true"] {
  color: var(--pp-fg);
}
.pp-switch-track {
  position: relative;
  display: inline-block;
  width: 28px;
  height: 15px;
  border-radius: 999px;
  background: color-mix(in srgb, var(--pp-muted-fg) 35%, transparent);
  border: 1px solid var(--pp-border);
  transition: background-color 0.15s ease, border-color 0.15s ease;
  flex: none;
}
.pp-switch-thumb {
  position: absolute;
  top: 1px;
  left: 1px;
  width: 11px;
  height: 11px;
  border-radius: 50%;
  background: var(--pp-fg);
  transition: transform 0.15s ease, background-color 0.15s ease;
}
.pp-switch[aria-checked="true"] .pp-switch-track {
  background: var(--vscode-button-background, var(--pp-accent));
  border-color: var(--vscode-button-background, var(--pp-accent));
}
.pp-switch[aria-checked="true"] .pp-switch-thumb {
  transform: translateX(13px);
  background: var(--vscode-button-foreground, #ffffff);
}
.pp-input-area {
  padding: 6px 12px 7px;
  border-bottom: 1px solid var(--pp-border);
  background: var(--pp-surface-bg);
  display: flex;
  flex-direction: column;
  gap: 5px;
  flex: none;
}
.pp-input-header {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 8px;
  flex-wrap: wrap;
}
.pp-input-label-group {
  display: inline-flex;
  align-items: center;
  gap: 6px;
  font-size: 11px;
  font-weight: 600;
  text-transform: uppercase;
  letter-spacing: 0.04em;
  color: var(--pp-muted-fg);
}
.pp-input-meta {
  font-family: var(--pp-font-mono);
  font-weight: 400;
  text-transform: none;
  letter-spacing: 0;
}
.pp-input-toolbar {
  padding-bottom: 0;
  gap: 6px;
}
#play-generated,
#play-history {
  max-width: 170px;
}
#play-input {
  width: 100%;
  min-height: 48px;
  height: 58px;
  max-height: 160px;
  resize: vertical;
  font-family: var(--pp-font-mono);
  font-size: 12px;
  line-height: 1.45;
  padding: 5px 8px;
}
.pp-summary-strip {
  display: flex;
  align-items: center;
  gap: 10px;
  flex-wrap: wrap;
  min-height: 28px;
  padding: 4px 12px;
  border-bottom: 1px solid var(--pp-border);
  background: var(--pp-panel-bg);
  font-size: 12px;
  flex: none;
}
.pp-play-tablist {
  background: var(--pp-panel-bg);
  border-bottom: 1px solid var(--pp-border);
  padding: 0 8px;
  flex: none;
}
.pp-play-tablist [role="tab"] {
  display: inline-flex;
  align-items: center;
  gap: 5px;
  padding: 6px 8px;
  font-size: 12px;
}
.pp-tab-count {
  font-family: var(--pp-font-mono);
  font-size: 10px;
  line-height: 1;
  padding: 2px 5px;
  border-radius: 999px;
  background: color-mix(in srgb, var(--pp-fg) 10%, transparent);
  color: var(--pp-muted-fg);
  font-variant-numeric: tabular-nums;
}
[role="tab"][aria-selected="true"] .pp-tab-count {
  background: color-mix(in srgb, var(--pp-accent) 20%, transparent);
  color: var(--pp-fg);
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
  border-radius: 5px;
  padding: 10px 12px;
  margin-top: 10px;
  background: var(--pp-panel-bg);
}
.pp-section-card:first-child {
  margin-top: 0;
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
.pp-result-heading {
  margin: 0 0 8px 0;
  font-size: 13px;
  font-weight: 600;
  color: var(--pp-heading-fg);
}
.pp-slice-box {
  font-family: var(--pp-font-mono);
  white-space: pre-wrap;
  word-break: break-word;
  padding: 8px 10px;
  border: 1px solid var(--pp-border);
  border-radius: 4px;
  background: var(--pp-surface-bg);
  margin: 6px 0;
  font-size: 12px;
  line-height: 1.5;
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
.pp-chip-list {
  display: flex;
  flex-wrap: wrap;
  gap: 4px;
  margin: 4px 0;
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

/* Sub-toolbar (e.g. Trace filter & expand/collapse) */
.pp-sub-toolbar {
  display: flex;
  align-items: center;
  gap: 6px;
  flex-wrap: wrap;
  padding: 6px 12px;
  border-bottom: 1px solid var(--pp-border);
  background: var(--pp-panel-bg);
  flex: none;
}
.pp-sub-toolbar input[type="search"] {
  background: var(--vscode-input-background, #ffffff);
  color: var(--vscode-input-foreground, #1e293b);
  border: 1px solid var(--vscode-input-border, var(--pp-border));
  border-radius: 3px;
  font-family: inherit;
  font-size: 12px;
  padding: 2px 7px;
  min-height: 24px;
  flex: 1 1 160px;
  max-width: 280px;
}
.pp-sub-count {
  margin-inline-start: auto;
  font-family: var(--pp-font-mono);
  font-size: 11px;
  color: var(--pp-muted-fg);
  font-variant-numeric: tabular-nums;
}

/* Clean VS Code-style Tree View (Trace & AST) */
.pp-trace-list {
  list-style: none;
  margin: 0;
  padding-left: 10px;
  margin-left: 10px;
  border-left: 1px solid var(--pp-grid);
}
.pp-trace-list.pp-trace-root {
  padding-left: 0;
  margin-left: 0;
  border-left: 0;
  min-width: max-content;
}
.pp-trace-row {
  display: flex;
  align-items: center;
  gap: 6px;
  min-height: 24px;
  padding: 1px 6px 1px 2px;
  border-radius: 3px;
  font-size: 12px;
  cursor: pointer;
}
.pp-trace-row-static {
  cursor: default;
}
.pp-trace-row:hover {
  background: color-mix(in srgb, var(--pp-fg) 6%, transparent);
}
.pp-trace-row-active {
  background: color-mix(in srgb, var(--pp-accent) 18%, transparent);
  box-shadow: inset 2px 0 0 var(--pp-accent);
}
.pp-tree-twistie {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  width: 18px;
  height: 18px;
  min-width: 18px;
  min-height: 18px;
  padding: 0;
  border: 0;
  border-radius: 3px;
  background: transparent;
  color: var(--pp-muted-fg);
  flex: none;
}
.pp-tree-twistie:hover:not(:disabled) {
  color: var(--pp-fg);
  background: color-mix(in srgb, var(--pp-fg) 10%, transparent);
}
.pp-tree-twistie svg {
  width: 12px;
  height: 12px;
  transition: transform 0.12s ease;
}
.pp-tree-twistie[aria-expanded="true"] svg {
  transform: rotate(90deg);
}
.pp-tree-twistie-spacer {
  display: inline-block;
  width: 18px;
  height: 18px;
  flex: none;
}
.pp-bp-gutter {
  position: relative;
  display: inline-flex;
  align-items: center;
  justify-content: center;
  width: 14px;
  height: 18px;
  min-width: 14px;
  min-height: 18px;
  padding: 0;
  border: 0;
  border-radius: 3px;
  background: transparent;
  flex: none;
}
.pp-bp-gutter:hover:not(:disabled) {
  background: transparent;
}
.pp-bp-gutter::before {
  content: "";
  width: 8px;
  height: 8px;
  border-radius: 50%;
  background: var(--pp-danger);
  opacity: 0;
  transform: scale(0.75);
  transition: opacity 0.12s ease, transform 0.12s ease;
}
.pp-trace-row:hover .pp-bp-gutter::before,
.pp-bp-gutter:focus-visible::before {
  opacity: 0.32;
  transform: scale(0.95);
}
.pp-bp-gutter:hover::before {
  opacity: 0.7;
  transform: scale(1);
}
.pp-bp-gutter.pp-bp-active::before {
  opacity: 1;
  transform: scale(1);
}
.pp-bp-spacer {
  display: inline-block;
  width: 14px;
  height: 18px;
  flex: none;
}
.pp-status-pill {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  min-width: 36px;
  padding: 1px 5px;
  border-radius: 3px;
  font-family: var(--pp-font-mono);
  font-size: 10px;
  font-weight: 700;
  letter-spacing: 0.02em;
  flex: none;
}
.pp-status-ok {
  background: color-mix(in srgb, var(--pp-success) 16%, transparent);
  color: var(--pp-success);
}
.pp-status-fail {
  background: color-mix(in srgb, var(--pp-danger) 16%, transparent);
  color: var(--pp-danger);
}
.pp-status-warn {
  background: color-mix(in srgb, var(--pp-warning) 18%, transparent);
  color: var(--pp-warning);
}
.pp-status-enter {
  background: color-mix(in srgb, var(--pp-accent) 16%, transparent);
  color: var(--pp-accent);
}
.pp-trace-label {
  font-family: var(--pp-font-mono);
  color: var(--pp-fg);
  white-space: nowrap;
}
.pp-trace-label-rule {
  font-weight: 600;
}
.pp-trace-meta {
  font-family: var(--pp-font-mono);
  font-size: 11px;
  color: var(--pp-muted-fg);
  font-variant-numeric: tabular-nums;
  white-space: nowrap;
}
.pp-trace-val {
  font-family: var(--pp-font-mono);
  font-size: 11px;
  color: var(--pp-muted-fg);
  min-width: 0;
  flex: 0 1 auto;
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
  max-width: 260px;
}
.pp-trace-fail {
  font-size: 11px;
  color: var(--pp-danger);
  min-width: 0;
  flex: 0 1 auto;
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
  max-width: 280px;
}
.pp-trace-src {
  margin-inline-start: auto;
  padding-inline-start: 8px;
  flex: none;
}

/* Backtrack heatmap */
.pp-backtrack-heat-section {
  position: sticky;
  left: 0;
  padding: 10px 12px 12px;
  border-bottom: 1px solid var(--pp-border);
  background: var(--pp-surface-bg);
}
.pp-sub-heading {
  font-size: 11px;
  font-weight: 600;
  text-transform: uppercase;
  letter-spacing: 0.04em;
  color: var(--pp-muted-fg);
  margin-bottom: 6px;
}
.pp-heatmap-box {
  font-family: var(--pp-font-mono);
  font-size: 12px;
  white-space: pre-wrap;
  word-break: break-word;
  padding: 8px 10px;
  border: 1px solid var(--pp-border);
  border-radius: 4px;
  background: var(--pp-panel-bg);
  line-height: 1.6;
}
.pp-heat-1 { background: color-mix(in srgb, var(--pp-warning) 18%, transparent); }
.pp-heat-2 { background: color-mix(in srgb, var(--pp-warning) 35%, transparent); }
.pp-heat-3 { background: color-mix(in srgb, var(--pp-danger) 30%, transparent); }
.pp-heat-4 { background: color-mix(in srgb, var(--pp-danger) 50%, transparent); }

/* Debug Tab (Time-Travel Debugger + Integrated Progress Chart) */
.pp-debug-scroll {
  display: flex;
  flex-direction: column;
  gap: 10px;
}
.pp-dbg-workspace {
  display: flex;
  flex-direction: column;
  gap: 10px;
}
.pp-dbg-card {
  border: 1px solid var(--pp-border);
  border-radius: 5px;
  background: var(--pp-panel-bg);
  padding: 8px 10px;
  display: flex;
  flex-direction: column;
  gap: 8px;
}
.pp-dbg-row {
  display: flex;
  align-items: center;
  gap: 6px;
  flex-wrap: wrap;
}
.pp-dbg-transport {
  display: inline-flex;
  align-items: center;
  gap: 2px;
}
.pp-icon-btn {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  width: 26px;
  height: 24px;
  padding: 0;
}
.pp-icon-btn svg {
  width: 13px;
  height: 13px;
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
  font-variant-numeric: tabular-nums;
}
.pp-dbg-note {
  font-size: 11px;
  color: var(--pp-warning);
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
  padding: 8px 10px;
  border: 1px solid var(--pp-border);
  border-radius: 4px;
  background: var(--pp-surface-bg);
  max-height: 110px;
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
  display: inline-flex;
  align-items: center;
  gap: 5px;
  font-family: var(--pp-font-mono);
  font-size: 11px;
  padding: 2px 7px;
  min-height: 24px;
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
.pp-dbg-frame-bp::before {
  content: "";
  width: 6px;
  height: 6px;
  border-radius: 50%;
  background: var(--pp-danger);
  flex: none;
}
.pp-dbg-bp-chip {
  display: inline-flex;
  align-items: center;
  gap: 5px;
  font-family: var(--pp-font-mono);
  font-size: 11px;
  padding: 1px 7px;
  min-height: 24px;
  border: 1px solid var(--pp-danger);
  border-radius: 999px;
  background: color-mix(in srgb, var(--pp-danger) 14%, transparent);
  color: var(--pp-fg);
}
.pp-bp-dot-inline {
  display: inline-block;
  width: 6px;
  height: 6px;
  border-radius: 50%;
  background: var(--pp-danger);
  flex: none;
}
.pp-bp-chip-x {
  opacity: 0.7;
  font-weight: 700;
  line-height: 1;
}
.pp-dbg-fail-text {
  color: var(--pp-danger);
  font-family: var(--pp-font-mono);
  font-size: 12px;
}
.pp-dbg-val-text {
  color: var(--pp-muted-fg);
  font-family: var(--pp-font-mono);
  font-size: 12px;
}
.pp-progress-wrap {
  overflow: auto;
  max-height: 200px;
}
.pp-progress-wrap svg {
  display: block;
  width: 100%;
  height: auto;
}
.pp-progress-scrubbable {
  cursor: crosshair;
  touch-action: none;
}
.pp-link-btn {
  font-size: 11px;
  white-space: nowrap;
}
@media (forced-colors: active) {
  .pp-switch-thumb,
  .pp-bp-dot-inline,
  .pp-bp-gutter.pp-bp-active::before,
  .pp-dbg-frame-bp::before {
    background: CanvasText;
    border: 1px solid CanvasText;
  }
  .pp-mode-btn[aria-checked="true"] {
    outline: 2px solid Highlight;
    outline-offset: -2px;
  }
}
`;

  const bodyHtml = `
<header class="pp-play-header">
  <div class="pp-play-header-group">
    <div class="pp-mode-switch" role="radiogroup" aria-label="Execution mode">
      <button type="button" role="radio" id="play-mode-static" class="pp-mode-btn" aria-checked="true" title="Safe instant Static Mode (no project Dart code execution)">Static</button>
      <button type="button" role="radio" id="play-mode-live" class="pp-mode-btn" aria-checked="false" title="Live Dart Mode (executes real .map/.where/custom Parser code in a trusted workspace)">Live Dart</button>
    </div>
    <span id="play-mode-badge" class="pp-badge" hidden></span>
    <button type="button" role="switch" id="play-labeled-only" class="pp-switch" aria-checked="true" title="Show only labeled productions in trace, profile, and debug steps">
      <span class="pp-switch-track" aria-hidden="true"><span class="pp-switch-thumb"></span></span>
      <span>Labeled only</span>
    </button>
  </div>
  <div class="pp-play-header-group">
    <button type="button" id="play-run" class="pp-primary" title="Run parser (Ctrl/Cmd+Enter)">Run</button>
    <button type="button" id="play-debug-dart" title="Launch native Dart breakpoint debugging with the current input">Debug in Dart</button>
  </div>
</header>

<section class="pp-input-area" aria-label="Sample input">
  <div class="pp-input-header">
    <div class="pp-input-label-group">
      <label for="play-input">Input</label>
      <span id="play-input-meta" class="pp-input-meta">0 chars</span>
    </div>
    <div class="pp-toolbar pp-input-toolbar">
      <button type="button" id="play-generate" title="Generate sample inputs for the current parser">Generate</button>
      <span class="pp-field" id="play-generated-wrap" hidden>
        <select id="play-generated" aria-label="Generated samples"></select>
      </span>
      <select id="play-history" aria-label="Recent sample inputs" disabled>
        <option value="">History...</option>
      </select>
      <button type="button" id="play-clear" disabled>Clear</button>
    </div>
  </div>
  <textarea id="play-input" spellcheck="false" placeholder="Type sample input to parse (Ctrl/Cmd+Enter to run)..."></textarea>
</section>

<div id="play-live-notice" class="pp-banner pp-banner-warning pp-banner-row" hidden></div>
<div id="play-transparency" class="pp-banner pp-banner-warning" hidden></div>
<div id="play-error" class="pp-banner pp-banner-error" role="alert" hidden></div>
<div id="play-summary" class="pp-summary-strip" aria-live="polite">Ready</div>

<div class="pp-tablist pp-play-tablist" role="tablist" aria-label="Play views" id="play-tablist">
  <button type="button" role="tab" id="play-tab-result" data-tab="result" aria-selected="true" tabindex="0">Result</button>
  <button type="button" role="tab" id="play-tab-debug" data-tab="debug" aria-selected="false" tabindex="-1">Debug</button>
  <button type="button" role="tab" id="play-tab-trace" data-tab="trace" aria-selected="false" tabindex="-1">Trace</button>
  <button type="button" role="tab" id="play-tab-diagnose" data-tab="diagnose" aria-selected="false" tabindex="-1">Diagnose<span id="play-count-diagnose" class="pp-tab-count" hidden></span></button>
  <button type="button" role="tab" id="play-tab-profile" data-tab="profile" aria-selected="false" tabindex="-1">Profile</button>
  <button type="button" role="tab" id="play-tab-backtrack" data-tab="backtrack" aria-selected="false" tabindex="-1">Backtrack<span id="play-count-backtrack" class="pp-tab-count" hidden></span></button>
</div>

<div id="play-table-status" class="visually-hidden" role="status" aria-live="polite"></div>

<main class="pp-main">
  <div role="tabpanel" id="play-panel-result" aria-labelledby="play-tab-result" tabindex="0">
    <div class="pp-panel-scroll" id="play-content-result"></div>
  </div>

  <div role="tabpanel" id="play-panel-debug" aria-labelledby="play-tab-debug" hidden>
    <div class="pp-panel-scroll pp-debug-scroll" id="play-content-debug">
      <p id="play-dbg-empty" class="pp-empty">Run a sample input to step through execution.</p>
      <div id="play-dbg-workspace" class="pp-dbg-workspace" hidden>
        <section class="pp-dbg-card" aria-label="Time-travel step controls">
          <div class="pp-dbg-row">
            <div class="pp-dbg-transport">
              <button type="button" id="play-dbg-first" class="pp-icon-btn" title="First step" aria-label="First step">
                <svg viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M3.5 3.5v9"/><path d="M12.5 3.5 7 8l5.5 4.5z" fill="currentColor"/></svg>
              </button>
              <button type="button" id="play-dbg-prev" class="pp-icon-btn" title="Step backward (Alt+Left)" aria-label="Step backward">
                <svg viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M11 3.5 5 8l6 4.5z" fill="currentColor"/></svg>
              </button>
              <button type="button" id="play-dbg-next" class="pp-icon-btn" title="Step forward (Alt+Right)" aria-label="Step forward">
                <svg viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M5 3.5 11 8l-6 4.5z" fill="currentColor"/></svg>
              </button>
              <button type="button" id="play-dbg-last" class="pp-icon-btn" title="Last step" aria-label="Last step">
                <svg viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M12.5 3.5v9"/><path d="M3.5 3.5 9 8l-5.5 4.5z" fill="currentColor"/></svg>
              </button>
            </div>
            <input type="range" id="play-dbg-slider" class="pp-dbg-slider" min="0" max="0" value="0" aria-label="Time-travel step scrubber">
            <span id="play-dbg-counter" class="pp-dbg-counter">0 steps</span>
          </div>
          <div class="pp-dbg-row">
            <button type="button" id="play-dbg-farthest-fail" title="Jump to farthest failure step">Farthest Failure</button>
            <button type="button" id="play-dbg-worst-cliff" title="Jump to worst backtracking cliff">Worst Cliff</button>
            <button type="button" id="play-dbg-exit" title="Clear active step and Dart editor highlight" hidden>Clear Highlight</button>
            <span id="play-dbg-note" class="pp-dbg-note" hidden></span>
          </div>
        </section>

        <section id="play-dbg-inspector" class="pp-dbg-card" aria-label="Active step inspector" hidden>
          <div id="play-dbg-meta" class="pp-dbg-meta-row"></div>
          <div id="play-dbg-input" class="pp-dbg-input-box" aria-label="Input cursor, matched or failed range, and backtrack heatmap"></div>
          <div id="play-dbg-stack" class="pp-dbg-stack" aria-label="Active production call stack"></div>
        </section>
      </div>

      <section id="play-dbg-progress-card" class="pp-dbg-card" aria-label="Progress timeline" hidden>
        <div class="pp-section-heading">
          <span>Progress</span>
          <span id="play-dbg-progress-hint" class="pp-dbg-counter">Click or drag to scrub</span>
        </div>
        <div id="play-dbg-progress-wrap" class="pp-progress-wrap"></div>
      </section>

      <section id="play-dbg-bp-card" class="pp-dbg-card" aria-label="Production breakpoints" hidden>
        <div class="pp-dbg-row">
          <span class="pp-field">
            <label for="play-dbg-bp-production">Breakpoint</label>
            <select id="play-dbg-bp-production">
              <option value="">Select production...</option>
            </select>
          </span>
          <button type="button" id="play-dbg-bp-toggle" title="Toggle breakpoint on selected production" disabled>Add</button>
          <button type="button" id="play-dbg-bp-prev" title="Jump backward to previous production breakpoint" disabled>Prev BP</button>
          <button type="button" id="play-dbg-bp-next" title="Jump forward to next production breakpoint" disabled>Next BP</button>
        </div>
        <div id="play-dbg-bp-list" class="pp-chip-list" hidden></div>
      </section>
    </div>
  </div>

  <div role="tabpanel" id="play-panel-trace" aria-labelledby="play-tab-trace" hidden>
    <div id="play-trace-toolbar" class="pp-sub-toolbar" hidden>
      <input type="search" id="play-trace-filter" placeholder="Filter productions..." aria-label="Filter trace nodes">
      <button type="button" id="play-trace-expand">Expand All</button>
      <button type="button" id="play-trace-collapse">Collapse All</button>
      <span id="play-trace-count" class="pp-sub-count"></span>
    </div>
    <div class="pp-panel-scroll" id="play-content-trace"></div>
  </div>

  <div role="tabpanel" id="play-panel-diagnose" aria-labelledby="play-tab-diagnose" hidden>
    <div class="pp-panel-scroll pp-panel-scroll-flush" id="play-content-diagnose" role="region" aria-label="Diagnose failures"></div>
  </div>

  <div role="tabpanel" id="play-panel-profile" aria-labelledby="play-tab-profile" hidden>
    <div class="pp-panel-scroll pp-panel-scroll-flush" id="play-content-profile" role="region" aria-label="Production profile"></div>
  </div>

  <div role="tabpanel" id="play-panel-backtrack" aria-labelledby="play-tab-backtrack" hidden>
    <div class="pp-panel-scroll pp-panel-scroll-flush" id="play-content-backtrack" role="region" aria-label="Backtrack hotspots"></div>
  </div>
</main>
`;

  return renderWebviewShell({
    title: 'Play',
    cspSource: params.cspSource,
    nonce: params.nonce,
    scriptUri: params.scriptUri,
    extraCss,
    bodyHtml,
  });
}
