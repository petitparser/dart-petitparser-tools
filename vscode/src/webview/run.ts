import type { RunExample } from '../runExamples';
import type {
  InspectGrammarResult,
  LiveReflectionPayload,
  RunDebugStepPayload,
  RunMode,
  RunResult,
  RunStaticLimitationPayload,
  RunTraceNodePayload,
  RunValueTreeNode,
  SpanPayload,
} from '../types';
import { computeHeatmapLevel, parseSafeSvgElement } from './canvasController';
import {
  buildDisambiguatedFileLabels,
  formatCompactInputRange,
  formatInputPosition,
  formatMicros,
  formatParserStack,
  formatSourceLocation,
} from './runFormat';
import {
  buildSortableTableHead,
  TableSortState,
  wireSortableTable,
} from './sortableTable';
import { wireAccessibleTabs } from './tabs';
import {
  buildSynchronizedInputSegments,
  clientXToProgressSvgX,
  findAdjacentOutcomeStepIndex,
  findBoundaryOutcomeStepIndex,
  findFarthestFailureStepIndex,
  findNearestStepIndexForProgressStep,
  findStepIndexForBacktrack,
  findStepIndexForDiagnose,
  findStepIndexForProduction,
  findStepIndexForTraceId,
  findWorstBacktrackCliff,
  getDebugStepLabel,
  mapProgressXToStep,
  offsetToLineColumn,
  reconstructDebugCallStack,
} from './timeTravel';

interface VsCodeApi {
  postMessage(message: unknown): void;
  getState<T>(): T | undefined;
  setState<T>(state: T): void;
}

declare function acquireVsCodeApi(): VsCodeApi;

type RunTab =
  | 'result'
  | 'debug'
  | 'trace'
  | 'diagnose'
  | 'profile'
  | 'backtrack';

type ResultViewMode = 'text' | 'tree';
type StatusIconKind = 'ok' | 'fail' | 'warn' | 'enter';

const VALID_RUN_TABS = new Set<RunTab>([
  'result',
  'debug',
  'trace',
  'diagnose',
  'profile',
  'backtrack',
]);

const STATIC_MODE_BASE_TOOLTIP =
  'Simulate the parser statically without running project Dart code (fast and safe; skips .map()/.where() actions and dynamic / custom parsers)';
const LIVE_MODE_BASE_TOOLTIP =
  "Compile and execute your project's real Dart parser, including .map()/.where() actions and dynamic / custom parsers (requires a trusted workspace)";

function normalizePersistedTab(value: unknown): RunTab {
  if (value === 'progress') return 'debug';
  if (typeof value === 'string' && VALID_RUN_TABS.has(value as RunTab)) {
    return value as RunTab;
  }
  return 'result';
}

function normalizeResultView(value: unknown): ResultViewMode {
  return value === 'text' ? 'text' : 'tree';
}

interface PersistedRunState {
  tab: RunTab;
  resultView: ResultViewMode;
}

interface HostTargetState {
  filePath: string;
  grammarName?: string;
  ruleName?: string;
  parserName?: string;
  mode: RunMode;
  labeledOnly: boolean;
  pinned?: boolean;
  input: string;
  examples?: RunExample[];
}

interface ModeNoticePayload {
  kind: 'untrusted' | 'opt_in' | 'ineligible' | 'dirty' | 'static_limited';
  reasonKind?: string;
  message: string;
  limitations?: readonly RunStaticLimitationPayload[];
  canConfigureFactory?: boolean;
  canManageTrust?: boolean;
  canSaveFile?: boolean;
  canSwitchToLive?: boolean;
}

type HostMessage =
  | {
      type: 'targets';
      state: HostTargetState;
      inspect: InspectGrammarResult;
    }
  | { type: 'running'; mode?: RunMode }
  | {
      type: 'modeNotice';
      mode: RunMode;
      labeledOnly?: boolean;
      notice: ModeNoticePayload | null;
    }
  | {
      type: 'dirtyNotice';
      hasUnsavedChanges: boolean;
      unsavedFiles: string[];
    }
  | {
      type: 'result';
      state: HostTargetState;
      inspect?: InspectGrammarResult | null;
      result: RunResult;
    }
  | { type: 'examples'; examples: RunExample[] }
  | { type: 'error'; message: string };

const SVG_NS = 'http://www.w3.org/2000/svg';

const vscode = acquireVsCodeApi();
const rawPersisted = vscode.getState<Partial<PersistedRunState> | null>();
const persisted: PersistedRunState = {
  tab: normalizePersistedTab(rawPersisted?.tab),
  resultView: normalizeResultView(rawPersisted?.resultView),
};

const btnModeStatic = document.getElementById(
  'run-mode-static',
) as HTMLButtonElement;
const btnModeLive = document.getElementById(
  'run-mode-live',
) as HTMLButtonElement;
const modeBadgeEl = document.getElementById('run-mode-badge')!;
const btnLabeledOnly = document.getElementById(
  'run-labeled-only',
) as HTMLButtonElement;
const btnRun = document.getElementById('run-execute') as HTMLButtonElement;
const btnDebugDart = document.getElementById(
  'run-debug-dart',
) as HTMLButtonElement;
const selExamples = document.getElementById(
  'run-examples',
) as HTMLSelectElement;
const btnSaveExample = document.getElementById(
  'run-save-example',
) as HTMLButtonElement;
const btnRemoveExample = document.getElementById(
  'run-remove-example',
) as HTMLButtonElement;
const btnClear = document.getElementById('run-clear') as HTMLButtonElement;
const inputEl = document.getElementById('run-input') as HTMLTextAreaElement;
const inputBackdropEl = document.getElementById('run-input-backdrop')!;
const inputMetaEl = document.getElementById('run-input-meta')!;
const statusIconEl = document.getElementById('run-status-icon')!;
const statusMetaEl = document.getElementById('run-status-meta')!;

const liveNoticeEl = document.getElementById('run-live-notice')!;
const errorEl = document.getElementById('run-error')!;
const tableStatusEl = document.getElementById('run-table-status')!;

const countDiagnoseEl = document.getElementById('run-count-diagnose')!;
const countBacktrackEl = document.getElementById('run-count-backtrack')!;

// Trace toolbar elements
const traceToolbarEl = document.getElementById('run-trace-toolbar')!;
const traceFilterEl = document.getElementById(
  'run-trace-filter',
) as HTMLInputElement;
const btnTraceExpand = document.getElementById(
  'run-trace-expand',
) as HTMLButtonElement;
const btnTraceCollapse = document.getElementById(
  'run-trace-collapse',
) as HTMLButtonElement;
const traceCountEl = document.getElementById('run-trace-count')!;

// Debug tab elements (Flat: Controls Top, Status Icon + Stack Directly Below)
const dbgEmptyEl = document.getElementById('run-dbg-empty')!;
const dbgControlsEl = document.getElementById('run-dbg-controls')!;
const dbgBodyEl = document.getElementById('run-dbg-body')!;
const btnDbgFirst = document.getElementById(
  'run-dbg-first',
) as HTMLButtonElement;
const btnDbgPrev = document.getElementById('run-dbg-prev') as HTMLButtonElement;
const btnDbgNext = document.getElementById('run-dbg-next') as HTMLButtonElement;
const btnDbgLast = document.getElementById('run-dbg-last') as HTMLButtonElement;
const btnDbgFirstOk = document.getElementById(
  'run-dbg-first-ok',
) as HTMLButtonElement;
const btnDbgPrevOk = document.getElementById(
  'run-dbg-prev-ok',
) as HTMLButtonElement;
const btnDbgNextOk = document.getElementById(
  'run-dbg-next-ok',
) as HTMLButtonElement;
const btnDbgLastOk = document.getElementById(
  'run-dbg-last-ok',
) as HTMLButtonElement;
const btnDbgFirstFail = document.getElementById(
  'run-dbg-first-fail',
) as HTMLButtonElement;
const btnDbgPrevFail = document.getElementById(
  'run-dbg-prev-fail',
) as HTMLButtonElement;
const btnDbgNextFail = document.getElementById(
  'run-dbg-next-fail',
) as HTMLButtonElement;
const btnDbgLastFail = document.getElementById(
  'run-dbg-last-fail',
) as HTMLButtonElement;
const btnDbgFarthestFail = document.getElementById(
  'run-dbg-farthest-fail',
) as HTMLButtonElement;
const btnDbgWorstCliff = document.getElementById(
  'run-dbg-worst-cliff',
) as HTMLButtonElement;
const sliderDbg = document.getElementById('run-dbg-slider') as HTMLInputElement;
const dbgCounterEl = document.getElementById('run-dbg-counter')!;
const dbgMetaEl = document.getElementById('run-dbg-meta')!;
const dbgStackEl = document.getElementById('run-dbg-stack')!;
const dbgScrollEl = document.getElementById('run-dbg-scroll')!;
const dbgProgressEl = document.getElementById('run-dbg-progress')!;
const dbgLegendEl = document.getElementById('run-dbg-legend')!;
const dbgProgressWrapEl = document.getElementById('run-dbg-progress-wrap')!;

const contentEls: Record<RunTab, HTMLElement> = {
  result: document.getElementById('run-content-result')!,
  debug: document.getElementById('run-content-debug')!,
  trace: document.getElementById('run-content-trace')!,
  diagnose: document.getElementById('run-content-diagnose')!,
  profile: document.getElementById('run-content-profile')!,
  backtrack: document.getElementById('run-content-backtrack')!,
};

let activeTab: RunTab = persisted.tab;
let resultViewMode: ResultViewMode = persisted.resultView;
let activeMode: RunMode = 'static';
let labeledOnly = true;
let examples: RunExample[] = [];
let activeTargetIdentity = '';
let latestResult: RunResult | null = null;
let latestInspect: InspectGrammarResult | null = null;
let latestInput = '';
let latestResultInput: string | null = null;
let currentFileLabels: Map<string, string> = new Map();
const tableSortState = new Map<string, TableSortState>();
let activeDebugStepIndex: number | null = null;
let suppressAutoSelectDebugStep = false;
let activeTraceRowEl: HTMLElement | null = null;
let activeTraceItemEl: HTMLLIElement | null = null;
let traceFilterQuery = '';
const traceRowById = new Map<
  number,
  { item: HTMLLIElement; row: HTMLDivElement; expandAncestors: () => void }
>();
const traceExpandControllers: Array<(expanded: boolean) => void> = [];
let progressSvgEl: SVGSVGElement | null = null;
let progressCursorLine: SVGLineElement | null = null;
let progressCursorDot: SVGEllipseElement | null = null;
let debounceTimer: number | undefined;

// Dirty-flag lazy rendering: only render the active tab on updates!
const dirtyTabs = new Set<RunTab>([
  'result',
  'debug',
  'trace',
  'diagnose',
  'profile',
  'backtrack',
]);

const tabsController = wireAccessibleTabs<RunTab>({
  tablist: document.getElementById('run-tablist')!,
  tabs: [
    document.getElementById('run-tab-result') as HTMLButtonElement,
    document.getElementById('run-tab-debug') as HTMLButtonElement,
    document.getElementById('run-tab-trace') as HTMLButtonElement,
    document.getElementById('run-tab-diagnose') as HTMLButtonElement,
    document.getElementById('run-tab-profile') as HTMLButtonElement,
    document.getElementById('run-tab-backtrack') as HTMLButtonElement,
  ],
  panels: new Map<RunTab, HTMLElement>([
    ['result', document.getElementById('run-panel-result')!],
    ['debug', document.getElementById('run-panel-debug')!],
    ['trace', document.getElementById('run-panel-trace')!],
    ['diagnose', document.getElementById('run-panel-diagnose')!],
    ['profile', document.getElementById('run-panel-profile')!],
    ['backtrack', document.getElementById('run-panel-backtrack')!],
  ]),
  initialTab: activeTab,
  onSelect: (tab) => {
    activeTab = tab;
    saveState();
    renderActiveTabIfDirty();
    if (tab === 'trace') {
      syncActiveTraceHighlight({ scrollIntoView: true });
    }
    if (
      tab === 'debug' &&
      !suppressAutoSelectDebugStep &&
      latestResult &&
      (latestResult.debugSteps?.length ?? 0) > 0 &&
      activeDebugStepIndex === null
    ) {
      setActiveDebugStep(0, { scrollTrace: false });
    }
    suppressAutoSelectDebugStep = false;
    renderInputBackdrop();
  },
});

function saveState(): void {
  vscode.setState<PersistedRunState>({
    tab: activeTab,
    resultView: resultViewMode,
  });
}

function syncBackdropScroll(): void {
  inputBackdropEl.scrollTop = inputEl.scrollTop;
  inputBackdropEl.scrollLeft = inputEl.scrollLeft;
}

inputEl.addEventListener('scroll', syncBackdropScroll);
if (typeof ResizeObserver !== 'undefined') {
  const ro = new ResizeObserver(() => syncBackdropScroll());
  ro.observe(inputEl);
}

function normalizeLineEndings(value: string): string {
  return value.replace(/\r\n/g, '\n');
}

/**
 * Renders synchronized highlights directly inside the shared Run input box
 * backdrop depending on the active tab:
 * - Result: matched (green) / trailing (yellow) / failure position (red)
 * - Debug: active step matched/failed/active range + zero-width cursor caret
 * - Backtrack: redundant-visit heatmap (pp-heat-1..4)
 * - Other tabs (or while editing): clean (no stale overlay)
 */
