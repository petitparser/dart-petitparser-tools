import type {
  GenerateSamplesResult,
  InspectGrammarResult,
  LiveDartReflectionPayload,
  LiveDartValueTreeNode,
  PlaygroundDebugStepPayload,
  PlaygroundMode,
  PlaygroundResult,
  PlaygroundTraceNodePayload,
  SpanPayload,
} from '../types';
import {
  computeHeatmapLevel,
  parseSafeSvgElement,
} from './canvasController';
import { wireAccessibleTabs } from './tabs';
import {
  buildSynchronizedInputSegments,
  findFarthestFailureStepIndex,
  findNearestStepIndexForProgressStep,
  findNextBreakpointStepIndex,
  findStepIndexForTraceId,
  findWorstBacktrackCliff,
  mapProgressXToStep,
} from './timeTravel';

interface VsCodeApi {
  postMessage(message: unknown): void;
  getState<T>(): T | undefined;
  setState<T>(state: T): void;
}

declare function acquireVsCodeApi(): VsCodeApi;

type PlaygroundTab =
  | 'result'
  | 'trace'
  | 'diagnose'
  | 'profile'
  | 'backtrack'
  | 'progress';

interface PersistedPlaygroundState {
  tab: PlaygroundTab;
  history: string[];
  breakpoints?: string[];
}

interface HostTargetState {
  filePath: string;
  grammarName?: string;
  ruleName?: string;
  parserName?: string;
  mode: PlaygroundMode;
  optimized: boolean;
  labeledOnly: boolean;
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
  | { type: 'running'; mode?: PlaygroundMode }
  | { type: 'modeNotice'; mode: PlaygroundMode; notice: ModeNoticePayload | null }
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
      result: PlaygroundResult;
    }
  | { type: 'error'; message: string };

const MAX_HISTORY = 12;

const vscode = acquireVsCodeApi();
const persisted = vscode.getState<PersistedPlaygroundState>() ?? {
  tab: 'result',
  history: [],
};

const headingEl = document.getElementById('pg-heading')!;
const btnModeStatic = document.getElementById(
  'pg-mode-static',
) as HTMLButtonElement;
const btnModeLive = document.getElementById(
  'pg-mode-live',
) as HTMLButtonElement;
const modeBadgeEl = document.getElementById('pg-mode-badge')!;
const selTarget = document.getElementById('pg-target') as HTMLSelectElement;
const selRule = document.getElementById('pg-rule') as HTMLSelectElement;
const wrapRule = document.getElementById('pg-rule-wrap')!;
const chkOptimized = document.getElementById('pg-optimized') as HTMLInputElement;
const chkLabeledOnly = document.getElementById(
  'pg-labeled-only',
) as HTMLInputElement;
const btnRun = document.getElementById('pg-run') as HTMLButtonElement;
const btnDebugDart = document.getElementById(
  'pg-debug-dart',
) as HTMLButtonElement;
const btnGenerate = document.getElementById('pg-generate') as HTMLButtonElement;
const wrapGenerated = document.getElementById('pg-generated-wrap')!;
const selGenerated = document.getElementById('pg-generated') as HTMLSelectElement;
const btnSaveTest = document.getElementById('pg-save-test') as HTMLButtonElement;
const btnClear = document.getElementById('pg-clear') as HTMLButtonElement;
const selHistory = document.getElementById('pg-history') as HTMLSelectElement;
const inputEl = document.getElementById('pg-input') as HTMLTextAreaElement;

const liveNoticeEl = document.getElementById('pg-live-notice')!;
const transparencyEl = document.getElementById('pg-transparency')!;
const errorEl = document.getElementById('pg-error')!;
const summaryEl = document.getElementById('pg-summary')!;

// Level 1 Time-Travel Debugger elements
const dbgBarEl = document.getElementById('pg-dbg-bar')!;
const btnDbgFirst = document.getElementById('pg-dbg-first') as HTMLButtonElement;
const btnDbgPrev = document.getElementById('pg-dbg-prev') as HTMLButtonElement;
const sliderDbg = document.getElementById('pg-dbg-slider') as HTMLInputElement;
const btnDbgNext = document.getElementById('pg-dbg-next') as HTMLButtonElement;
const btnDbgLast = document.getElementById('pg-dbg-last') as HTMLButtonElement;
const dbgCounterEl = document.getElementById('pg-dbg-counter')!;
const btnDbgFarthestFail = document.getElementById(
  'pg-dbg-farthest-fail',
) as HTMLButtonElement;
const btnDbgWorstCliff = document.getElementById(
  'pg-dbg-worst-cliff',
) as HTMLButtonElement;
const btnDbgExit = document.getElementById('pg-dbg-exit') as HTMLButtonElement;
const selDbgBpRule = document.getElementById(
  'pg-dbg-bp-rule',
) as HTMLSelectElement;
const btnDbgBpToggle = document.getElementById(
  'pg-dbg-bp-toggle',
) as HTMLButtonElement;
const btnDbgBpPrev = document.getElementById(
  'pg-dbg-bp-prev',
) as HTMLButtonElement;
const btnDbgBpNext = document.getElementById(
  'pg-dbg-bp-next',
) as HTMLButtonElement;
const dbgBpListEl = document.getElementById('pg-dbg-bp-list')!;
const dbgNoteEl = document.getElementById('pg-dbg-note')!;
const dbgInspectorEl = document.getElementById('pg-dbg-inspector')!;
const dbgMetaEl = document.getElementById('pg-dbg-meta')!;
const dbgInputEl = document.getElementById('pg-dbg-input')!;
const dbgStackEl = document.getElementById('pg-dbg-stack')!;

const contentEls: Record<PlaygroundTab, HTMLElement> = {
  result: document.getElementById('pg-content-result')!,
  trace: document.getElementById('pg-content-trace')!,
  diagnose: document.getElementById('pg-content-diagnose')!,
  profile: document.getElementById('pg-content-profile')!,
  backtrack: document.getElementById('pg-content-backtrack')!,
  progress: document.getElementById('pg-content-progress')!,
};

let activeTab: PlaygroundTab = persisted.tab;
let activeMode: PlaygroundMode = 'static';
let history: string[] = [...persisted.history];
const breakpointRules = new Set<string>(persisted.breakpoints ?? []);
let latestResult: PlaygroundResult | null = null;
let latestInput = '';
let latestGenerationNote: string | null = null;
let activeDebugStepIndex: number | null = null;
let activeTraceRowEl: HTMLElement | null = null;
const traceRowById = new Map<
  number,
  { row: HTMLElement; expandAncestors: () => void }
>();
let progressSvgEl: SVGSVGElement | null = null;
let progressCursorLine: SVGLineElement | null = null;
let progressCursorDot: SVGCircleElement | null = null;
let suppressControlEvents = false;
let debounceTimer: number | undefined;
let debugHostSyncTimer: number | undefined;
let pendingDebugHostMessage: Record<string, unknown> | null = null;

