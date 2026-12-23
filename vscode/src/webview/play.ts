import type {
  GenerateSamplesResult,
  InspectGrammarResult,
  LiveDartReflectionPayload,
  LiveDartValueTreeNode,
  PlayDebugStepPayload,
  PlayMode,
  PlayResult,
  PlayTraceNodePayload,
  SpanPayload,
} from '../types';
import {
  computeHeatmapLevel,
  parseSafeSvgElement,
} from './canvasController';
import {
  buildDisambiguatedFileLabels,
  formatInputPosition,
  formatInputRange,
  formatMicros,
  formatSourceLocation,
} from './playFormat';
import {
  buildSortableTableHead,
  TableSortState,
  wireSortableTable,
} from './sortableTable';
import { wireAccessibleTabs } from './tabs';
import {
  buildSynchronizedInputSegments,
  findFarthestFailureStepIndex,
  findNearestStepIndexForProgressStep,
  findNextBreakpointStepIndex,
  findStepIndexForTraceId,
  findWorstBacktrackCliff,
  mapProgressXToStep,
  offsetToLineColumn,
} from './timeTravel';

interface VsCodeApi {
  postMessage(message: unknown): void;
  getState<T>(): T | undefined;
  setState<T>(state: T): void;
}

declare function acquireVsCodeApi(): VsCodeApi;

type PlayTab =
  | 'result'
  | 'debug'
  | 'trace'
  | 'diagnose'
  | 'profile'
  | 'backtrack';

const VALID_PLAY_TABS = new Set<PlayTab>([
  'result',
  'debug',
  'trace',
  'diagnose',
  'profile',
  'backtrack',
]);

function normalizePersistedTab(value: unknown): PlayTab {
  if (value === 'progress') return 'debug';
  if (typeof value === 'string' && VALID_PLAY_TABS.has(value as PlayTab)) {
    return value as PlayTab;
  }
  return 'result';
}

interface PersistedPlayState {
  tab: PlayTab;
  history: string[];
  breakpoints?: string[];
}

interface HostTargetState {
  filePath: string;
  grammarName?: string;
  ruleName?: string;
  parserName?: string;
  mode: PlayMode;
  labeledOnly: boolean;
  pinned?: boolean;
  input: string;
}

interface ModeNoticePayload {
  kind: 'untrusted' | 'opt_in' | 'ineligible' | 'dirty';
  reasonKind?: string;
  message: string;
  canConfigureFactory?: boolean;
  canManageTrust?: boolean;
  canSaveFile?: boolean;
}

type HostMessage =
  | {
      type: 'targets';
      state: HostTargetState;
      inspect: InspectGrammarResult;
      clearGenerated?: boolean;
    }
  | { type: 'running'; mode?: PlayMode }
  | { type: 'modeNotice'; mode: PlayMode; notice: ModeNoticePayload | null }
  | {
      type: 'dirtyNotice';
      hasUnsavedChanges: boolean;
      unsavedFiles: string[];
    }
  | { type: 'generatingSample'; busy: boolean }
  | {
      type: 'generatedSamples';
      state: HostTargetState;
      result: GenerateSamplesResult;
      selectedIndex: number;
    }
  | {
      type: 'result';
      state: HostTargetState;
      inspect?: InspectGrammarResult | null;
      result: PlayResult;
    }
  | { type: 'error'; message: string };

const MAX_HISTORY = 12;
const SVG_NS = 'http://www.w3.org/2000/svg';

const vscode = acquireVsCodeApi();
const rawPersisted = vscode.getState<Partial<PersistedPlayState> | null>();
const persisted: PersistedPlayState = {
  tab: normalizePersistedTab(rawPersisted?.tab),
  history: Array.isArray(rawPersisted?.history)
    ? rawPersisted.history.filter((x): x is string => typeof x === 'string')
    : [],
  breakpoints: Array.isArray(rawPersisted?.breakpoints)
    ? rawPersisted.breakpoints.filter((x): x is string => typeof x === 'string')
    : [],
};

const btnModeStatic = document.getElementById(
  'play-mode-static',
) as HTMLButtonElement;
const btnModeLive = document.getElementById(
  'play-mode-live',
) as HTMLButtonElement;
const modeBadgeEl = document.getElementById('play-mode-badge')!;
const btnLabeledOnly = document.getElementById(
  'play-labeled-only',
) as HTMLButtonElement;
const btnRun = document.getElementById('play-run') as HTMLButtonElement;
const btnDebugDart = document.getElementById(
  'play-debug-dart',
) as HTMLButtonElement;
const btnGenerate = document.getElementById(
  'play-generate',
) as HTMLButtonElement;
const wrapGenerated = document.getElementById('play-generated-wrap')!;
const selGenerated = document.getElementById(
  'play-generated',
) as HTMLSelectElement;
const btnClear = document.getElementById('play-clear') as HTMLButtonElement;
const selHistory = document.getElementById('play-history') as HTMLSelectElement;
const inputEl = document.getElementById('play-input') as HTMLTextAreaElement;
const inputMetaEl = document.getElementById('play-input-meta')!;

const liveNoticeEl = document.getElementById('play-live-notice')!;
const transparencyEl = document.getElementById('play-transparency')!;
const errorEl = document.getElementById('play-error')!;
const summaryEl = document.getElementById('play-summary')!;
const tableStatusEl = document.getElementById('play-table-status')!;

const countDiagnoseEl = document.getElementById('play-count-diagnose')!;
const countBacktrackEl = document.getElementById('play-count-backtrack')!;

// Trace toolbar elements
const traceToolbarEl = document.getElementById('play-trace-toolbar')!;
const traceFilterEl = document.getElementById(
  'play-trace-filter',
) as HTMLInputElement;
const btnTraceExpand = document.getElementById(
  'play-trace-expand',
) as HTMLButtonElement;
const btnTraceCollapse = document.getElementById(
  'play-trace-collapse',
) as HTMLButtonElement;
const traceCountEl = document.getElementById('play-trace-count')!;

// Debug tab elements (Time-Travel Debugger + integrated Progress Timeline)
const dbgEmptyEl = document.getElementById('play-dbg-empty')!;
const dbgWorkspaceEl = document.getElementById('play-dbg-workspace')!;
const dbgBpCardEl = document.getElementById('play-dbg-bp-card')!;
const dbgProgressHintEl = document.getElementById('play-dbg-progress-hint')!;
const btnDbgFirst = document.getElementById(
  'play-dbg-first',
) as HTMLButtonElement;
const btnDbgPrev = document.getElementById(
  'play-dbg-prev',
) as HTMLButtonElement;
const sliderDbg = document.getElementById(
  'play-dbg-slider',
) as HTMLInputElement;
const btnDbgNext = document.getElementById(
  'play-dbg-next',
) as HTMLButtonElement;
const btnDbgLast = document.getElementById(
  'play-dbg-last',
) as HTMLButtonElement;
const dbgCounterEl = document.getElementById('play-dbg-counter')!;
const btnDbgFarthestFail = document.getElementById(
  'play-dbg-farthest-fail',
) as HTMLButtonElement;
const btnDbgWorstCliff = document.getElementById(
  'play-dbg-worst-cliff',
) as HTMLButtonElement;
const btnDbgExit = document.getElementById(
  'play-dbg-exit',
) as HTMLButtonElement;
const selDbgBpProduction = document.getElementById(
  'play-dbg-bp-production',
) as HTMLSelectElement;
const btnDbgBpToggle = document.getElementById(
  'play-dbg-bp-toggle',
) as HTMLButtonElement;
const btnDbgBpPrev = document.getElementById(
  'play-dbg-bp-prev',
) as HTMLButtonElement;
const btnDbgBpNext = document.getElementById(
  'play-dbg-bp-next',
) as HTMLButtonElement;
const dbgBpListEl = document.getElementById('play-dbg-bp-list')!;
const dbgNoteEl = document.getElementById('play-dbg-note')!;
const dbgInspectorEl = document.getElementById('play-dbg-inspector')!;
const dbgMetaEl = document.getElementById('play-dbg-meta')!;
const dbgInputEl = document.getElementById('play-dbg-input')!;
const dbgStackEl = document.getElementById('play-dbg-stack')!;
const dbgProgressCardEl = document.getElementById('play-dbg-progress-card')!;
const dbgProgressWrapEl = document.getElementById('play-dbg-progress-wrap')!;

const contentEls: Record<PlayTab, HTMLElement> = {
  result: document.getElementById('play-content-result')!,
  debug: document.getElementById('play-content-debug')!,
  trace: document.getElementById('play-content-trace')!,
  diagnose: document.getElementById('play-content-diagnose')!,
  profile: document.getElementById('play-content-profile')!,
  backtrack: document.getElementById('play-content-backtrack')!,
};