function renderInputBackdrop(): void {
  inputBackdropEl.replaceChildren();
  const r = latestResult;
  const text = inputEl.value;
  if (
    !r ||
    latestResultInput === null ||
    normalizeLineEndings(text) !== latestResultInput ||
    (r.fatalErrors?.length ?? 0) > 0
  ) {
    return;
  }

  const appendTrailingGuard = (): void => {
    if (text.endsWith('\n')) {
      inputBackdropEl.appendChild(document.createTextNode('\u200b'));
    }
    syncBackdropScroll();
  };

  if (activeTab === 'result') {
    if (text.length === 0) {
      if (!r.isSuccess) {
        const eof = document.createElement('span');
        eof.className = 'pp-hl-fail-eof';
        inputBackdropEl.appendChild(eof);
      }
      syncBackdropScroll();
      return;
    }

    if (r.isSuccess) {
      const matchedEnd = Math.max(0, Math.min(r.matchedPosition, text.length));
      if (matchedEnd > 0) {
        const matched = document.createElement('span');
        matched.className = 'pp-hl-matched';
        matched.textContent = text.slice(0, matchedEnd);
        inputBackdropEl.appendChild(matched);
      }
      if (matchedEnd < text.length) {
        const trailing = document.createElement('span');
        trailing.className = 'pp-hl-trailing';
        trailing.textContent = text.slice(matchedEnd);
        inputBackdropEl.appendChild(trailing);
      }
    } else {
      const pos = Math.min(text.length, Math.max(0, r.failurePosition ?? 0));
      if (pos > 0) {
        inputBackdropEl.appendChild(document.createTextNode(text.slice(0, pos)));
      }
      if (pos < text.length) {
        const ch = text[pos];
        if (ch === '\n' || ch === '\r') {
          // A newline has zero inline box width; place a visible zero-width
          // failure marker right before it without shifting text alignment.
          const marker = document.createElement('span');
          marker.className = 'pp-hl-fail-eof';
          inputBackdropEl.appendChild(marker);
          inputBackdropEl.appendChild(document.createTextNode(text.slice(pos)));
        } else {
          const failChar = document.createElement('span');
          failChar.className = 'pp-hl-fail';
          failChar.textContent = ch;
          inputBackdropEl.appendChild(failChar);
          if (pos + 1 < text.length) {
            inputBackdropEl.appendChild(
              document.createTextNode(text.slice(pos + 1)),
            );
          }
        }
      } else {
        const eof = document.createElement('span');
        eof.className = 'pp-hl-fail-eof';
        inputBackdropEl.appendChild(eof);
      }
    }
    appendTrailingGuard();
    return;
  }

  if (activeTab === 'debug') {
    const steps = r.debugSteps ?? [];
    if (activeDebugStepIndex === null || !steps[activeDebugStepIndex]) {
      return;
    }
    const step = steps[activeDebugStepIndex];
    const synced = buildSynchronizedInputSegments(text, [], step);
    if (text.length === 0) {
      const caret = document.createElement('span');
      caret.className = 'pp-input-caret';
      inputBackdropEl.appendChild(caret);
      syncBackdropScroll();
      return;
    }
    for (const seg of synced.segments) {
      if (seg.cursorBefore) {
        const caret = document.createElement('span');
        caret.className = 'pp-input-caret';
        inputBackdropEl.appendChild(caret);
      }
      if (seg.rangeKind === 'none') {
        inputBackdropEl.appendChild(document.createTextNode(seg.text));
      } else if (
        seg.rangeKind === 'failed' &&
        (seg.text === '\n' || seg.text === '\r')
      ) {
        const marker = document.createElement('span');
        marker.className = 'pp-hl-fail-eof';
        inputBackdropEl.appendChild(marker);
        inputBackdropEl.appendChild(document.createTextNode(seg.text));
      } else {
        const spanEl = document.createElement('span');
        spanEl.className =
          seg.rangeKind === 'matched'
            ? 'pp-hl-matched'
            : seg.rangeKind === 'failed'
              ? 'pp-hl-fail'
              : 'pp-hl-active';
        spanEl.textContent = seg.text;
        inputBackdropEl.appendChild(spanEl);
      }
    }
    if (synced.cursorAtEnd) {
      const caret = document.createElement('span');
      caret.className = 'pp-input-caret';
      inputBackdropEl.appendChild(caret);
    }
    appendTrailingGuard();
    return;
  }

  if (activeTab === 'backtrack') {
    const heatmap = r.heatmap ?? [];
    if (text.length === 0 || heatmap.length === 0) {
      return;
    }
    let cursor = 0;
    for (const seg of heatmap) {
      const start = Math.max(cursor, Math.min(seg.start, text.length));
      const end = Math.max(start, Math.min(seg.end, text.length));
      if (start > cursor) {
        inputBackdropEl.appendChild(
          document.createTextNode(text.slice(cursor, start)),
        );
      }
      if (end > start) {
        const span = document.createElement('span');
        span.className = `pp-heat-${computeHeatmapLevel(seg.intensity)}`;
        span.textContent = text.slice(start, end);
        inputBackdropEl.appendChild(span);
      }
      cursor = end;
    }
    if (cursor < text.length) {
      inputBackdropEl.appendChild(document.createTextNode(text.slice(cursor)));
    }
    appendTrailingGuard();
  }
}

function updateInputMeta(): void {
  const text = inputEl.value;
  const chars = text.length;
  const lines = text.length === 0 ? 0 : text.split(/\r\n|\r|\n/).length;
  inputMetaEl.textContent =
    lines > 1
      ? `${chars.toLocaleString()} chars · ${lines} lines`
      : `${chars.toLocaleString()} ${chars === 1 ? 'char' : 'chars'}`;
  const matchedIndex =
    text.length > 0 ? examples.findIndex((e) => e.input === text) : -1;
  const isSaved = matchedIndex !== -1;
  btnClear.disabled = chars === 0;
  btnSaveExample.disabled = chars === 0 || isSaved;
  btnSaveExample.title = isSaved
    ? 'Current input is already saved as an example for this parser'
    : 'Save current input as an example for this parser';
  btnRemoveExample.disabled = !isSaved;
  btnRemoveExample.title = isSaved
    ? 'Remove this saved example from this parser'
    : 'Load or enter a saved example to remove it';
  selExamples.value = isSaved ? String(matchedIndex) : '';
  selExamples.title = isSaved
    ? `Example "${examples[matchedIndex].label}" — select another saved example for this parser`
    : 'Load a saved example input for this parser';
}

function updateLabeledOnlyUi(enabled: boolean, visible?: boolean): void {
  labeledOnly = enabled;
  btnLabeledOnly.setAttribute('aria-checked', String(enabled));
  if (visible !== undefined) {
    btnLabeledOnly.hidden = !visible;
  }
}

function renderExampleOptions(): void {
  selExamples.replaceChildren();
  const placeholder = document.createElement('option');
  placeholder.value = '';
  placeholder.textContent =
    examples.length > 0 ? `Examples (${examples.length})` : 'Examples...';
  selExamples.appendChild(placeholder);
  selExamples.disabled = examples.length === 0;

  examples.forEach((item, index) => {
    const opt = document.createElement('option');
    opt.value = String(index);
    const label = item.label.trim();
    opt.textContent = label.length > 32 ? `${label.slice(0, 31)}…` : label;
    selExamples.appendChild(opt);
  });

  const matchedIndex =
    inputEl.value.length > 0
      ? examples.findIndex((e) => e.input === inputEl.value)
      : -1;
  selExamples.value = matchedIndex !== -1 ? String(matchedIndex) : '';
}

function postRun(): void {
  const input = inputEl.value;
  latestInput = input;
  updateInputMeta();
  vscode.postMessage({
    type: 'run',
    input,
    labeledOnly,
  });
}

function updateModeUi(
  mode: RunMode,
  options: {
    warmReused?: boolean;
    hasOpaque?: boolean;
    skippedActionKinds?: readonly string[];
  } = {},
): void {
  activeMode = mode;
  btnModeStatic.setAttribute('aria-checked', String(mode === 'static'));
  btnModeLive.setAttribute('aria-checked', String(mode === 'live'));

  const staticNotes: string[] = [];
  if (options.hasOpaque) {
    staticNotes.push(
      'Current target contains dynamic / custom parser(s) that cannot execute statically.',
    );
  }
  if (options.skippedActionKinds && options.skippedActionKinds.length > 0) {
    staticNotes.push(
      `Skipped runtime actions: ${options.skippedActionKinds.join(', ')}.`,
    );
  }
  btnModeStatic.title =
    staticNotes.length > 0
      ? `${STATIC_MODE_BASE_TOOLTIP}\n\n${staticNotes.join(' ')}`
      : STATIC_MODE_BASE_TOOLTIP;
  btnModeLive.title = LIVE_MODE_BASE_TOOLTIP;

  if (mode === 'live' && options.warmReused !== undefined) {
    modeBadgeEl.className = options.warmReused
      ? 'pp-badge pp-badge-ok'
      : 'pp-badge';
    modeBadgeEl.textContent = options.warmReused ? 'warm' : 'cold';
    modeBadgeEl.title = options.warmReused
      ? 'Warm Live runner: reused the already-compiled background Dart process for fast re-runs (restarts automatically when Dart files change).'
      : 'Cold Live runner: compiled and started a fresh background Dart process for this run; subsequent runs reuse it while Dart files stay unchanged.';
    modeBadgeEl.hidden = false;
  } else {
    modeBadgeEl.hidden = true;
  }
}

function buildStaticLimitationNotice(
  hasOpaque: boolean,
  skippedActionKinds: readonly string[],
  staticLimitations?: readonly RunStaticLimitationPayload[],
): ModeNoticePayload | null {
  const byKind = new Map<string, RunStaticLimitationPayload>();
  for (const lim of staticLimitations ?? []) {
    if (!byKind.has(lim.kind)) {
      byKind.set(lim.kind, lim);
    }
  }
  if ((hasOpaque || skippedActionKinds.includes('opaque')) && !byKind.has('custom')) {
    byKind.set('custom', { kind: 'custom', label: 'custom', count: 1 });
  }
  if (skippedActionKinds.includes('.where') && !byKind.has('.where')) {
    byKind.set('.where', { kind: '.where', label: '.where()', count: 1 });
  }
  if (skippedActionKinds.includes('.callCC') && !byKind.has('.callCC')) {
    byKind.set('.callCC', { kind: '.callCC', label: '.callCC()', count: 1 });
  }

  const ordered = ['custom', '.where', '.callCC']
    .map((k) => byKind.get(k))
    .filter((x): x is RunStaticLimitationPayload => x !== undefined);
  if (ordered.length === 0) return null;

  return {
    kind: 'static_limited',
    message: 'Static mode may be inaccurate — switch to Live mode for full fidelity.',
    limitations: ordered,
    canSwitchToLive: true,
  };
}

function limitationNoun(lim: RunStaticLimitationPayload): string {
  if (lim.kind === 'custom') {
    return lim.count === 1
      ? 'dynamic / custom parser'
      : 'dynamic / custom parsers';
  }
  if (lim.kind === '.where') {
    return lim.count === 1 ? '.where() predicate' : '.where() predicates';
  }
  if (lim.kind === '.callCC') {
    return lim.count === 1 ? '.callCC() continuation' : '.callCC() continuations';
  }
  return lim.label;
}

function renderLiveNotice(notice: ModeNoticePayload | null): void {
  liveNoticeEl.replaceChildren();
  if (!notice) {
    liveNoticeEl.hidden = true;
    return;
  }
  const textSpan = document.createElement('span');
  if (notice.limitations && notice.limitations.length > 0) {
    textSpan.appendChild(
      document.createTextNode('Static mode may be inaccurate — this parser uses '),
    );
    const items = notice.limitations;
    items.forEach((lim, index) => {
      if (index > 0) {
        if (items.length === 2) {
          textSpan.appendChild(document.createTextNode(' and '));
        } else if (index === items.length - 1) {
          textSpan.appendChild(document.createTextNode(', and '));
        } else {
          textSpan.appendChild(document.createTextNode(', '));
        }
      }
      textSpan.appendChild(document.createTextNode(limitationNoun(lim)));
      if (lim.span) {
        const loc = formatSourceLocation(lim.span, currentFileLabels);
        textSpan.appendChild(document.createTextNode(' ('));
        const refBtn = document.createElement('button');
        refBtn.type = 'button';
        refBtn.className = 'pp-link-btn pp-mono';
        refBtn.textContent = loc.text;
        refBtn.title = `Reveal ${lim.label} in code editor (${loc.tooltip})`;
        refBtn.addEventListener('click', () => {
          vscode.postMessage({ type: 'jumpToSpan', span: lim.span });
        });
        textSpan.appendChild(refBtn);
        if (lim.count > 1) {
          textSpan.appendChild(document.createTextNode(`, +${lim.count - 1} more`));
        }
        textSpan.appendChild(document.createTextNode(')'));
      } else if (
        lim.kind === 'custom' &&
        lim.label &&
        lim.label !== 'custom' &&
        lim.label !== 'opaque'
      ) {
        textSpan.appendChild(document.createTextNode(` (${lim.label})`));
      }
    });
    textSpan.appendChild(
      document.createTextNode(', which cannot execute statically.'),
    );
  } else {
    textSpan.textContent = notice.message;
  }
  liveNoticeEl.appendChild(textSpan);

  const actions = document.createElement('span');
  actions.className = 'pp-banner-actions';

  if (notice.canManageTrust) {
    const trustBtn = document.createElement('button');
    trustBtn.type = 'button';
    trustBtn.textContent = 'Manage Workspace Trust';
    trustBtn.title = 'Open Workspace Trust settings to allow Live mode execution';
    trustBtn.addEventListener('click', () => {
      vscode.postMessage({ type: 'manageWorkspaceTrust' });
    });
    actions.appendChild(trustBtn);
  }
  if (notice.canConfigureFactory) {
    const factoryBtn = document.createElement('button');
    factoryBtn.type = 'button';
    factoryBtn.textContent = 'Configure Factory...';
    factoryBtn.title = 'Configure a Dart factory expression in settings for constructing this parser in Live mode';
    factoryBtn.addEventListener('click', () => {
      vscode.postMessage({ type: 'configureFactory' });
    });
    actions.appendChild(factoryBtn);
  }
  if (notice.canSaveFile || notice.kind === 'dirty') {
    const saveBtn = document.createElement('button');
    saveBtn.type = 'button';
    saveBtn.className = 'pp-primary';
    saveBtn.textContent = 'Save & Refresh';
    saveBtn.title = 'Save modified Dart files to disk and re-run in Live mode';
    saveBtn.addEventListener('click', () => {
      vscode.postMessage({ type: 'saveAndRefresh' });
    });
    actions.appendChild(saveBtn);
  }
  if (notice.canSwitchToLive) {
    const switchBtn = document.createElement('button');
    switchBtn.type = 'button';
    switchBtn.className = 'pp-primary';
    switchBtn.textContent = 'Switch to Live';
    switchBtn.title =
      "Switch to Live mode to compile and execute your project's real Dart parser";
    switchBtn.addEventListener('click', () => {
      window.clearTimeout(debounceTimer);
      vscode.postMessage({ type: 'setMode', mode: 'live' });
    });
    actions.appendChild(switchBtn);
  }
  if (actions.childElementCount > 0) {
    liveNoticeEl.appendChild(actions);
  }
  liveNoticeEl.hidden = false;
}

