import type { RailroadSvgResult, SpanPayload } from '../types';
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
  parserName?: string;
  allRules: boolean;
  pinned: boolean;
}

type HostMessage =
  | { type: 'loading'; state: HostStateSnapshot }
  | { type: 'data'; state: HostStateSnapshot; railroad: RailroadSvgResult }
  | { type: 'error'; state: HostStateSnapshot; message: string }
  | {
      type: 'highlightProduction';
      ruleName: string;
      state: HostStateSnapshot;
    };

const vscode = acquireVsCodeApi();

const headingEl = document.getElementById('rr-heading')!;
const errorEl = document.getElementById('rr-error')!;
const statusEl = document.getElementById('rr-status')!;
const wrapAllProductions = document.getElementById('wrap-all-productions')!;
const chkAllProductions = document.getElementById(
  'chk-all-productions',
) as HTMLInputElement;
const btnPin = document.getElementById('btn-pin') as HTMLButtonElement;
const btnExportSvg = document.getElementById(
  'btn-export-svg',
) as HTMLButtonElement;
const btnZoomReset = document.getElementById(
  'btn-zoom-reset',
) as HTMLButtonElement;
const canvasRailroad = document.getElementById('canvas-railroad')!;

let currentOriginSpans: Record<string, SpanPayload> = {};
let suppressControlEvents = false;
let isPinned = false;

const updateZoomLabel = (scale: number): void => {
  btnZoomReset.textContent = `${Math.round(scale * 100)}%`;
};

const railroadCanvas = new SvgCanvasController(canvasRailroad, updateZoomLabel);

chkAllProductions.addEventListener('change', () => {
  if (suppressControlEvents) return;
  vscode.postMessage({
    type: 'setAllRules',
    allRules: chkAllProductions.checked,
  });
});

btnPin.addEventListener('click', () => {
  isPinned = !isPinned;
  updatePinUi(isPinned);
  vscode.postMessage({ type: 'setPinned', pinned: isPinned });
});

btnExportSvg.addEventListener('click', () => {
  vscode.postMessage({ type: 'exportSvg' });
});

btnZoomReset.addEventListener('click', () => {
  railroadCanvas.reset100();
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
    wrapAllProductions.hidden = Boolean(state.parserName);
    chkAllProductions.checked = state.allRules;

    const titleTarget =
      state.parserName ??
      (state.grammarName
        ? state.ruleName && !state.allRules
          ? `${state.grammarName}.${state.ruleName}()`
          : state.grammarName
        : '');
    headingEl.textContent = titleTarget
      ? `Railroad — ${titleTarget}`
      : 'Railroad';
  } finally {
    suppressControlEvents = false;
  }
}

function highlightActiveProductionInAllSvg(ruleName: string): void {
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
      section.scrollIntoView({ behavior: 'smooth', block: 'center' });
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
    highlightActiveProductionInAllSvg(msg.ruleName);
    statusEl.textContent = `Production ${msg.ruleName}()`;
    return;
  }

  if (msg.type === 'data') {
    errorEl.hidden = true;
    syncHeaderState(msg.state);
    currentOriginSpans = msg.railroad.originSpans ?? {};
    const svg = parseSafeSvgElement(msg.railroad.svg);
    // Default zoom is 100% (no auto-fit).
    railroadCanvas.setSvg(svg, { fit: false });
    if (msg.state.allRules && msg.state.ruleName) {
      highlightActiveProductionInAllSvg(msg.state.ruleName);
    }
    statusEl.textContent = `${Math.round(msg.railroad.width)}×${Math.round(msg.railroad.height)}`;
  }
});

vscode.postMessage({ type: 'ready' });
