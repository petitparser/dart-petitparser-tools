import type { RailroadSvgResult, SpanPayload } from '../types';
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
  parserName?: string;
  allRules: boolean;
  pinned: boolean;
}

type HostMessage =
  | { type: 'loading'; state: HostStateSnapshot }
  | { type: 'data'; state: HostStateSnapshot; railroad: RailroadSvgResult }
  | { type: 'error'; state: HostStateSnapshot; message: string }
  | {
      type: 'highlightParser';
      ruleName: string;
      state: HostStateSnapshot;
    }
  | { type: 'resetZoom' };

const vscode = acquireVsCodeApi();

const errorEl = document.getElementById('rr-error')!;
const canvasRailroad = document.getElementById('canvas-railroad')!;

let currentOriginSpans: Record<string, SpanPayload> = {};

const railroadCanvas = new SvgCanvasController(canvasRailroad);

window.addEventListener('keydown', (ev: KeyboardEvent) => {
  if ((ev.ctrlKey || ev.metaKey) && ev.key === '0') {
    ev.preventDefault();
    railroadCanvas.reset100();
  }
});

canvasRailroad.addEventListener('click', (e) => {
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

function highlightActiveParserInAllSvg(ruleName: string): void {
  const prev = canvasRailroad.querySelectorAll('.pp-active-rule');
  for (const el of Array.from(prev)) {
    el.classList.remove('pp-active-rule');
  }
  const sections = canvasRailroad.querySelectorAll<SVGGElement>(
    'g.pp-rr-rule-section',
  );
  for (const section of Array.from(sections)) {
    if (section.getAttribute('data-rule') === ruleName) {
      section.classList.add('pp-active-rule');
      scrollElementInCanvas(canvasRailroad, section, 'left-aligned');
      break;
    }
  }
}

window.addEventListener('message', (event: MessageEvent<HostMessage>) => {
  const msg = event.data;
  if (!msg || typeof msg !== 'object') return;

  if (msg.type === 'resetZoom') {
    railroadCanvas.reset100();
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
    highlightActiveParserInAllSvg(msg.ruleName);
    return;
  }

  if (msg.type === 'data') {
    errorEl.hidden = true;
    currentOriginSpans = msg.railroad.originSpans ?? {};
    const svg = parseSafeSvgElement(msg.railroad.svg);
    // Default zoom is 100% (no auto-fit).
    railroadCanvas.setSvg(svg, { fit: false });
    if (msg.state.allRules && msg.state.ruleName) {
      highlightActiveParserInAllSvg(msg.state.ruleName);
    } else {
      canvasRailroad.scrollLeft = 0;
    }
  }
});

vscode.postMessage({ type: 'ready' });