btnModeStatic.addEventListener('click', () => {
  if (activeMode === 'static') return;
  window.clearTimeout(debounceTimer);
  vscode.postMessage({ type: 'setMode', mode: 'static' });
});

btnModeLive.addEventListener('click', () => {
  if (activeMode === 'live') return;
  window.clearTimeout(debounceTimer);
  vscode.postMessage({ type: 'setMode', mode: 'live' });
});

const handleModeRadioKeydown = (ev: KeyboardEvent): void => {
  if (ev.key === 'ArrowRight' || ev.key === 'ArrowLeft') {
    ev.preventDefault();
    const targetMode: RunMode = activeMode === 'static' ? 'live' : 'static';
    window.clearTimeout(debounceTimer);
    (targetMode === 'live' ? btnModeLive : btnModeStatic).focus();
    vscode.postMessage({ type: 'setMode', mode: targetMode });
  }
};
btnModeStatic.addEventListener('keydown', handleModeRadioKeydown);
btnModeLive.addEventListener('keydown', handleModeRadioKeydown);

btnLabeledOnly.addEventListener('click', () => {
  updateLabeledOnlyUi(!labeledOnly);
  window.clearTimeout(debounceTimer);
  vscode.postMessage({ type: 'setLabeledOnly', labeledOnly });
});

inputEl.addEventListener('input', () => {
  updateInputMeta();
  renderInputBackdrop();
  window.clearTimeout(debounceTimer);
  debounceTimer = window.setTimeout(() => postRun(), 180);
});

inputEl.addEventListener('keydown', (ev: KeyboardEvent) => {
  if ((ev.ctrlKey || ev.metaKey) && ev.key === 'Enter') {
    ev.preventDefault();
    window.clearTimeout(debounceTimer);
    postRun();
  }
});

btnRun.addEventListener('click', () => {
  window.clearTimeout(debounceTimer);
  postRun();
});

btnDebugDart.addEventListener('click', () => {
  window.clearTimeout(debounceTimer);
  vscode.postMessage({ type: 'debugInDart', input: inputEl.value });
});

btnSaveExample.addEventListener('click', () => {
  const value = inputEl.value;
  if (value.length === 0 || examples.some((e) => e.input === value)) return;
  vscode.postMessage({ type: 'saveExample', input: value });
});

btnRemoveExample.addEventListener('click', () => {
  const value = inputEl.value;
  const matched = examples.find((e) => e.input === value);
  if (value.length === 0 || !matched) return;
  vscode.postMessage({
    type: 'removeExample',
    label: matched.label,
    input: matched.input,
  });
});

btnClear.addEventListener('click', () => {
  inputEl.value = '';
  updateInputMeta();
  renderInputBackdrop();
  postRun();
  inputEl.focus();
});

selExamples.addEventListener('change', () => {
  if (selExamples.value === '') return;
  const idx = Number.parseInt(selExamples.value, 10);
  if (Number.isInteger(idx) && examples[idx] !== undefined) {
    inputEl.value = examples[idx].input;
    updateInputMeta();
    renderInputBackdrop();
    postRun();
  }
});

traceFilterEl.addEventListener('input', () => {
  traceFilterQuery = traceFilterEl.value.trim().toLowerCase();
  if (latestResult && activeTab === 'trace') {
    renderTraceTab(latestResult);
  }
});

btnTraceExpand.addEventListener('click', () => {
  for (const setExpanded of traceExpandControllers) {
    setExpanded(true);
  }
});

btnTraceCollapse.addEventListener('click', () => {
  for (const setExpanded of traceExpandControllers) {
    setExpanded(false);
  }
});

function normalizeExamples(raw: unknown): RunExample[] {
  if (!Array.isArray(raw)) return [];
  const result: RunExample[] = [];
  for (const item of raw) {
    if (
      item &&
      typeof item === 'object' &&
      typeof (item as Record<string, unknown>).label === 'string' &&
      typeof (item as Record<string, unknown>).input === 'string'
    ) {
      result.push({
        label: (item as RunExample).label,
        input: (item as RunExample).input,
      });
    }
  }
  return result;
}

function syncHostState(state: HostTargetState): void {
  updateLabeledOnlyUi(
    state.labeledOnly,
    state.parserName ? false : undefined,
  );
  updateModeUi(state.mode ?? 'static');
  if (state.examples !== undefined) {
    examples = normalizeExamples(state.examples);
  }
  const targetIdentity = `${state.filePath}|${state.grammarName ?? ''}|${state.ruleName ?? ''}|${state.parserName ?? ''}`;
  const targetChanged = targetIdentity !== activeTargetIdentity;
  activeTargetIdentity = targetIdentity;
  if (
    inputEl.value !== state.input &&
    (targetChanged || document.activeElement !== inputEl)
  ) {
    inputEl.value = state.input;
    latestInput = state.input;
  }
  renderExampleOptions();
  updateInputMeta();
}

function updateTabCounts(r: RunResult): void {
  const diagCount = (r.diagnose ?? []).length;
  countDiagnoseEl.textContent = String(diagCount);
  countDiagnoseEl.hidden = diagCount === 0;

  const btCount = (r.backtrackHotspots ?? []).length;
  countBacktrackEl.textContent = String(btCount);
  countBacktrackEl.hidden = btCount === 0;
}

function setRunStatus(
  kind: StatusIconKind | null,
  tooltip: string,
  meta: string,
): void {
  statusIconEl.replaceChildren();
  if (kind) {
    const icon = createStatusIcon(kind);
    icon.title = tooltip;
    icon.setAttribute('aria-label', tooltip);
    statusIconEl.appendChild(icon);
    statusIconEl.hidden = false;
  } else {
    statusIconEl.hidden = true;
  }
  statusMetaEl.textContent = meta;
  statusMetaEl.title = tooltip;
}

function updateRunStatus(r: RunResult): void {
  const isLive = r.mode === 'live';
  const fatalErrors = r.fatalErrors ?? [];
  const skippedActionKinds = r.skippedActionKinds ?? [];

  updateModeUi(isLive ? 'live' : 'static', {
    warmReused: isLive ? r.warmRunnerReused : undefined,
    hasOpaque: !isLive && r.hasOpaque,
    skippedActionKinds: !isLive ? skippedActionKinds : undefined,
  });
  const hasLabeled = r.hasLabeledParsers ?? r.labeledOnly;
  updateLabeledOnlyUi(labeledOnly, hasLabeled);
  updateTabCounts(r);

  if (isLive && r.hasUnsavedChanges) {
    renderLiveNotice({
      kind: 'dirty',
      message:
        'Unsaved changes detected — Live mode executes saved disk files. Save to refresh.',
      canSaveFile: true,
    });
  } else if (!isLive && fatalErrors.length === 0) {
    renderLiveNotice(
      buildStaticLimitationNotice(
        r.hasOpaque,
        skippedActionKinds,
        r.staticLimitations,
      ),
    );
  } else {
    renderLiveNotice(null);
  }

  let iconKind: StatusIconKind = 'ok';
  let tooltip = 'Full match';
  if (fatalErrors.length > 0) {
    iconKind = 'fail';
    tooltip = 'Blocked (fatal lint error)';
  } else if (r.runtimeError) {
    iconKind = 'fail';
    tooltip = `Runtime exception: ${r.runtimeError}`;
  } else if (r.abortedByStepBudget) {
    iconKind = 'warn';
    tooltip = 'Aborted by step budget';
  } else if (r.isSuccess && r.isFullMatch) {
    iconKind = 'ok';
    tooltip = 'Full match';
  } else if (r.isSuccess) {
    iconKind = 'warn';
    tooltip = `Partial match (${r.matchedPosition}/${r.inputLength}, ${r.trailingLength} trailing)`;
  } else {
    iconKind = 'fail';
    const pos =
      r.failureLine !== undefined && r.failureColumn !== undefined
        ? formatInputPosition(r.failureLine, r.failureColumn, r.failurePosition)
        : formatInputPosition(
            offsetToLineColumn(latestInput, r.failurePosition ?? 0).line,
            offsetToLineColumn(latestInput, r.failurePosition ?? 0).column,
            r.failurePosition ?? 0,
          );
    tooltip = `Failure at ${pos.text}`;
  }

  const metaParts = [`${(r.totalSteps ?? 0).toLocaleString()} steps`];
  if (r.durationMicros !== undefined) {
    metaParts.push(formatMicros(r.durationMicros));
  }
  setRunStatus(iconKind, tooltip, metaParts.join(' · '));
}

function renderActiveTabIfDirty(): void {
  if (!latestResult || !dirtyTabs.has(activeTab)) return;
  dirtyTabs.delete(activeTab);

  switch (activeTab) {
    case 'result':
      renderResultTab(latestResult);
      break;
    case 'debug':
      renderDebugTab(latestResult);
      break;
    case 'trace':
      renderTraceTab(latestResult);
      break;
    case 'diagnose':
      renderDiagnoseTab(latestResult);
      break;
    case 'profile':
      renderProfileTab(latestResult);
      break;
    case 'backtrack':
      renderBacktrackTab(latestResult);
      break;
  }
}

// ---------------------------------------------------------------------------
// Compact Custom Square Status Icons
// ---------------------------------------------------------------------------

function createStatusIcon(kind: StatusIconKind): HTMLSpanElement {
  const wrap = document.createElement('span');
  wrap.className = `pp-status-icon pp-status-icon-${kind}`;
  const label =
    kind === 'ok'
      ? 'Success'
      : kind === 'fail'
        ? 'Failure'
        : kind === 'warn'
          ? 'Aborted'
          : 'Enter';
  wrap.title = label;
  wrap.setAttribute('role', 'img');
  wrap.setAttribute('aria-label', label);

  const svg = document.createElementNS(SVG_NS, 'svg');
  svg.setAttribute('viewBox', '0 0 14 14');
  svg.setAttribute('fill', 'none');
  svg.setAttribute('aria-hidden', 'true');

  const rect = document.createElementNS(SVG_NS, 'rect');
  rect.setAttribute('class', 'pp-si-box');
  rect.setAttribute('x', '0.75');
  rect.setAttribute('y', '0.75');
  rect.setAttribute('width', '12.5');
  rect.setAttribute('height', '12.5');
  rect.setAttribute('rx', '2.5');
  rect.setAttribute('stroke-width', '1.1');
  svg.appendChild(rect);

  const glyph = document.createElementNS(SVG_NS, 'path');
  glyph.setAttribute('class', 'pp-si-glyph');
  glyph.setAttribute('stroke-width', '1.6');
  glyph.setAttribute('stroke-linecap', 'round');
  glyph.setAttribute('stroke-linejoin', 'round');
  if (kind === 'ok') {
    glyph.setAttribute('d', 'M3.7 7.2 6.0 9.5 10.3 4.6');
  } else if (kind === 'fail') {
    glyph.setAttribute('d', 'M4.5 4.5 9.5 9.5 M9.5 4.5 4.5 9.5');
  } else if (kind === 'warn') {
    glyph.setAttribute('d', 'M7 3.8v4.0 M7 10.1h0.01');
  } else {
    glyph.setAttribute('d', 'M4.5 7h5 M7.3 4.5 9.8 7 7.3 9.5');
  }
  svg.appendChild(glyph);
  wrap.appendChild(svg);
  return wrap;
}

// ---------------------------------------------------------------------------
// Shared Row Action Icons (Hover-Only: Open in Debugger / Open in Code Editor)
// ---------------------------------------------------------------------------

function createDebugActionSvg(): SVGSVGElement {
  const svg = document.createElementNS(SVG_NS, 'svg');
  svg.setAttribute('viewBox', '0 0 16 16');
  svg.setAttribute('fill', 'none');
  svg.setAttribute('stroke', 'currentColor');
  svg.setAttribute('stroke-width', '1.4');
  svg.setAttribute('stroke-linecap', 'round');
  svg.setAttribute('stroke-linejoin', 'round');
  svg.setAttribute('aria-hidden', 'true');
  const head = document.createElementNS(SVG_NS, 'circle');
  head.setAttribute('cx', '8');
  head.setAttribute('cy', '8.5');
  head.setAttribute('r', '3.2');
  const lines = document.createElementNS(SVG_NS, 'path');
  lines.setAttribute(
    'd',
    'M6.2 5.4 5 3.6 M9.8 5.4 11 3.6 M4.8 8.5H2.5 M13.5 8.5h-2.3 M5.4 10.7 3.5 12.2 M10.6 10.7l1.9 1.5',
  );
  svg.append(head, lines);
  return svg;
}

function createCodeActionSvg(): SVGSVGElement {
  const svg = document.createElementNS(SVG_NS, 'svg');
  svg.setAttribute('viewBox', '0 0 16 16');
  svg.setAttribute('fill', 'none');
  svg.setAttribute('stroke', 'currentColor');
  svg.setAttribute('stroke-width', '1.4');
  svg.setAttribute('stroke-linecap', 'round');
  svg.setAttribute('stroke-linejoin', 'round');
  svg.setAttribute('aria-hidden', 'true');
  const frame = document.createElementNS(SVG_NS, 'path');
  frame.setAttribute('d', 'M13.5 9.5v3a1 1 0 0 1-1 1h-9a1 1 0 0 1-1-1v-9a1 1 0 0 1 1-1h3');
  const arrow = document.createElementNS(SVG_NS, 'path');
  arrow.setAttribute('d', 'M9 2.5h4.5V7 M13.5 2.5 7.5 8.5');
  svg.append(frame, arrow);
  return svg;
}

function createTextViewSvg(): SVGSVGElement {
  const svg = document.createElementNS(SVG_NS, 'svg');
  svg.setAttribute('viewBox', '0 0 16 16');
  svg.setAttribute('fill', 'none');
  svg.setAttribute('stroke', 'currentColor');
  svg.setAttribute('stroke-width', '1.5');
  svg.setAttribute('stroke-linecap', 'round');
  svg.setAttribute('aria-hidden', 'true');
  const path = document.createElementNS(SVG_NS, 'path');
  path.setAttribute('d', 'M3 4.5h10 M3 8h10 M3 11.5h6.5');
  svg.appendChild(path);
  return svg;
}

