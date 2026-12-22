import type { DependencyGraphResult, SpanPayload } from '../types';
import {
  parseSafeSvgElement,
  resolveSvgClickAction,
  SvgCanvasController,
} from './canvasController';

interface VsCodeApi {
  postMessage(message: unknown): void;
  getState<T>(): T | undefined;
  setState<T>(state: T): void;
}

declare function acquireVsCodeApi(): VsCodeApi;

interface HostStateSnapshot {
  filePath: string;
  grammarName?: string;
  ruleName?: string;
  layout: 'layered' | 'stress' | 'tree' | 'radial';
  hops: 'all' | '1' | '2';
  pinned: boolean;
}

type HostMessage =
  | { type: 'loading'; state: HostStateSnapshot }
  | {
      type: 'data';
      state: HostStateSnapshot;
      dependency: DependencyGraphResult;
    }
  | { type: 'error'; state: HostStateSnapshot; message: string }
  | {
      type: 'highlightProduction';
      ruleName: string;
      state: HostStateSnapshot;
    };

const vscode = acquireVsCodeApi();

const headingEl = document.getElementById('dep-heading')!;
const errorEl = document.getElementById('dep-error')!;
const statusEl = document.getElementById('dep-status')!;
const selLayout = document.getElementById('sel-layout') as HTMLSelectElement;
const selHops = document.getElementById('sel-hops') as HTMLSelectElement;
const btnPin = document.getElementById('btn-pin') as HTMLButtonElement;
const btnExportSvg = document.getElementById(
  'btn-export-svg',
) as HTMLButtonElement;
const btnExportDot = document.getElementById(
  'btn-export-dot',
) as HTMLButtonElement;
const btnExportMmd = document.getElementById(
  'btn-export-mmd',
) as HTMLButtonElement;
const btnZoomReset = document.getElementById(
  'btn-zoom-reset',
) as HTMLButtonElement;
const canvasDependencies = document.getElementById('canvas-dependencies')!;

let currentOriginSpans: Record<string, SpanPayload> = {};
let suppressControlEvents = false;
let isPinned = false;

const updateZoomLabel = (scale: number): void => {
  btnZoomReset.textContent = `${Math.round(scale * 100)}%`;
};

const dependencyCanvas = new SvgCanvasController(
  canvasDependencies,
  updateZoomLabel,
);

selLayout.addEventListener('change', () => {
  if (suppressControlEvents) return;
  vscode.postMessage({ type: 'setOptions', layout: selLayout.value });
});

selHops.addEventListener('change', () => {
  if (suppressControlEvents) return;
  vscode.postMessage({ type: 'setOptions', hops: selHops.value });
});

btnPin.addEventListener('click', () => {
  isPinned = !isPinned;
  updatePinUi(isPinned);
  vscode.postMessage({ type: 'setPinned', pinned: isPinned });
});

btnExportSvg.addEventListener('click', () => {
  vscode.postMessage({ type: 'export', format: 'svg' });
});

btnExportDot.addEventListener('click', () => {
  vscode.postMessage({ type: 'export', format: 'dot' });
});

btnExportMmd.addEventListener('click', () => {
  vscode.postMessage({ type: 'export', format: 'mermaid' });
});

btnZoomReset.addEventListener('click', () => {
  dependencyCanvas.reset100();
});

canvasDependencies.addEventListener('click', (e) => {
  const target = e.target as Element | null;
  if (!target) return;

  const originNode = target.closest('[data-origin-id]');
  const ruleNode = target.closest('[data-rule]');
  const action = resolveSvgClickAction({
    originId: originNode?.getAttribute('data-origin-id'),
    originElementRule: originNode?.getAttribute('data-rule'),
    ancestorRule: ruleNode?.getAttribute('data-rule'),
    originSpans: currentOriginSpans,
  });

  if (!action) return;
  if (action.kind === 'jumpToRule') {
    vscode.postMessage({
      type: 'jumpToProduction',
      ruleName: action.ruleName,
      fallbackSpan: action.fallbackSpan,
    });
  } else {
    vscode.postMessage({
      type: 'jumpToSpan',
      span: action.span,
    });
  }
});

function updatePinUi(pinned: boolean): void {
  btnPin.setAttribute('aria-pressed', String(pinned));
  btnPin.textContent = pinned ? 'Pinned' : 'Pin';
  btnPin.title = pinned
    ? 'Pinned to current selection (click to follow editor selection again)'
    : 'Pin to current selection (stop following editor selection)';
}

function syncHeaderState(state: HostStateSnapshot): void {
  suppressControlEvents = true;
  try {
    isPinned = state.pinned;
    updatePinUi(isPinned);
    selLayout.value = state.layout;
    selHops.value = state.hops;

    const titleTarget = state.grammarName
      ? state.ruleName && state.hops !== 'all'
        ? `${state.grammarName}.${state.ruleName}()`
        : state.grammarName
      : '';
    headingEl.textContent = titleTarget
      ? `Dependencies — ${titleTarget}`
      : 'Dependencies';
  } finally {
    suppressControlEvents = false;
  }
}

function highlightActiveProductionNode(ruleName: string): void {
  const prev = canvasDependencies.querySelectorAll('.pp-active-rule');
  for (const el of Array.from(prev)) {
    el.classList.remove('pp-active-rule');
  }
  const nodes = canvasDependencies.querySelectorAll<SVGGElement>('[data-rule]');
  for (const node of Array.from(nodes)) {
    if (node.getAttribute('data-rule') === ruleName) {
      node.classList.add('pp-active-rule');
      break;
    }
  }
}

window.addEventListener('message', (event: MessageEvent<HostMessage>) => {
  const msg = event.data;
  if (!msg || typeof msg !== 'object') return;

  if (msg.type === 'loading') {
    errorEl.hidden = true;
    syncHeaderState(msg.state);
    statusEl.textContent = 'Rendering...';
    return;
  }

  if (msg.type === 'error') {
    syncHeaderState(msg.state);
    errorEl.textContent = msg.message;
    errorEl.hidden = false;
    statusEl.textContent = 'Error';
    return;
  }

  if (msg.type === 'highlightProduction') {
    syncHeaderState(msg.state);
    highlightActiveProductionNode(msg.ruleName);
    return;
  }

  if (msg.type === 'data') {
    errorEl.hidden = true;
    syncHeaderState(msg.state);
    currentOriginSpans = msg.dependency.originSpans ?? {};
    const svg = msg.dependency.svg
      ? parseSafeSvgElement(msg.dependency.svg)
      : null;
    // Default zoom is 100% (no auto-fit).
    dependencyCanvas.setSvg(svg, { fit: false });
    if (msg.state.ruleName) {
      highlightActiveProductionNode(msg.state.ruleName);
    }
    const sccCount = msg.dependency.stronglyConnectedComponents.length;
    statusEl.textContent = `${msg.dependency.nodeCount} production${msg.dependency.nodeCount === 1 ? '' : 's'} · ${msg.dependency.edgeCount} edge${msg.dependency.edgeCount === 1 ? '' : 's'} · ${sccCount} cycle SCC${sccCount === 1 ? '' : 's'}`;
  }
});

vscode.postMessage({ type: 'ready' });
