import * as crypto from 'node:crypto';

export function createNonce(): string {
  return crypto.randomBytes(16).toString('base64');
}

export function buildWebviewCsp(cspSource: string, nonce: string): string {
  return [
    "default-src 'none'",
    `style-src ${cspSource} 'nonce-${nonce}'`,
    `script-src 'nonce-${nonce}'`,
    `img-src ${cspSource} data:`,
    `font-src ${cspSource}`,
  ].join('; ');
}

/**
 * Shared base CSS for both PetitParser Webviews:
 * - Maps `--vscode-*` theme tokens onto every `--pp-*` custom property used by
 *   Railroad, Dependency Graph, and Progress Chart SVGs (Light, Dark, High Contrast).
 * - Implements accessible single-row tabs with shape-based `::after` border
 *   indicator (preserved in Forced Colors / High Contrast mode).
 * - Provides `:focus-visible` outlines and >= 24px interactive targets.
 */
export const SHARED_WEBVIEW_CSS = `
:root {
  color-scheme: light dark;
  --pp-font-mono: var(--vscode-editor-font-family, ui-monospace, SFMono-Regular, Menlo, Monaco, Consolas, monospace);
  --pp-font-sans: var(--vscode-font-family, -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif);
  --pp-surface-bg: var(--vscode-editor-background, #ffffff);
  --pp-panel-bg: var(--vscode-sideBar-background, var(--vscode-editorWidget-background, #f8fafc));
  --pp-table-header-bg: var(--vscode-editorWidget-background, var(--vscode-sideBar-background, #f1f5f9));
  --pp-fg: var(--vscode-editor-foreground, #1e293b);
  --pp-heading-fg: var(--vscode-editor-foreground, #0f172a);
  --pp-muted-fg: var(--vscode-descriptionForeground, #64748b);
  --pp-border: var(--vscode-panel-border, var(--vscode-widget-border, #cbd5e1));
  --pp-grid: var(--vscode-editorIndentGuide-background1, rgba(148, 163, 184, 0.25));
  --pp-accent: var(--vscode-focusBorder, #0284c7);
  --pp-success: var(--vscode-testing-iconPassed, #16a34a);
  --pp-danger: var(--vscode-errorForeground, #dc2626);
  --pp-warning: var(--vscode-editorWarning-foreground, #d97706);

  /* Railroad SVG tokens */
  --pp-track: var(--vscode-descriptionForeground, #64748b);
  --pp-endpoint: var(--vscode-focusBorder, #0284c7);
  --pp-term-bg: var(--vscode-badge-background, #e6f2fa);
  --pp-term-border: var(--vscode-focusBorder, #0284c7);
  --pp-term-fg: var(--vscode-badge-foreground, var(--vscode-editor-foreground, #0c4a6e));
  --pp-nonterm-bg: var(--vscode-editorWidget-background, #f1f5f9);
  --pp-nonterm-border: var(--vscode-editor-foreground, #334155);
  --pp-nonterm-fg: var(--vscode-editor-foreground, #0f172a);
  --pp-opaque-bg: color-mix(in srgb, var(--vscode-editorWarning-foreground, #d97706) 16%, var(--vscode-editor-background, #ffffff));
  --pp-opaque-border: var(--vscode-editorWarning-foreground, #d97706);
  --pp-opaque-fg: var(--vscode-editor-foreground, #92400e);
  --pp-skip-bg: var(--vscode-sideBar-background, #f8fafc);
  --pp-skip-border: var(--vscode-descriptionForeground, #94a3b8);
  --pp-lookahead-bg: color-mix(in srgb, var(--vscode-descriptionForeground, #64748b) 10%, transparent);
  --pp-lookahead-border: var(--vscode-descriptionForeground, #64748b);

  /* Dependency Graph SVG tokens */
  --pp-edge: var(--vscode-descriptionForeground, #64748b);
  --pp-cycle: var(--vscode-errorForeground, #d9534f);
  --pp-cycle-bg: color-mix(in srgb, var(--vscode-errorForeground, #d9534f) 18%, var(--vscode-editor-background, #ffffff));
  --pp-node-bg: var(--vscode-editorWidget-background, #f1f5f9);
  --pp-node-border: var(--vscode-editor-foreground, #334155);
  --pp-node-fg: var(--vscode-editor-foreground, #0f172a);
  --pp-start-bg: color-mix(in srgb, var(--vscode-focusBorder, #1d4ed8) 20%, var(--vscode-editor-background, #ffffff));
  --pp-start-border: var(--vscode-focusBorder, #1d4ed8);
  --pp-unreachable-bg: var(--vscode-sideBar-background, #f8fafc);
  --pp-unreachable-border: var(--vscode-descriptionForeground, #94a3b8);
}

* {
  box-sizing: border-box;
}

[hidden] {
  display: none !important;
}

html, body {
  margin: 0;
  padding: 0;
  height: 100%;
  background: var(--pp-surface-bg);
  color: var(--pp-fg);
  font-family: var(--pp-font-sans);
  font-size: var(--vscode-font-size, 13px);
  line-height: 1.45;
}

body {
  display: flex;
  flex-direction: column;
  overflow: hidden;
}

.pp-toolbar {
  display: flex;
  align-items: center;
  gap: 8px;
  flex-wrap: wrap;
  padding-bottom: 6px;
}

.pp-field {
  display: inline-flex;
  align-items: center;
  gap: 4px;
}

.pp-field label {
  color: var(--pp-muted-fg);
  font-size: 12px;
}

select, input[type="text"], textarea {
  background: var(--vscode-input-background, #ffffff);
  color: var(--vscode-input-foreground, #1e293b);
  border: 1px solid var(--vscode-input-border, var(--pp-border));
  border-radius: 3px;
  font-family: inherit;
  font-size: 12px;
  padding: 3px 6px;
  min-height: 24px;
}

button {
  background: var(--vscode-button-secondaryBackground, rgba(128, 128, 128, 0.18));
  color: var(--vscode-button-secondaryForeground, var(--pp-fg));
  border: 1px solid var(--pp-border);
  border-radius: 3px;
  font-family: inherit;
  font-size: 12px;
  padding: 3px 8px;
  min-height: 24px;
  min-width: 24px;
  cursor: pointer;
}

button:hover:not(:disabled) {
  background: var(--vscode-button-secondaryHoverBackground, rgba(128, 128, 128, 0.28));
}

button.pp-primary {
  background: var(--vscode-button-background, #0284c7);
  color: var(--vscode-button-foreground, #ffffff);
  border-color: transparent;
}

button.pp-primary:hover:not(:disabled) {
  background: var(--vscode-button-hoverBackground, #0369a1);
}

button:disabled {
  opacity: 0.55;
  cursor: default;
}

:focus-visible {
  outline: 2px solid var(--pp-accent);
  outline-offset: 2px;
}

/* Single-row accessible tablist */
.pp-tablist {
  display: flex;
  align-items: stretch;
  gap: 2px;
  overflow-x: auto;
  scrollbar-width: thin;
}

.pp-tablist [role="tab"] {
  position: relative;
  flex: none;
  background: transparent;
  border: 0;
  border-radius: 0;
  color: var(--pp-muted-fg);
  padding: 6px 12px;
  min-height: 28px;
  font-weight: 500;
}

.pp-tablist [role="tab"]:hover {
  color: var(--pp-fg);
  background: transparent;
}

.pp-tablist [role="tab"][aria-selected="true"] {
  color: var(--pp-fg);
}

.pp-tablist [role="tab"][aria-selected="true"]::after {
  content: "";
  position: absolute;
  inset: auto 0 0;
  border-block-end: 2px solid var(--pp-accent);
}

main.pp-main {
  flex: 1 1 auto;
  min-width: 0;
  min-height: 0;
  display: flex;
  flex-direction: column;
  overflow: hidden;
}

[role="tabpanel"] {
  flex: 1 1 auto;
  min-width: 0;
  min-height: 0;
  display: flex;
  flex-direction: column;
  overflow: hidden;
}

[role="tabpanel"][hidden] {
  display: none;
}

.pp-panel-scroll {
  position: relative;
  flex: 1 1 auto;
  min-width: 0;
  min-height: 0;
  max-inline-size: 100%;
  overflow: auto;
  padding: 12px;
  scroll-padding-top: 32px;
}

.pp-panel-scroll-flush {
  padding: 0;
}

.pp-inline-table-wrap {
  position: relative;
  min-width: 0;
  max-inline-size: 100%;
  overflow: auto;
  max-height: 260px;
  margin-top: 6px;
  padding: 0;
  border: 1px solid var(--pp-border);
  border-radius: 4px;
  background: var(--pp-surface-bg);
  scroll-padding-top: 32px;
}

.pp-banner {
  display: flex;
  align-items: flex-start;
  gap: 8px;
  padding: 8px 12px;
  border-bottom: 1px solid var(--pp-border);
  font-size: 12px;
}

.pp-banner-warning {
  background: var(--pp-opaque-bg);
  color: var(--pp-fg);
  border-left: 3px solid var(--pp-warning);
}

.pp-banner-error {
  background: var(--pp-cycle-bg);
  color: var(--pp-fg);
  border-left: 3px solid var(--pp-danger);
}

.pp-canvas-viewport {
  position: relative;
  flex: 1 1 auto;
  min-height: 0;
  overflow: auto;
  padding: 16px;
  cursor: grab;
  background: var(--pp-surface-bg);
}

.pp-canvas-viewport.pp-dragging {
  cursor: grabbing;
  user-select: none;
}

.pp-canvas-viewport svg {
  display: block;
}

.pp-canvas-viewport svg [data-rule],
.pp-canvas-viewport svg [data-origin-id] {
  cursor: pointer;
}

.pp-canvas-viewport svg [data-rule]:hover rect,
.pp-canvas-viewport svg [data-origin-id]:hover rect {
  stroke: var(--pp-accent);
  stroke-width: 2;
}

.pp-canvas-viewport svg .pp-active-rule > text.pp-rr-rule-title {
  fill: var(--pp-accent);
  font-weight: 700;
}

.pp-canvas-viewport svg [data-rule].pp-active-rule rect {
  stroke: var(--pp-accent);
  stroke-width: 2.5;
}

table.pp-table {
  min-width: 100%;
  width: max-content;
  border-collapse: separate;
  border-spacing: 0;
  font-size: 12px;
}

table.pp-table caption {
  text-align: left;
  font-weight: 600;
  margin-bottom: 6px;
  color: var(--pp-muted-fg);
}

table.pp-table th,
table.pp-table td {
  text-align: left;
  padding: 6px 10px;
  border-bottom: 1px solid var(--pp-border);
  vertical-align: middle;
  white-space: nowrap;
}

table.pp-table th.pp-num,
table.pp-table td.pp-num {
  text-align: right;
  font-variant-numeric: tabular-nums;
  white-space: nowrap;
}

table.pp-table thead th {
  font-weight: 600;
  font-size: 11px;
  text-transform: uppercase;
  letter-spacing: 0.03em;
  color: var(--pp-muted-fg);
  background-color: var(--pp-surface-bg);
  background-image: linear-gradient(var(--pp-table-header-bg), var(--pp-table-header-bg));
  position: sticky;
  top: 0;
  z-index: 2;
  white-space: nowrap;
  border-bottom: 0;
  box-shadow: 0 -2px 0 0 var(--pp-surface-bg), inset 0 -1px 0 var(--pp-border);
}

table.pp-table thead th:has(> .pp-sort-btn) {
  padding: 0;
}

.pp-sort-btn {
  width: 100%;
  display: flex;
  align-items: center;
  justify-content: flex-start;
  gap: 5px;
  padding: 6px 10px;
  min-height: 28px;
  border: 0;
  border-radius: 0;
  background: transparent;
  color: inherit;
  font-weight: 600;
  font-size: 11px;
  text-transform: uppercase;
  letter-spacing: 0.03em;
  text-align: left;
}

th.pp-num > .pp-sort-btn {
  justify-content: flex-end;
}

.pp-sort-btn:hover:not(:disabled) {
  color: var(--pp-fg);
  background: color-mix(in srgb, var(--pp-fg) 6%, transparent);
}

.pp-sort-indicator {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  width: 10px;
  height: 10px;
  opacity: 0.35;
  flex: none;
}

.pp-sort-indicator::after {
  content: "⇅";
  font-size: 10px;
  line-height: 1;
}

th[aria-sort="ascending"] .pp-sort-btn,
th[aria-sort="descending"] .pp-sort-btn {
  color: var(--pp-fg);
}

th[aria-sort="ascending"] .pp-sort-indicator,
th[aria-sort="descending"] .pp-sort-indicator {
  opacity: 1;
  color: var(--pp-accent);
}

th[aria-sort="ascending"] .pp-sort-indicator::after {
  content: "▲";
  font-size: 8px;
}

th[aria-sort="descending"] .pp-sort-indicator::after {
  content: "▼";
  font-size: 8px;
}

table.pp-table tbody tr:hover td {
  background: color-mix(in srgb, var(--pp-fg) 4%, transparent);
}

.pp-mono {
  font-family: var(--pp-font-mono);
}

.pp-badge {
  display: inline-block;
  padding: 1px 6px;
  border-radius: 10px;
  font-size: 11px;
  font-weight: 600;
  border: 1px solid var(--pp-border);
  background: var(--pp-panel-bg);
}

.pp-badge-ok {
  border-color: var(--pp-success);
  color: var(--pp-success);
}

.pp-badge-warn {
  border-color: var(--pp-warning);
  color: var(--pp-warning);
}

.pp-badge-err {
  border-color: var(--pp-danger);
  color: var(--pp-danger);
}

.pp-link-btn {
  background: transparent;
  border: 0;
  padding: 1px 4px;
  min-height: 24px;
  color: var(--vscode-textLink-foreground, var(--pp-accent));
  text-decoration: none;
  cursor: pointer;
}

.pp-link-btn:hover,
.pp-link-btn:focus-visible {
  color: var(--vscode-textLink-activeForeground, var(--pp-accent));
  background: transparent;
  text-decoration: underline;
  text-underline-offset: 2px;
}

.pp-empty {
  color: var(--pp-muted-fg);
  padding: 16px;
  text-align: center;
}

.visually-hidden {
  position: absolute !important;
  clip-path: inset(50%) !important;
  overflow: hidden !important;
  width: 1px !important;
  height: 1px !important;
  margin: -1px !important;
  padding: 0 !important;
  border: 0 !important;
  white-space: nowrap !important;
}
`;

export function renderWebviewShell(options: {
  title: string;
  cspSource: string;
  nonce: string;
  scriptUri: string;
  extraCss?: string;
  bodyHtml: string;
}): string {
  const csp = buildWebviewCsp(options.cspSource, options.nonce);
  return `<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="UTF-8">
  <meta name="viewport" content="width=device-width, initial-scale=1.0">
  <meta http-equiv="Content-Security-Policy" content="${csp}">
  <title>${escapeHtmlText(options.title)}</title>
  <style nonce="${options.nonce}">${SHARED_WEBVIEW_CSS}\n${options.extraCss ?? ''}</style>
</head>
<body>
${options.bodyHtml}
<script nonce="${options.nonce}" src="${options.scriptUri}"></script>
</body>
</html>`;
}

function escapeHtmlText(text: string): string {
  return text
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;');
}