function createTreeViewSvg(): SVGSVGElement {
  const svg = document.createElementNS(SVG_NS, 'svg');
  svg.setAttribute('viewBox', '0 0 16 16');
  svg.setAttribute('fill', 'none');
  svg.setAttribute('stroke', 'currentColor');
  svg.setAttribute('stroke-width', '1.4');
  svg.setAttribute('stroke-linecap', 'round');
  svg.setAttribute('stroke-linejoin', 'round');
  svg.setAttribute('aria-hidden', 'true');
  const path = document.createElementNS(SVG_NS, 'path');
  path.setAttribute(
    'd',
    'M3.5 3v9.5 M3.5 7h4 M3.5 11.5h4 M9 3h4 M9 7h4 M9 11.5h4',
  );
  svg.appendChild(path);
  return svg;
}

function createRowActionIcons(options: {
  onDebug?: () => void;
  debugTooltip?: string;
  onOpenCode?: () => void;
  codeTooltip?: string;
}): HTMLSpanElement {
  const wrap = document.createElement('span');
  wrap.className = 'pp-row-actions';
  if (options.onDebug) {
    const btn = document.createElement('button');
    btn.type = 'button';
    btn.className = 'pp-row-action-btn';
    const label = options.debugTooltip ?? 'Jump to this invocation in the Debug tab';
    btn.title = label;
    btn.setAttribute('aria-label', label);
    btn.appendChild(createDebugActionSvg());
    btn.addEventListener('click', (ev) => {
      ev.stopPropagation();
      options.onDebug!();
    });
    wrap.appendChild(btn);
  }
  if (options.onOpenCode) {
    const btn = document.createElement('button');
    btn.type = 'button';
    btn.className = 'pp-row-action-btn';
    const label = options.codeTooltip ?? 'Reveal parser definition in the code editor';
    btn.title = label;
    btn.setAttribute('aria-label', label);
    btn.appendChild(createCodeActionSvg());
    btn.addEventListener('click', (ev) => {
      ev.stopPropagation();
      options.onOpenCode!();
    });
    wrap.appendChild(btn);
  }
  return wrap;
}

function openStepInDebugger(stepIndex: number | null): void {
  if (!latestResult || (latestResult.debugSteps?.length ?? 0) === 0) return;
  if (stepIndex !== null) {
    setActiveDebugStep(stepIndex, { scrollTrace: false });
    tabsController.selectTab('debug');
  } else {
    suppressAutoSelectDebugStep = true;
    tabsController.selectTab('debug');
  }
}

function lookupRuleSpanByName(name: string): SpanPayload | undefined {
  if (!latestInspect) return undefined;
  for (const g of latestInspect.grammars) {
    const match = g.rules.find((rule) => rule.name === name);
    if (match?.definitionSpan) return match.definitionSpan;
  }
  return undefined;
}

// ---------------------------------------------------------------------------
// Result Tab (Full-Height Value Area with Floating Upper-Right Icon Toggle)
// ---------------------------------------------------------------------------

function renderResultTab(
  r: RunResult,
  options: { focusViewSwitch?: boolean } = {},
): void {
  const container = contentEls.result;
  container.replaceChildren();
  const fatalErrors = r.fatalErrors ?? [];

  if (fatalErrors.length > 0) {
    const scrollWrap = document.createElement('div');
    scrollWrap.className = 'pp-result-value-fill';
    const heading = document.createElement('h2');
    heading.className = 'pp-result-heading';
    heading.textContent = 'Execution blocked by fatal grammar errors';
    scrollWrap.appendChild(heading);

    const list = document.createElement('ul');
    for (const err of fatalErrors) {
      const li = document.createElement('li');
      const strong = document.createElement('strong');
      strong.className = 'pp-mono';
      strong.textContent = `${err.kind}: `;
      li.append(strong, document.createTextNode(err.message));
      if (err.span) {
        li.appendChild(document.createTextNode(' '));
        li.appendChild(createJumpButton(err.span));
      }
      list.appendChild(li);
    }
    scrollWrap.appendChild(list);
    container.appendChild(scrollWrap);
    if (r.mode === 'live' && r.liveReflection) {
      container.appendChild(renderLiveReflectionDetails(r.liveReflection));
    }
    return;
  }

  if (r.abortedByStepBudget) {
    const notice = document.createElement('p');
    notice.className = 'pp-banner pp-banner-error';
    notice.textContent = `Execution aborted after ${(r.totalSteps ?? 0).toLocaleString()} steps to prevent runaway backtracking. Partial Debug, Trace, and Backtrack diagnostics are available in the other tabs.`;
    container.appendChild(notice);
  }

  if (r.isSuccess) {
    const box = document.createElement('div');
    box.className = 'pp-result-box';

    const viewSwitch = document.createElement('div');
    viewSwitch.className = 'pp-result-view-toggle';
    viewSwitch.setAttribute('role', 'radiogroup');
    viewSwitch.setAttribute('aria-label', 'Result view format');

    const btnText = document.createElement('button');
    btnText.type = 'button';
    btnText.setAttribute('role', 'radio');
    btnText.className = 'pp-view-icon-btn';
    btnText.title = 'Display the parsed output value as plain text';
    btnText.setAttribute('aria-label', 'Text view');
    btnText.appendChild(createTextViewSvg());

    const btnTree = document.createElement('button');
    btnTree.type = 'button';
    btnTree.setAttribute('role', 'radio');
    btnTree.className = 'pp-view-icon-btn';
    btnTree.title = 'Inspect the parsed output value as an expandable tree';
    btnTree.setAttribute('aria-label', 'Tree view');
    btnTree.appendChild(createTreeViewSvg());
    const hasTree = Boolean(r.valueTree);
    btnTree.disabled = !hasTree;

    const effectiveView: ResultViewMode =
      resultViewMode === 'tree' && hasTree ? 'tree' : 'text';
    btnText.setAttribute('aria-checked', String(effectiveView === 'text'));
    btnTree.setAttribute('aria-checked', String(effectiveView === 'tree'));

    const selectView = (
      next: ResultViewMode,
      focusAfterRender = false,
    ): void => {
      if (next === 'tree' && !hasTree) return;
      if (resultViewMode === next) return;
      resultViewMode = next;
      saveState();
      renderResultTab(r, { focusViewSwitch: focusAfterRender });
    };

    btnText.addEventListener('click', () => selectView('text'));
    btnTree.addEventListener('click', () => selectView('tree'));
    const onViewKey = (ev: KeyboardEvent): void => {
      if (ev.key === 'ArrowLeft' || ev.key === 'ArrowRight') {
        ev.preventDefault();
        const next: ResultViewMode = effectiveView === 'text' ? 'tree' : 'text';
        if (next === 'tree' && !hasTree) return;
        selectView(next, true);
      }
    };
    btnText.addEventListener('keydown', onViewKey);
    btnTree.addEventListener('keydown', onViewKey);

    viewSwitch.append(btnTree, btnText);
    box.appendChild(viewSwitch);

    if (effectiveView === 'tree' && r.valueTree) {
      const treeWrap = document.createElement('div');
      treeWrap.className = 'pp-result-value-fill';
      const treeList = document.createElement('ul');
      treeList.className = 'pp-trace-list pp-trace-root';
      treeList.setAttribute('role', 'tree');
      treeList.setAttribute('aria-label', 'Parsed value tree');
      treeList.appendChild(buildValueTreeItem(r.valueTree, 0));
      treeWrap.appendChild(treeList);
      box.appendChild(treeWrap);
    } else {
      const pre = document.createElement('pre');
      pre.className = 'pp-result-value-fill';
      pre.textContent = r.valuePreview ?? 'null';
      box.appendChild(pre);
    }
    container.appendChild(box);

    if (options.focusViewSwitch) {
      (effectiveView === 'tree' ? btnTree : btnText).focus();
    }
  } else {
    const failBox = document.createElement('div');
    failBox.className = 'pp-result-value-fill';
    const pos =
      r.failureLine !== undefined && r.failureColumn !== undefined
        ? formatInputPosition(r.failureLine, r.failureColumn, r.failurePosition)
        : formatInputPosition(
            offsetToLineColumn(latestInput, r.failurePosition ?? 0).line,
            offsetToLineColumn(latestInput, r.failurePosition ?? 0).column,
            r.failurePosition ?? 0,
          );
    const msg = document.createElement('p');
    msg.className = 'pp-dbg-fail-text';
    msg.title = pos.tooltip;
    msg.textContent = `${r.failureMessage ?? 'Parse failed'} (${pos.text})`;
    failBox.appendChild(msg);
    container.appendChild(failBox);
  }

  if (r.printedLines && r.printedLines.length > 0) {
    const details = document.createElement('details');
    details.className = 'pp-result-details';
    const sum = document.createElement('summary');
    sum.textContent = `Captured print() output (${r.printedLines.length})`;
    const pre = document.createElement('pre');
    pre.className = 'pp-slice-box';
    pre.textContent = r.printedLines.join('\n');
    details.append(sum, pre);
    container.appendChild(details);
  }

  if (r.liveReflection) {
    container.appendChild(renderLiveReflectionDetails(r.liveReflection));
  }
}

function createChevronSvg(): SVGSVGElement {
  const svg = document.createElementNS(SVG_NS, 'svg');
  svg.setAttribute('viewBox', '0 0 16 16');
  svg.setAttribute('fill', 'none');
  svg.setAttribute('stroke', 'currentColor');
  svg.setAttribute('stroke-width', '1.8');
  svg.setAttribute('stroke-linecap', 'round');
  svg.setAttribute('stroke-linejoin', 'round');
  svg.setAttribute('aria-hidden', 'true');
  const path = document.createElementNS(SVG_NS, 'path');
  path.setAttribute('d', 'M6 3.5L10.5 8L6 12.5');
  svg.appendChild(path);
  return svg;
}

function buildValueTreeItem(
  node: RunValueTreeNode,
  depth: number,
): HTMLLIElement {
  const li = document.createElement('li');
  li.setAttribute('role', 'treeitem');
  const row = document.createElement('div');
  const hasChildren = Boolean(node.children && node.children.length > 0);
  row.className = hasChildren
    ? 'pp-trace-row'
    : 'pp-trace-row pp-trace-row-static';

  let childList: HTMLUListElement | null = null;
  let toggle: HTMLButtonElement | null = null;
  let expanded = depth < 2;

  const setExpanded = (next: boolean): void => {
    expanded = next;
    if (toggle) {
      const label = expanded ? 'Collapse child values' : 'Expand child values';
      toggle.setAttribute('aria-expanded', String(expanded));
      toggle.setAttribute('aria-label', label);
      toggle.title = label;
    }
    if (childList) {
      childList.hidden = !expanded;
    }
  };

  if (hasChildren) {
    const label = expanded ? 'Collapse child values' : 'Expand child values';
    toggle = document.createElement('button');
    toggle.type = 'button';
    toggle.className = 'pp-tree-twistie';
    toggle.setAttribute('aria-expanded', String(expanded));
    toggle.setAttribute('aria-label', label);
    toggle.title = label;
    toggle.appendChild(createChevronSvg());
    toggle.addEventListener('click', (ev) => {
      ev.stopPropagation();
      setExpanded(!expanded);
    });
    row.addEventListener('click', () => setExpanded(!expanded));
    row.appendChild(toggle);
  } else {
    const spacer = document.createElement('span');
    spacer.className = 'pp-tree-twistie-spacer';
    spacer.setAttribute('aria-hidden', 'true');
    row.appendChild(spacer);
  }

  if (node.key !== undefined) {
    const keyEl = document.createElement('span');
    keyEl.className = 'pp-mono pp-ast-key';
    keyEl.textContent = `${node.key}:`;
    row.appendChild(keyEl);
  }

  const typeEl = document.createElement('span');
  typeEl.className = 'pp-mono pp-ast-type';
  typeEl.textContent = node.type;

  const summarySpan = document.createElement('span');
  summarySpan.className = 'pp-mono pp-trace-detail';
  summarySpan.textContent = node.summary;
  summarySpan.title = node.summary;

  row.append(typeEl, summarySpan);
  li.appendChild(row);

  if (hasChildren && node.children) {
    childList = document.createElement('ul');
    childList.className = 'pp-trace-list';
    childList.setAttribute('role', 'group');
    childList.hidden = !expanded;
    for (const child of node.children) {
      childList.appendChild(buildValueTreeItem(child, depth + 1));
    }
    li.appendChild(childList);
  }

  return li;
}

function renderLiveReflectionDetails(
  refl: LiveReflectionPayload,
): HTMLElement {
  const details = document.createElement('details');
  details.className = 'pp-result-details';

  const summary = document.createElement('summary');
  summary.textContent = `Live Parser Analysis (${refl.nodeCount} nodes · ${refl.isRootNullable ? 'nullable ε' : 'non-nullable'} · ${refl.cycleCount} cyclic · ${refl.linterIssues.length} ${refl.linterIssues.length === 1 ? 'issue' : 'issues'})`;
  details.appendChild(summary);

  const renderChips = (labelText: string, items: string[]): void => {
    const lbl = document.createElement('div');
    lbl.className = 'pp-muted-label';
    lbl.textContent = `${labelText} (${items.length})`;
    const list = document.createElement('div');
    list.className = 'pp-chip-list';
    if (items.length === 0) {
      const empty = document.createElement('span');
      empty.className = 'pp-chip';
      empty.textContent = '∅';
      list.appendChild(empty);
    } else {
      for (const item of items) {
        const chip = document.createElement('span');
        chip.className = 'pp-chip';
        chip.textContent = item;
        list.appendChild(chip);
      }
    }
    details.append(lbl, list);
  };

  renderChips('First consumers', refl.firstSet);
  renderChips('Following consumers', refl.followSet);

  const lintLabel = document.createElement('div');
  lintLabel.className = 'pp-muted-label';
  lintLabel.textContent = `Linter issues (${refl.linterIssues.length})`;
  details.appendChild(lintLabel);

  if (refl.linterIssues.length === 0) {
    const ok = document.createElement('span');
    ok.className = 'pp-badge pp-badge-ok';
    ok.textContent = '0 linter issues';
    details.appendChild(ok);
  } else {
    const tableId = 'run-table-live-lint';
    const table = document.createElement('table');
    table.id = tableId;
    table.className = 'pp-table';
    const caption = document.createElement('caption');
    caption.className = 'visually-hidden';
    caption.textContent = 'Live linter issues';
    table.appendChild(caption);

    table.appendChild(
      buildSortableTableHead(tableId, [
        { label: 'Severity', type: 'text' },
        { label: 'Check', type: 'text' },
        { label: 'Description', type: 'text' },
      ]),
    );

    const tbody = document.createElement('tbody');
    for (const issue of refl.linterIssues) {
      const tr = document.createElement('tr');
      const tdSev = document.createElement('td');
      tdSev.dataset.value = issue.type;
      const badge = document.createElement('span');
      badge.className = `pp-badge ${issue.type === 'error' ? 'pp-badge-err' : issue.type === 'warning' ? 'pp-badge-warn' : ''}`;
      badge.textContent = issue.type;
      tdSev.appendChild(badge);

      const tdTitle = document.createElement('td');
      tdTitle.className = 'pp-mono';
      tdTitle.textContent = issue.title;

      const tdDesc = document.createElement('td');
      tdDesc.textContent = issue.description;

      tr.append(tdSev, tdTitle, tdDesc);
      tbody.appendChild(tr);
    }
    table.appendChild(tbody);
    const savedSort = tableSortState.get(tableId);
    wireSortableTable(table, tableStatusEl, {
      initialSort: savedSort,
      onSortChange: (next) => tableSortState.set(tableId, next),
    });
    const wrap = document.createElement('div');
    wrap.className = 'pp-inline-table-wrap';
    wrap.setAttribute('tabindex', '0');
    wrap.setAttribute('role', 'region');
    wrap.setAttribute('aria-label', 'Live linter findings');
    wrap.appendChild(table);
    details.appendChild(wrap);
  }

  return details;
}