let activeTab: PlayTab = persisted.tab;
let activeMode: PlayMode = 'static';
let labeledOnly = true;
let history: string[] = [...persisted.history];
const breakpointProductions = new Set<string>(persisted.breakpoints ?? []);
let latestResult: PlayResult | null = null;
let latestInput = '';
let latestGenerationNote: string | null = null;
let currentFileLabels: Map<string, string> = new Map();
const tableSortState = new Map<string, TableSortState>();
let activeDebugStepIndex: number | null = null;
let suppressAutoSelectDebugStep = false;
let activeTraceRowEl: HTMLElement | null = null;
let traceFilterQuery = '';
const traceRowById = new Map<
  number,
  { row: HTMLElement; expandAncestors: () => void }
>();
const traceExpandControllers: Array<(expanded: boolean) => void> = [];
let progressSvgEl: SVGSVGElement | null = null;
let progressCursorLine: SVGLineElement | null = null;
let progressCursorDot: SVGCircleElement | null = null;
let debounceTimer: number | undefined;
let debugHostSyncTimer: number | undefined;
let pendingDebugHostMessage: Record<string, unknown> | null = null;

// Dirty-flag lazy rendering: only render the active tab on updates!
const dirtyTabs = new Set<PlayTab>([
  'result',
  'debug',
  'trace',
  'diagnose',
  'profile',
  'backtrack',
]);

const tabsController = wireAccessibleTabs<PlayTab>({
  tablist: document.getElementById('play-tablist')!,
  tabs: [
    document.getElementById('play-tab-result') as HTMLButtonElement,
    document.getElementById('play-tab-debug') as HTMLButtonElement,
    document.getElementById('play-tab-trace') as HTMLButtonElement,
    document.getElementById('play-tab-diagnose') as HTMLButtonElement,
    document.getElementById('play-tab-profile') as HTMLButtonElement,
    document.getElementById('play-tab-backtrack') as HTMLButtonElement,
  ],
  panels: new Map<PlayTab, HTMLElement>([
    ['result', document.getElementById('play-panel-result')!],
    ['debug', document.getElementById('play-panel-debug')!],
    ['trace', document.getElementById('play-panel-trace')!],
    ['diagnose', document.getElementById('play-panel-diagnose')!],
    ['profile', document.getElementById('play-panel-profile')!],
    ['backtrack', document.getElementById('play-panel-backtrack')!],
  ]),
  initialTab: activeTab,
  onSelect: (tab) => {
    activeTab = tab;
    saveState();
    renderActiveTabIfDirty();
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
  },
});

function saveState(): void {
  vscode.setState<PersistedPlayState>({
    tab: activeTab,
    history,
    breakpoints: [...breakpointProductions],
  });
}

function updateInputMeta(): void {
  const text = inputEl.value;
  const chars = text.length;
  const lines = text.length === 0 ? 0 : text.split(/\r\n|\r|\n/).length;
  inputMetaEl.textContent =
    lines > 1
      ? `${chars.toLocaleString()} chars · ${lines} lines`
      : `${chars.toLocaleString()} ${chars === 1 ? 'char' : 'chars'}`;
  btnClear.disabled = chars === 0;
}

function updateLabeledOnlyUi(enabled: boolean): void {
  labeledOnly = enabled;
  btnLabeledOnly.setAttribute('aria-checked', String(enabled));
}

function recordHistory(sample: string): void {
  if (!sample.trim()) return;
  history = [sample, ...history.filter((h) => h !== sample)].slice(
    0,
    MAX_HISTORY,
  );
  saveState();
  renderHistoryOptions();
}

function renderHistoryOptions(): void {
  selHistory.replaceChildren();
  const placeholder = document.createElement('option');
  placeholder.value = '';
  placeholder.textContent =
    history.length > 0 ? `History (${history.length})...` : 'History...';
  selHistory.appendChild(placeholder);
  selHistory.disabled = history.length === 0;

  history.forEach((item, index) => {
    const opt = document.createElement('option');
    opt.value = String(index);
    const preview = item.replace(/\n/g, '↵');
    opt.textContent = preview.length > 48 ? `${preview.slice(0, 48)}…` : preview;
    selHistory.appendChild(opt);
  });
}

function postRun(recordSample: boolean): void {
  const input = inputEl.value;
  latestInput = input;
  updateInputMeta();
  if (recordSample) {
    recordHistory(input);
  }
  vscode.postMessage({
    type: 'run',
    input,
    labeledOnly,
  });
}

function updateModeUi(
  mode: PlayMode,
  options: { warmReused?: boolean } = {},
): void {
  activeMode = mode;
  btnModeStatic.setAttribute('aria-checked', String(mode === 'static'));
  btnModeLive.setAttribute('aria-checked', String(mode === 'live'));

  if (mode === 'live' && options.warmReused !== undefined) {
    modeBadgeEl.className = 'pp-badge pp-badge-ok';
    modeBadgeEl.textContent = options.warmReused ? 'warm' : 'cold';
    modeBadgeEl.title = options.warmReused
      ? 'Reused warm Live Dart runner'
      : 'Compiled fresh Live Dart runner';
    modeBadgeEl.hidden = false;
  } else {
    modeBadgeEl.hidden = true;
  }
}

function renderLiveNotice(notice: ModeNoticePayload | null): void {
  liveNoticeEl.replaceChildren();
  if (!notice) {
    liveNoticeEl.hidden = true;
    return;
  }
  const textSpan = document.createElement('span');
  textSpan.textContent = notice.message;
  liveNoticeEl.appendChild(textSpan);

  const actions = document.createElement('span');
  actions.className = 'pp-banner-actions';

  if (notice.canManageTrust) {
    const trustBtn = document.createElement('button');
    trustBtn.type = 'button';
    trustBtn.textContent = 'Manage Workspace Trust';
    trustBtn.addEventListener('click', () => {
      vscode.postMessage({ type: 'manageWorkspaceTrust' });
    });
    actions.appendChild(trustBtn);
  }
  if (notice.canConfigureFactory) {
    const factoryBtn = document.createElement('button');
    factoryBtn.type = 'button';
    factoryBtn.textContent = 'Configure Factory...';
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
    saveBtn.addEventListener('click', () => {
      vscode.postMessage({ type: 'saveAndRefresh' });
    });
    actions.appendChild(saveBtn);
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
    const targetMode: PlayMode = activeMode === 'static' ? 'live' : 'static';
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
  latestGenerationNote = null;
  updateInputMeta();
  window.clearTimeout(debounceTimer);
  debounceTimer = window.setTimeout(() => postRun(false), 180);
});

inputEl.addEventListener('keydown', (ev: KeyboardEvent) => {
  if ((ev.ctrlKey || ev.metaKey) && ev.key === 'Enter') {
    ev.preventDefault();
    window.clearTimeout(debounceTimer);
    postRun(true);
  }
});

btnRun.addEventListener('click', () => {
  window.clearTimeout(debounceTimer);
  postRun(true);
});

btnDebugDart.addEventListener('click', () => {
  window.clearTimeout(debounceTimer);
  vscode.postMessage({ type: 'debugInDart', input: inputEl.value });
});

btnClear.addEventListener('click', () => {
  latestGenerationNote = null;
  inputEl.value = '';
  updateInputMeta();
  postRun(false);
  inputEl.focus();
});

btnGenerate.addEventListener('click', () => {
  window.clearTimeout(debounceTimer);
  vscode.postMessage({ type: 'generateSample' });
});

selGenerated.addEventListener('change', () => {
  const idx = Number.parseInt(selGenerated.value, 10);
  if (Number.isInteger(idx) && idx >= 0) {
    vscode.postMessage({ type: 'selectGeneratedSample', index: idx });
  }
});