// Dirty-flag lazy rendering: only render the active tab on updates!
const dirtyTabs = new Set<PlaygroundTab>([
  'result',
  'trace',
  'diagnose',
  'profile',
  'backtrack',
  'progress',
]);

wireAccessibleTabs<PlaygroundTab>({
  tablist: document.getElementById('pg-tablist')!,
  tabs: [
    document.getElementById('pg-tab-result') as HTMLButtonElement,
    document.getElementById('pg-tab-trace') as HTMLButtonElement,
    document.getElementById('pg-tab-diagnose') as HTMLButtonElement,
    document.getElementById('pg-tab-profile') as HTMLButtonElement,
    document.getElementById('pg-tab-backtrack') as HTMLButtonElement,
    document.getElementById('pg-tab-progress') as HTMLButtonElement,
  ],
  panels: new Map<PlaygroundTab, HTMLElement>([
    ['result', document.getElementById('pg-panel-result')!],
    ['trace', document.getElementById('pg-panel-trace')!],
    ['diagnose', document.getElementById('pg-panel-diagnose')!],
    ['profile', document.getElementById('pg-panel-profile')!],
    ['backtrack', document.getElementById('pg-panel-backtrack')!],
    ['progress', document.getElementById('pg-panel-progress')!],
  ]),
  initialTab: activeTab,
  onSelect: (tab) => {
    activeTab = tab;
    saveState();
    renderActiveTabIfDirty();
  },
});

function saveState(): void {
  vscode.setState<PersistedPlaygroundState>({
    tab: activeTab,
    history,
    breakpoints: [...breakpointRules],
  });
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
    history.length > 0 ? `Recent samples (${history.length})...` : 'No history yet';
  selHistory.appendChild(placeholder);

  history.forEach((item, index) => {
    const opt = document.createElement('option');
    opt.value = String(index);
    const preview = item.replace(/\n/g, '↵');
    opt.textContent = preview.length > 48 ? `${preview.slice(0, 48)}…` : preview;
    selHistory.appendChild(opt);
  });
}

function postRun(
  recordSample: boolean,
  options: { resetRule?: boolean } = {},
): void {
  const input = inputEl.value;
  latestInput = input;
  if (recordSample) {
    recordHistory(input);
  }
  const targetVal = selTarget.value;
  const payload: Record<string, unknown> = {
    type: 'run',
    input,
    optimized: chkOptimized.checked,
    labeledOnly: chkLabeledOnly.checked,
  };
  if (targetVal.startsWith('grammar:')) {
    payload.grammarName = targetVal.slice('grammar:'.length);
    payload.ruleName = options.resetRule ? '' : selRule.value;
    payload.parserName = '';
  } else if (targetVal.startsWith('standalone:')) {
    payload.parserName = targetVal.slice('standalone:'.length);
    payload.grammarName = '';
    payload.ruleName = '';
  }
  vscode.postMessage(payload);
}