// ---------------------------------------------------------------------------
// Debug Tab (Controls Top, Top-Aligned Progress Chart + Step Inspector Below)
// ---------------------------------------------------------------------------

function renderProgressLegend(svg: SVGSVGElement | null): void {
  dbgLegendEl.replaceChildren();
  if (!svg || svg.querySelector('.pp-prog-empty') !== null) {
    dbgLegendEl.hidden = true;
    return;
  }

  const addItem = (swatchClass: string, text: string): void => {
    const item = document.createElement('span');
    item.className = 'pp-dbg-legend-item';
    const swatch = document.createElement('span');
    swatch.className = `pp-dbg-swatch ${swatchClass}`;
    item.append(swatch, document.createTextNode(text));
    dbgLegendEl.appendChild(item);
  };

  addItem('pp-dbg-swatch-pos', 'Input Position');
  if (svg.querySelector('.pp-prog-backtrack') !== null) {
    addItem('pp-dbg-swatch-backtrack', 'Backtrack');
  }
  const maxDepth = Number.parseInt(svg.dataset.maxDepth ?? '0', 10) || 0;
  if (maxDepth > 0 || svg.querySelector('.pp-prog-depth-area') !== null) {
    addItem('pp-dbg-swatch-depth', 'Stack Depth');
  }
  dbgLegendEl.hidden = false;
}

function renderDebugTab(r: RunResult): void {
  progressSvgEl = null;
  progressCursorLine = null;
  progressCursorDot = null;
  dbgProgressWrapEl.replaceChildren();

  const steps = r.debugSteps ?? [];
  const fatalErrors = r.fatalErrors ?? [];
  const hasSteps = steps.length > 0;
  let hasProgress = false;

  if (fatalErrors.length === 0 && r.progressSvg) {
    const parsed = parseSafeSvgElement(r.progressSvg);
    if (parsed) {
      const hasEmpty = parsed.querySelector('.pp-prog-empty') !== null;
      parsed.setAttribute('preserveAspectRatio', hasEmpty ? 'xMidYMid meet' : 'none');
      if (hasSteps) {
        parsed.classList.add('pp-progress-scrubbable');
        parsed.setAttribute(
          'aria-label',
          'Execution progress chart — click or drag to scrub steps',
        );
        dbgProgressEl.title = 'Click or drag horizontally across the chart to scrub execution steps';
        wireProgressSvgScrubbing(parsed);
      } else {
        dbgProgressEl.removeAttribute('title');
      }
      dbgProgressWrapEl.appendChild(parsed);
      progressSvgEl = parsed;
      dbgProgressEl.hidden = false;
      hasProgress = true;
      renderProgressLegend(parsed);
      syncProgressDotAspect();
    } else {
      renderProgressLegend(null);
      dbgProgressEl.removeAttribute('title');
      dbgProgressEl.hidden = true;
    }
  } else {
    renderProgressLegend(null);
    dbgProgressEl.removeAttribute('title');
    dbgProgressEl.hidden = true;
  }

  dbgScrollEl.hidden = !hasProgress && !hasSteps;

  if (!hasSteps) {
    dbgControlsEl.hidden = true;
    dbgBodyEl.hidden = true;
    dbgEmptyEl.hidden = false;
    dbgEmptyEl.textContent =
      fatalErrors.length > 0
        ? 'Execution was blocked by fatal grammar errors; no debug steps were recorded.'
        : 'No debug steps recorded (set petitparser.run.maxDebugSteps > 0 to enable time-travel debugging).';
    return;
  }

  dbgEmptyEl.hidden = true;
  dbgControlsEl.hidden = false;
  syncProgressSvgCursor();
  updateDebuggerButtons();

  if (activeDebugStepIndex !== null && steps[activeDebugStepIndex]) {
    dbgBodyEl.hidden = false;
    renderDebugInspector(r, steps[activeDebugStepIndex]);
  } else {
    dbgBodyEl.hidden = true;
  }
}

// ---------------------------------------------------------------------------
// Trace Tab (Compact Square Icons, Single-Line Ellipsized Detail, No BP Dots)
// ---------------------------------------------------------------------------

function countTraceNodes(nodes: readonly RunTraceNodePayload[]): number {
  let total = 0;
  for (const n of nodes) {
    total += 1;
    if (n.children && n.children.length > 0) {
      total += countTraceNodes(n.children);
    }
  }
  return total;
}

function filterTraceTree(
  nodes: readonly RunTraceNodePayload[],
  query: string,
): RunTraceNodePayload[] {
  if (!query) return [...nodes];
  const out: RunTraceNodePayload[] = [];
  for (const node of nodes) {
    const filteredChildren = node.children
      ? filterTraceTree(node.children, query)
      : [];
    const selfMatches =
      node.label.toLowerCase().includes(query) ||
      (node.ruleName?.toLowerCase().includes(query) ?? false) ||
      (node.failureMessage?.toLowerCase().includes(query) ?? false);
    if (selfMatches || filteredChildren.length > 0) {
      out.push({
        ...node,
        children: filteredChildren,
      });
    }
  }
  return out;
}

function renderTraceTab(r: RunResult): void {
  const container = contentEls.trace;
  container.replaceChildren();
  traceRowById.clear();
  traceExpandControllers.length = 0;
  activeTraceRowEl = null;
  activeTraceItemEl = null;

  const rawNodes = r.trace ?? [];
  if (rawNodes.length === 0) {
    traceToolbarEl.hidden = true;
    const empty = document.createElement('p');
    empty.className = 'pp-empty';
    empty.textContent = 'No trace events recorded.';
    container.appendChild(empty);
    return;
  }

  traceToolbarEl.hidden = false;
  const totalCount = countTraceNodes(rawNodes);
  const visibleNodes = filterTraceTree(rawNodes, traceFilterQuery);
  const visibleCount = traceFilterQuery
    ? countTraceNodes(visibleNodes)
    : totalCount;
  traceCountEl.textContent = traceFilterQuery
    ? `${visibleCount} / ${totalCount} nodes`
    : `${totalCount} ${totalCount === 1 ? 'node' : 'nodes'}`;

  if (visibleNodes.length === 0) {
    btnTraceExpand.disabled = true;
    btnTraceCollapse.disabled = true;
    const empty = document.createElement('p');
    empty.className = 'pp-empty';
    empty.textContent = `No trace nodes matching "${traceFilterEl.value.trim()}".`;
    container.appendChild(empty);
    return;
  }

  const hasDebugSteps = (r.debugSteps?.length ?? 0) > 0;
  const rootList = document.createElement('ul');
  rootList.className = 'pp-trace-list pp-trace-root';
  rootList.setAttribute('role', 'tree');
  rootList.setAttribute('aria-label', 'Execution trace');
  for (const node of visibleNodes) {
    rootList.appendChild(
      buildTraceItem(
        node,
        0,
        () => undefined,
        Boolean(traceFilterQuery),
        hasDebugSteps,
      ),
    );
  }
  btnTraceExpand.disabled = traceExpandControllers.length === 0;
  btnTraceCollapse.disabled = traceExpandControllers.length === 0;
  container.appendChild(rootList);
  syncActiveTraceHighlight({ scrollIntoView: activeTab === 'trace' });
}

function buildTraceItem(
  node: RunTraceNodePayload,
  depth: number,
  expandParent: () => void,
  forceExpand: boolean,
  hasDebugSteps: boolean,
): HTMLLIElement {
  const li = document.createElement('li');
  li.setAttribute('role', 'treeitem');
  const row = document.createElement('div');
  const hasChildren = Boolean(node.children && node.children.length > 0);
  row.className = hasChildren
    ? 'pp-trace-row'
    : 'pp-trace-row pp-trace-row-static';
  row.dataset.traceId = String(node.id);

  let childList: HTMLUListElement | null = null;
  let toggleBtn: HTMLButtonElement | null = null;
  let expanded = forceExpand || depth < 2;

  const setExpanded = (next: boolean): void => {
    expanded = next;
    if (toggleBtn) {
      const label = expanded ? 'Collapse nested parser calls' : 'Expand nested parser calls';
      toggleBtn.setAttribute('aria-expanded', String(expanded));
      toggleBtn.setAttribute('aria-label', label);
      toggleBtn.title = label;
    }
    if (childList) {
      childList.hidden = !expanded;
    }
  };

  if (hasChildren) {
    const label = expanded ? 'Collapse nested parser calls' : 'Expand nested parser calls';
    toggleBtn = document.createElement('button');
    toggleBtn.type = 'button';
    toggleBtn.className = 'pp-tree-twistie';
    toggleBtn.setAttribute('aria-expanded', String(expanded));
    toggleBtn.setAttribute('aria-label', label);
    toggleBtn.title = label;
    toggleBtn.appendChild(createChevronSvg());
    toggleBtn.addEventListener('click', (ev) => {
      ev.stopPropagation();
      setExpanded(!expanded);
    });
    traceExpandControllers.push(setExpanded);
    row.addEventListener('click', () => setExpanded(!expanded));
    row.appendChild(toggleBtn);
  } else {
    const spacer = document.createElement('span');
    spacer.className = 'pp-tree-twistie-spacer';
    spacer.setAttribute('aria-hidden', 'true');
    row.appendChild(spacer);
  }

  const statusIcon = createStatusIcon(
    node.aborted ? 'warn' : node.isSuccess ? 'ok' : 'fail',
  );

  const label = document.createElement('span');
  label.className = `pp-trace-label${node.isRule ? ' pp-trace-label-rule' : ''}`;
  label.textContent = node.label;

  const startLc = offsetToLineColumn(latestInput, node.startPosition);
  const endLc = offsetToLineColumn(latestInput, node.endPosition);
  const range = formatCompactInputRange(
    startLc.line,
    startLc.column,
    endLc.line,
    endLc.column,
    node.startPosition,
    node.endPosition,
  );
  const dur = formatMicros(node.durationMicros);

  const detail = document.createElement('span');
  detail.className = 'pp-trace-detail';
  const prefix = `${range.text} · ${dur}`;

  if (node.failureMessage) {
    const flatFail = node.failureMessage.replace(/\r?\n/g, '↵');
    detail.appendChild(document.createTextNode(`${prefix} · `));
    const failSpan = document.createElement('span');
    failSpan.className = 'pp-trace-detail-fail';
    failSpan.textContent = flatFail;
    detail.appendChild(failSpan);
    detail.title = `${range.tooltip} · ${dur} · ${node.failureMessage}`;
  } else if (node.valuePreview !== undefined) {
    const preview =
      node.valuePreview.length === 0
        ? '""'
        : node.valuePreview.replace(/\r?\n/g, '↵');
    detail.textContent = `${prefix} → ${preview}`;
    detail.title = `${range.tooltip} · ${dur} → ${node.valuePreview}`;
  } else {
    detail.textContent = prefix;
    detail.title = `${range.tooltip} · ${dur}`;
  }

  row.append(statusIcon, label, detail);

  if (hasDebugSteps || node.originSpan) {
    const codeLoc = node.originSpan
      ? formatSourceLocation(node.originSpan, currentFileLabels)
      : null;
    row.appendChild(
      createRowActionIcons({
        onDebug: hasDebugSteps
          ? () => {
              const steps = latestResult?.debugSteps ?? [];
              const stepIdx = findStepIndexForTraceId(steps, node.id);
              openStepInDebugger(stepIdx);
            }
          : undefined,
        debugTooltip: 'Jump to this invocation in the Debug tab',
        onOpenCode: node.originSpan
          ? () => vscode.postMessage({ type: 'jumpToSpan', span: node.originSpan })
          : undefined,
        codeTooltip: codeLoc
          ? `Reveal parser definition in the code editor (${codeLoc.tooltip})`
          : 'Reveal parser definition in the code editor',
      }),
    );
  }

  traceRowById.set(node.id, { item: li, row, expandAncestors: expandParent });
  li.appendChild(row);

  if (hasChildren && node.children) {
    childList = document.createElement('ul');
    childList.className = 'pp-trace-list';
    childList.setAttribute('role', 'group');
    childList.hidden = !expanded;
    const expandThis = (): void => {
      expandParent();
      if (!expanded) {
        setExpanded(true);
      }
    };
    for (const child of node.children) {
      childList.appendChild(
        buildTraceItem(child, depth + 1, expandThis, forceExpand, hasDebugSteps),
      );
    }
    li.appendChild(childList);
  }

  return li;
}

// ---------------------------------------------------------------------------
// Diagnose Tab (Sortable Table with Middle-Ellipsized Parser Stack)
// ---------------------------------------------------------------------------

function createParserCell(label: string): HTMLTableCellElement {
  const td = document.createElement('td');
  td.className = 'pp-mono pp-parser-col';
  td.title = label;
  const span = document.createElement('span');
  span.className = 'pp-parser-label';
  span.textContent = label;
  td.appendChild(span);
  return td;
}

