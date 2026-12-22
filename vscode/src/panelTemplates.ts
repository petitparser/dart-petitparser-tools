import { renderWebviewShell } from './webviewHtml';

export interface PanelTemplateParams {
  cspSource: string;
  nonce: string;
  scriptUri: string;
}

export function buildRailroadHtml(params: PanelTemplateParams): string {
  const bodyHtml = `
<header class="pp-header">
  <div class="pp-title-row">
    <h1 id="rr-heading">Railroad</h1>
    <div class="pp-toolbar" role="toolbar" aria-label="Railroad controls">
      <span class="pp-field" id="wrap-all-productions">
        <input type="checkbox" id="chk-all-productions">
        <label for="chk-all-productions">All productions</label>
      </span>
      <button type="button" id="btn-pin" class="pp-pin-btn" aria-pressed="false" title="Pin to current selection (stop following editor selection)">Pin</button>
      <button type="button" id="btn-export-svg">Export SVG</button>
    </div>
  </div>
</header>

<div id="rr-error" class="pp-banner pp-banner-error" role="alert" hidden></div>

<main class="pp-main">
  <div class="pp-canvas-viewport" id="canvas-railroad"></div>
</main>

<footer class="pp-status-bar">
  <span id="rr-status" aria-live="polite">Ready</span>
  <span>
    <button type="button" id="btn-zoom-reset" class="pp-link-btn pp-mono" title="Click to reset zoom to 100%">100%</button>
    · Ctrl/Cmd + Wheel to zoom · Drag to pan · Click node to jump to Dart
  </span>
</footer>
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
<header class="pp-header">
  <div class="pp-title-row">
    <h1 id="dep-heading">Dependencies</h1>
    <div class="pp-toolbar" role="toolbar" aria-label="Dependencies controls">
      <span class="pp-field">
        <label for="sel-layout">Layout</label>
        <select id="sel-layout">
          <option value="layered">Layered</option>
          <option value="stress">Stress</option>
          <option value="tree">Tree</option>
          <option value="radial">Radial</option>
        </select>
      </span>
      <span class="pp-field">
        <label for="sel-hops">Focus</label>
        <select id="sel-hops">
          <option value="all">All productions</option>
          <option value="1">±1 hop</option>
          <option value="2">±2 hops</option>
        </select>
      </span>
      <button type="button" id="btn-pin" class="pp-pin-btn" aria-pressed="false" title="Pin to current selection (stop following editor selection)">Pin</button>
      <button type="button" id="btn-export-svg">Export SVG</button>
      <button type="button" id="btn-export-dot">Export DOT</button>
      <button type="button" id="btn-export-mmd">Export Mermaid</button>
    </div>
  </div>
</header>

<div id="dep-error" class="pp-banner pp-banner-error" role="alert" hidden></div>

<main class="pp-main">
  <div class="pp-canvas-viewport" id="canvas-dependencies"></div>
</main>

<footer class="pp-status-bar">
  <span id="dep-status" aria-live="polite">Ready</span>
  <span>
    <button type="button" id="btn-zoom-reset" class="pp-link-btn pp-mono" title="Click to reset zoom to 100%">100%</button>
    · Ctrl/Cmd + Wheel to zoom · Drag to pan · Click node to jump to Dart
  </span>
</footer>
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
#play-input {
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
  cursor: pointer;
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
.pp-play-tablist {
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
    <h1 id="play-heading">Play</h1>
    <div class="pp-mode-controls">
      <div class="pp-mode-switch" role="radiogroup" aria-label="Play execution mode">
        <button type="button" role="radio" id="play-mode-static" class="pp-mode-btn" aria-checked="true" title="Safe instant Static Mode (zero arbitrary user Dart code execution)">Static Mode</button>
        <button type="button" role="radio" id="play-mode-live" class="pp-mode-btn" aria-checked="false" title="Opt-in Live Dart Mode (executes real .map/.where/custom Parser code in a trusted workspace)">Live Dart</button>
      </div>
      <span id="play-mode-badge" class="pp-badge" title="Active execution mode">Static Mode</span>
    </div>
  </div>

  <div class="pp-toolbar" aria-label="Play target and execution options">
    <span class="pp-field">
      <label for="play-target">Target</label>
      <select id="play-target"></select>
    </span>
    <span class="pp-field" id="play-production-wrap">
      <label for="play-production">Production</label>
      <select id="play-production"></select>
    </span>
    <span class="pp-field">
      <input type="checkbox" id="play-optimized">
      <label for="play-optimized">Optimized</label>
    </span>
    <span class="pp-field">
      <input type="checkbox" id="play-labeled-only" checked>
      <label for="play-labeled-only">Labeled productions only</label>
    </span>
    <button type="button" id="play-run" class="pp-primary">Run</button>
    <button type="button" id="play-debug-dart" title="Launch native Dart-Code breakpoint debugging in .dart_tool/petitparser_ide/ with the current target, production, factory, and sample input">Debug in Dart</button>
  </div>
</header>

<section class="pp-input-area" aria-label="Sample input">
  <div class="pp-input-header">
    <label for="play-input">Sample input</label>
    <div class="pp-toolbar pp-input-toolbar">
      <button type="button" id="play-generate" title="Synthesize valid sample inputs using min-depth DP">Generate Sample</button>
      <span class="pp-field" id="play-generated-wrap" hidden>
        <label for="play-generated">Generated</label>
        <select id="play-generated"></select>
      </span>
      <span class="pp-field">
        <label for="play-history">History</label>
        <select id="play-history">
          <option value="">Recent samples...</option>
        </select>
      </span>
      <button type="button" id="play-clear">Clear</button>
    </div>
  </div>
  <textarea id="play-input" spellcheck="false" placeholder="Type sample input to parse immediately (Ctrl/Cmd+Enter to run)..."></textarea>
</section>

<div id="play-live-notice" class="pp-banner pp-banner-warning pp-banner-row" hidden></div>
<div id="play-transparency" class="pp-banner pp-banner-warning" hidden></div>
<div id="play-error" class="pp-banner pp-banner-error" role="alert" hidden></div>
<div id="play-summary" class="pp-summary-strip" aria-live="polite">Ready</div>

<section id="play-dbg-bar" class="pp-dbg-bar" aria-label="Time-travel parser debugger" hidden>
  <div class="pp-dbg-row">
    <button type="button" id="play-dbg-first" title="Jump to first recorded step">|◀</button>
    <button type="button" id="play-dbg-prev" title="Step backward (Alt+Left)">◀</button>
    <input type="range" id="play-dbg-slider" class="pp-dbg-slider" min="0" max="0" value="0" aria-label="Time-travel step scrubber">
    <button type="button" id="play-dbg-next" title="Step forward (Alt+Right)">▶</button>
    <button type="button" id="play-dbg-last" title="Jump to last recorded step">▶|</button>
    <span id="play-dbg-counter" class="pp-dbg-counter">Scrub 0 steps</span>
    <button type="button" id="play-dbg-farthest-fail" title="Jump to farthest failure step">Farthest Failure</button>
    <button type="button" id="play-dbg-worst-cliff" title="Jump to worst backtracking cliff">Worst Cliff</button>
    <button type="button" id="play-dbg-exit" title="Exit time-travel mode and clear Dart editor highlight" hidden>Exit</button>
  </div>
  <div class="pp-dbg-row">
    <span class="pp-field">
      <label for="play-dbg-bp-production">Break on production</label>
      <select id="play-dbg-bp-production">
        <option value="">Select production...</option>
      </select>
    </span>
    <button type="button" id="play-dbg-bp-toggle" title="Toggle breakpoint on selected production">Toggle Breakpoint</button>
    <button type="button" id="play-dbg-bp-prev" title="Continue backward to previous production breakpoint" disabled>◀● Prev BP</button>
    <button type="button" id="play-dbg-bp-next" title="Continue forward to next production breakpoint" disabled>Next BP ●▶</button>
    <div id="play-dbg-bp-list" class="pp-chip-list"></div>
    <span id="play-dbg-note" class="pp-dbg-note" hidden></span>
  </div>
</section>

<section id="play-dbg-inspector" class="pp-dbg-inspector" aria-label="Time-travel step inspector" hidden>
  <div id="play-dbg-meta" class="pp-dbg-meta-row"></div>
  <div id="play-dbg-input" class="pp-dbg-input-box" aria-label="Synchronized input cursor, matched or failed range, and backtrack heatmap"></div>
  <div id="play-dbg-stack" class="pp-dbg-stack" aria-label="Active production call stack"></div>
</section>

<div class="pp-tablist pp-play-tablist" role="tablist" aria-label="Play diagnostics" id="play-tablist">
  <button type="button" role="tab" id="play-tab-result" data-tab="result" aria-selected="true" tabindex="0">Result</button>
  <button type="button" role="tab" id="play-tab-trace" data-tab="trace" aria-selected="false" tabindex="-1">Trace</button>
  <button type="button" role="tab" id="play-tab-diagnose" data-tab="diagnose" aria-selected="false" tabindex="-1">Diagnose</button>
  <button type="button" role="tab" id="play-tab-profile" data-tab="profile" aria-selected="false" tabindex="-1">Profile</button>
  <button type="button" role="tab" id="play-tab-backtrack" data-tab="backtrack" aria-selected="false" tabindex="-1">Backtrack &amp; Heatmap</button>
  <button type="button" role="tab" id="play-tab-progress" data-tab="progress" aria-selected="false" tabindex="-1">Progress</button>
</div>

<main class="pp-main">
  <div role="tabpanel" id="play-panel-result" aria-labelledby="play-tab-result" tabindex="0">
    <div class="pp-panel-scroll" id="play-content-result"></div>
  </div>
  <div role="tabpanel" id="play-panel-trace" aria-labelledby="play-tab-trace" hidden>
    <div class="pp-panel-scroll" id="play-content-trace"></div>
  </div>
  <div role="tabpanel" id="play-panel-diagnose" aria-labelledby="play-tab-diagnose" hidden>
    <div class="pp-panel-scroll" id="play-content-diagnose"></div>
  </div>
  <div role="tabpanel" id="play-panel-profile" aria-labelledby="play-tab-profile" hidden>
    <div class="pp-panel-scroll" id="play-content-profile"></div>
  </div>
  <div role="tabpanel" id="play-panel-backtrack" aria-labelledby="play-tab-backtrack" hidden>
    <div class="pp-panel-scroll" id="play-content-backtrack"></div>
  </div>
  <div role="tabpanel" id="play-panel-progress" aria-labelledby="play-tab-progress" hidden>
    <div class="pp-panel-scroll" id="play-content-progress"></div>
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