function updateModeUi(
  mode: PlaygroundMode,
  options: { warmReused?: boolean } = {},
): void {
  activeMode = mode;
  btnModeStatic.setAttribute('aria-checked', String(mode === 'static'));
  btnModeLive.setAttribute('aria-checked', String(mode === 'live'));
  modeBadgeEl.className = 'pp-badge';
  if (mode === 'live') {
    modeBadgeEl.classList.add('pp-badge-ok');
    modeBadgeEl.textContent =
      options.warmReused === undefined
        ? 'Live Dart'
        : options.warmReused
          ? 'Live Dart · warm'
          : 'Live Dart · cold';
    modeBadgeEl.title =
      'Executes your real Dart parser inside a warm resident runner under .dart_tool/petitparser_ide/';
  } else {
    modeBadgeEl.textContent = 'Static Mode';
    modeBadgeEl.title =
      'Executes the symbolically evaluated parser graph without running arbitrary user Dart code';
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

inputEl.addEventListener('input', () => {
  latestGenerationNote = null;
  window.clearTimeout(debounceTimer);
  debounceTimer = window.setTimeout(() => postRun(false), 180);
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

btnSaveTest.addEventListener('click', () => {
  window.clearTimeout(debounceTimer);
  vscode.postMessage({ type: 'saveAsTest', input: inputEl.value });
});

selHistory.addEventListener('change', () => {
  const idx = Number.parseInt(selHistory.value, 10);
  if (Number.isInteger(idx) && history[idx] !== undefined) {
    inputEl.value = history[idx];
    selHistory.value = '';
    postRun(false);
  }
});

selTarget.addEventListener('change', () => {
  if (suppressControlEvents) return;
  latestGenerationNote = null;
  wrapGenerated.hidden = true;
  selGenerated.replaceChildren();
  postRun(false, { resetRule: true });
});
selRule.addEventListener('change', () => {
  if (suppressControlEvents) return;
  latestGenerationNote = null;
  wrapGenerated.hidden = true;
  selGenerated.replaceChildren();
  postRun(false);
});
chkOptimized.addEventListener('change', () => {
  if (suppressControlEvents) return;
  postRun(false);
});
chkLabeledOnly.addEventListener('change', () => {
  if (suppressControlEvents) return;
  postRun(false);
});

function populateSelectors(
  inspect: InspectGrammarResult | null | undefined,
  state: HostTargetState,
): void {
  suppressControlEvents = true;
  try {
    selTarget.replaceChildren();
    if (inspect) {
      for (const g of inspect.grammars) {
        const opt = document.createElement('option');
        opt.value = `grammar:${g.name}`;
        opt.textContent = `${g.name}${g.isMixin ? ' (mixin)' : ''}`;
        selTarget.appendChild(opt);
      }
      for (const s of inspect.standaloneParsers) {
        const name = s.enclosingName ? `${s.enclosingName}.${s.name}` : s.name;
        const opt = document.createElement('option');
        opt.value = `standalone:${name}`;
        opt.textContent = `${name} (standalone)`;
        selTarget.appendChild(opt);
      }
    }

    if (state.parserName) {
      selTarget.value = `standalone:${state.parserName}`;
    } else if (state.grammarName) {
      selTarget.value = `grammar:${state.grammarName}`;
    }

    const activeGrammar = inspect?.grammars.find(
      (g) => g.name === state.grammarName,
    );
    selRule.replaceChildren();
    if (activeGrammar && !state.parserName) {
      wrapRule.hidden = false;
      for (const r of activeGrammar.rules) {
        const opt = document.createElement('option');
        opt.value = r.name;
        opt.textContent = r.name;
        selRule.appendChild(opt);
      }
      if (state.ruleName) {
        selRule.value = state.ruleName;
      }
    } else {
      wrapRule.hidden = true;
    }

    chkOptimized.checked = state.optimized;
    chkLabeledOnly.checked = state.labeledOnly;
    updateModeUi(state.mode ?? 'static');
    if (inputEl.value !== state.input && document.activeElement !== inputEl) {
      inputEl.value = state.input;
      latestInput = state.input;
    }

    const label =
      state.parserName ??
      (state.grammarName
        ? state.ruleName
          ? `${state.grammarName}.${state.ruleName}()`
          : state.grammarName
        : 'Playground');
    headingEl.textContent = `PetitParser Playground — ${label}`;
  } finally {
    suppressControlEvents = false;
  }
}

function updateSummaryAndBanners(r: PlaygroundResult): void {
  const isLive = r.mode === 'live';
  updateModeUi(isLive ? 'live' : 'static', {
    warmReused: isLive ? r.warmRunnerReused : undefined,
  });

  if (isLive && r.hasUnsavedChanges) {
    renderLiveNotice({
      kind: 'dirty',
      message:
        'Unsaved changes detected — Live Dart Mode executes saved disk files. Save file to refresh Live Dart runner.',
      canSaveFile: true,
    });
  } else if (isLive) {
    renderLiveNotice(null);
  }

  // Static-mode fidelity transparency banner
  const notes: string[] = [];
  if (latestGenerationNote) {
    notes.push(latestGenerationNote);
  }
  if (!isLive && r.hasOpaque) {
    notes.push('OpaqueParser placeholder(s) present (dynamic/custom parser code not executed)');
  }
  if (!isLive && r.skippedActionKinds.length > 0) {
    notes.push(
      `Skipped runtime actions: ${r.skippedActionKinds.join(', ')}`,
    );
  }
  if (notes.length > 0) {
    transparencyEl.textContent =
      !isLive && (r.hasOpaque || r.skippedActionKinds.length > 0)
        ? `Static Mode notice: ${notes.join(' · ')}. Switch to Live Dart for real execution.`
        : notes.join(' · ');
    transparencyEl.hidden = false;
  } else {
    transparencyEl.hidden = true;
  }

  summaryEl.replaceChildren();

  const statusBadge = document.createElement('span');
  statusBadge.className = 'pp-badge';
  if (r.fatalErrors.length > 0) {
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
    const posText =
      r.failureLine !== undefined && r.failureColumn !== undefined
        ? `${r.failureLine}:${r.failureColumn}`
        : `offset ${r.failurePosition ?? 0}`;
    statusBadge.textContent = `Failure @ ${posText}`;
  }

  const stepsEl = document.createElement('span');
  stepsEl.className = 'pp-mono';
  stepsEl.textContent = `${r.totalSteps.toLocaleString()} steps`;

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

  if (r.optimized) {
    const optBadge = document.createElement('span');
    optBadge.className = 'pp-badge';
    optBadge.textContent = 'Optimized';
    summaryEl.appendChild(optBadge);
  }
}

function renderActiveTabIfDirty(): void {
  if (!latestResult || !dirtyTabs.has(activeTab)) return;
  dirtyTabs.delete(activeTab);

  switch (activeTab) {
    case 'result':
      renderResultTab(latestResult);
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
    case 'progress':
      renderProgressTab(latestResult);
      break;
  }
}

function renderResultTab(r: PlaygroundResult): void {
  const container = contentEls.result;
  container.replaceChildren();

  if (r.fatalErrors.length > 0) {
    const heading = document.createElement('h2');
    heading.style.fontSize = '13px';
    heading.textContent = 'Execution blocked by fatal grammar errors';
    container.appendChild(heading);

    const list = document.createElement('ul');
    for (const err of r.fatalErrors) {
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
    notice.textContent = `Execution aborted after ${r.totalSteps.toLocaleString()} steps to prevent runaway backtracking. Partial Trace, Backtrack, and Progress diagnostics are available in the other tabs.`;
    container.appendChild(notice);
  }

  // Input slice visual preview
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
      astTitle.textContent = 'Live Dart AST Result';
      const typeBadge = document.createElement('span');
      typeBadge.className = 'pp-badge pp-mono';
      typeBadge.textContent = r.valueType ?? r.valueTree.type;
      astHeader.append(astTitle, typeBadge);
      astCard.appendChild(astHeader);

      const treeList = document.createElement('ul');
      treeList.className = 'pp-trace-list pp-trace-root';
      treeList.appendChild(buildAstTreeItem(r.valueTree, 0));
      astCard.appendChild(treeList);

      const rawLabel = document.createElement('div');
      rawLabel.className = 'pp-muted-label';
      rawLabel.textContent = 'toString() preview:';
      const pre = document.createElement('pre');
      pre.className = 'pp-slice-box';
      pre.textContent = r.valuePreview ?? 'null';
      astCard.append(rawLabel, pre);
      container.appendChild(astCard);
    } else {
      const label = document.createElement('div');
      label.className = 'pp-muted-label';
      label.textContent = isLive
        ? `Value preview (${r.valueType ?? 'Live Dart'}):`
        : 'Value preview (Static Mode):';
      const pre = document.createElement('pre');
      pre.className = 'pp-slice-box';
      pre.textContent = r.valuePreview ?? 'null';
      container.append(label, pre);
    }
  } else {
    const msg = document.createElement('p');
    msg.className = 'pp-mono';
    msg.textContent = `Failure: ${r.failureMessage ?? 'parse failed'} (position ${r.failurePosition ?? 0})`;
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

function buildAstTreeItem(
  node: LiveDartValueTreeNode,
  depth: number,
): HTMLLIElement {
  const li = document.createElement('li');
  const row = document.createElement('div');
  row.className = 'pp-trace-row';

  const hasChildren = Boolean(node.children && node.children.length > 0);
  let childList: HTMLUListElement | null = null;
  let expanded = depth < 2;

  if (hasChildren) {
    const toggle = document.createElement('button');
    toggle.type = 'button';
    toggle.className = 'pp-trace-toggle';
    toggle.textContent = expanded ? '▾' : '▸';
    toggle.setAttribute('aria-expanded', String(expanded));
    toggle.addEventListener('click', () => {
      expanded = !expanded;
      toggle.textContent = expanded ? '▾' : '▸';
      toggle.setAttribute('aria-expanded', String(expanded));
      if (childList) {
        childList.hidden = !expanded;
      }
    });
    row.appendChild(toggle);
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
  title.textContent = 'Live Analyzer(liveParser) Reflection';
  const meta = document.createElement('span');
  meta.className = 'pp-mono';
  meta.textContent = `${refl.nodeCount} nodes · ${refl.isRootNullable ? 'nullable ε' : 'non-nullable'} · ${refl.cycleCount} cyclic`;
  header.append(title, meta);
  card.appendChild(header);

  const renderChips = (labelText: string, items: string[]): void => {
    const lbl = document.createElement('div');
    lbl.className = 'pp-muted-label';
    lbl.textContent = `${labelText} (${items.length}):`;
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

  renderChips('Live FIRST set', refl.firstSet);
  renderChips('Live FOLLOW set', refl.followSet);

  const lintLabel = document.createElement('div');
  lintLabel.className = 'pp-muted-label';
  lintLabel.textContent = `Live linter(liveParser) findings (${refl.linterIssues.length}):`;
  card.appendChild(lintLabel);

  if (refl.linterIssues.length === 0) {
    const ok = document.createElement('span');
    ok.className = 'pp-badge pp-badge-ok';
    ok.textContent = '0 linter issues';
    card.appendChild(ok);
  } else {
    const table = document.createElement('table');
    table.className = 'pp-table';
    const thead = document.createElement('thead');
    const hr = document.createElement('tr');
    for (const col of ['Severity', 'Rule', 'Description']) {
      const th = document.createElement('th');
      th.scope = 'col';
      th.textContent = col;
      hr.appendChild(th);
    }
    thead.appendChild(hr);
    table.appendChild(thead);

    const tbody = document.createElement('tbody');
    for (const issue of refl.linterIssues) {
      const tr = document.createElement('tr');
      const tdSev = document.createElement('td');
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
    card.appendChild(table);
  }

  return card;
}

function renderTraceTab(r: PlaygroundResult): void {
  const container = contentEls.trace;
  container.replaceChildren();
  traceRowById.clear();
  activeTraceRowEl = null;

  if (r.traceTruncated) {
    const note = document.createElement('p');
    note.className = 'pp-banner pp-banner-warning';
    note.textContent =
      'Trace output was truncated at maxTraceNodes to keep rendering responsive.';
    container.appendChild(note);
  }

  if (r.trace.length === 0) {
    const empty = document.createElement('p');
    empty.className = 'pp-empty';
    empty.textContent = 'No trace events recorded.';
    container.appendChild(empty);
    return;
  }

  const rootList = document.createElement('ul');
  rootList.className = 'pp-trace-list pp-trace-root';
  for (const node of r.trace) {
    rootList.appendChild(buildTraceItem(node, 0, () => undefined));
  }
  container.appendChild(rootList);
  syncActiveTraceHighlight({ scrollIntoView: false });
}

function buildTraceItem(
  node: PlaygroundTraceNodePayload,
  depth: number,
  expandParent: () => void,
): HTMLLIElement {
  const li = document.createElement('li');
  const row = document.createElement('div');
  row.className = 'pp-trace-row';
  row.dataset.traceId = String(node.id);
  row.title = 'Click to time-travel to this parser activation';

  const hasChildren = Boolean(node.children && node.children.length > 0);
  let childList: HTMLUListElement | null = null;
  let toggleBtn: HTMLButtonElement | null = null;
  let expanded = depth < 2;

  const setExpanded = (next: boolean): void => {
    expanded = next;
    if (toggleBtn) {
      toggleBtn.textContent = expanded ? '▾' : '▸';
      toggleBtn.setAttribute('aria-expanded', String(expanded));
    }
    if (childList) {
      childList.hidden = !expanded;
    }
  };

  if (hasChildren) {
    toggleBtn = document.createElement('button');
    toggleBtn.type = 'button';
    toggleBtn.className = 'pp-trace-toggle';
    toggleBtn.textContent = expanded ? '▾' : '▸';
    toggleBtn.setAttribute('aria-expanded', String(expanded));
    toggleBtn.addEventListener('click', (ev) => {
      ev.stopPropagation();
      setExpanded(!expanded);
    });
    row.appendChild(toggleBtn);
  }

  const ruleKey = node.ruleName ?? (node.isRule ? node.label : undefined);
  if (ruleKey) {
    const bpDot = document.createElement('button');
    bpDot.type = 'button';
    bpDot.className = `pp-bp-dot${breakpointRules.has(ruleKey) ? ' pp-bp-dot-active' : ''}`;
    bpDot.dataset.bpRule = ruleKey;
    bpDot.textContent = '●';
    bpDot.title = breakpointRules.has(ruleKey)
      ? `Remove breakpoint on ${ruleKey}`
      : `Break on rule ${ruleKey}`;
    bpDot.addEventListener('click', (ev) => {
      ev.stopPropagation();
      toggleBreakpointRule(ruleKey);
    });
    row.appendChild(bpDot);
  }

  const badge = document.createElement('span');
  badge.className = `pp-badge ${node.aborted ? 'pp-badge-warn' : node.isSuccess ? 'pp-badge-ok' : 'pp-badge-err'}`;
  badge.textContent = node.aborted ? 'ABORT' : node.isSuccess ? 'OK' : 'FAIL';

  const label = document.createElement('span');
  label.className = 'pp-mono';
  label.textContent = node.label;

  const spanText = document.createElement('span');
  spanText.className = 'pp-mono';
  spanText.style.color = 'var(--pp-muted-fg)';
  spanText.textContent = `[${node.startPosition}..${node.endPosition}] · ${formatMicros(node.durationMicros)}`;

  row.append(badge, label, spanText);

  if (node.failureMessage) {
    const fail = document.createElement('span');
    fail.style.color = 'var(--pp-danger)';
    fail.textContent = node.failureMessage;
    row.appendChild(fail);
  } else if (node.valuePreview) {
    const val = document.createElement('span');
    val.className = 'pp-mono';
    val.style.color = 'var(--pp-muted-fg)';
    val.textContent = `=> ${node.valuePreview}`;
    row.appendChild(val);
  }

  if (node.originSpan) {
    const jumpBtn = createJumpButton(node.originSpan);
    jumpBtn.addEventListener('click', (ev) => ev.stopPropagation());
    row.appendChild(jumpBtn);
  }

  row.addEventListener('click', () => {
    if (!latestResult || latestResult.debugSteps.length === 0) return;
    const stepIdx = findStepIndexForTraceId(latestResult.debugSteps, node.id);
    if (stepIdx !== null) {
      setActiveDebugStep(stepIdx, { scrollTrace: false });
    } else if (latestResult.debugStepsTruncated) {
      setDebuggerNote(
        `Trace node #${node.id} occurred past the maxDebugSteps cap; increase petitparser.playground.maxDebugSteps to inspect it.`,
      );
    }
  });

  traceRowById.set(node.id, { row, expandAncestors: expandParent });
  li.appendChild(row);

  if (hasChildren && node.children) {
    childList = document.createElement('ul');
    childList.className = 'pp-trace-list';
    childList.hidden = !expanded;
    const expandThis = (): void => {
      expandParent();
      if (!expanded) {
        setExpanded(true);
      }
    };
    for (const child of node.children) {
      childList.appendChild(buildTraceItem(child, depth + 1, expandThis));
    }
    li.appendChild(childList);
  }

  return li;
}

function renderDiagnoseTab(r: PlaygroundResult): void {
  const container = contentEls.diagnose;
  container.replaceChildren();

  if (r.diagnose.length === 0) {
    const empty = document.createElement('p');
    empty.className = 'pp-empty';
    empty.textContent = 'No leaf failures recorded.';
    container.appendChild(empty);
    return;
  }

  const table = document.createElement('table');
  table.className = 'pp-table';
  const caption = document.createElement('caption');
  caption.textContent = `Farthest Failures (position ${r.farthestFailurePosition ?? 0})`;
  table.appendChild(caption);

  const thead = document.createElement('thead');
  const hr = document.createElement('tr');
  for (const col of ['Location', 'Expected / Message', 'Parser', 'Rule Stack', 'Source']) {
    const th = document.createElement('th');
    th.scope = 'col';
    th.textContent = col;
    hr.appendChild(th);
  }
  thead.appendChild(hr);
  table.appendChild(thead);

  const tbody = document.createElement('tbody');
  for (const d of r.diagnose) {
    const tr = document.createElement('tr');
    const tdPos = document.createElement('td');
    tdPos.className = 'pp-mono';
    tdPos.textContent = `${d.line}:${d.column} (#${d.position})`;

    const tdMsg = document.createElement('td');
    tdMsg.textContent = d.message;

    const tdParser = document.createElement('td');
    tdParser.className = 'pp-mono';
    tdParser.textContent = d.parserLabel;

    const tdStack = document.createElement('td');
    tdStack.className = 'pp-mono';
    tdStack.textContent = d.ruleStack.join(' → ') || '—';

    const tdSrc = document.createElement('td');
    if (d.originSpan) {
      tdSrc.appendChild(createJumpButton(d.originSpan));
    } else {
      tdSrc.textContent = '—';
    }

    tr.append(tdPos, tdMsg, tdParser, tdStack, tdSrc);
    tbody.appendChild(tr);
  }
  table.appendChild(tbody);
  container.appendChild(table);
}

function renderProfileTab(r: PlaygroundResult): void {
  const container = contentEls.profile;
  container.replaceChildren();

  if (r.profile.length === 0) {
    const empty = document.createElement('p');
    empty.className = 'pp-empty';
    empty.textContent = 'No profile entries recorded.';
    container.appendChild(empty);
    return;
  }

  const table = document.createElement('table');
  table.className = 'pp-table';
  const caption = document.createElement('caption');
  caption.textContent = 'Inclusive Rule Profile (recursive double-counting removed)';
  table.appendChild(caption);

  const thead = document.createElement('thead');
  const hr = document.createElement('tr');
  for (const col of ['Rule / Parser', 'Calls', 'Success', 'Failure', 'Inclusive Time', 'Source']) {
    const th = document.createElement('th');
    th.scope = 'col';
    th.textContent = col;
    hr.appendChild(th);
  }
  thead.appendChild(hr);
  table.appendChild(thead);

  const tbody = document.createElement('tbody');
  for (const entry of r.profile) {
    const tr = document.createElement('tr');
    const tdLabel = document.createElement('td');
    tdLabel.className = 'pp-mono';
    tdLabel.textContent = entry.label;

    const tdCalls = document.createElement('td');
    tdCalls.className = 'pp-mono';
    tdCalls.textContent = String(entry.invocations);

    const tdOk = document.createElement('td');
    tdOk.className = 'pp-mono';
    tdOk.textContent = String(entry.successes);

    const tdFail = document.createElement('td');
    tdFail.className = 'pp-mono';
    tdFail.textContent = String(entry.failures);

    const tdTime = document.createElement('td');
    tdTime.className = 'pp-mono';
    tdTime.textContent = formatMicros(entry.inclusiveMicros);

    const tdSrc = document.createElement('td');
    if (entry.originSpan) {
      tdSrc.appendChild(createJumpButton(entry.originSpan));
    } else {
      tdSrc.textContent = '—';
    }

    tr.append(tdLabel, tdCalls, tdOk, tdFail, tdTime, tdSrc);
    tbody.appendChild(tr);
  }
  table.appendChild(tbody);
  container.appendChild(table);
}

function renderBacktrackTab(r: PlaygroundResult): void {
  const container = contentEls.backtrack;
  container.replaceChildren();

  // Character-aligned backtrack heatmap overlay
  const heatHeading = document.createElement('div');
  heatHeading.style.fontWeight = '600';
  heatHeading.style.marginBottom = '6px';
  heatHeading.textContent = 'Input Backtrack Heatmap (redundant re-parses per offset)';
  container.appendChild(heatHeading);

  const heatBox = document.createElement('div');
  heatBox.className = 'pp-heatmap-box';
  if (latestInput.length === 0) {
    heatBox.textContent = '(empty input)';
  } else if (r.heatmap.length === 0) {
    heatBox.textContent = latestInput;
  } else {
    let cursor = 0;
    for (const seg of r.heatmap) {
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
  container.appendChild(heatBox);

  if (r.backtrackHotspots.length === 0) {
    const empty = document.createElement('p');
    empty.className = 'pp-empty';
    empty.textContent = 'No redundant backtracking hotspots detected.';
    container.appendChild(empty);
    return;
  }

  const table = document.createElement('table');
  table.className = 'pp-table';
  const caption = document.createElement('caption');
  caption.textContent = `Backtrack Hotspots (${r.backtrackHotspots.length})`;
  table.appendChild(caption);

  const thead = document.createElement('thead');
  const hr = document.createElement('tr');
  for (const col of ['Rule / Parser', 'Redundant Visits', 'Max @ Offset', 'Worst Offset', 'Total Calls', 'Source']) {
    const th = document.createElement('th');
    th.scope = 'col';
    th.textContent = col;
    hr.appendChild(th);
  }
  thead.appendChild(hr);
  table.appendChild(thead);

  const tbody = document.createElement('tbody');
  for (const b of r.backtrackHotspots) {
    const tr = document.createElement('tr');
    const tdLabel = document.createElement('td');
    tdLabel.className = 'pp-mono';
    tdLabel.textContent = b.label;

    const tdRed = document.createElement('td');
    tdRed.className = 'pp-mono';
    tdRed.textContent = String(b.redundantVisits);

    const tdMax = document.createElement('td');
    tdMax.className = 'pp-mono';
    tdMax.textContent = String(b.maxVisitsAtSingleOffset);

    const tdOff = document.createElement('td');
    tdOff.className = 'pp-mono';
    tdOff.textContent = String(b.worstOffset);

    const tdTotal = document.createElement('td');
    tdTotal.className = 'pp-mono';
    tdTotal.textContent = String(b.totalInvocations);

    const tdSrc = document.createElement('td');
    if (b.originSpan) {
      tdSrc.appendChild(createJumpButton(b.originSpan));
    } else {
      tdSrc.textContent = '—';
    }

    tr.append(tdLabel, tdRed, tdMax, tdOff, tdTotal, tdSrc);
    tbody.appendChild(tr);
  }
  table.appendChild(tbody);
  container.appendChild(table);
}

function renderProgressTab(r: PlaygroundResult): void {
  const container = contentEls.progress;
  container.replaceChildren();
  progressSvgEl = null;
  progressCursorLine = null;
  progressCursorDot = null;

  if (!r.progressSvg) {
    const empty = document.createElement('p');
    empty.className = 'pp-empty';
    empty.textContent = 'No progress chart available.';
    container.appendChild(empty);
    return;
  }

  const hint = document.createElement('div');
  hint.className = 'pp-muted-label';
  hint.textContent =
    r.debugSteps.length > 0
      ? 'Click or drag across the Progress chart to time-travel scrub parser steps.'
      : r.fatalErrors.length > 0
        ? 'Execution was blocked by fatal grammar errors; no steps were recorded.'
        : 'Step recording is disabled (set petitparser.playground.maxDebugSteps > 0 to scrub).';
  container.appendChild(hint);

  const wrap = document.createElement('div');
  wrap.className = 'pp-progress-wrap';
  const parsed = parseSafeSvgElement(r.progressSvg);
  if (parsed) {
    if (r.debugSteps.length > 0) {
      parsed.classList.add('pp-progress-scrubbable');
      wireProgressSvgScrubbing(parsed);
    }
    progressSvgEl = parsed;
    wrap.appendChild(parsed);
    syncProgressSvgCursor();
  }
  container.appendChild(wrap);
}

// ---------------------------------------------------------------------------
// Level 1 Time-Travel Parser Debugger controller
// ---------------------------------------------------------------------------

function resolveStepSpan(
  r: PlaygroundResult,
  step: PlaygroundDebugStepPayload,
): SpanPayload | undefined {
  if (step.spanId === undefined) return undefined;
  return r.debugSpans[step.spanId];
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

function populateDebuggerForResult(r: PlaygroundResult): void {
  cancelPendingDebugHostSync();
  activeDebugStepIndex = null;
  dbgInspectorEl.hidden = true;
  btnDbgExit.hidden = true;
  setDebuggerNote(null);

  const steps = r.debugSteps ?? [];
  if (steps.length === 0) {
    dbgBarEl.hidden = true;
    return;
  }

  dbgBarEl.hidden = false;
  sliderDbg.min = '0';
  sliderDbg.max = String(Math.max(0, steps.length - 1));
  sliderDbg.value = '0';
  dbgCounterEl.textContent = `Ready · ${steps.length.toLocaleString()} steps${r.debugStepsTruncated ? ' (capped)' : ''}`;

  if (r.debugStepsTruncated) {
    setDebuggerNote(
      `Step history capped at ${steps.length.toLocaleString()} events (adjust petitparser.playground.maxDebugSteps to increase).`,
    );
  }

  // Populate Break-on-Rule selector with unique rule labels observed in this run.
  const previousSelection = selDbgBpRule.value;
  const ruleNames = new Set<string>();
  for (const s of steps) {
    const key = s.ruleName ?? (s.isRule ? s.label : undefined);
    if (key) ruleNames.add(key);
  }
  if (ruleNames.size === 0) {
    for (const s of steps) {
      ruleNames.add(s.label);
    }
  }
  const sortedRules = [...ruleNames].sort();
  selDbgBpRule.replaceChildren();
  const placeholder = document.createElement('option');
  placeholder.value = '';
  placeholder.textContent =
    sortedRules.length > 0 ? 'Select rule...' : 'No rules recorded';
  selDbgBpRule.appendChild(placeholder);
  for (const rule of sortedRules) {
    const opt = document.createElement('option');
    opt.value = rule;
    opt.textContent = breakpointRules.has(rule) ? `● ${rule}` : rule;
    selDbgBpRule.appendChild(opt);
  }
  if (previousSelection && ruleNames.has(previousSelection)) {
    selDbgBpRule.value = previousSelection;
  }

  renderBreakpointChips();
  updateDebuggerButtons();
}

function renderBreakpointChips(): void {
  dbgBpListEl.replaceChildren();
  for (const rule of [...breakpointRules].sort()) {
    const chip = document.createElement('button');
    chip.type = 'button';
    chip.className = 'pp-dbg-bp-chip';
    chip.textContent = `● ${rule} ×`;
    chip.title = `Remove breakpoint on ${rule}`;
    chip.addEventListener('click', () => toggleBreakpointRule(rule));
    dbgBpListEl.appendChild(chip);
  }
  const hasBps = breakpointRules.size > 0;
  btnDbgBpPrev.disabled = !hasBps;
  btnDbgBpNext.disabled = !hasBps;

  // Keep trace breakpoint dots in sync without re-rendering the entire tree.
  const dots = contentEls.trace.querySelectorAll<HTMLButtonElement>('.pp-bp-dot');
  for (const dot of dots) {
    const r = dot.dataset.bpRule;
    if (!r) continue;
    const isActive = breakpointRules.has(r);
    dot.classList.toggle('pp-bp-dot-active', isActive);
    dot.title = isActive ? `Remove breakpoint on ${r}` : `Break on rule ${r}`;
  }

  // Keep selector labels in sync.
  for (const opt of Array.from(selDbgBpRule.options)) {
    if (!opt.value) continue;
    opt.textContent = breakpointRules.has(opt.value)
      ? `● ${opt.value}`
      : opt.value;
  }
}

function toggleBreakpointRule(rule: string): void {
  const trimmed = rule.trim();
  if (!trimmed) return;
  if (breakpointRules.has(trimmed)) {
    breakpointRules.delete(trimmed);
  } else {
    breakpointRules.add(trimmed);
  }
  saveState();
  renderBreakpointChips();
  if (activeDebugStepIndex !== null && latestResult) {
    renderDebugInspector(latestResult, latestResult.debugSteps[activeDebugStepIndex]);
  }
}

function updateDebuggerButtons(): void {
  const total = latestResult?.debugSteps.length ?? 0;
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
    const count = latestResult.debugSteps.length;
    dbgCounterEl.textContent = `Ready · ${count.toLocaleString()} steps${latestResult.debugStepsTruncated ? ' (capped)' : ''}`;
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
  if (!latestResult || latestResult.debugSteps.length === 0) return;
  const steps = latestResult.debugSteps;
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

function renderDebugInspector(
  r: PlaygroundResult,
  step: PlaygroundDebugStepPayload,
): void {
  // 1. Metadata strip: phase/outcome badge, label, range, cursor, duration, backtrack, preview, Dart jump
  dbgMetaEl.replaceChildren();

  const badge = document.createElement('span');
  badge.className = 'pp-badge';
  if (step.phase === 'enter') {
    badge.textContent = 'ENTER';
  } else if (step.outcome === 'success') {
    badge.classList.add('pp-badge-ok');
    badge.textContent = 'OK';
  } else if (step.outcome === 'aborted') {
    badge.classList.add('pp-badge-warn');
    badge.textContent = 'ABORT';
  } else {
    badge.classList.add('pp-badge-err');
    badge.textContent = 'FAIL';
  }

  const labelEl = document.createElement('strong');
  labelEl.className = 'pp-mono';
  labelEl.textContent = step.label;

  const syncedInput = buildSynchronizedInputSegments(latestInput, r.heatmap, step);

  const posEl = document.createElement('span');
  posEl.className = 'pp-mono';
  posEl.textContent =
    step.phase === 'enter'
      ? `@ ${step.position} (L${syncedInput.line}:${syncedInput.column})`
      : `[${step.startPosition}..${step.endPosition}] · cursor ${step.position} (L${syncedInput.line}:${syncedInput.column})`;

  dbgMetaEl.append(badge, labelEl, posEl);

  if (step.durationMicros !== undefined) {
    const durEl = document.createElement('span');
    durEl.className = 'pp-mono';
    durEl.textContent = formatMicros(step.durationMicros);
    dbgMetaEl.appendChild(durEl);
  }

  if (step.visitCount > 1) {
    const btBadge = document.createElement('span');
    btBadge.className = 'pp-badge pp-badge-warn';
    btBadge.textContent = `Backtrack visit #${step.visitCount} @ ${step.startPosition}`;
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
    valEl.textContent = `=> ${step.valuePreview}`;
    dbgMetaEl.appendChild(valEl);
  }

  const span = resolveStepSpan(r, step);
  if (span) {
    dbgMetaEl.appendChild(createJumpButton(span));
  }

  // 2. Synchronized input cursor + matched/failed range + backtrack heatmap overlay
  dbgInputEl.replaceChildren();
  if (latestInput.length === 0) {
    const cursor = document.createElement('span');
    cursor.className = 'pp-dbg-cursor';
    cursor.title = 'Cursor @ 0 (empty input)';
    const emptyText = document.createElement('span');
    emptyText.className = 'pp-dbg-val-text';
    emptyText.textContent = '(empty input)';
    dbgInputEl.append(cursor, emptyText);
  } else {
    for (const seg of syncedInput.segments) {
      if (seg.cursorBefore) {
        const cursor = document.createElement('span');
        cursor.className = 'pp-dbg-cursor';
        cursor.title = `Cursor @ offset ${syncedInput.cursorOffset} (L${syncedInput.line}:${syncedInput.column})`;
        dbgInputEl.appendChild(cursor);
      }
      if (seg.heatLevel === 0 && seg.rangeKind === 'none') {
        dbgInputEl.appendChild(document.createTextNode(seg.text));
      } else {
        const spanEl = document.createElement('span');
        const classes: string[] = [];
        if (seg.heatLevel > 0) classes.push(`pp-heat-${seg.heatLevel}`);
        if (seg.rangeKind === 'matched') classes.push('pp-dbg-range-matched');
        else if (seg.rangeKind === 'failed') classes.push('pp-dbg-range-failed');
        else if (seg.rangeKind === 'active') classes.push('pp-dbg-range-active');
        spanEl.className = classes.join(' ');
        spanEl.textContent = seg.text;
        dbgInputEl.appendChild(spanEl);
      }
    }
    if (syncedInput.cursorAtEnd) {
      const cursor = document.createElement('span');
      cursor.className = 'pp-dbg-cursor';
      cursor.title = `Cursor @ EOF (offset ${syncedInput.cursorOffset})`;
      dbgInputEl.appendChild(cursor);
    }
  }

  // 3. Active rule call stack breadcrumbs (click any frame to toggle rule breakpoint)
  dbgStackEl.replaceChildren();
  const stackLabel = document.createElement('span');
  stackLabel.className = 'pp-dbg-counter';
  stackLabel.textContent = 'Call stack:';
  dbgStackEl.appendChild(stackLabel);

  if (step.ruleStack.length === 0) {
    const rootFrame = document.createElement('span');
    rootFrame.className = 'pp-dbg-frame pp-dbg-frame-top';
    rootFrame.textContent = step.label;
    dbgStackEl.appendChild(rootFrame);
  } else {
    step.ruleStack.forEach((ruleName, idx) => {
      if (idx > 0) {
        const sep = document.createElement('span');
        sep.className = 'pp-dbg-counter';
        sep.textContent = '→';
        dbgStackEl.appendChild(sep);
      }
      const isTop = idx === step.ruleStack.length - 1;
      const hasBp = breakpointRules.has(ruleName);
      const btn = document.createElement('button');
      btn.type = 'button';
      btn.className = `pp-dbg-frame${isTop ? ' pp-dbg-frame-top' : ''}${hasBp ? ' pp-dbg-frame-bp' : ''}`;
      btn.textContent = hasBp ? `● ${ruleName}` : ruleName;
      btn.title = hasBp
        ? `Click to remove breakpoint on ${ruleName}`
        : `Click to set breakpoint on ${ruleName}`;
      btn.addEventListener('click', () => toggleBreakpointRule(ruleName));
      dbgStackEl.appendChild(btn);
    });
  }
}

function syncActiveTraceHighlight(options: { scrollIntoView: boolean }): void {
  if (activeTraceRowEl) {
    activeTraceRowEl.classList.remove('pp-trace-row-active');
    activeTraceRowEl = null;
  }
  if (!latestResult || activeDebugStepIndex === null) return;
  const step = latestResult.debugSteps[activeDebugStepIndex];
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
    if (!latestResult || latestResult.debugSteps.length === 0) return;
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
    const idx = findNearestStepIndexForProgressStep(
      latestResult.debugSteps,
      targetStep,
    );
    if (idx !== null) {
      setActiveDebugStep(idx, { scrollTrace: false, throttleHostSync: throttle });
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
  if (!latestResult || activeDebugStepIndex === null) {
    if (progressCursorLine) progressCursorLine.setAttribute('visibility', 'hidden');
    if (progressCursorDot) progressCursorDot.setAttribute('visibility', 'hidden');
    return;
  }
  const step = latestResult.debugSteps[activeDebugStepIndex];
  if (!step) return;

  const svgNs = 'http://www.w3.org/2000/svg';
  if (!progressCursorLine) {
    progressCursorLine = document.createElementNS(svgNs, 'line');
    progressCursorLine.setAttribute('class', 'pp-prog-cursor-line');
    progressSvgEl.appendChild(progressCursorLine);
  }
  if (!progressCursorDot) {
    progressCursorDot = document.createElementNS(svgNs, 'circle');
    progressCursorDot.setAttribute('r', '4');
    progressSvgEl.appendChild(progressCursorDot);
  }

  const vbW = Number.parseFloat(progressSvgEl.dataset.vbW ?? '560') || 560;
  const vbH = Number.parseFloat(progressSvgEl.dataset.vbH ?? '180') || 180;
  const padLeft = Number.parseFloat(progressSvgEl.dataset.padLeft ?? '44') || 44;
  const padRight = Number.parseFloat(progressSvgEl.dataset.padRight ?? '16') || 16;
  const padTop = Number.parseFloat(progressSvgEl.dataset.padTop ?? '16') || 16;
  const padBottom = Number.parseFloat(progressSvgEl.dataset.padBottom ?? '28') || 28;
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
  const total = latestResult?.debugSteps.length ?? 0;
  if (total === 0) return;
  const next = activeDebugStepIndex === null ? total - 1 : activeDebugStepIndex - 1;
  setActiveDebugStep(next);
});
btnDbgNext.addEventListener('click', () => {
  const total = latestResult?.debugSteps.length ?? 0;
  if (total === 0) return;
  const next = activeDebugStepIndex === null ? 0 : activeDebugStepIndex + 1;
  setActiveDebugStep(next);
});
btnDbgLast.addEventListener('click', () => {
  const total = latestResult?.debugSteps.length ?? 0;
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
  if (!latestResult || latestResult.debugSteps.length === 0) return;
  const idx = findFarthestFailureStepIndex(
    latestResult.debugSteps,
    activeDebugStepIndex,
    latestResult.farthestFailurePosition,
  );
  if (idx === null) {
    setDebuggerNote('No failure steps recorded in this run.');
    return;
  }
  const step = latestResult.debugSteps[idx];
  setActiveDebugStep(idx, {
    note: `Farthest failure @ offset ${step.position} (${step.label})`,
  });
});

btnDbgWorstCliff.addEventListener('click', () => {
  if (!latestResult || latestResult.debugSteps.length === 0) return;
  const cliff = findWorstBacktrackCliff(
    latestResult.debugSteps,
    latestResult.backtrackHotspots,
  );
  if (!cliff) {
    setDebuggerNote('No backtracking cliffs detected in this run.');
    return;
  }
  const note = cliff.fallbackByVisitCount
    ? `Backtrack hotspot @ offset ${cliff.fromPosition} (${cliff.toLabel})`
    : `Worst backtrack cliff: pos ${cliff.fromPosition} → ${cliff.toPosition} (-${cliff.drop}) from ${cliff.fromLabel} to ${cliff.toLabel}`;
  setActiveDebugStep(cliff.index, { note });
});

btnDbgBpToggle.addEventListener('click', () => {
  if (!selDbgBpRule.value) return;
  toggleBreakpointRule(selDbgBpRule.value);
});

btnDbgBpNext.addEventListener('click', () => {
  if (!latestResult || latestResult.debugSteps.length === 0) return;
  const next = findNextBreakpointStepIndex(
    latestResult.debugSteps,
    activeDebugStepIndex,
    breakpointRules,
    'forward',
  );
  if (next === null) {
    setDebuggerNote('No further rule breakpoint hits ahead.');
    return;
  }
  const step = latestResult.debugSteps[next];
  setActiveDebugStep(next, {
    note: `Hit breakpoint on ${step.ruleName ?? step.label} @ offset ${step.position}`,
  });
});

btnDbgBpPrev.addEventListener('click', () => {
  if (!latestResult || latestResult.debugSteps.length === 0) return;
  const prev = findNextBreakpointStepIndex(
    latestResult.debugSteps,
    activeDebugStepIndex,
    breakpointRules,
    'backward',
  );
  if (prev === null) {
    setDebuggerNote('No earlier rule breakpoint hits before current step.');
    return;
  }
  const step = latestResult.debugSteps[prev];
  setActiveDebugStep(prev, {
    note: `Hit breakpoint on ${step.ruleName ?? step.label} @ offset ${step.position}`,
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
  if (!latestResult || latestResult.debugSteps.length === 0) return;
  if (ev.key === 'ArrowRight') {
    ev.preventDefault();
    const next = activeDebugStepIndex === null ? 0 : activeDebugStepIndex + 1;
    setActiveDebugStep(next);
  } else if (ev.key === 'ArrowLeft') {
    ev.preventDefault();
    const prev =
      activeDebugStepIndex === null
        ? latestResult.debugSteps.length - 1
        : activeDebugStepIndex - 1;
    setActiveDebugStep(prev);
  }
});

function createJumpButton(span: SpanPayload): HTMLButtonElement {
  const btn = document.createElement('button');
  btn.type = 'button';
  btn.className = 'pp-link-btn pp-mono';
  btn.textContent = span.line !== undefined ? `L${span.line}` : 'Jump';
  btn.addEventListener('click', () => {
    vscode.postMessage({ type: 'jumpToSpan', span });
  });
  return btn;
}

function formatMicros(us: number): string {
  if (us < 1000) return `${us} µs`;
  if (us < 1_000_000) return `${(us / 1000).toFixed(2)} ms`;
  return `${(us / 1_000_000).toFixed(2)} s`;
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
    }
    populateSelectors(msg.inspect, msg.state);
    return;
  }

  if (msg.type === 'running') {
    cancelPendingDebugHostSync();
    const runMode = msg.mode ?? activeMode;
    summaryEl.textContent =
      runMode === 'live'
        ? 'Running in Live Dart Mode...'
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
          'Unsaved changes in Dart source — Live Dart Mode executes saved disk files. Save file to refresh Live Dart runner.',
        canSaveFile: true,
      });
    } else {
      renderLiveNotice(null);
    }
    return;
  }

  if (msg.type === 'generatingSample') {
    btnGenerate.disabled = msg.busy;
    btnGenerate.textContent = msg.busy ? 'Generating...' : 'Generate Sample';
    if (msg.busy) {
      summaryEl.textContent = 'Synthesizing samples via min-depth DP...';
    }
    return;
  }

  if (msg.type === 'generatedSamples') {
    const gen = msg.result;
    selGenerated.replaceChildren();
    if (gen.samples.length === 0) {
      wrapGenerated.hidden = true;
      errorEl.textContent =
        gen.reason ?? 'Could not synthesize a valid sample for this target.';
      errorEl.hidden = false;
      summaryEl.textContent = gen.uninhabited
        ? 'Uninhabited rule (no finite sample)'
        : 'No sample synthesized';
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
      const clipped = preview.length > 36 ? `${preview.slice(0, 36)}…` : preview;
      opt.textContent = `${marker} #${index + 1}: ${clipped}`;
      selGenerated.appendChild(opt);
    });
    if (msg.selectedIndex >= 0 && msg.selectedIndex < gen.samples.length) {
      selGenerated.value = String(msg.selectedIndex);
      inputEl.value = gen.samples[msg.selectedIndex].text;
      latestInput = inputEl.value;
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
    dbgBarEl.hidden = true;
    dbgInspectorEl.hidden = true;
    btnDbgExit.hidden = true;
    setDebuggerNote(null);
    syncActiveTraceHighlight({ scrollIntoView: false });
    syncProgressSvgCursor();
    errorEl.textContent = msg.message;
    errorEl.hidden = false;
    summaryEl.textContent = 'Error';
    return;
  }

  if (msg.type === 'result') {
    errorEl.hidden = true;
    if (msg.inspect) {
      populateSelectors(msg.inspect, msg.state);
    }
    latestResult = msg.result;
    latestInput = msg.state.input;
    updateSummaryAndBanners(msg.result);
    populateDebuggerForResult(msg.result);
    dirtyTabs.add('result');
    dirtyTabs.add('trace');
    dirtyTabs.add('diagnose');
    dirtyTabs.add('profile');
    dirtyTabs.add('backtrack');
    dirtyTabs.add('progress');
    renderActiveTabIfDirty();
  }
});

renderHistoryOptions();
vscode.postMessage({ type: 'ready' });