function renderDiagnoseTab(r: RunResult): void {
  const container = contentEls.diagnose;
  container.replaceChildren();
  const entries = r.diagnose ?? [];

  if (entries.length === 0) {
    const empty = document.createElement('p');
    empty.className = 'pp-empty';
    empty.textContent = 'No failures recorded.';
    container.appendChild(empty);
    return;
  }

  const tableId = 'run-table-diagnose';
  const table = document.createElement('table');
  table.id = tableId;
  table.className = 'pp-table pp-parser-table';
  const caption = document.createElement('caption');
  caption.className = 'visually-hidden';
  caption.textContent = 'Diagnose failures';
  table.appendChild(caption);

  table.appendChild(
    buildSortableTableHead(tableId, [
      { label: 'Parser', type: 'text', className: 'pp-parser-col' },
      { label: 'Input Position', type: 'number' },
      { label: 'Expected / Message', type: 'text' },
      { label: 'Parser Stack', type: 'text' },
      { label: '', type: 'text', sortable: false, className: 'pp-actions-col' },
    ]),
  );

  const hasDebugSteps = (r.debugSteps?.length ?? 0) > 0;
  const tbody = document.createElement('tbody');
  for (const d of entries) {
    const tr = document.createElement('tr');
    const codeLoc = d.originSpan
      ? formatSourceLocation(d.originSpan, currentFileLabels)
      : null;
    const pos = formatInputPosition(d.line, d.column, d.position);

    const tdPos = document.createElement('td');
    tdPos.className = 'pp-mono';
    tdPos.dataset.value = String(d.position);
    tdPos.textContent = pos.text;
    tdPos.title = pos.tooltip;

    const tdMsg = document.createElement('td');
    tdMsg.textContent = d.message;

    const tdParser = createParserCell(d.parserLabel);

    const tdStack = document.createElement('td');
    tdStack.className = 'pp-mono pp-diag-stack';
    const stackInfo = formatParserStack(d.ruleStack);
    tdStack.dataset.value = stackInfo.tooltip;
    tdStack.textContent = stackInfo.text;
    if (stackInfo.tooltip) {
      tdStack.title = stackInfo.tooltip;
    }

    const tdActions = document.createElement('td');
    tdActions.className = 'pp-actions-col';
    tdActions.appendChild(
      createRowActionIcons({
        onDebug: hasDebugSteps
          ? () => {
              const stepIdx = findStepIndexForDiagnose(
                latestResult?.debugSteps ?? [],
                latestResult?.debugLabels ?? [],
                d,
              );
              openStepInDebugger(stepIdx);
            }
          : undefined,
        debugTooltip: 'Jump to this invocation in the Debug tab',
        onOpenCode: d.originSpan
          ? () => vscode.postMessage({ type: 'jumpToSpan', span: d.originSpan })
          : undefined,
        codeTooltip: codeLoc
          ? `Reveal parser definition in the code editor (${codeLoc.tooltip})`
          : 'Reveal parser definition in the code editor',
      }),
    );

    tr.append(tdParser, tdPos, tdMsg, tdStack, tdActions);
    tbody.appendChild(tr);
  }
  table.appendChild(tbody);
  const savedSort = tableSortState.get(tableId);
  wireSortableTable(table, tableStatusEl, {
    initialSort: savedSort,
    onSortChange: (next) => tableSortState.set(tableId, next),
  });
  container.appendChild(table);
}

// ---------------------------------------------------------------------------
// Profile Tab (Sortable Table + Responsive Stacked Calls Bar Chart)
// ---------------------------------------------------------------------------

function createProfileBarSvg(
  invocations: number,
  successes: number,
  failures: number,
  maxCalls: number,
): SVGSVGElement {
  const safeMax = Math.max(1, maxCalls);
  const minVisible = 1.5;
  let okW =
    successes > 0
      ? Math.max(minVisible, Math.min(100, (successes / safeMax) * 100))
      : 0;
  let failW =
    failures > 0
      ? Math.max(minVisible, Math.min(100, (failures / safeMax) * 100))
      : 0;
  const other = Math.max(0, invocations - successes - failures);
  let otherW =
    other > 0
      ? Math.max(minVisible, Math.min(100, (other / safeMax) * 100))
      : 0;
  const totalW = okW + failW + otherW;
  if (totalW > 100) {
    const scale = 100 / totalW;
    okW *= scale;
    failW *= scale;
    otherW *= scale;
  }

  const svg = document.createElementNS(SVG_NS, 'svg');
  svg.setAttribute('class', 'pp-profile-bar');
  svg.setAttribute('viewBox', '0 0 100 10');
  svg.setAttribute('preserveAspectRatio', 'none');
  svg.setAttribute('aria-hidden', 'true');

  const track = document.createElementNS(SVG_NS, 'rect');
  track.setAttribute('class', 'pp-bar-track');
  track.setAttribute('x', '0');
  track.setAttribute('y', '0');
  track.setAttribute('width', '100');
  track.setAttribute('height', '10');
  track.setAttribute('rx', '2');
  svg.appendChild(track);

  if (okW > 0) {
    const okRect = document.createElementNS(SVG_NS, 'rect');
    okRect.setAttribute('class', 'pp-bar-ok');
    okRect.setAttribute('x', '0');
    okRect.setAttribute('y', '0');
    okRect.setAttribute('width', okW.toFixed(2));
    okRect.setAttribute('height', '10');
    okRect.setAttribute('rx', failW === 0 && otherW === 0 ? '2' : '0');
    svg.appendChild(okRect);
  }

  if (failW > 0) {
    const failRect = document.createElementNS(SVG_NS, 'rect');
    failRect.setAttribute('class', 'pp-bar-fail');
    failRect.setAttribute('x', okW.toFixed(2));
    failRect.setAttribute('y', '0');
    failRect.setAttribute('width', failW.toFixed(2));
    failRect.setAttribute('height', '10');
    failRect.setAttribute('rx', okW === 0 && otherW === 0 ? '2' : '0');
    svg.appendChild(failRect);
  }

  if (otherW > 0) {
    const otherRect = document.createElementNS(SVG_NS, 'rect');
    otherRect.setAttribute('class', 'pp-bar-other');
    otherRect.setAttribute('x', (okW + failW).toFixed(2));
    otherRect.setAttribute('y', '0');
    otherRect.setAttribute('width', otherW.toFixed(2));
    otherRect.setAttribute('height', '10');
    svg.appendChild(otherRect);
  }

  return svg;
}

function renderProfileTab(r: RunResult): void {
  const container = contentEls.profile;
  container.replaceChildren();
  const entries = r.profile ?? [];

  if (entries.length === 0) {
    const empty = document.createElement('p');
    empty.className = 'pp-empty';
    empty.textContent = 'No profile entries recorded.';
    container.appendChild(empty);
    return;
  }

  const maxCalls = entries.reduce(
    (acc, entry) => Math.max(acc, entry.invocations),
    1,
  );

  const tableId = 'run-table-profile';
  const table = document.createElement('table');
  table.id = tableId;
  table.className = 'pp-table pp-parser-table';
  const caption = document.createElement('caption');
  caption.className = 'visually-hidden';
  caption.textContent = 'Parser profile';
  table.appendChild(caption);

  table.appendChild(
    buildSortableTableHead(tableId, [
      { label: 'Parser', type: 'text', className: 'pp-parser-col' },
      { label: 'Calls', type: 'number', align: 'right' },
      { label: 'Success', type: 'number', align: 'right' },
      { label: 'Failure', type: 'number', align: 'right' },
      {
        label: 'Distribution',
        type: 'number',
        className: 'pp-profile-chart-col',
      },
      { label: 'Time', type: 'number', align: 'right' },
      { label: '', type: 'text', sortable: false, className: 'pp-actions-col' },
    ]),
  );

  const hasDebugSteps = (r.debugSteps?.length ?? 0) > 0;
  const tbody = document.createElement('tbody');
  for (const entry of entries) {
    const tr = document.createElement('tr');
    const codeLoc = entry.originSpan
      ? formatSourceLocation(entry.originSpan, currentFileLabels)
      : null;
    const tdLabel = createParserCell(entry.label);

    const tdCalls = document.createElement('td');
    tdCalls.className = 'pp-mono pp-num';
    tdCalls.dataset.value = String(entry.invocations);
    tdCalls.textContent = entry.invocations.toLocaleString();

    const tdOk = document.createElement('td');
    tdOk.className = 'pp-mono pp-num';
    tdOk.dataset.value = String(entry.successes);
    tdOk.textContent = entry.successes.toLocaleString();

    const tdFail = document.createElement('td');
    tdFail.className = 'pp-mono pp-num';
    tdFail.dataset.value = String(entry.failures);
    tdFail.textContent = entry.failures.toLocaleString();

    const tdChart = document.createElement('td');
    tdChart.className = 'pp-profile-chart-col';
    tdChart.dataset.value = String(entry.invocations);
    const okPct =
      entry.invocations > 0
        ? Math.round((entry.successes / entry.invocations) * 100)
        : 0;
    const failPct =
      entry.invocations > 0
        ? Math.round((entry.failures / entry.invocations) * 100)
        : 0;
    tdChart.title = `${entry.invocations.toLocaleString()} calls: ${entry.successes.toLocaleString()} succeeded (${okPct}%), ${entry.failures.toLocaleString()} failed (${failPct}%)`;
    tdChart.appendChild(
      createProfileBarSvg(
        entry.invocations,
        entry.successes,
        entry.failures,
        maxCalls,
      ),
    );

    const tdTime = document.createElement('td');
    tdTime.className = 'pp-mono pp-num';
    tdTime.dataset.value = String(entry.inclusiveMicros);
    tdTime.textContent = formatMicros(entry.inclusiveMicros);

    const tdActions = document.createElement('td');
    tdActions.className = 'pp-actions-col';
    tdActions.appendChild(
      createRowActionIcons({
        onDebug: hasDebugSteps
          ? () => {
              const stepIdx = findStepIndexForProduction(
                latestResult?.debugSteps ?? [],
                latestResult?.debugLabels ?? [],
                entry,
              );
              openStepInDebugger(stepIdx);
            }
          : undefined,
        debugTooltip: 'Jump to this invocation in the Debug tab',
        onOpenCode: entry.originSpan
          ? () =>
              vscode.postMessage({ type: 'jumpToSpan', span: entry.originSpan })
          : undefined,
        codeTooltip: codeLoc
          ? `Reveal parser definition in the code editor (${codeLoc.tooltip})`
          : 'Reveal parser definition in the code editor',
      }),
    );

    tr.append(tdLabel, tdCalls, tdOk, tdFail, tdChart, tdTime, tdActions);
    tbody.appendChild(tr);
  }
  table.appendChild(tbody);
  const savedSort = tableSortState.get(tableId);
  wireSortableTable(table, tableStatusEl, {
    initialSort: savedSort ?? {
      colIndex: 5,
      direction: 'descending',
      alreadySorted: true,
    },
    onSortChange: (next) => tableSortState.set(tableId, next),
  });
  container.appendChild(table);
}

// ---------------------------------------------------------------------------
// Backtrack Tab (Hotspots Table — Heatmap Displayed in Shared Input Box)
// ---------------------------------------------------------------------------

function renderBacktrackTab(r: RunResult): void {
  const container = contentEls.backtrack;
  container.replaceChildren();
  const hotspots = r.backtrackHotspots ?? [];

  if (hotspots.length === 0) {
    const empty = document.createElement('p');
    empty.className = 'pp-empty';
    empty.textContent = 'No redundant backtracking hotspots detected.';
    container.appendChild(empty);
    return;
  }

  const tableId = 'run-table-backtrack';
  const table = document.createElement('table');
  table.id = tableId;
  table.className = 'pp-table pp-parser-table';
  const caption = document.createElement('caption');
  caption.className = 'visually-hidden';
  caption.textContent = 'Backtrack hotspots';
  table.appendChild(caption);

  table.appendChild(
    buildSortableTableHead(tableId, [
      { label: 'Parser', type: 'text', className: 'pp-parser-col' },
      { label: 'Redundant Visits', type: 'number', align: 'right' },
      { label: 'Max at Position', type: 'number', align: 'right' },
      { label: 'Worst Position', type: 'number' },
      { label: 'Total Calls', type: 'number', align: 'right' },
      { label: '', type: 'text', sortable: false, className: 'pp-actions-col' },
    ]),
  );

  const hasDebugSteps = (r.debugSteps?.length ?? 0) > 0;
  const tbody = document.createElement('tbody');
  for (const b of hotspots) {
    const tr = document.createElement('tr');
    const codeLoc = b.originSpan
      ? formatSourceLocation(b.originSpan, currentFileLabels)
      : null;
    const tdLabel = createParserCell(b.label);

    const tdRed = document.createElement('td');
    tdRed.className = 'pp-mono pp-num';
    tdRed.dataset.value = String(b.redundantVisits);
    tdRed.textContent = b.redundantVisits.toLocaleString();

    const tdMax = document.createElement('td');
    tdMax.className = 'pp-mono pp-num';
    tdMax.dataset.value = String(b.maxVisitsAtSingleOffset);
    tdMax.textContent = b.maxVisitsAtSingleOffset.toLocaleString();

    const worstLc = offsetToLineColumn(latestInput, b.worstOffset);
    const worstPos = formatInputPosition(
      worstLc.line,
      worstLc.column,
      b.worstOffset,
    );
    const tdOff = document.createElement('td');
    tdOff.className = 'pp-mono';
    tdOff.dataset.value = String(b.worstOffset);
    tdOff.textContent = worstPos.text;
    tdOff.title = worstPos.tooltip;

    const tdTotal = document.createElement('td');
    tdTotal.className = 'pp-mono pp-num';
    tdTotal.dataset.value = String(b.totalInvocations);
    tdTotal.textContent = b.totalInvocations.toLocaleString();

    const tdActions = document.createElement('td');
    tdActions.className = 'pp-actions-col';
    tdActions.appendChild(
      createRowActionIcons({
        onDebug: hasDebugSteps
          ? () => {
              const stepIdx = findStepIndexForBacktrack(
                latestResult?.debugSteps ?? [],
                latestResult?.debugLabels ?? [],
                b,
              );
              openStepInDebugger(stepIdx);
            }
          : undefined,
        debugTooltip: 'Jump to this invocation in the Debug tab',
        onOpenCode: b.originSpan
          ? () => vscode.postMessage({ type: 'jumpToSpan', span: b.originSpan })
          : undefined,
        codeTooltip: codeLoc
          ? `Reveal parser definition in the code editor (${codeLoc.tooltip})`
          : 'Reveal parser definition in the code editor',
      }),
    );

    tr.append(tdLabel, tdRed, tdMax, tdOff, tdTotal, tdActions);
    tbody.appendChild(tr);
  }
  table.appendChild(tbody);
  const savedSort = tableSortState.get(tableId);
  wireSortableTable(table, tableStatusEl, {
    initialSort: savedSort ?? {
      colIndex: 1,
      direction: 'descending',
      alreadySorted: true,
    },
    onSortChange: (next) => tableSortState.set(tableId, next),
  });
  container.appendChild(table);
}

