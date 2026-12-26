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

export function buildRunHtml(params: PanelTemplateParams): string {
  const extraCss = `
body {
  overflow: hidden;
  background: var(--pp-surface-bg);
}
main.pp-main {
  flex: 1 1 auto;
  min-height: 0;
  background: var(--pp-surface-bg);
}
header.pp-run-header {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 8px;
  flex-wrap: wrap;
  padding: 6px 12px;
  border-bottom: 1px solid var(--pp-border);
  background: var(--pp-surface-bg);
  flex: none;
}
.pp-run-header-group {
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

/* Shared Input Box with Auto-Sizing (1–10 lines) and Synchronized Backdrop */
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
  min-height: 20px;
}
.pp-run-status-slot {
  display: inline-flex;
  align-items: center;
  flex: none;
}
.pp-input-meta {
  font-family: var(--pp-font-mono);
  font-weight: 400;
  text-transform: none;
  letter-spacing: 0;
  color: var(--pp-muted-fg);
}
.pp-input-toolbar {
  padding-bottom: 0;
  gap: 4px;
}
#run-examples {
  max-width: 140px;
  min-width: 0;
  text-overflow: ellipsis;
}
.pp-input-editor {
  position: relative;
  border: 1px solid var(--vscode-input-border, var(--pp-border));
  border-radius: 3px;
  background: var(--vscode-input-background, var(--pp-surface-bg));
  overflow: hidden;
}
.pp-input-editor:focus-within {
  border-color: var(--pp-accent);
  outline: 1px solid var(--pp-accent);
}
.pp-input-backdrop,
#run-input {
  font-family: var(--pp-font-mono);
  font-size: 12px;
  font-weight: 400;
  line-height: 1.5;
  letter-spacing: normal;
  word-spacing: normal;
  text-indent: 0;
  tab-size: 2;
  padding: 5px 8px;
  margin: 0;
  border: 0;
  white-space: pre-wrap;
  word-break: break-word;
  overflow-wrap: break-word;
  overflow-x: hidden;
  overflow-y: auto;
  scrollbar-gutter: stable;
}
.pp-input-backdrop {
  position: absolute;
  inset: 0;
  pointer-events: none;
  color: transparent;
  background: transparent;
  user-select: none;
  scrollbar-color: transparent transparent;
}
.pp-input-backdrop::-webkit-scrollbar {
  background: transparent;
}
.pp-input-backdrop::-webkit-scrollbar-thumb {
  background: transparent;
}
#run-input {
  position: relative;
  z-index: 1;
  display: block;
  field-sizing: content;
  width: 100%;
  height: auto;
  min-block-size: calc(1lh + 10px);
  max-block-size: calc(10lh + 10px);
  resize: none;
  background: transparent;
  color: var(--vscode-input-foreground, var(--pp-fg));
  caret-color: var(--vscode-editorCursor-foreground, var(--pp-fg));
  outline: none;
}
.pp-hl-matched {
  background: color-mix(in srgb, var(--pp-success) 20%, transparent);
  box-shadow: inset 0 -2px 0 var(--pp-success);
}
.pp-hl-trailing {
  background: color-mix(in srgb, var(--pp-warning) 20%, transparent);
  box-shadow: inset 0 -2px 0 var(--pp-warning);
}
.pp-hl-fail {
  background: color-mix(in srgb, var(--pp-danger) 28%, transparent);
  box-shadow: inset 0 -2px 0 var(--pp-danger);
}
.pp-hl-fail-eof {
  position: relative;
  display: inline-block;
  width: 0;
  height: 1em;
  vertical-align: text-bottom;
}
.pp-hl-fail-eof::after {
  content: "";
  position: absolute;
  left: 0;
  top: 0;
  bottom: -2px;
  width: 3px;
  border-radius: 1px;
  background: var(--pp-danger);
}
.pp-hl-active {
  background: color-mix(in srgb, var(--pp-accent) 20%, transparent);
  box-shadow: inset 0 -2px 0 var(--pp-accent);
}
.pp-input-caret {
  position: relative;
  display: inline-block;
  width: 0;
  height: 1em;
  vertical-align: text-bottom;
}
.pp-input-caret::after {
  content: "";
  position: absolute;
  left: -1px;
  top: -1px;
  bottom: -2px;
  width: 2px;
  border-radius: 1px;
  background: var(--pp-accent);
}
.pp-heat-1 { background: color-mix(in srgb, var(--pp-warning) 18%, transparent); }
.pp-heat-2 { background: color-mix(in srgb, var(--pp-warning) 35%, transparent); }
.pp-heat-3 { background: color-mix(in srgb, var(--pp-danger) 30%, transparent); }
.pp-heat-4 { background: color-mix(in srgb, var(--pp-danger) 50%, transparent); }

/* Flat Tablist */
.pp-run-tablist {
  background: var(--pp-surface-bg);
  border-bottom: 1px solid var(--pp-border);
  padding: 0 8px;
  flex: none;
}
.pp-run-tablist [role="tab"] {
  display: inline-flex;
  align-items: center;
  gap: 5px;
  padding: 6px 8px;
  font-size: 12px;
}
.pp-tab-count {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  min-width: 16px;
  height: 16px;
  padding: 0 5px;
  font-size: 10px;
  font-weight: 600;
  line-height: 1;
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
.pp-banner .pp-link-btn {
  min-height: 0;
  padding: 0 2px;
  font-size: inherit;
  vertical-align: baseline;
  text-decoration: underline;
  text-underline-offset: 2px;
}

/* Result Tab: Full-Height Value Area with Consistent Upper-Right Icon Toggle */
.pp-result-container {
  flex: 1 1 auto;
  min-height: 0;
  display: flex;
  flex-direction: column;
  gap: 0;
  padding: 0;
  overflow: hidden;
  background: var(--pp-surface-bg);
}
.pp-result-box {
  position: relative;
  flex: 1 1 auto;
  min-height: 0;
  display: flex;
  flex-direction: column;
  overflow: hidden;
  background: var(--pp-surface-bg);
}
.pp-result-view-toggle {
  position: absolute;
  top: 6px;
  right: 10px;
  z-index: 2;
  display: inline-flex;
  align-items: center;
  border: 1px solid var(--pp-border);
  border-radius: 4px;
  overflow: hidden;
  background: var(--pp-surface-bg);
}
.pp-view-icon-btn {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  width: 24px;
  height: 22px;
  min-width: 24px;
  min-height: 22px;
  padding: 0;
  border: 0;
  border-radius: 0;
  background: transparent;
  color: var(--pp-muted-fg);
}
.pp-view-icon-btn svg {
  width: 13px;
  height: 13px;
}
.pp-view-icon-btn:hover:not(:disabled) {
  color: var(--pp-fg);
  background: color-mix(in srgb, var(--pp-fg) 8%, transparent);
}
.pp-view-icon-btn[aria-checked="true"] {
  background: var(--vscode-button-background, var(--pp-accent));
  color: var(--vscode-button-foreground, #ffffff);
}
.pp-view-icon-btn[aria-checked="true"]:hover:not(:disabled) {
  background: var(--vscode-button-hoverBackground, var(--pp-accent));
  color: var(--vscode-button-foreground, #ffffff);
}
.pp-result-value-fill {
  flex: 1 1 auto;
  min-height: 0;
  overflow: auto;
  padding: 8px 10px;
  margin: 0;
  background: var(--pp-surface-bg);
  font-family: var(--pp-font-mono);
  font-size: 12px;
  line-height: 1.5;
}
.pp-result-value-fill > p {
  margin: 0;
  white-space: pre-wrap;
  word-break: break-word;
}
.pp-result-box > .pp-result-value-fill {
  padding-right: 66px;
}
pre.pp-result-value-fill {
  white-space: pre-wrap;
  word-break: break-word;
}
.pp-result-heading {
  margin: 0 0 6px 0;
  font-size: 13px;
  font-weight: 600;
  color: var(--pp-heading-fg);
}
.pp-result-details {
  flex: none;
  border: 0;
  border-top: 1px solid var(--pp-border);
  border-radius: 0;
  background: var(--pp-surface-bg);
  padding: 6px 10px;
  max-height: 45%;
  overflow: auto;
}
.pp-result-details > summary {
  cursor: pointer;
  font-size: 12px;
  font-weight: 600;
  color: var(--pp-heading-fg);
  list-style: disclosure-closed;
}
.pp-result-details[open] > summary {
  list-style: disclosure-open;
  margin-bottom: 6px;
}
.pp-slice-box {
  font-family: var(--pp-font-mono);
  white-space: pre-wrap;
  word-break: break-word;
  padding: 8px 10px;
  border: 1px solid var(--pp-border);
  border-radius: 4px;
  background: var(--pp-surface-bg);
  margin: 4px 0 0;
  font-size: 12px;
  line-height: 1.5;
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
  white-space: nowrap;
  flex: none;
}
.pp-ast-type {
  color: var(--pp-muted-fg);
  font-size: 11px;
  white-space: nowrap;
  flex: none;
}
.pp-muted-label {
  color: var(--pp-muted-fg);
  font-size: 12px;
  margin-top: 6px;
}

/* Flat Sub-toolbar (Trace filter & expand/collapse) */
.pp-sub-toolbar {
  display: flex;
  align-items: center;
  gap: 6px;
  flex-wrap: wrap;
  padding: 6px 12px;
  border-bottom: 1px solid var(--pp-border);
  background: var(--pp-surface-bg);
  flex: none;
}
.pp-sub-toolbar input[type="search"] {
  background: var(--vscode-input-background, var(--pp-surface-bg));
  color: var(--vscode-input-foreground, var(--pp-fg));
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

/* Clean VS Code-style Tree View (Trace & Value Tree) */
.pp-trace-list {
  list-style: none;
  margin: 0;
  padding-left: 5px;
  margin-left: 9px;
  border-left: 1px solid var(--pp-grid);
  min-width: 0;
}
.pp-trace-list.pp-trace-root {
  padding-left: 0;
  margin-left: 0;
  border-left: 0;
  min-width: 100%;
  width: max-content;
}
.pp-trace-list > li {
  min-width: 0;
}
.pp-trace-row {
  display: flex;
  align-items: center;
  gap: 6px;
  min-width: 0;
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
  background: color-mix(in srgb, var(--pp-accent) 20%, transparent);
  box-shadow: inset 3px 0 0 var(--pp-accent);
}
.pp-trace-row-active:hover {
  background: color-mix(in srgb, var(--pp-accent) 24%, transparent);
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

/* Uniform Hover-Only Row Action Icons (Debug & Open in Code Editor) */
.pp-row-actions {
  display: inline-flex;
  align-items: center;
  justify-content: flex-end;
  gap: 2px;
  opacity: 0;
  transition: opacity 0.1s ease;
  flex: none;
}
.pp-trace-row > .pp-row-actions {
  margin-inline-start: auto;
  position: sticky;
  right: 4px;
  padding-left: 4px;
  border-radius: 3px;
}
.pp-trace-row:hover > .pp-row-actions,
.pp-trace-row:focus-within > .pp-row-actions {
  background: color-mix(in srgb, var(--pp-fg) 6%, var(--pp-surface-bg));
}
.pp-trace-row-active > .pp-row-actions,
.pp-trace-row-active:hover > .pp-row-actions {
  background: color-mix(in srgb, var(--pp-accent) 18%, var(--pp-surface-bg));
}
.pp-trace-row:hover .pp-row-actions,
.pp-trace-row:focus-within .pp-row-actions,
table.pp-table tbody tr:hover .pp-row-actions,
table.pp-table tbody tr:focus-within .pp-row-actions,
.pp-dbg-meta-row:hover .pp-row-actions,
.pp-dbg-meta-row:focus-within .pp-row-actions {
  opacity: 1;
}
.pp-row-action-btn {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  width: 22px;
  height: 20px;
  min-width: 22px;
  min-height: 20px;
  padding: 0;
  border: 0;
  border-radius: 3px;
  background: transparent;
  color: var(--pp-muted-fg);
}
.pp-row-action-btn svg {
  width: 13px;
  height: 13px;
}
.pp-row-action-btn:hover:not(:disabled) {
  color: var(--pp-fg);
  background: color-mix(in srgb, var(--pp-fg) 10%, transparent);
}
.pp-actions-col {
  width: 54px;
  min-width: 54px;
  padding-inline: 6px;
  text-align: right;
  white-space: nowrap;
}
table.pp-table.pp-parser-table {
  width: 100%;
  min-width: 100%;
}
table.pp-table.pp-parser-table th:not(.pp-parser-col):not(.pp-actions-col):not(.pp-profile-chart-col),
table.pp-table.pp-parser-table td:not(.pp-parser-col):not(.pp-actions-col):not(.pp-profile-chart-col) {
  width: 1%;
  white-space: nowrap;
}
table.pp-table.pp-parser-table th.pp-parser-col {
  min-width: 12ch;
  width: auto;
}
table.pp-table.pp-parser-table td.pp-parser-col {
  width: 100%;
  max-width: 0;
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}
.pp-parser-label {
  display: block;
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}

/* Compact Custom Square Status Icons (OK / FAIL / ABORT / ENTER) */
.pp-status-icon {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  width: 14px;
  height: 14px;
  flex: none;
}
.pp-status-icon svg {
  display: block;
  width: 14px;
  height: 14px;
}
.pp-status-icon-ok .pp-si-box {
  fill: color-mix(in srgb, var(--pp-success) 16%, transparent);
  stroke: var(--pp-success);
}
.pp-status-icon-ok .pp-si-glyph {
  stroke: var(--pp-success);
}
.pp-status-icon-fail .pp-si-box {
  fill: color-mix(in srgb, var(--pp-danger) 16%, transparent);
  stroke: var(--pp-danger);
}
.pp-status-icon-fail .pp-si-glyph {
  stroke: var(--pp-danger);
}
.pp-status-icon-warn .pp-si-box {
  fill: color-mix(in srgb, var(--pp-warning) 18%, transparent);
  stroke: var(--pp-warning);
}
.pp-status-icon-warn .pp-si-glyph {
  stroke: var(--pp-warning);
}
.pp-status-icon-enter .pp-si-box {
  fill: color-mix(in srgb, var(--pp-accent) 16%, transparent);
  stroke: var(--pp-accent);
}
.pp-status-icon-enter .pp-si-glyph {
  stroke: var(--pp-accent);
}

.pp-trace-label {
  font-family: var(--pp-font-mono);
  color: var(--pp-fg);
  white-space: nowrap;
  flex: none;
}
.pp-trace-label-rule {
  font-weight: 600;
}
.pp-trace-detail {
  font-family: var(--pp-font-mono);
  font-size: 11px;
  color: var(--pp-muted-fg);
  font-variant-numeric: tabular-nums;
  flex: 0 1 auto;
  max-width: 64ch;
  min-width: 0;
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}
.pp-trace-detail-fail {
  color: var(--pp-danger);
}
.pp-trace-meta {
  font-family: var(--pp-font-mono);
  font-size: 11px;
  color: var(--pp-muted-fg);
  font-variant-numeric: tabular-nums;
  white-space: nowrap;
}

/* Profile Tab Responsive Bar Chart Column */
#run-content-profile {
  container-type: inline-size;
}
.pp-profile-chart-col {
  display: none;
}
@container (min-width: 540px) {
  .pp-profile-chart-col {
    display: table-cell;
    width: 120px;
    min-width: 100px;
  }
}
@container (min-width: 740px) {
  .pp-profile-chart-col {
    width: 170px;
  }
}
.pp-profile-bar {
  display: block;
  width: 100%;
  min-width: 100px;
  height: 10px;
}
.pp-bar-track {
  fill: color-mix(in srgb, var(--pp-fg) 9%, transparent);
}
.pp-bar-ok {
  fill: var(--pp-success);
}
.pp-bar-fail {
  fill: var(--pp-danger);
}
.pp-bar-other {
  fill: var(--pp-warning);
}

/* Debug Tab: Flat Layout (Controls Top, Status Icon + Stack Directly Below) */
.pp-debug-layout {
  display: flex;
  flex-direction: column;
  height: 100%;
  padding: 0;
  overflow: hidden;
  background: var(--pp-surface-bg);
}
.pp-dbg-controls {
  flex: 0 0 auto;
  display: flex;
  align-items: center;
  gap: 4px;
  flex-wrap: wrap;
  padding: 6px 12px;
  border-bottom: 1px solid var(--pp-border);
  background: var(--pp-surface-bg);
}
.pp-dbg-sep {
  display: inline-block;
  width: 1px;
  height: 16px;
  margin: 0 3px;
  background: var(--pp-border);
  flex: none;
}
.pp-icon-btn {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  width: 24px;
  height: 24px;
  min-width: 24px;
  min-height: 24px;
  padding: 0;
  background: transparent;
  border: 1px solid transparent;
  color: var(--pp-fg);
}
.pp-icon-btn:hover:not(:disabled) {
  background: color-mix(in srgb, var(--pp-fg) 8%, transparent);
  border-color: var(--pp-border);
}
.pp-icon-btn svg {
  width: 14px;
  height: 14px;
}
.pp-icon-btn-ok {
  color: var(--pp-success);
}
.pp-icon-btn-fail {
  color: var(--pp-danger);
}
.pp-icon-btn-warn {
  color: var(--pp-warning);
}
.pp-dbg-slider {
  flex: 1 1 100px;
  min-width: 80px;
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
.pp-dbg-scroll {
  flex: 1 1 auto;
  min-height: 0;
  overflow-y: auto;
  display: flex;
  flex-direction: column;
  align-items: stretch;
  justify-content: flex-start;
  padding: 0;
  gap: 0;
  background: var(--pp-surface-bg);
}
.pp-dbg-progress {
  position: relative;
  flex: 0 0 auto;
  width: 100%;
  border-bottom: 1px solid var(--pp-border);
}
.pp-dbg-legend {
  position: absolute;
  top: 4px;
  left: 8px;
  z-index: 1;
  display: inline-flex;
  align-items: center;
  gap: 10px;
  flex-wrap: wrap;
  padding: 2px 6px;
  border-radius: 3px;
  background: color-mix(in srgb, var(--pp-surface-bg) 82%, transparent);
  color: var(--pp-muted-fg);
  font-size: 10px;
  line-height: 1.2;
  pointer-events: none;
}
.pp-dbg-legend-item {
  display: inline-flex;
  align-items: center;
  gap: 4px;
  white-space: nowrap;
}
.pp-dbg-swatch {
  display: inline-block;
  flex: none;
}
.pp-dbg-swatch-pos {
  width: 10px;
  height: 2px;
  border-radius: 1px;
  background: var(--pp-accent);
}
.pp-dbg-swatch-depth {
  width: 10px;
  height: 8px;
  border-radius: 1px;
  background: color-mix(in srgb, var(--pp-muted-fg) 22%, transparent);
  border-top: 1px solid color-mix(in srgb, var(--pp-muted-fg) 42%, transparent);
}
.pp-dbg-swatch-backtrack {
  width: 10px;
  height: 2px;
  border-radius: 1px;
  background: var(--pp-danger);
}
.pp-dbg-progress-wrap {
  width: 100%;
}
.pp-dbg-progress-wrap svg {
  display: block;
  width: 100%;
  height: 200px;
}
.pp-progress-scrubbable {
  cursor: crosshair;
  touch-action: none;
}
.pp-dbg-body {
  flex: 0 0 auto;
  display: flex;
  flex-direction: column;
  align-items: stretch;
  justify-content: flex-start;
  gap: 0;
  background: var(--pp-surface-bg);
}
.pp-dbg-meta-row {
  display: flex;
  align-items: center;
  gap: 8px;
  flex-wrap: wrap;
  padding: 8px 10px;
}
.pp-dbg-meta-row > .pp-row-actions {
  margin-inline-start: auto;
}
.pp-dbg-stack {
  display: block;
  overflow-x: auto;
}
.pp-dbg-fail-text {
  margin: 0;
  color: var(--pp-danger);
  font-family: var(--pp-font-mono);
  font-size: 12px;
}
.pp-dbg-val-text {
  color: var(--pp-muted-fg);
  font-family: var(--pp-font-mono);
  font-size: 12px;
}
.pp-link-btn {
  font-size: 11px;
  white-space: nowrap;
}
@media (forced-colors: active) {
  .pp-switch-thumb,
  .pp-input-caret::after,
  .pp-hl-fail-eof::after {
    background: CanvasText;
    border: 1px solid CanvasText;
  }
  .pp-mode-btn[aria-checked="true"],
  .pp-view-icon-btn[aria-checked="true"] {
    outline: 2px solid Highlight;
    outline-offset: -2px;
  }
}
`;

  const bodyHtml = `
<header class="pp-run-header">
  <div class="pp-run-header-group">
    <div class="pp-mode-switch" role="radiogroup" aria-label="Execution mode">
      <button type="button" role="radio" id="run-mode-static" class="pp-mode-btn" aria-checked="true" title="Simulate the parser statically without running project Dart code (fast and safe; skips .map()/.where() actions and dynamic / custom parsers)">Static</button>
      <button type="button" role="radio" id="run-mode-live" class="pp-mode-btn" aria-checked="false" title="Compile and execute your project's real Dart parser, including .map()/.where() actions and dynamic / custom parsers (requires a trusted workspace)">Live</button>
    </div>
    <span id="run-mode-badge" class="pp-badge" hidden></span>
    <button type="button" role="switch" id="run-labeled-only" class="pp-switch" aria-checked="true" title="Filter Debug, Trace, Profile, and Backtrack to named/labeled parsers only; turn off to inspect every combinator">
      <span class="pp-switch-track" aria-hidden="true"><span class="pp-switch-thumb"></span></span>
      <span>Labeled only</span>
    </button>
  </div>
  <div class="pp-run-header-group">
    <button type="button" id="run-execute" class="pp-primary" title="Re-run the parser on the current input (Ctrl/Cmd+Enter)">Run</button>
    <button type="button" id="run-debug-dart" title="Launch the Dart debugger on this parser with the current input so you can set breakpoints in Dart code">Debug in Dart</button>
  </div>
</header>

<section class="pp-input-area" aria-label="Parser input">
  <div class="pp-input-header">
    <div class="pp-input-label-group">
      <label for="run-input">Input</label>
      <span id="run-status-icon" class="pp-run-status-slot" hidden></span>
      <span id="run-input-meta" class="pp-input-meta">0 chars</span>
      <span id="run-status-meta" class="pp-input-meta" aria-live="polite"></span>
    </div>
    <div class="pp-toolbar pp-input-toolbar">
      <select id="run-examples" aria-label="Saved examples" title="Load a saved example input for this parser" disabled>
        <option value="">Examples...</option>
      </select>
      <button type="button" id="run-save-example" class="pp-icon-btn" title="Save current input as an example for this parser" aria-label="Save example" disabled>
        <svg viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M3 2.5h8l2.5 2.5v8.5H3z"/><path d="M5.5 2.5v3.5h4.5V2.5"/><path d="M5.5 13.5v-4h5v4"/></svg>
      </button>
      <button type="button" id="run-remove-example" class="pp-icon-btn" title="Load or enter a saved example to remove it" aria-label="Remove saved example" disabled>
        <svg viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M2.5 4h11"/><path d="M6 4V2.5h4V4"/><path d="M4 4l.7 9.5h6.6L12 4"/><path d="M6.7 7v4"/><path d="M9.3 7v4"/></svg>
      </button>
      <button type="button" id="run-clear" class="pp-icon-btn" title="Clear the input text and re-run the parser on an empty string" aria-label="Clear input" disabled>
        <svg viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M4 4l8 8"/><path d="M12 4l-8 8"/></svg>
      </button>
    </div>
  </div>
  <div class="pp-input-editor" id="run-input-editor">
    <div class="pp-input-backdrop" id="run-input-backdrop" aria-hidden="true"></div>
    <textarea id="run-input" rows="1" spellcheck="false" placeholder="Type input to parse..." title="Enter input text to parse; results update automatically as you type (press Ctrl/Cmd+Enter to run immediately)"></textarea>
  </div>
</section>

<div id="run-live-notice" class="pp-banner pp-banner-warning pp-banner-row" hidden></div>
<div id="run-error" class="pp-banner pp-banner-error" role="alert" hidden></div>

<div class="pp-tablist pp-run-tablist" role="tablist" aria-label="Run views" id="run-tablist">
  <button type="button" role="tab" id="run-tab-result" data-tab="result" aria-selected="true" tabindex="0" title="Inspect the parsed output value as a tree or text, or see why parsing failed">Result</button>
  <button type="button" role="tab" id="run-tab-debug" data-tab="debug" aria-selected="false" tabindex="-1" title="Step forward and backward through parser execution, call stack, and input progress">Debug</button>
  <button type="button" role="tab" id="run-tab-trace" data-tab="trace" aria-selected="false" tabindex="-1" title="Browse the full hierarchical tree of parser invocations, ranges, timings, and results">Trace</button>
  <button type="button" role="tab" id="run-tab-diagnose" data-tab="diagnose" aria-selected="false" tabindex="-1" title="Inspect the farthest failure positions, expected messages, and active rule stacks">Diagnose<span id="run-count-diagnose" class="pp-tab-count" hidden></span></button>
  <button type="button" role="tab" id="run-tab-profile" data-tab="profile" aria-selected="false" tabindex="-1" title="Compare call counts, success/failure rates, and inclusive timings per parser">Profile</button>
  <button type="button" role="tab" id="run-tab-backtrack" data-tab="backtrack" aria-selected="false" tabindex="-1" title="Find parsers repeatedly re-entered at the same input positions (backtracking hotspots)">Backtrack<span id="run-count-backtrack" class="pp-tab-count" hidden></span></button>
</div>

<div id="run-table-status" class="visually-hidden" role="status" aria-live="polite"></div>

<main class="pp-main">
  <div role="tabpanel" id="run-panel-result" aria-labelledby="run-tab-result" tabindex="0">
    <div class="pp-result-container" id="run-content-result"></div>
  </div>

  <div role="tabpanel" id="run-panel-debug" aria-labelledby="run-tab-debug" hidden>
    <div class="pp-debug-layout" id="run-content-debug">
      <p id="run-dbg-empty" class="pp-empty">Run an input to step through execution.</p>
      <div id="run-dbg-controls" class="pp-dbg-controls" role="toolbar" aria-label="Time-travel step controls" hidden>
        <button type="button" id="run-dbg-first" class="pp-icon-btn" title="Jump to the first recorded execution step" aria-label="First step">
          <svg viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M3.5 3.5v9"/><path d="M12.5 3.5 7 8l5.5 4.5z" fill="currentColor"/></svg>
        </button>
        <button type="button" id="run-dbg-prev" class="pp-icon-btn" title="Step backward one event (Alt+Left)" aria-label="Previous step">
          <svg viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M11 3.5 5 8l6 4.5z" fill="currentColor"/></svg>
        </button>
        <button type="button" id="run-dbg-next" class="pp-icon-btn" title="Step forward one event (Alt+Right)" aria-label="Next step">
          <svg viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M5 3.5 11 8l-6 4.5z" fill="currentColor"/></svg>
        </button>
        <button type="button" id="run-dbg-last" class="pp-icon-btn" title="Jump to the last recorded execution step" aria-label="Last step">
          <svg viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M12.5 3.5v9"/><path d="M3.5 3.5 9 8l-5.5 4.5z" fill="currentColor"/></svg>
        </button>
        <span class="pp-dbg-sep" aria-hidden="true"></span>
        <button type="button" id="run-dbg-first-ok" class="pp-icon-btn pp-icon-btn-ok" title="Jump to the first successful parser exit" aria-label="First success">
          <svg viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M2 3.5v9"/><path d="M6.5 4.5 4 8l2.5 3.5"/><path d="M8.5 8.5l2 2 3.5-4.5"/></svg>
        </button>
        <button type="button" id="run-dbg-prev-ok" class="pp-icon-btn pp-icon-btn-ok" title="Jump to the previous successful parser exit" aria-label="Previous success">
          <svg viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M5.5 4.5 2.5 8l3 3.5"/><path d="M7.5 8.5l2 2 4-4.5"/></svg>
        </button>
        <button type="button" id="run-dbg-next-ok" class="pp-icon-btn pp-icon-btn-ok" title="Jump to the next successful parser exit" aria-label="Next success">
          <svg viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M2.5 8.5l2 2 4-4.5"/><path d="M10.5 4.5l3 3.5-3 3.5"/></svg>
        </button>
        <button type="button" id="run-dbg-last-ok" class="pp-icon-btn pp-icon-btn-ok" title="Jump to the last successful parser exit" aria-label="Last success">
          <svg viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M2 8.5l2 2 3.5-4.5"/><path d="M9.5 4.5 12 8l-2.5 3.5"/><path d="M14 3.5v9"/></svg>
        </button>
        <span class="pp-dbg-sep" aria-hidden="true"></span>
        <button type="button" id="run-dbg-first-fail" class="pp-icon-btn pp-icon-btn-fail" title="Jump to the first failing parser exit" aria-label="First failure">
          <svg viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M2 3.5v9"/><path d="M6.5 4.5 4 8l2.5 3.5"/><path d="M9 5.5l4.5 5 M13.5 5.5L9 10.5"/></svg>
        </button>
        <button type="button" id="run-dbg-prev-fail" class="pp-icon-btn pp-icon-btn-fail" title="Jump to the previous failing parser exit" aria-label="Previous failure">
          <svg viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M5.5 4.5 2.5 8l3 3.5"/><path d="M8.5 5.5l4.5 5 M13 5.5l-4.5 5"/></svg>
        </button>
        <button type="button" id="run-dbg-next-fail" class="pp-icon-btn pp-icon-btn-fail" title="Jump to the next failing parser exit" aria-label="Next failure">
          <svg viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M3 5.5l4.5 5 M7.5 5.5L3 10.5"/><path d="M10.5 4.5l3 3.5-3 3.5"/></svg>
        </button>
        <button type="button" id="run-dbg-last-fail" class="pp-icon-btn pp-icon-btn-fail" title="Jump to the last failing parser exit" aria-label="Last failure">
          <svg viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M2.5 5.5l4.5 5 M7 5.5l-4.5 5"/><path d="M9.5 4.5 12 8l-2.5 3.5"/><path d="M14 3.5v9"/></svg>
        </button>
        <span class="pp-dbg-sep" aria-hidden="true"></span>
        <button type="button" id="run-dbg-farthest-fail" class="pp-icon-btn pp-icon-btn-fail" title="Jump to the failure that reached the farthest position in the input" aria-label="Farthest failure">
          <svg viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M13 2.5v11"/><path d="M2.5 8h7.5 M7 5l3 3-3 3"/></svg>
        </button>
        <button type="button" id="run-dbg-worst-cliff" class="pp-icon-btn pp-icon-btn-warn" title="Jump to the largest backward jump in input position (worst backtracking cliff)" aria-label="Worst backtrack cliff">
          <svg viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M2 5.5l4.5-2.5 2.5 8.5 4.5-1.5"/><path d="M7.5 11.5h3v-3"/></svg>
        </button>
        <input type="range" id="run-dbg-slider" class="pp-dbg-slider" min="0" max="0" value="0" title="Drag to scrub forward and backward through recorded execution steps" aria-label="Scrub execution steps">
        <span id="run-dbg-counter" class="pp-dbg-counter">0 steps</span>
      </div>

      <div id="run-dbg-scroll" class="pp-dbg-scroll" hidden>
        <div id="run-dbg-progress" class="pp-dbg-progress" aria-label="Progress timeline" hidden>
          <div id="run-dbg-legend" class="pp-dbg-legend" aria-hidden="true" hidden></div>
          <div id="run-dbg-progress-wrap" class="pp-dbg-progress-wrap"></div>
        </div>
        <div id="run-dbg-body" class="pp-dbg-body" aria-label="Active step inspector" hidden>
          <div id="run-dbg-meta" class="pp-dbg-meta-row"></div>
          <div id="run-dbg-stack" class="pp-dbg-stack" aria-label="Active parser call stack"></div>
        </div>
      </div>
    </div>
  </div>

  <div role="tabpanel" id="run-panel-trace" aria-labelledby="run-tab-trace" hidden>
    <div id="run-trace-toolbar" class="pp-sub-toolbar" hidden>
      <input type="search" id="run-trace-filter" placeholder="Filter parsers..." title="Filter trace rows by parser label, rule name, or failure message" aria-label="Filter trace nodes">
      <button type="button" id="run-trace-expand" title="Expand all nested parser nodes in the trace tree">Expand all</button>
      <button type="button" id="run-trace-collapse" title="Collapse all nested parser nodes in the trace tree">Collapse all</button>
      <span id="run-trace-count" class="pp-sub-count"></span>
    </div>
    <div class="pp-panel-scroll" id="run-content-trace" tabindex="0" role="region" aria-label="Execution trace"></div>
  </div>

  <div role="tabpanel" id="run-panel-diagnose" aria-labelledby="run-tab-diagnose" hidden>
    <div class="pp-panel-scroll pp-panel-scroll-flush" id="run-content-diagnose" tabindex="0" role="region" aria-label="Diagnose failures"></div>
  </div>

  <div role="tabpanel" id="run-panel-profile" aria-labelledby="run-tab-profile" hidden>
    <div class="pp-panel-scroll pp-panel-scroll-flush" id="run-content-profile" tabindex="0" role="region" aria-label="Parser profile"></div>
  </div>

  <div role="tabpanel" id="run-panel-backtrack" aria-labelledby="run-tab-backtrack" hidden>
    <div class="pp-panel-scroll pp-panel-scroll-flush" id="run-content-backtrack" tabindex="0" role="region" aria-label="Backtrack hotspots"></div>
  </div>
</main>
`;

  return renderWebviewShell({
    title: 'Run',
    cspSource: params.cspSource,
    nonce: params.nonce,
    scriptUri: params.scriptUri,
    extraCss,
    bodyHtml,
  });
}
