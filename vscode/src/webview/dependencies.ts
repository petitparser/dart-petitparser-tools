import type { DependencyGraphResult, SpanPayload } from '../types';
import {
  parseSafeSvgElement,
  resolveSvgClickAction,
  scrollElementInCanvas,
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
      type: 'highlightParser';
      ruleName: string;
      state: HostStateSnapshot;
    }
  | { type: 'resetZoom' };

const vscode = acquireVsCodeApi();

const errorEl = document.getElementById('dep-error')!;
const canvasDependencies = document.getElementById('canvas-dependencies')!;

let currentOriginSpans: Record<string, SpanPayload> = {};

const dependencyCanvas = new SvgCanvasController(canvasDependencies);

window.addEventListener('keydown', (ev: KeyboardEvent) => {
  if ((ev.ctrlKey || ev.metaKey) && ev.key === '0') {
    ev.preventDefault();
    dependencyCanvas.reset100();
  }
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
      type: 'jumpToParser',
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

function highlightActiveParserNode(ruleName: string): void {
  const prev = canvasDependencies.querySelectorAll('.pp-active-rule');
  for (const el of Array.from(prev)) {
    el.classList.remove('pp-active-rule');
  }
  const nodes = canvasDependencies.querySelectorAll<SVGGElement>('[data-rule]');
  for (const node of Array.from(nodes)) {
    if (node.getAttribute('data-rule') === ruleName) {
      node.classList.add('pp-active-rule');
      scrollElementInCanvas(canvasDependencies, node, 'if-needed');
      break;
    }
  }
}

window.addEventListener('message', (event: MessageEvent<HostMessage>) => {
  const msg = event.data;
  if (!msg || typeof msg !== 'object') return;

  if (msg.type === 'resetZoom') {
    dependencyCanvas.reset100();
    return;
  }

  if (msg.type === 'loading') {
    errorEl.hidden = true;
    return;
  }

  if (msg.type === 'error') {
    errorEl.textContent = msg.message;
    errorEl.hidden = false;
    return;
  }

  if (msg.type === 'highlightParser') {
    highlightActiveParserNode(msg.ruleName);
    return;
  }

  if (msg.type === 'data') {
    errorEl.hidden = true;
    currentOriginSpans = msg.dependency.originSpans ?? {};
    const svg = msg.dependency.svg
      ? parseSafeSvgElement(msg.dependency.svg)
      : null;
    // Default zoom is 100% (no auto-fit).
    dependencyCanvas.setSvg(svg, { fit: false });
    if (msg.state.ruleName) {
      highlightActiveParserNode(msg.state.ruleName);
    }
  }
});

vscode.postMessage({ type: 'ready' });