selHistory.addEventListener('change', () => {
  const idx = Number.parseInt(selHistory.value, 10);
  if (Number.isInteger(idx) && history[idx] !== undefined) {
    inputEl.value = history[idx];
    updateInputMeta();
    selHistory.value = '';
    postRun(false);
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

function syncHostState(state: HostTargetState): void {
  updateLabeledOnlyUi(state.labeledOnly);
  updateModeUi(state.mode ?? 'static');
  if (inputEl.value !== state.input && document.activeElement !== inputEl) {
    inputEl.value = state.input;
    latestInput = state.input;
    updateInputMeta();
  }
}

function updateTabCounts(r: PlayResult): void {
  const diagCount = (r.diagnose ?? []).length;
  countDiagnoseEl.textContent = String(diagCount);
  countDiagnoseEl.hidden = diagCount === 0;

  const btCount = (r.backtrackHotspots ?? []).length;
  countBacktrackEl.textContent = String(btCount);
  countBacktrackEl.hidden = btCount === 0;
}

function updateSummaryAndBanners(r: PlayResult): void {
  const isLive = r.mode === 'live';
  const fatalErrors = r.fatalErrors ?? [];
  const skippedActionKinds = r.skippedActionKinds ?? [];

  updateModeUi(isLive ? 'live' : 'static', {
    warmReused: isLive ? r.warmRunnerReused : undefined,
  });
  updateTabCounts(r);

  if (isLive && r.hasUnsavedChanges) {
    renderLiveNotice({
      kind: 'dirty',
      message:
        'Unsaved changes detected — Live Dart executes saved disk files. Save to refresh.',
      canSaveFile: true,
    });
  } else if (isLive) {
    renderLiveNotice(null);
  }

  const notes: string[] = [];
  if (latestGenerationNote) {
    notes.push(latestGenerationNote);
  }
  if (!isLive && r.hasOpaque) {
    notes.push(
      'Opaque parser placeholder(s) present (dynamic/custom Dart code not executed)',
    );
  }
  if (!isLive && skippedActionKinds.length > 0) {
    notes.push(`Skipped runtime actions: ${skippedActionKinds.join(', ')}`);
  }
  if (notes.length > 0) {
    transparencyEl.textContent =
      !isLive && (r.hasOpaque || skippedActionKinds.length > 0)
        ? `Static Mode: ${notes.join(' · ')}. Switch to Live Dart for real execution.`
        : notes.join(' · ');
    transparencyEl.hidden = false;
  } else {
    transparencyEl.hidden = true;
  }

  summaryEl.replaceChildren();

  const statusBadge = document.createElement('span');
  statusBadge.className = 'pp-badge';
  if (fatalErrors.length > 0) {
    statusBadge.classList.add('pp-badge-err');
    statusBadge.textContent = 'Blocked (Fatal Lint)';
  } else if (r.runtimeError) {
    statusBadge.classList.add('pp-badge-err');
    statusBadge.textContent = 'Runtime Exception';
  } else if (r.abortedByStepBudget) {
    statusBadge.classList.add('pp-badge-err');
    statusBadge.textContent = 'Step Budget Aborted';
  } else if (r.isSuccess && r.isFullMatch) {
    statusBadge.classList.add('pp-badge-ok');
    statusBadge.textContent = 'Full Match';
  } else if (r.isSuccess) {
    statusBadge.classList.add('pp-badge-warn');
    statusBadge.textContent = `Partial Match (${r.matchedPosition}/${r.inputLength}, ${r.trailingLength} trailing)`;
  } else {
    statusBadge.classList.add('pp-badge-err');
    const pos =
      r.failureLine !== undefined && r.failureColumn !== undefined
        ? formatInputPosition(r.failureLine, r.failureColumn, r.failurePosition)
        : formatInputPosition(
            offsetToLineColumn(latestInput, r.failurePosition ?? 0).line,
            offsetToLineColumn(latestInput, r.failurePosition ?? 0).column,
            r.failurePosition ?? 0,
          );
    statusBadge.textContent = `Failure at ${pos.text}`;
    statusBadge.title = pos.tooltip;
  }

  const stepsEl = document.createElement('span');
  stepsEl.className = 'pp-mono';
  stepsEl.textContent = `${(r.totalSteps ?? 0).toLocaleString()} steps`;

  summaryEl.append(statusBadge, stepsEl);

  if (r.durationMicros !== undefined) {
    const timeEl = document.createElement('span');
    timeEl.className = 'pp-mono';
    timeEl.textContent = formatMicros(r.durationMicros);
    summaryEl.appendChild(timeEl);
  }

  if (isLive && r.valueType) {
    const typeBadge = document.createElement('span');
    typeBadge.className = 'pp-badge pp-mono';
    typeBadge.textContent = r.valueType;
    summaryEl.appendChild(typeBadge);
  }

  if (isLive && r.liveReflection) {
    const reflBadge = document.createElement('span');
    reflBadge.className = 'pp-badge';
    const issueCount = r.liveReflection.linterIssues.length;
    reflBadge.textContent = `${r.liveReflection.nodeCount} nodes · ${issueCount} lint${issueCount === 1 ? '' : 's'}`;
    summaryEl.appendChild(reflBadge);
  }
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
// Result Tab
// ---------------------------------------------------------------------------

function renderResultTab(r: PlayResult): void {
  const container = contentEls.result;
  container.replaceChildren();
  const fatalErrors = r.fatalErrors ?? [];

  if (fatalErrors.length > 0) {
    const heading = document.createElement('h2');
    heading.className = 'pp-result-heading';
    heading.textContent = 'Execution blocked by fatal grammar errors';
    container.appendChild(heading);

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
    container.appendChild(list);
    if (r.mode === 'live' && r.liveReflection) {
      container.appendChild(renderLiveReflectionCard(r.liveReflection));
    }
    return;
  }

  if (r.abortedByStepBudget) {
    const notice = document.createElement('p');
    notice.className = 'pp-banner pp-banner-error';
    notice.textContent = `Execution aborted after ${(r.totalSteps ?? 0).toLocaleString()} steps to prevent runaway backtracking. Partial Debug, Trace, and Backtrack diagnostics are available in the other tabs.`;
    container.appendChild(notice);
  }

  // Input slice preview
  const sliceBox = document.createElement('div');
  sliceBox.className = 'pp-slice-box';
  if (latestInput.length === 0) {
    sliceBox.textContent = '(empty input)';
  } else if (r.isSuccess) {
    const matched = document.createElement('span');
    matched.className = 'pp-slice-matched';
    matched.textContent = latestInput.slice(0, r.matchedPosition);
    sliceBox.appendChild(matched);
    if (r.trailingLength > 0) {
      const trailing = document.createElement('span');
      trailing.className = 'pp-slice-trailing';
      trailing.textContent = latestInput.slice(r.matchedPosition);
      sliceBox.appendChild(trailing);
    }
  } else {
    const pos = Math.min(
      latestInput.length,
      Math.max(0, r.failurePosition ?? 0),
    );
    sliceBox.appendChild(document.createTextNode(latestInput.slice(0, pos)));
    const marker = document.createElement('span');
    marker.className = 'pp-slice-fail-pos';
    marker.textContent = pos < latestInput.length ? latestInput[pos] : '⏎';
    sliceBox.appendChild(marker);
    if (pos + 1 < latestInput.length) {
      sliceBox.appendChild(document.createTextNode(latestInput.slice(pos + 1)));
    }
  }
  container.appendChild(sliceBox);

  if (r.isSuccess) {
    const isLive = r.mode === 'live';
    if (isLive && r.valueTree) {
      const astCard = document.createElement('section');
      astCard.className = 'pp-section-card';
      const astHeader = document.createElement('div');
      astHeader.className = 'pp-section-heading';
      const astTitle = document.createElement('span');
      astTitle.textContent = 'Parsed Value Tree';
      const typeBadge = document.createElement('span');
      typeBadge.className = 'pp-badge pp-mono';
      typeBadge.textContent = r.valueType ?? r.valueTree.type;
      astHeader.append(astTitle, typeBadge);
      astCard.appendChild(astHeader);

      const treeList = document.createElement('ul');
      treeList.className = 'pp-trace-list pp-trace-root';
      treeList.setAttribute('role', 'tree');
      treeList.setAttribute('aria-label', 'Parsed value tree');
      treeList.appendChild(buildAstTreeItem(r.valueTree, 0));
      astCard.appendChild(treeList);

      const rawLabel = document.createElement('div');
      rawLabel.className = 'pp-muted-label';
      rawLabel.textContent = 'toString()';
      const pre = document.createElement('pre');
      pre.className = 'pp-slice-box';
      pre.textContent = r.valuePreview ?? 'null';
      astCard.append(rawLabel, pre);
      container.appendChild(astCard);
    } else {
      const label = document.createElement('div');
      label.className = 'pp-muted-label';
      label.textContent = isLive
        ? `Value (${r.valueType ?? 'Live Dart'})`
        : 'Value';
      const pre = document.createElement('pre');
      pre.className = 'pp-slice-box';
      pre.textContent = r.valuePreview ?? 'null';
      container.append(label, pre);
    }
  } else {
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
    container.appendChild(msg);
  }

  if (r.printedLines && r.printedLines.length > 0) {
    const printCard = document.createElement('section');
    printCard.className = 'pp-section-card';
    const heading = document.createElement('div');
    heading.className = 'pp-section-heading';
    heading.textContent = `Captured print() output (${r.printedLines.length})`;
    const pre = document.createElement('pre');
    pre.className = 'pp-slice-box';
    pre.textContent = r.printedLines.join('\n');
    printCard.append(heading, pre);
    container.appendChild(printCard);
  }

  if (r.liveReflection) {
    container.appendChild(renderLiveReflectionCard(r.liveReflection));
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

function buildAstTreeItem(
  node: LiveDartValueTreeNode,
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
      toggle.setAttribute('aria-expanded', String(expanded));
      toggle.setAttribute('aria-label', expanded ? 'Collapse' : 'Expand');
    }
    if (childList) {
      childList.hidden = !expanded;
    }
  };

  if (hasChildren) {
    toggle = document.createElement('button');
    toggle.type = 'button';
    toggle.className = 'pp-tree-twistie';
    toggle.setAttribute('aria-expanded', String(expanded));
    toggle.setAttribute('aria-label', expanded ? 'Collapse' : 'Expand');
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
  summarySpan.className = 'pp-mono';
  summarySpan.textContent = node.summary;

  row.append(typeEl, summarySpan);
  li.appendChild(row);

  if (hasChildren && node.children) {
    childList = document.createElement('ul');
    childList.className = 'pp-trace-list';
    childList.setAttribute('role', 'group');
    childList.hidden = !expanded;
    for (const child of node.children) {
      childList.appendChild(buildAstTreeItem(child, depth + 1));
    }
    li.appendChild(childList);
  }

  return li;
}

function renderLiveReflectionCard(refl: LiveDartReflectionPayload): HTMLElement {
  const card = document.createElement('section');
  card.className = 'pp-section-card';

  const header = document.createElement('div');
  header.className = 'pp-section-heading';
  const title = document.createElement('span');
  title.textContent = 'Live Parser Analysis';
  const meta = document.createElement('span');
  meta.className = 'pp-mono';
  meta.textContent = `${refl.nodeCount} nodes · ${refl.isRootNullable ? 'nullable ε' : 'non-nullable'} · ${refl.cycleCount} cyclic`;
  header.append(title, meta);
  card.appendChild(header);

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
    card.append(lbl, list);
  };

  renderChips('First consumers', refl.firstSet);
  renderChips('Following consumers', refl.followSet);

  const lintLabel = document.createElement('div');
  lintLabel.className = 'pp-muted-label';
  lintLabel.textContent = `Linter findings (${refl.linterIssues.length})`;
  card.appendChild(lintLabel);

  if (refl.linterIssues.length === 0) {
    const ok = document.createElement('span');
    ok.className = 'pp-badge pp-badge-ok';
    ok.textContent = '0 linter issues';
    card.appendChild(ok);
  } else {
    const tableId = 'play-table-live-lint';
    const table = document.createElement('table');
    table.id = tableId;
    table.className = 'pp-table';
    const caption = document.createElement('caption');
    caption.className = 'visually-hidden';
    caption.textContent = 'Live linter findings';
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
    wrap.setAttribute('role', 'region');
    wrap.setAttribute('aria-label', 'Live linter findings');
    wrap.appendChild(table);
    card.appendChild(wrap);
  }

  return card;
}

// ---------------------------------------------------------------------------
// Debug Tab (Time-Travel Debugger + Integrated Progress Timeline)
// ---------------------------------------------------------------------------

function renderDebugTab(r: PlayResult): void {
  progressSvgEl = null;
  progressCursorLine = null;
  progressCursorDot = null;
  dbgProgressWrapEl.replaceChildren();

  const steps = r.debugSteps ?? [];
  const fatalErrors = r.fatalErrors ?? [];
  const hasSteps = steps.length > 0;

  if (r.progressSvg) {
    const parsed = parseSafeSvgElement(r.progressSvg);
    if (parsed) {
      if (hasSteps) {
        parsed.classList.add('pp-progress-scrubbable');
        wireProgressSvgScrubbing(parsed);
        dbgProgressHintEl.textContent = 'Click or drag to scrub';
      } else {
        dbgProgressHintEl.textContent = 'Read-only (no debug steps recorded)';
      }
      progressSvgEl = parsed;
      dbgProgressWrapEl.appendChild(parsed);
      dbgProgressCardEl.hidden = false;
    } else {
      dbgProgressCardEl.hidden = true;
    }
  } else {
    dbgProgressCardEl.hidden = true;
  }

  if (!hasSteps) {
    dbgWorkspaceEl.hidden = true;
    dbgBpCardEl.hidden = true;
    dbgEmptyEl.hidden = false;
    dbgEmptyEl.textContent =
      fatalErrors.length > 0
        ? 'Execution was blocked by fatal grammar errors; no debug steps were recorded.'
        : 'No debug steps recorded (set petitparser.play.maxDebugSteps > 0 to enable time-travel debugging).';
    return;
  }

  dbgEmptyEl.hidden = true;
  dbgWorkspaceEl.hidden = false;
  dbgBpCardEl.hidden = false;
  syncProgressSvgCursor();

  if (activeDebugStepIndex !== null && steps[activeDebugStepIndex]) {
    dbgInspectorEl.hidden = false;
    renderDebugInspector(r, steps[activeDebugStepIndex]);
  }
}

// ---------------------------------------------------------------------------
// Trace Tab
// ---------------------------------------------------------------------------

function countTraceNodes(nodes: readonly PlayTraceNodePayload[]): number {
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
  nodes: readonly PlayTraceNodePayload[],
  query: string,
): PlayTraceNodePayload[] {
  if (!query) return [...nodes];
  const out: PlayTraceNodePayload[] = [];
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

function renderTraceTab(r: PlayResult): void {
  const container = contentEls.trace;
  container.replaceChildren();
  traceRowById.clear();
  traceExpandControllers.length = 0;
  activeTraceRowEl = null;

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

  if (r.traceTruncated) {
    const note = document.createElement('p');
    note.className = 'pp-banner pp-banner-warning';
    note.textContent = 'Trace output was truncated for display.';
    container.appendChild(note);
  }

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
  syncActiveTraceHighlight({ scrollIntoView: false });
}

function buildTraceItem(
  node: PlayTraceNodePayload,
  depth: number,
  expandParent: () => void,
  forceExpand: boolean,
  hasDebugSteps: boolean,
): HTMLLIElement {
  const li = document.createElement('li');
  li.setAttribute('role', 'treeitem');
  const row = document.createElement('div');
  row.className = hasDebugSteps
    ? 'pp-trace-row'
    : 'pp-trace-row pp-trace-row-static';
  row.dataset.traceId = String(node.id);
  if (hasDebugSteps) {
    row.title = 'Click to inspect this step in the Debug tab';
  }

  const hasChildren = Boolean(node.children && node.children.length > 0);
  let childList: HTMLUListElement | null = null;
  let toggleBtn: HTMLButtonElement | null = null;
  let expanded = forceExpand || depth < 2;

  const setExpanded = (next: boolean): void => {
    expanded = next;
    if (toggleBtn) {
      toggleBtn.setAttribute('aria-expanded', String(expanded));
      toggleBtn.setAttribute('aria-label', expanded ? 'Collapse' : 'Expand');
    }
    if (childList) {
      childList.hidden = !expanded;
    }
  };

  if (hasChildren) {
    toggleBtn = document.createElement('button');
    toggleBtn.type = 'button';
    toggleBtn.className = 'pp-tree-twistie';
    toggleBtn.setAttribute('aria-expanded', String(expanded));
    toggleBtn.setAttribute('aria-label', expanded ? 'Collapse' : 'Expand');
    toggleBtn.appendChild(createChevronSvg());
    toggleBtn.addEventListener('click', (ev) => {
      ev.stopPropagation();
      setExpanded(!expanded);
    });
    traceExpandControllers.push(setExpanded);
    row.appendChild(toggleBtn);
  } else {
    const spacer = document.createElement('span');
    spacer.className = 'pp-tree-twistie-spacer';
    spacer.setAttribute('aria-hidden', 'true');
    row.appendChild(spacer);
  }

  const prodKey = node.ruleName ?? (node.isRule ? node.label : undefined);
  if (prodKey) {
    const bpGutter = document.createElement('button');
    bpGutter.type = 'button';
    const isActive = breakpointProductions.has(prodKey);
    bpGutter.className = `pp-bp-gutter${isActive ? ' pp-bp-active' : ''}`;
    bpGutter.dataset.bpProduction = prodKey;
    bpGutter.setAttribute('aria-pressed', String(isActive));
    bpGutter.setAttribute(
      'aria-label',
      isActive
        ? `Remove breakpoint on ${prodKey}`
        : `Break on production ${prodKey}`,
    );
    bpGutter.title = isActive
      ? `Remove breakpoint on ${prodKey}`
      : `Break on production ${prodKey}`;
    bpGutter.addEventListener('click', (ev) => {
      ev.stopPropagation();
      toggleBreakpointProduction(prodKey);
    });
    row.appendChild(bpGutter);
  } else {
    const bpSpacer = document.createElement('span');
    bpSpacer.className = 'pp-bp-spacer';
    bpSpacer.setAttribute('aria-hidden', 'true');
    row.appendChild(bpSpacer);
  }

  const badge = document.createElement('span');
  badge.className = `pp-status-pill ${
    node.aborted
      ? 'pp-status-warn'
      : node.isSuccess
        ? 'pp-status-ok'
        : 'pp-status-fail'
  }`;
  badge.textContent = node.aborted ? 'ABORT' : node.isSuccess ? 'OK' : 'FAIL';

  const label = document.createElement('span');
  label.className = `pp-trace-label${node.isRule ? ' pp-trace-label-rule' : ''}`;
  label.textContent = node.label;

  const startLc = offsetToLineColumn(latestInput, node.startPosition);
  const endLc = offsetToLineColumn(latestInput, node.endPosition);
  const range = formatInputRange(
    startLc.line,
    startLc.column,
    endLc.line,
    endLc.column,
    node.startPosition,
    node.endPosition,
  );
  const metaText = document.createElement('span');
  metaText.className = 'pp-trace-meta';
  metaText.textContent = `${range.text} · ${formatMicros(node.durationMicros)}`;
  metaText.title = range.tooltip;

  row.append(badge, label, metaText);

  if (node.failureMessage) {
    const fail = document.createElement('span');
    fail.className = 'pp-trace-fail';
    fail.textContent = node.failureMessage.replace(/\r?\n/g, '↵');
    fail.title = node.failureMessage;
    row.appendChild(fail);
  } else if (node.valuePreview !== undefined) {
    const val = document.createElement('span');
    val.className = 'pp-trace-val';
    const preview =
      node.valuePreview.length === 0
        ? '""'
        : node.valuePreview.replace(/\r?\n/g, '↵');
    val.textContent = `→ ${preview}`;
    val.title = node.valuePreview;
    row.appendChild(val);
  }

  if (node.originSpan) {
    const jumpBtn = createJumpButton(node.originSpan);
    jumpBtn.classList.add('pp-trace-src');
    jumpBtn.addEventListener('click', (ev) => ev.stopPropagation());
    row.appendChild(jumpBtn);
  }

  if (hasDebugSteps) {
    row.addEventListener('click', () => {
      const steps = latestResult?.debugSteps ?? [];
      if (!latestResult || steps.length === 0) return;
      const stepIdx = findStepIndexForTraceId(steps, node.id);
      if (stepIdx !== null) {
        setActiveDebugStep(stepIdx, { scrollTrace: false });
        tabsController.selectTab('debug');
      } else if (latestResult.debugStepsTruncated) {
        suppressAutoSelectDebugStep = true;
        tabsController.selectTab('debug');
        setDebuggerNote(
          `This trace event occurred past the maxDebugSteps cap; increase petitparser.play.maxDebugSteps to inspect it.`,
        );
      }
    });
  }

  traceRowById.set(node.id, { row, expandAncestors: expandParent });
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
// Diagnose Tab (Sortable Table, flush sticky header)
// ---------------------------------------------------------------------------

function renderDiagnoseTab(r: PlayResult): void {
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

  const tableId = 'play-table-diagnose';
  const table = document.createElement('table');
  table.id = tableId;
  table.className = 'pp-table';
  const caption = document.createElement('caption');
  caption.className = 'visually-hidden';
  caption.textContent = 'Diagnose failures';
  table.appendChild(caption);

  table.appendChild(
    buildSortableTableHead(tableId, [
      { label: 'Input Position', type: 'number' },
      { label: 'Expected / Message', type: 'text' },
      { label: 'Parser', type: 'text' },
      { label: 'Production Stack', type: 'text' },
      { label: 'Source', type: 'text' },
    ]),
  );

  const tbody = document.createElement('tbody');
  for (const d of entries) {
    const tr = document.createElement('tr');
    const pos = formatInputPosition(d.line, d.column, d.position);

    const tdPos = document.createElement('td');
    tdPos.className = 'pp-mono';
    tdPos.dataset.value = String(d.position);
    tdPos.textContent = pos.text;
    tdPos.title = pos.tooltip;

    const tdMsg = document.createElement('td');
    tdMsg.textContent = d.message;

    const tdParser = document.createElement('td');
    tdParser.className = 'pp-mono';
    tdParser.textContent = d.parserLabel;

    const tdStack = document.createElement('td');
    tdStack.className = 'pp-mono';
    const stackStr = d.ruleStack.join(' → ');
    tdStack.dataset.value = stackStr;
    tdStack.textContent = stackStr || '—';

    const tdSrc = document.createElement('td');
    if (d.originSpan) {
      const loc = formatSourceLocation(d.originSpan, currentFileLabels);
      tdSrc.dataset.value = loc.text;
      tdSrc.appendChild(createJumpButton(d.originSpan));
    } else {
      tdSrc.dataset.value = '';
      tdSrc.textContent = '—';
    }

    tr.append(tdPos, tdMsg, tdParser, tdStack, tdSrc);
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
// Profile Tab (Sortable Table, flush sticky header)
// ---------------------------------------------------------------------------

function renderProfileTab(r: PlayResult): void {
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

  const tableId = 'play-table-profile';
  const table = document.createElement('table');
  table.id = tableId;
  table.className = 'pp-table';
  const caption = document.createElement('caption');
  caption.className = 'visually-hidden';
  caption.textContent = 'Production profile';
  table.appendChild(caption);

  table.appendChild(
    buildSortableTableHead(tableId, [
      { label: 'Production / Parser', type: 'text' },
      { label: 'Calls', type: 'number', align: 'right' },
      { label: 'Success', type: 'number', align: 'right' },
      { label: 'Failure', type: 'number', align: 'right' },
      { label: 'Time', type: 'number', align: 'right' },
      { label: 'Source', type: 'text' },
    ]),
  );

  const tbody = document.createElement('tbody');
  for (const entry of entries) {
    const tr = document.createElement('tr');
    const tdLabel = document.createElement('td');
    tdLabel.className = 'pp-mono';
    tdLabel.textContent = entry.label;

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

    const tdTime = document.createElement('td');
    tdTime.className = 'pp-mono pp-num';
    tdTime.dataset.value = String(entry.inclusiveMicros);
    tdTime.textContent = formatMicros(entry.inclusiveMicros);

    const tdSrc = document.createElement('td');
    if (entry.originSpan) {
      const loc = formatSourceLocation(entry.originSpan, currentFileLabels);
      tdSrc.dataset.value = loc.text;
      tdSrc.appendChild(createJumpButton(entry.originSpan));
    } else {
      tdSrc.dataset.value = '';
      tdSrc.textContent = '—';
    }

    tr.append(tdLabel, tdCalls, tdOk, tdFail, tdTime, tdSrc);
    tbody.appendChild(tr);
  }
  table.appendChild(tbody);
  const savedSort = tableSortState.get(tableId);
  wireSortableTable(table, tableStatusEl, {
    initialSort: savedSort ?? {
      colIndex: 4,
      direction: 'descending',
      alreadySorted: true,
    },
    onSortChange: (next) => tableSortState.set(tableId, next),
  });
  container.appendChild(table);
}

// ---------------------------------------------------------------------------
// Backtrack Tab (Heatmap + Sortable Hotspots Table, flush sticky header)
// ---------------------------------------------------------------------------

function renderBacktrackTab(r: PlayResult): void {
  const container = contentEls.backtrack;
  container.replaceChildren();
  const heatmap = r.heatmap ?? [];
  const hotspots = r.backtrackHotspots ?? [];

  const heatSection = document.createElement('section');
  heatSection.className = 'pp-backtrack-heat-section';

  const heatHeading = document.createElement('div');
  heatHeading.className = 'pp-sub-heading';
  heatHeading.textContent = 'Input Heatmap';
  heatSection.appendChild(heatHeading);

  const heatBox = document.createElement('div');
  heatBox.className = 'pp-heatmap-box';
  if (latestInput.length === 0) {
    heatBox.textContent = '(empty input)';
  } else if (heatmap.length === 0) {
    heatBox.textContent = latestInput;
  } else {
    let cursor = 0;
    for (const seg of heatmap) {
      if (seg.start > cursor) {
        heatBox.appendChild(
          document.createTextNode(latestInput.slice(cursor, seg.start)),
        );
      }
      const span = document.createElement('span');
      const level = computeHeatmapLevel(seg.intensity);
      span.className = `pp-heat-${level}`;
      span.title = `${seg.redundantVisits} redundant visit(s)`;
      span.textContent = latestInput.slice(seg.start, seg.end);
      heatBox.appendChild(span);
      cursor = seg.end;
    }
    if (cursor < latestInput.length) {
      heatBox.appendChild(document.createTextNode(latestInput.slice(cursor)));
    }
  }
  heatSection.appendChild(heatBox);
  container.appendChild(heatSection);

  if (hotspots.length === 0) {
    const empty = document.createElement('p');
    empty.className = 'pp-empty';
    empty.textContent = 'No redundant backtracking hotspots detected.';
    container.appendChild(empty);
    return;
  }

  const tableId = 'play-table-backtrack';
  const table = document.createElement('table');
  table.id = tableId;
  table.className = 'pp-table';
  const caption = document.createElement('caption');
  caption.className = 'visually-hidden';
  caption.textContent = 'Backtrack hotspots';
  table.appendChild(caption);

  table.appendChild(
    buildSortableTableHead(tableId, [
      { label: 'Production / Parser', type: 'text' },
      { label: 'Redundant Visits', type: 'number', align: 'right' },
      { label: 'Max @ Offset', type: 'number', align: 'right' },
      { label: 'Worst Position', type: 'number' },
      { label: 'Total Calls', type: 'number', align: 'right' },
      { label: 'Source', type: 'text' },
    ]),
  );

  const tbody = document.createElement('tbody');
  for (const b of hotspots) {
    const tr = document.createElement('tr');
    const tdLabel = document.createElement('td');
    tdLabel.className = 'pp-mono';
    tdLabel.textContent = b.label;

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

    const tdSrc = document.createElement('td');
    if (b.originSpan) {
      const loc = formatSourceLocation(b.originSpan, currentFileLabels);
      tdSrc.dataset.value = loc.text;
      tdSrc.appendChild(createJumpButton(b.originSpan));
    } else {
      tdSrc.dataset.value = '';
      tdSrc.textContent = '—';
    }

    tr.append(tdLabel, tdRed, tdMax, tdOff, tdTotal, tdSrc);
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
// Time-Travel Parser Debugger controller
// ---------------------------------------------------------------------------

function resolveStepSpan(
  r: PlayResult,
  step: PlayDebugStepPayload,
): SpanPayload | undefined {
  if (step.spanId === undefined) return undefined;
  return (r.debugSpans ?? [])[step.spanId];
}

function setDebuggerNote(text: string | null): void {
  if (!text) {
    dbgNoteEl.textContent = '';
    dbgNoteEl.hidden = true;
    return;
  }
  dbgNoteEl.textContent = text;
  dbgNoteEl.hidden = false;
}

function cancelPendingDebugHostSync(): void {
  if (debugHostSyncTimer !== undefined) {
    window.clearTimeout(debugHostSyncTimer);
    debugHostSyncTimer = undefined;
  }
  pendingDebugHostMessage = null;
}

function postDebugStepToHost(
  payload: Record<string, unknown>,
  throttle: boolean,
): void {
  if (!throttle) {
    cancelPendingDebugHostSync();
    vscode.postMessage(payload);
    return;
  }
  pendingDebugHostMessage = payload;
  if (debugHostSyncTimer === undefined) {
    debugHostSyncTimer = window.setTimeout(() => {
      debugHostSyncTimer = undefined;
      const msg = pendingDebugHostMessage;
      pendingDebugHostMessage = null;
      if (msg && activeDebugStepIndex !== null) {
        vscode.postMessage(msg);
      }
    }, 32);
  }
}

function populateDebuggerForResult(r: PlayResult): void {
  cancelPendingDebugHostSync();
  activeDebugStepIndex = null;
  progressSvgEl = null;
  progressCursorLine = null;
  progressCursorDot = null;
  dbgProgressWrapEl.replaceChildren();
  dbgInspectorEl.hidden = true;
  btnDbgExit.hidden = true;
  setDebuggerNote(null);

  const steps = r.debugSteps ?? [];
  if (steps.length === 0) {
    dbgWorkspaceEl.hidden = true;
    dbgBpCardEl.hidden = true;
    dbgEmptyEl.hidden = false;
    return;
  }

  dbgEmptyEl.hidden = true;
  dbgWorkspaceEl.hidden = false;
  dbgBpCardEl.hidden = false;
  sliderDbg.min = '0';
  sliderDbg.max = String(Math.max(0, steps.length - 1));
  sliderDbg.value = '0';
  dbgCounterEl.textContent = `${steps.length.toLocaleString()} steps${r.debugStepsTruncated ? ' (capped)' : ''}`;

  if (r.debugStepsTruncated) {
    setDebuggerNote(
      `Step history capped at ${steps.length.toLocaleString()} events (adjust petitparser.play.maxDebugSteps to increase).`,
    );
  }

  const previousSelection = selDbgBpProduction.value;
  const prodNames = new Set<string>();
  for (const s of steps) {
    const key = s.ruleName ?? (s.isRule ? s.label : undefined);
    if (key) prodNames.add(key);
  }
  if (prodNames.size === 0) {
    for (const s of steps) {
      prodNames.add(s.label);
    }
  }
  const sortedProds = [...prodNames].sort();
  selDbgBpProduction.replaceChildren();
  const placeholder = document.createElement('option');
  placeholder.value = '';
  placeholder.textContent =
    sortedProds.length > 0
      ? 'Select production...'
      : 'No productions recorded';
  selDbgBpProduction.appendChild(placeholder);
  for (const prod of sortedProds) {
    const opt = document.createElement('option');
    opt.value = prod;
    opt.textContent = breakpointProductions.has(prod) ? `✓ ${prod}` : prod;
    selDbgBpProduction.appendChild(opt);
  }
  if (previousSelection && prodNames.has(previousSelection)) {
    selDbgBpProduction.value = previousSelection;
  }

  renderBreakpointChips();
  updateBreakpointToggleButton();
  updateDebuggerButtons();
}

function updateBreakpointToggleButton(): void {
  const selected = selDbgBpProduction.value;
  if (!selected) {
    btnDbgBpToggle.disabled = true;
    btnDbgBpToggle.textContent = 'Add';
    return;
  }
  btnDbgBpToggle.disabled = false;
  btnDbgBpToggle.textContent = breakpointProductions.has(selected)
    ? 'Remove'
    : 'Add';
}

function renderBreakpointChips(): void {
  dbgBpListEl.replaceChildren();
  for (const prod of [...breakpointProductions].sort()) {
    const chip = document.createElement('button');
    chip.type = 'button';
    chip.className = 'pp-dbg-bp-chip';
    const dot = document.createElement('span');
    dot.className = 'pp-bp-dot-inline';
    dot.setAttribute('aria-hidden', 'true');
    const name = document.createElement('span');
    name.textContent = prod;
    const x = document.createElement('span');
    x.className = 'pp-bp-chip-x';
    x.setAttribute('aria-hidden', 'true');
    x.textContent = '×';
    chip.append(dot, name, x);
    chip.title = `Remove breakpoint on ${prod}`;
    chip.setAttribute('aria-label', `Remove breakpoint on ${prod}`);
    chip.addEventListener('click', () => toggleBreakpointProduction(prod));
    dbgBpListEl.appendChild(chip);
  }
  const hasBps = breakpointProductions.size > 0;
  dbgBpListEl.hidden = !hasBps;
  btnDbgBpPrev.disabled = !hasBps;
  btnDbgBpNext.disabled = !hasBps;

  const gutters =
    contentEls.trace.querySelectorAll<HTMLButtonElement>('.pp-bp-gutter');
  for (const gutter of gutters) {
    const p = gutter.dataset.bpProduction;
    if (!p) continue;
    const isActive = breakpointProductions.has(p);
    gutter.classList.toggle('pp-bp-active', isActive);
    gutter.setAttribute('aria-pressed', String(isActive));
    gutter.title = isActive
      ? `Remove breakpoint on ${p}`
      : `Break on production ${p}`;
  }

  for (const opt of Array.from(selDbgBpProduction.options)) {
    if (!opt.value) continue;
    opt.textContent = breakpointProductions.has(opt.value)
      ? `✓ ${opt.value}`
      : opt.value;
  }
  updateBreakpointToggleButton();
}

function toggleBreakpointProduction(production: string): void {
  const trimmed = production.trim();
  if (!trimmed) return;
  if (breakpointProductions.has(trimmed)) {
    breakpointProductions.delete(trimmed);
  } else {
    breakpointProductions.add(trimmed);
  }
  saveState();
  renderBreakpointChips();
  const steps = latestResult?.debugSteps ?? [];
  if (
    activeDebugStepIndex !== null &&
    latestResult &&
    steps[activeDebugStepIndex]
  ) {
    renderDebugInspector(latestResult, steps[activeDebugStepIndex]);
  }
}

function updateDebuggerButtons(): void {
  const total = latestResult?.debugSteps?.length ?? 0;
  const idx = activeDebugStepIndex;
  btnDbgFirst.disabled = total === 0 || idx === 0;
  btnDbgPrev.disabled = total === 0 || idx === 0;
  btnDbgNext.disabled = total === 0 || (idx !== null && idx >= total - 1);
  btnDbgLast.disabled = total === 0 || idx === total - 1;
  btnDbgExit.hidden = idx === null;
}

function exitTimeTravelMode(): void {
  cancelPendingDebugHostSync();
  activeDebugStepIndex = null;
  dbgInspectorEl.hidden = true;
  btnDbgExit.hidden = true;
  if (latestResult) {
    const count = latestResult.debugSteps?.length ?? 0;
    dbgCounterEl.textContent = `${count.toLocaleString()} steps${latestResult.debugStepsTruncated ? ' (capped)' : ''}`;
  }
  syncActiveTraceHighlight({ scrollIntoView: false });
  syncProgressSvgCursor();
  updateDebuggerButtons();
  vscode.postMessage({ type: 'debugClear' });
}

function setActiveDebugStep(
  index: number,
  options: {
    scrollTrace?: boolean;
    note?: string | null;
    throttleHostSync?: boolean;
  } = {},
): void {
  const steps = latestResult?.debugSteps ?? [];
  if (!latestResult || steps.length === 0) return;
  const clamped = Math.max(0, Math.min(index, steps.length - 1));
  activeDebugStepIndex = clamped;
  const step = steps[clamped];

  sliderDbg.value = String(clamped);
  dbgCounterEl.textContent = `Step ${(clamped + 1).toLocaleString()} / ${steps.length.toLocaleString()}${latestResult.debugStepsTruncated ? ' (capped)' : ''}`;
  if (options.note !== undefined) {
    setDebuggerNote(options.note);
  } else if (!latestResult.debugStepsTruncated) {
    setDebuggerNote(null);
  }

  dbgInspectorEl.hidden = false;
  renderDebugInspector(latestResult, step);
  syncActiveTraceHighlight({ scrollIntoView: options.scrollTrace ?? true });
  syncProgressSvgCursor();
  updateDebuggerButtons();

  const span = resolveStepSpan(latestResult, step);
  postDebugStepToHost(
    {
      type: 'debugStepChanged',
      span,
      stepIndex: clamped,
      totalSteps: steps.length,
      label: step.label,
      phase: step.phase,
      outcome: step.outcome,
      startPosition: step.startPosition,
      endPosition: step.endPosition,
      position: step.position,
      failureMessage: step.failureMessage,
      valuePreview: step.valuePreview,
    },
    Boolean(options.throttleHostSync),
  );
}

function renderDebugInspector(r: PlayResult, step: PlayDebugStepPayload): void {
  dbgMetaEl.replaceChildren();

  const badge = document.createElement('span');
  if (step.phase === 'enter') {
    badge.className = 'pp-status-pill pp-status-enter';
    badge.textContent = 'ENTER';
  } else if (step.outcome === 'success') {
    badge.className = 'pp-status-pill pp-status-ok';
    badge.textContent = 'OK';
  } else if (step.outcome === 'aborted') {
    badge.className = 'pp-status-pill pp-status-warn';
    badge.textContent = 'ABORT';
  } else {
    badge.className = 'pp-status-pill pp-status-fail';
    badge.textContent = 'FAIL';
  }

  const labelEl = document.createElement('strong');
  labelEl.className = 'pp-mono';
  labelEl.textContent = step.label;

  const syncedInput = buildSynchronizedInputSegments(
    latestInput,
    r.heatmap ?? [],
    step,
  );
  const pos = formatInputPosition(
    syncedInput.line,
    syncedInput.column,
    step.position,
  );
  const startLc = offsetToLineColumn(latestInput, step.startPosition);
  const endLc = offsetToLineColumn(latestInput, step.endPosition);
  const range = formatInputRange(
    startLc.line,
    startLc.column,
    endLc.line,
    endLc.column,
    step.startPosition,
    step.endPosition,
  );

  const posEl = document.createElement('span');
  posEl.className = 'pp-trace-meta';
  if (step.phase === 'enter') {
    posEl.textContent = pos.text;
    posEl.title = pos.tooltip;
  } else {
    posEl.textContent = range.text;
    posEl.title = range.tooltip;
  }

  dbgMetaEl.append(badge, labelEl, posEl);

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

  if (step.failureMessage) {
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
    const jumpBtn = createJumpButton(span);
    jumpBtn.classList.add('pp-trace-src');
    dbgMetaEl.appendChild(jumpBtn);
  }

  dbgInputEl.replaceChildren();
  if (latestInput.length === 0) {
    const cursor = document.createElement('span');
    cursor.className = 'pp-dbg-cursor';
    cursor.title = 'Cursor at start (empty input)';
    const emptyText = document.createElement('span');
    emptyText.className = 'pp-dbg-val-text';
    emptyText.textContent = '(empty input)';
    dbgInputEl.append(cursor, emptyText);
  } else {
    for (const seg of syncedInput.segments) {
      if (seg.cursorBefore) {
        const cursor = document.createElement('span');
        cursor.className = 'pp-dbg-cursor';
        cursor.title = `Cursor at ${pos.text} (offset ${syncedInput.cursorOffset})`;
        dbgInputEl.appendChild(cursor);
      }
      if (seg.heatLevel === 0 && seg.rangeKind === 'none') {
        dbgInputEl.appendChild(document.createTextNode(seg.text));
      } else {
        const spanEl = document.createElement('span');
        const classes: string[] = [];
        if (seg.heatLevel > 0) classes.push(`pp-heat-${seg.heatLevel}`);
        if (seg.rangeKind === 'matched') classes.push('pp-dbg-range-matched');
        else if (seg.rangeKind === 'failed')
          classes.push('pp-dbg-range-failed');
        else if (seg.rangeKind === 'active')
          classes.push('pp-dbg-range-active');
        spanEl.className = classes.join(' ');
        spanEl.textContent = seg.text;
        dbgInputEl.appendChild(spanEl);
      }
    }
    if (syncedInput.cursorAtEnd) {
      const cursor = document.createElement('span');
      cursor.className = 'pp-dbg-cursor';
      cursor.title = `Cursor at end of input (offset ${syncedInput.cursorOffset})`;
      dbgInputEl.appendChild(cursor);
    }
  }

  dbgStackEl.replaceChildren();
  const stackLabel = document.createElement('span');
  stackLabel.className = 'pp-dbg-counter';
  stackLabel.textContent = 'Stack:';
  dbgStackEl.appendChild(stackLabel);

  if (step.ruleStack.length === 0) {
    const rootFrame = document.createElement('span');
    rootFrame.className = 'pp-dbg-frame pp-dbg-frame-top';
    rootFrame.textContent = step.label;
    dbgStackEl.appendChild(rootFrame);
  } else {
    step.ruleStack.forEach((prodName, idx) => {
      if (idx > 0) {
        const sep = document.createElement('span');
        sep.className = 'pp-dbg-counter';
        sep.textContent = '→';
        dbgStackEl.appendChild(sep);
      }
      const isTop = idx === step.ruleStack.length - 1;
      const hasBp = breakpointProductions.has(prodName);
      const btn = document.createElement('button');
      btn.type = 'button';
      btn.className = `pp-dbg-frame${isTop ? ' pp-dbg-frame-top' : ''}${hasBp ? ' pp-dbg-frame-bp' : ''}`;
      btn.textContent = prodName;
      btn.setAttribute('aria-pressed', String(hasBp));
      btn.title = hasBp
        ? `Click to remove breakpoint on ${prodName}`
        : `Click to set breakpoint on ${prodName}`;
      btn.addEventListener('click', () => toggleBreakpointProduction(prodName));
      dbgStackEl.appendChild(btn);
    });
  }
}

function syncActiveTraceHighlight(options: { scrollIntoView: boolean }): void {
  if (activeTraceRowEl) {
    activeTraceRowEl.classList.remove('pp-trace-row-active');
    activeTraceRowEl = null;
  }
  const steps = latestResult?.debugSteps ?? [];
  if (!latestResult || activeDebugStepIndex === null) return;
  const step = steps[activeDebugStepIndex];
  if (!step || step.traceId === undefined) return;
  const entry = traceRowById.get(step.traceId);
  if (!entry) return;
  entry.expandAncestors();
  entry.row.classList.add('pp-trace-row-active');
  activeTraceRowEl = entry.row;
  if (options.scrollIntoView && activeTab === 'trace') {
    entry.row.scrollIntoView({ block: 'nearest' });
  }
}

function wireProgressSvgScrubbing(svg: SVGSVGElement): void {
  const scrubAtClientX = (clientX: number, throttle: boolean): void => {
    const steps = latestResult?.debugSteps ?? [];
    if (!latestResult || steps.length === 0) return;
    const rect = svg.getBoundingClientRect();
    if (rect.width <= 0) return;
    const vbW = Number.parseFloat(svg.dataset.vbW ?? '560') || 560;
    const padLeft = Number.parseFloat(svg.dataset.padLeft ?? '44') || 44;
    const padRight = Number.parseFloat(svg.dataset.padRight ?? '16') || 16;
    const maxStep = Number.parseFloat(svg.dataset.maxStep ?? '1') || 1;
    const svgX = ((clientX - rect.left) / rect.width) * vbW;
    const targetStep = mapProgressXToStep(
      svgX,
      padLeft,
      vbW - padLeft - padRight,
      maxStep,
    );
    const idx = findNearestStepIndexForProgressStep(steps, targetStep);
    if (idx !== null) {
      setActiveDebugStep(idx, {
        scrollTrace: false,
        throttleHostSync: throttle,
      });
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
    scrubAtClientX(ev.clientX, false);
  });
  svg.addEventListener('pointermove', (ev: PointerEvent) => {
    if (!dragging) return;
    scrubAtClientX(ev.clientX, true);
  });
  const stopDrag = (): void => {
    if (!dragging) return;
    dragging = false;
    if (activeDebugStepIndex !== null && pendingDebugHostMessage) {
      const msg = pendingDebugHostMessage;
      cancelPendingDebugHostSync();
      vscode.postMessage(msg);
    }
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
    progressCursorDot = document.createElementNS(SVG_NS, 'circle');
    progressCursorDot.setAttribute('r', '4');
    progressSvgEl.appendChild(progressCursorDot);
  }

  const vbW = Number.parseFloat(progressSvgEl.dataset.vbW ?? '560') || 560;
  const vbH = Number.parseFloat(progressSvgEl.dataset.vbH ?? '180') || 180;
  const padLeft = Number.parseFloat(progressSvgEl.dataset.padLeft ?? '44') || 44;
  const padRight =
    Number.parseFloat(progressSvgEl.dataset.padRight ?? '16') || 16;
  const padTop = Number.parseFloat(progressSvgEl.dataset.padTop ?? '16') || 16;
  const padBottom =
    Number.parseFloat(progressSvgEl.dataset.padBottom ?? '28') || 28;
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
sliderDbg.addEventListener('input', () => {
  const idx = Number.parseInt(sliderDbg.value, 10);
  if (Number.isInteger(idx)) {
    setActiveDebugStep(idx, { throttleHostSync: true });
  }
});
sliderDbg.addEventListener('change', () => {
  const idx = Number.parseInt(sliderDbg.value, 10);
  if (Number.isInteger(idx)) {
    setActiveDebugStep(idx, { throttleHostSync: false });
  }
});
btnDbgExit.addEventListener('click', () => exitTimeTravelMode());

btnDbgFarthestFail.addEventListener('click', () => {
  const steps = latestResult?.debugSteps ?? [];
  if (!latestResult || steps.length === 0) return;
  const idx = findFarthestFailureStepIndex(
    steps,
    activeDebugStepIndex,
    latestResult.farthestFailurePosition,
  );
  if (idx === null) {
    setDebuggerNote('No failure steps recorded in this run.');
    return;
  }
  const step = steps[idx];
  const lc = offsetToLineColumn(latestInput, step.position);
  setActiveDebugStep(idx, {
    note: `Farthest failure at line ${lc.line}, col ${lc.column} (${step.label})`,
  });
});

btnDbgWorstCliff.addEventListener('click', () => {
  const steps = latestResult?.debugSteps ?? [];
  if (!latestResult || steps.length === 0) return;
  const cliff = findWorstBacktrackCliff(steps, latestResult.backtrackHotspots);
  if (!cliff) {
    setDebuggerNote('No backtracking cliffs detected in this run.');
    return;
  }
  const fromLc = offsetToLineColumn(latestInput, cliff.fromPosition);
  const toLc = offsetToLineColumn(latestInput, cliff.toPosition);
  const note = cliff.fallbackByVisitCount
    ? `Backtrack hotspot at line ${fromLc.line}, col ${fromLc.column} (${cliff.toLabel})`
    : `Worst backtrack cliff: line ${fromLc.line}, col ${fromLc.column} → line ${toLc.line}, col ${toLc.column} (-${cliff.drop} chars)`;
  setActiveDebugStep(cliff.index, { note });
});

selDbgBpProduction.addEventListener('change', () => {
  updateBreakpointToggleButton();
});

btnDbgBpToggle.addEventListener('click', () => {
  if (!selDbgBpProduction.value) return;
  toggleBreakpointProduction(selDbgBpProduction.value);
});

btnDbgBpNext.addEventListener('click', () => {
  const steps = latestResult?.debugSteps ?? [];
  if (!latestResult || steps.length === 0) return;
  const next = findNextBreakpointStepIndex(
    steps,
    activeDebugStepIndex,
    breakpointProductions,
    'forward',
  );
  if (next === null) {
    setDebuggerNote('No further production breakpoint hits ahead.');
    return;
  }
  const step = steps[next];
  const lc = offsetToLineColumn(latestInput, step.position);
  setActiveDebugStep(next, {
    note: `Hit breakpoint on ${step.ruleName ?? step.label} at line ${lc.line}, col ${lc.column}`,
  });
});

btnDbgBpPrev.addEventListener('click', () => {
  const steps = latestResult?.debugSteps ?? [];
  if (!latestResult || steps.length === 0) return;
  const prev = findNextBreakpointStepIndex(
    steps,
    activeDebugStepIndex,
    breakpointProductions,
    'backward',
  );
  if (prev === null) {
    setDebuggerNote(
      'No earlier production breakpoint hits before current step.',
    );
    return;
  }
  const step = steps[prev];
  const lc = offsetToLineColumn(latestInput, step.position);
  setActiveDebugStep(prev, {
    note: `Hit breakpoint on ${step.ruleName ?? step.label} at line ${lc.line}, col ${lc.column}`,
  });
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

function collectDisambiguatedFileLabels(r: PlayResult): Map<string, string> {
  const paths: string[] = [];
  const collectTrace = (nodes: readonly PlayTraceNodePayload[]): void => {
    for (const node of nodes) {
      if (node.originSpan?.filePath) paths.push(node.originSpan.filePath);
      if (node.children) collectTrace(node.children);
    }
  };
  for (const err of r.fatalErrors ?? []) {
    if (err.span?.filePath) paths.push(err.span.filePath);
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
  btn.title = loc.tooltip;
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
    if (msg.clearGenerated) {
      latestGenerationNote = null;
      wrapGenerated.hidden = true;
      selGenerated.replaceChildren();
      traceFilterEl.value = '';
      traceFilterQuery = '';
    }
    syncHostState(msg.state);
    return;
  }

  if (msg.type === 'running') {
    cancelPendingDebugHostSync();
    const runMode = msg.mode ?? activeMode;
    summaryEl.textContent =
      runMode === 'live'
        ? 'Running in Live Dart...'
        : 'Running in Static Mode...';
    return;
  }

  if (msg.type === 'modeNotice') {
    updateModeUi(msg.mode);
    renderLiveNotice(msg.notice);
    return;
  }

  if (msg.type === 'dirtyNotice') {
    if (msg.hasUnsavedChanges) {
      renderLiveNotice({
        kind: 'dirty',
        message:
          'Unsaved changes in Dart source — Live Dart executes saved disk files. Save to refresh.',
        canSaveFile: true,
      });
    } else {
      renderLiveNotice(null);
    }
    return;
  }

  if (msg.type === 'generatingSample') {
    btnGenerate.disabled = msg.busy;
    btnGenerate.textContent = msg.busy ? 'Generating...' : 'Generate';
    if (msg.busy) {
      summaryEl.textContent = 'Generating samples...';
    }
    return;
  }

  if (msg.type === 'generatedSamples') {
    const gen = msg.result;
    selGenerated.replaceChildren();
    if (gen.samples.length === 0) {
      wrapGenerated.hidden = true;
      errorEl.textContent =
        gen.reason ?? 'Could not generate a valid sample for this parser.';
      errorEl.hidden = false;
      summaryEl.textContent = gen.uninhabited
        ? 'Uninhabited production (no finite sample)'
        : 'No sample generated';
      return;
    }

    errorEl.hidden = true;
    wrapGenerated.hidden = false;
    gen.samples.forEach((sample, index) => {
      const opt = document.createElement('option');
      opt.value = String(index);
      const marker = sample.verified ? '✓' : '⚠';
      const preview =
        sample.text.length === 0
          ? 'ε (empty)'
          : sample.text.replace(/\n/g, '↵');
      const clipped =
        preview.length > 36 ? `${preview.slice(0, 36)}…` : preview;
      opt.textContent = `${marker} #${index + 1}: ${clipped}`;
      selGenerated.appendChild(opt);
    });
    if (msg.selectedIndex >= 0 && msg.selectedIndex < gen.samples.length) {
      selGenerated.value = String(msg.selectedIndex);
      inputEl.value = gen.samples[msg.selectedIndex].text;
      latestInput = inputEl.value;
      updateInputMeta();
      recordHistory(inputEl.value);
    }
    latestGenerationNote = gen.reason ?? null;
    if (latestGenerationNote) {
      transparencyEl.textContent = latestGenerationNote;
      transparencyEl.hidden = false;
    }
    return;
  }

  if (msg.type === 'error') {
    cancelPendingDebugHostSync();
    activeDebugStepIndex = null;
    progressSvgEl = null;
    progressCursorLine = null;
    progressCursorDot = null;
    dbgProgressWrapEl.replaceChildren();
    dbgWorkspaceEl.hidden = true;
    dbgBpCardEl.hidden = true;
    dbgProgressCardEl.hidden = true;
    dbgEmptyEl.hidden = false;
    dbgEmptyEl.textContent = 'Fix the error above and re-run to debug.';
    dbgInspectorEl.hidden = true;
    btnDbgExit.hidden = true;
    setDebuggerNote(null);
    syncActiveTraceHighlight({ scrollIntoView: false });
    errorEl.textContent = msg.message;
    errorEl.hidden = false;
    summaryEl.textContent = 'Error';
    return;
  }

  if (msg.type === 'result') {
    errorEl.hidden = true;
    syncHostState(msg.state);
    latestResult = msg.result;
    latestInput = msg.state.input;
    currentFileLabels = collectDisambiguatedFileLabels(msg.result);
    updateSummaryAndBanners(msg.result);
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
    }
  }
});

updateInputMeta();
renderHistoryOptions();
vscode.postMessage({ type: 'ready' });