// ---------------------------------------------------------------------------
// Progress SVG Scrubbing & Cursor Sync
// ---------------------------------------------------------------------------

function syncProgressDotAspect(): void {
  if (!progressSvgEl) return;
  if (progressSvgEl.getAttribute('preserveAspectRatio') !== 'none') return;
  const rect = progressSvgEl.getBoundingClientRect();
  const vbW = Number.parseFloat(progressSvgEl.dataset.vbW ?? '560') || 560;
  const vbH = Number.parseFloat(progressSvgEl.dataset.vbH ?? '200') || 200;
  if (rect.width <= 0 || rect.height <= 0 || vbW <= 0 || vbH <= 0) return;
  const scaleX = rect.width / vbW;
  const scaleY = rect.height / vbH;
  if (scaleX <= 0 || scaleY <= 0) return;

  const endOk = progressSvgEl.querySelector('.pp-prog-end-ok');
  const endFail = progressSvgEl.querySelector('.pp-prog-end-fail');
  const endDot = endOk ?? endFail;
  if (endDot) {
    endDot.setAttribute('rx', (3.5 / scaleX).toFixed(2));
    endDot.setAttribute('ry', (3.5 / scaleY).toFixed(2));
  }
  if (progressCursorDot) {
    progressCursorDot.setAttribute('rx', (4 / scaleX).toFixed(2));
    progressCursorDot.setAttribute('ry', (4 / scaleY).toFixed(2));
  }
}

if (typeof ResizeObserver === 'function') {
  const progressResizeObserver = new ResizeObserver(() => {
    syncProgressDotAspect();
  });
  progressResizeObserver.observe(dbgProgressWrapEl);
}

function wireProgressSvgScrubbing(svg: SVGSVGElement): void {
  const scrubAtClientX = (clientX: number): void => {
    const steps = latestResult?.debugSteps ?? [];
    if (!latestResult || steps.length === 0) return;
    const rect = svg.getBoundingClientRect();
    if (rect.width <= 0 || rect.height <= 0) return;
    const vbW = Number.parseFloat(svg.dataset.vbW ?? '560') || 560;
    const vbH = Number.parseFloat(svg.dataset.vbH ?? '200') || 200;
    const padLeft = Number.parseFloat(svg.dataset.padLeft ?? '8') || 8;
    const padRight = Number.parseFloat(svg.dataset.padRight ?? '8') || 8;
    const maxStep = Number.parseFloat(svg.dataset.maxStep ?? '1') || 1;
    const aspect =
      svg.getAttribute('preserveAspectRatio') === 'none' ? 'none' : 'meet';
    const svgX = clientXToProgressSvgX(clientX, rect, vbW, vbH, aspect);
    const targetStep = mapProgressXToStep(
      svgX,
      padLeft,
      vbW - padLeft - padRight,
      maxStep,
    );
    const idx = findNearestStepIndexForProgressStep(steps, targetStep);
    if (idx !== null) {
      setActiveDebugStep(idx, { scrollTrace: false });
    }
  };

  let dragging = false;
  svg.addEventListener('pointerdown', (ev: PointerEvent) => {
    dragging = true;
    if (typeof svg.setPointerCapture === 'function') {
      try {
        svg.setPointerCapture(ev.pointerId);
      } catch {
        // Ignore if pointer capture is unsupported in synthetic events.
      }
    }
    scrubAtClientX(ev.clientX);
  });
  svg.addEventListener('pointermove', (ev: PointerEvent) => {
    if (!dragging) return;
    scrubAtClientX(ev.clientX);
  });
  const stopDrag = (): void => {
    dragging = false;
  };
  svg.addEventListener('pointerup', stopDrag);
  svg.addEventListener('pointercancel', stopDrag);
}

function syncProgressSvgCursor(): void {
  if (!progressSvgEl) return;
  const steps = latestResult?.debugSteps ?? [];
  if (!latestResult || activeDebugStepIndex === null) {
    if (progressCursorLine) {
      progressCursorLine.setAttribute('visibility', 'hidden');
    }
    if (progressCursorDot) progressCursorDot.setAttribute('visibility', 'hidden');
    return;
  }
  const step = steps[activeDebugStepIndex];
  if (!step) return;

  if (!progressCursorLine) {
    progressCursorLine = document.createElementNS(SVG_NS, 'line');
    progressCursorLine.setAttribute('class', 'pp-prog-cursor-line');
    progressSvgEl.appendChild(progressCursorLine);
  }
  if (!progressCursorDot) {
    progressCursorDot = document.createElementNS(SVG_NS, 'ellipse');
    progressCursorDot.setAttribute('rx', '4');
    progressCursorDot.setAttribute('ry', '4');
    progressSvgEl.appendChild(progressCursorDot);
  }

  const vbW = Number.parseFloat(progressSvgEl.dataset.vbW ?? '560') || 560;
  const vbH = Number.parseFloat(progressSvgEl.dataset.vbH ?? '200') || 200;
  const padLeft = Number.parseFloat(progressSvgEl.dataset.padLeft ?? '8') || 8;
  const padRight =
    Number.parseFloat(progressSvgEl.dataset.padRight ?? '8') || 8;
  const padTop = Number.parseFloat(progressSvgEl.dataset.padTop ?? '10') || 10;
  const padBottom =
    Number.parseFloat(progressSvgEl.dataset.padBottom ?? '10') || 10;
  const maxStep = Math.max(
    1,
    Number.parseFloat(progressSvgEl.dataset.maxStep ?? '1') || 1,
  );
  const maxPos = Math.max(
    1,
    Number.parseFloat(progressSvgEl.dataset.maxPos ?? '1') || 1,
  );
  const plotW = Math.max(10, vbW - padLeft - padRight);
  const plotH = Math.max(10, vbH - padTop - padBottom);

  const clampedStep = Math.max(0, Math.min(step.step, maxStep));
  const clampedPos = Math.max(0, Math.min(step.position, maxPos));
  const x = padLeft + (clampedStep / maxStep) * plotW;
  const y = padTop + plotH * (1 - clampedPos / maxPos);

  progressCursorLine.setAttribute('x1', x.toFixed(1));
  progressCursorLine.setAttribute('x2', x.toFixed(1));
  progressCursorLine.setAttribute('y1', padTop.toFixed(1));
  progressCursorLine.setAttribute('y2', (padTop + plotH).toFixed(1));
  progressCursorLine.setAttribute('visibility', 'visible');

  const dotClass =
    step.outcome === 'failure' || step.outcome === 'aborted'
      ? 'pp-prog-cursor-dot pp-prog-cursor-dot-fail'
      : step.outcome === 'success'
        ? 'pp-prog-cursor-dot pp-prog-cursor-dot-ok'
        : 'pp-prog-cursor-dot';
  progressCursorDot.setAttribute('class', dotClass);
  progressCursorDot.setAttribute('cx', x.toFixed(1));
  progressCursorDot.setAttribute('cy', y.toFixed(1));
  progressCursorDot.setAttribute('visibility', 'visible');
  syncProgressDotAspect();
}

// ---------------------------------------------------------------------------
// Time-Travel Parser Debugger Controller
// ---------------------------------------------------------------------------

function resolveStepSpan(
  r: RunResult,
  step: RunDebugStepPayload,
): SpanPayload | undefined {
  if (step.spanId === undefined) return undefined;
  return (r.debugSpans ?? [])[step.spanId];
}

function populateDebuggerForResult(r: RunResult): void {
  activeDebugStepIndex = null;
  progressSvgEl = null;
  progressCursorLine = null;
  progressCursorDot = null;
  dbgProgressWrapEl.replaceChildren();
  renderProgressLegend(null);
  dbgProgressEl.removeAttribute('title');
  dbgProgressEl.hidden = true;
  dbgBodyEl.hidden = true;
  dbgScrollEl.hidden = true;

  const steps = r.debugSteps ?? [];
  if (steps.length === 0) {
    dbgControlsEl.hidden = true;
    dbgEmptyEl.hidden = false;
    return;
  }

  dbgEmptyEl.hidden = true;
  dbgControlsEl.hidden = false;
  sliderDbg.min = '0';
  sliderDbg.max = String(Math.max(0, steps.length - 1));
  sliderDbg.value = '0';
  dbgCounterEl.textContent = `${steps.length.toLocaleString()} steps${r.debugStepsTruncated ? ' (capped)' : ''}`;
  dbgCounterEl.title = r.debugStepsTruncated
    ? `Step history capped at ${steps.length.toLocaleString()} events (adjust petitparser.run.maxDebugSteps)`
    : `${steps.length.toLocaleString()} recorded steps`;

  updateDebuggerButtons();
}

function updateDebuggerButtons(): void {
  const steps = latestResult?.debugSteps ?? [];
  const total = steps.length;
  const idx = activeDebugStepIndex;
  btnDbgFirst.disabled = total === 0 || idx === 0;
  btnDbgPrev.disabled = total === 0 || idx === 0;
  btnDbgNext.disabled = total === 0 || (idx !== null && idx >= total - 1);
  btnDbgLast.disabled = total === 0 || idx === total - 1;
  const firstOkIdx = findBoundaryOutcomeStepIndex(steps, 'success', 'first');
  const lastOkIdx = findBoundaryOutcomeStepIndex(steps, 'success', 'last');
  const firstFailIdx = findBoundaryOutcomeStepIndex(steps, 'failure', 'first');
  const lastFailIdx = findBoundaryOutcomeStepIndex(steps, 'failure', 'last');
  btnDbgFirstOk.disabled = firstOkIdx === null || idx === firstOkIdx;
  btnDbgPrevOk.disabled =
    findAdjacentOutcomeStepIndex(steps, idx, 'success', 'prev') === null;
  btnDbgNextOk.disabled =
    findAdjacentOutcomeStepIndex(steps, idx, 'success', 'next') === null;
  btnDbgLastOk.disabled = lastOkIdx === null || idx === lastOkIdx;
  btnDbgFirstFail.disabled = firstFailIdx === null || idx === firstFailIdx;
  btnDbgPrevFail.disabled =
    findAdjacentOutcomeStepIndex(steps, idx, 'failure', 'prev') === null;
  btnDbgNextFail.disabled =
    findAdjacentOutcomeStepIndex(steps, idx, 'failure', 'next') === null;
  btnDbgLastFail.disabled = lastFailIdx === null || idx === lastFailIdx;
  btnDbgFarthestFail.disabled = total === 0;
  btnDbgWorstCliff.disabled = total === 0;
}

function setActiveDebugStep(
  index: number,
  options: {
    scrollTrace?: boolean;
  } = {},
): void {
  const steps = latestResult?.debugSteps ?? [];
  if (!latestResult || steps.length === 0) return;
  const clamped = Math.max(0, Math.min(index, steps.length - 1));
  activeDebugStepIndex = clamped;
  const step = steps[clamped];

  sliderDbg.value = String(clamped);
  dbgCounterEl.textContent = `${(clamped + 1).toLocaleString()} / ${steps.length.toLocaleString()}${latestResult.debugStepsTruncated ? ' (capped)' : ''}`;
  dbgCounterEl.title = latestResult.debugStepsTruncated
    ? `Step history capped at ${steps.length.toLocaleString()} events (adjust petitparser.run.maxDebugSteps)`
    : `Step ${(clamped + 1).toLocaleString()} of ${steps.length.toLocaleString()}`;

  dbgScrollEl.hidden = false;
  dbgBodyEl.hidden = false;
  renderDebugInspector(latestResult, step);
  syncProgressSvgCursor();
  syncActiveTraceHighlight({ scrollIntoView: options.scrollTrace ?? true });
  updateDebuggerButtons();
  renderInputBackdrop();
}

function renderDebugInspector(r: RunResult, step: RunDebugStepPayload): void {
  dbgMetaEl.replaceChildren();

  const iconKind: StatusIconKind =
    step.phase === 'enter'
      ? 'enter'
      : step.outcome === 'success'
        ? 'ok'
        : step.outcome === 'aborted'
          ? 'warn'
          : 'fail';
  const statusIcon = createStatusIcon(iconKind);

  const labels = r.debugLabels ?? [];
  const stepLabel = getDebugStepLabel(step, labels);
  const labelEl = document.createElement('strong');
  labelEl.className = 'pp-mono';
  labelEl.textContent = stepLabel;

  const startLc = offsetToLineColumn(latestInput, step.startPosition);
  const endLc = offsetToLineColumn(latestInput, step.endPosition);
  const range = formatCompactInputRange(
    startLc.line,
    startLc.column,
    endLc.line,
    endLc.column,
    step.startPosition,
    step.endPosition,
  );
  const posLc = offsetToLineColumn(latestInput, step.position);
  const posRange = formatCompactInputRange(
    posLc.line,
    posLc.column,
    posLc.line,
    posLc.column,
    step.position,
    step.position,
  );

  const posEl = document.createElement('span');
  posEl.className = 'pp-trace-meta';
  if (step.phase === 'enter') {
    posEl.textContent = posRange.text;
    posEl.title = posRange.tooltip;
  } else {
    posEl.textContent = range.text;
    posEl.title = range.tooltip;
  }

  dbgMetaEl.append(statusIcon, labelEl, posEl);

  if (step.durationMicros !== undefined) {
    const durEl = document.createElement('span');
    durEl.className = 'pp-trace-meta';
    durEl.textContent = formatMicros(step.durationMicros);
    dbgMetaEl.appendChild(durEl);
  }

  if (step.visitCount > 1) {
    const btBadge = document.createElement('span');
    btBadge.className = 'pp-badge pp-badge-warn';
    btBadge.textContent = `Revisit #${step.visitCount}`;
    btBadge.title = `Visited ${step.visitCount} times at input offset ${step.startPosition}`;
    dbgMetaEl.appendChild(btBadge);
  }

  if (step.failureMessage && step.failureMessage !== stepLabel) {
    const failEl = document.createElement('span');
    failEl.className = 'pp-dbg-fail-text';
    failEl.textContent = step.failureMessage;
    dbgMetaEl.appendChild(failEl);
  } else if (step.valuePreview !== undefined) {
    const valEl = document.createElement('span');
    valEl.className = 'pp-dbg-val-text';
    valEl.textContent = `→ ${step.valuePreview}`;
    dbgMetaEl.appendChild(valEl);
  }

  const span = resolveStepSpan(r, step);
  if (span) {
    const codeLoc = formatSourceLocation(span, currentFileLabels);
    dbgMetaEl.appendChild(
      createRowActionIcons({
        onOpenCode: () => vscode.postMessage({ type: 'jumpToSpan', span }),
        codeTooltip: `Reveal parser definition in the code editor (${codeLoc.tooltip})`,
      }),
    );
  }

  dbgStackEl.replaceChildren();
  const steps = r.debugSteps ?? [];
  const callStack = reconstructDebugCallStack(steps, step.index, labels);
  const callers = callStack.slice(0, -1).reverse();
  if (callers.length === 0) {
    dbgStackEl.hidden = true;
    return;
  }
  dbgStackEl.hidden = false;

  const table = document.createElement('table');
  table.className = 'pp-table pp-parser-table';
  const caption = document.createElement('caption');
  caption.className = 'visually-hidden';
  caption.textContent = 'Active parser call stack';
  table.appendChild(caption);

  const thead = document.createElement('thead');
  const headRow = document.createElement('tr');
  for (const [colLabel, colClass] of [
    ['Parser', 'pp-parser-col'],
    ['Input Position', ''],
    ['', 'pp-actions-col'],
  ] as const) {
    const th = document.createElement('th');
    th.scope = 'col';
    if (colClass) th.className = colClass;
    th.textContent = colLabel;
    headRow.appendChild(th);
  }
  thead.appendChild(headRow);
  table.appendChild(thead);

  const tbody = document.createElement('tbody');
  for (const frame of callers) {
    const tr = document.createElement('tr');
    const frameStep = steps[frame.stepIndex];
    const frameSpan =
      (frame.spanId !== undefined
        ? (r.debugSpans ?? [])[frame.spanId]
        : undefined) ?? lookupRuleSpanByName(frame.label);
    const codeLoc = frameSpan
      ? formatSourceLocation(frameSpan, currentFileLabels)
      : null;

    const tdLabel = createParserCell(frame.label);

    const tdPos = document.createElement('td');
    tdPos.className = 'pp-mono';
    if (frameStep) {
      const lc = offsetToLineColumn(latestInput, frameStep.startPosition);
      const pos = formatInputPosition(
        lc.line,
        lc.column,
        frameStep.startPosition,
      );
      tdPos.textContent = pos.text;
      tdPos.title = pos.tooltip;
    }

    const tdActions = document.createElement('td');
    tdActions.className = 'pp-actions-col';
    tdActions.appendChild(
      createRowActionIcons({
        onDebug: () => setActiveDebugStep(frame.stepIndex),
        debugTooltip: 'Jump to this invocation in the Debug tab',
        onOpenCode: frameSpan
          ? () => vscode.postMessage({ type: 'jumpToSpan', span: frameSpan })
          : undefined,
        codeTooltip: codeLoc
          ? `Reveal parser definition in the code editor (${codeLoc.tooltip})`
          : 'Reveal parser definition in the code editor',
      }),
    );

    tr.append(tdLabel, tdPos, tdActions);
    tbody.appendChild(tr);
  }
  table.appendChild(tbody);
  dbgStackEl.appendChild(table);
}

function syncActiveTraceHighlight(options: { scrollIntoView: boolean }): void {
  if (activeTraceRowEl) {
    activeTraceRowEl.classList.remove('pp-trace-row-active');
    activeTraceRowEl = null;
  }
  if (activeTraceItemEl) {
    activeTraceItemEl.removeAttribute('aria-selected');
    activeTraceItemEl = null;
  }
  const steps = latestResult?.debugSteps ?? [];
  if (!latestResult || activeDebugStepIndex === null) return;
  const step = steps[activeDebugStepIndex];
  if (!step || step.traceId === undefined) return;
  const entry = traceRowById.get(step.traceId);
  if (!entry) return;
  entry.expandAncestors();
  entry.row.classList.add('pp-trace-row-active');
  entry.item.setAttribute('aria-selected', 'true');
  activeTraceRowEl = entry.row;
  activeTraceItemEl = entry.item;
  if (options.scrollIntoView && activeTab === 'trace') {
    entry.row.scrollIntoView({ block: 'center', inline: 'nearest' });
  }
}

btnDbgFirst.addEventListener('click', () => setActiveDebugStep(0));
btnDbgPrev.addEventListener('click', () => {
  const total = latestResult?.debugSteps?.length ?? 0;
  if (total === 0) return;
  const next =
    activeDebugStepIndex === null ? total - 1 : activeDebugStepIndex - 1;
  setActiveDebugStep(next);
});
btnDbgNext.addEventListener('click', () => {
  const total = latestResult?.debugSteps?.length ?? 0;
  if (total === 0) return;
  const next = activeDebugStepIndex === null ? 0 : activeDebugStepIndex + 1;
  setActiveDebugStep(next);
});
btnDbgLast.addEventListener('click', () => {
  const total = latestResult?.debugSteps?.length ?? 0;
  if (total > 0) setActiveDebugStep(total - 1);
});
btnDbgFirstOk.addEventListener('click', () => {
  const idx = findBoundaryOutcomeStepIndex(
    latestResult?.debugSteps ?? [],
    'success',
    'first',
  );
  if (idx !== null) setActiveDebugStep(idx);
});
btnDbgPrevOk.addEventListener('click', () => {
  const idx = findAdjacentOutcomeStepIndex(
    latestResult?.debugSteps ?? [],
    activeDebugStepIndex,
    'success',
    'prev',
  );
  if (idx !== null) setActiveDebugStep(idx);
});
btnDbgNextOk.addEventListener('click', () => {
  const idx = findAdjacentOutcomeStepIndex(
    latestResult?.debugSteps ?? [],
    activeDebugStepIndex,
    'success',
    'next',
  );
  if (idx !== null) setActiveDebugStep(idx);
});
btnDbgLastOk.addEventListener('click', () => {
  const idx = findBoundaryOutcomeStepIndex(
    latestResult?.debugSteps ?? [],
    'success',
    'last',
  );
  if (idx !== null) setActiveDebugStep(idx);
});
btnDbgFirstFail.addEventListener('click', () => {
  const idx = findBoundaryOutcomeStepIndex(
    latestResult?.debugSteps ?? [],
    'failure',
    'first',
  );
  if (idx !== null) setActiveDebugStep(idx);
});
btnDbgPrevFail.addEventListener('click', () => {
  const idx = findAdjacentOutcomeStepIndex(
    latestResult?.debugSteps ?? [],
    activeDebugStepIndex,
    'failure',
    'prev',
  );
  if (idx !== null) setActiveDebugStep(idx);
});
btnDbgNextFail.addEventListener('click', () => {
  const idx = findAdjacentOutcomeStepIndex(
    latestResult?.debugSteps ?? [],
    activeDebugStepIndex,
    'failure',
    'next',
  );
  if (idx !== null) setActiveDebugStep(idx);
});
btnDbgLastFail.addEventListener('click', () => {
  const idx = findBoundaryOutcomeStepIndex(
    latestResult?.debugSteps ?? [],
    'failure',
    'last',
  );
  if (idx !== null) setActiveDebugStep(idx);
});
sliderDbg.addEventListener('input', () => {
  const idx = Number.parseInt(sliderDbg.value, 10);
  if (Number.isInteger(idx)) {
    setActiveDebugStep(idx);
  }
});
sliderDbg.addEventListener('change', () => {
  const idx = Number.parseInt(sliderDbg.value, 10);
  if (Number.isInteger(idx)) {
    setActiveDebugStep(idx);
  }
});

btnDbgFarthestFail.addEventListener('click', () => {
  const steps = latestResult?.debugSteps ?? [];
  if (!latestResult || steps.length === 0) return;
  const idx = findFarthestFailureStepIndex(
    steps,
    activeDebugStepIndex,
    latestResult.farthestFailurePosition,
  );
  if (idx !== null) {
    setActiveDebugStep(idx);
  }
});

btnDbgWorstCliff.addEventListener('click', () => {
  const steps = latestResult?.debugSteps ?? [];
  if (!latestResult || steps.length === 0) return;
  const cliff = findWorstBacktrackCliff(
    steps,
    latestResult.debugLabels ?? [],
    latestResult.backtrackHotspots,
  );
  if (cliff) {
    setActiveDebugStep(cliff.index);
  }
});

window.addEventListener('keydown', (ev: KeyboardEvent) => {
  if (!ev.altKey || ev.ctrlKey || ev.metaKey) return;
  if (
    ev.target instanceof HTMLTextAreaElement ||
    ev.target instanceof HTMLSelectElement ||
    (ev.target instanceof HTMLInputElement && ev.target.type !== 'range')
  ) {
    return;
  }
  const steps = latestResult?.debugSteps ?? [];
  if (!latestResult || steps.length === 0) return;
  if (ev.key === 'ArrowRight') {
    ev.preventDefault();
    const next = activeDebugStepIndex === null ? 0 : activeDebugStepIndex + 1;
    setActiveDebugStep(next);
  } else if (ev.key === 'ArrowLeft') {
    ev.preventDefault();
    const prev =
      activeDebugStepIndex === null
        ? steps.length - 1
        : activeDebugStepIndex - 1;
    setActiveDebugStep(prev);
  }
});

function collectDisambiguatedFileLabels(r: RunResult): Map<string, string> {
  const paths: string[] = [];
  const collectTrace = (nodes: readonly RunTraceNodePayload[]): void => {
    for (const node of nodes) {
      if (node.originSpan?.filePath) paths.push(node.originSpan.filePath);
      if (node.children) collectTrace(node.children);
    }
  };
  for (const err of r.fatalErrors ?? []) {
    if (err.span?.filePath) paths.push(err.span.filePath);
  }
  for (const lim of r.staticLimitations ?? []) {
    if (lim.span?.filePath) paths.push(lim.span.filePath);
  }
  collectTrace(r.trace ?? []);
  for (const d of r.diagnose ?? []) {
    if (d.originSpan?.filePath) paths.push(d.originSpan.filePath);
  }
  for (const p of r.profile ?? []) {
    if (p.originSpan?.filePath) paths.push(p.originSpan.filePath);
  }
  for (const b of r.backtrackHotspots ?? []) {
    if (b.originSpan?.filePath) paths.push(b.originSpan.filePath);
  }
  for (const span of r.debugSpans ?? []) {
    if (span.filePath) paths.push(span.filePath);
  }
  return buildDisambiguatedFileLabels(paths);
}

function createJumpButton(span: SpanPayload): HTMLButtonElement {
  const loc = formatSourceLocation(span, currentFileLabels);
  const btn = document.createElement('button');
  btn.type = 'button';
  btn.className = 'pp-link-btn pp-mono';
  btn.textContent = loc.text;
  btn.title = `Reveal in code editor (${loc.tooltip})`;
  btn.addEventListener('click', () => {
    vscode.postMessage({ type: 'jumpToSpan', span });
  });
  return btn;
}

window.addEventListener('message', (event: MessageEvent<HostMessage>) => {
  const msg = event.data;
  if (!msg || typeof msg !== 'object') return;

  if (msg.type === 'targets') {
    errorEl.hidden = true;
    latestInspect = msg.inspect;
    traceFilterEl.value = '';
    traceFilterQuery = '';
    syncHostState(msg.state);
    renderInputBackdrop();
    return;
  }

  if (msg.type === 'running') {
    const runMode = msg.mode ?? activeMode;
    setRunStatus(
      null,
      runMode === 'live' ? 'Running in Live mode...' : 'Running in Static mode...',
      'Running…',
    );
    return;
  }

  if (msg.type === 'modeNotice') {
    updateModeUi(msg.mode);
    if (msg.labeledOnly !== undefined) {
      updateLabeledOnlyUi(msg.labeledOnly);
    }
    renderLiveNotice(msg.notice);
    return;
  }

  if (msg.type === 'examples') {
    examples = normalizeExamples(msg.examples);
    renderExampleOptions();
    updateInputMeta();
    return;
  }

  if (msg.type === 'dirtyNotice') {
    if (msg.hasUnsavedChanges) {
      renderLiveNotice({
        kind: 'dirty',
        message:
          'Unsaved changes in Dart source — Live mode executes saved disk files. Save to refresh.',
        canSaveFile: true,
      });
    } else {
      renderLiveNotice(null);
    }
    return;
  }

  if (msg.type === 'error') {
    latestResultInput = null;
    activeDebugStepIndex = null;
    progressSvgEl = null;
    progressCursorLine = null;
    progressCursorDot = null;
    dbgProgressWrapEl.replaceChildren();
    renderProgressLegend(null);
    dbgProgressEl.removeAttribute('title');
    dbgProgressEl.hidden = true;
    dbgScrollEl.hidden = true;
    dbgControlsEl.hidden = true;
    dbgBodyEl.hidden = true;
    dbgEmptyEl.hidden = false;
    dbgEmptyEl.textContent = 'Fix the error above and re-run to debug.';
    syncActiveTraceHighlight({ scrollIntoView: false });
    renderInputBackdrop();
    errorEl.textContent = msg.message;
    errorEl.hidden = false;
    setRunStatus('fail', msg.message, 'Error');
    return;
  }

  if (msg.type === 'result') {
    errorEl.hidden = true;
    syncHostState(msg.state);
    if (msg.inspect !== undefined && msg.inspect !== null) {
      latestInspect = msg.inspect;
    }
    latestResult = msg.result;
    latestInput = msg.state.input;
    latestResultInput = normalizeLineEndings(msg.state.input);
    currentFileLabels = collectDisambiguatedFileLabels(msg.result);
    updateRunStatus(msg.result);
    populateDebuggerForResult(msg.result);
    dirtyTabs.add('result');
    dirtyTabs.add('debug');
    dirtyTabs.add('trace');
    dirtyTabs.add('diagnose');
    dirtyTabs.add('profile');
    dirtyTabs.add('backtrack');
    renderActiveTabIfDirty();
    if (
      activeTab === 'debug' &&
      (msg.result.debugSteps?.length ?? 0) > 0 &&
      activeDebugStepIndex === null
    ) {
      setActiveDebugStep(0, { scrollTrace: false });
    } else {
      renderInputBackdrop();
    }
  }
});

renderExampleOptions();
updateInputMeta();
vscode.postMessage({ type: 'ready' });
