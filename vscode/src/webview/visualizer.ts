import type {
  DependencyGraphResult,
  InspectGrammarResult,
  OptimizerDiffResult,
  RailroadSvgResult,
  SpanPayload,
  VisualizerTab,
} from '../types';
import {
  parseSafeSvgElement,
  resolveSvgClickAction,
  SvgCanvasController,
} from './canvasController';
import { wireAccessibleTabs } from './tabs';

interface VsCodeApi {
  postMessage(message: unknown): void;
  getState<T>(): T | undefined;
  setState<T>(state: T): void;
}

declare function acquireVsCodeApi(): VsCodeApi;

interface PersistedVisualizerState {
  tab: VisualizerTab;
  optPreview: 'after' | 'before';
}

interface HostStateSnapshot {
  tab: VisualizerTab;
  filePath: string;
  grammarName?: string;
  ruleName?: string;
  parserName?: string;
  allRules: boolean;
  optimized: boolean;
  layout: 'layered' | 'stress' | 'tree' | 'radial';
  hops: 'all' | '1' | '2';
}

type HostMessage =
  | { type: 'loading'; tab: VisualizerTab; state: HostStateSnapshot }
  | {
      type: 'data';
      tab: VisualizerTab;
      state: HostStateSnapshot;
      inspect: InspectGrammarResult;
      railroad?: RailroadSvgResult;
      dependency?: DependencyGraphResult;
      optimizer?: OptimizerDiffResult;
    }
  | {
      type: 'error';
      tab: VisualizerTab;
      state: HostStateSnapshot;
      inspect?: InspectGrammarResult | null;
      message: string;
    }
  | { type: 'highlightRule'; ruleName: string };

const vscode = acquireVsCodeApi();
const persisted = vscode.getState<PersistedVisualizerState>() ?? {
  tab: 'railroad',
  optPreview: 'after',
};

const headingEl = document.getElementById('viz-heading')!;
const errorEl = document.getElementById('viz-error')!;
const statusEl = document.getElementById('viz-status')!;
const zoomLabelEl = document.getElementById('zoom-label')!;

const selTarget = document.getElementById('sel-target') as HTMLSelectElement;
const selRule = document.getElementById('sel-rule') as HTMLSelectElement;
const wrapRule = document.getElementById('wrap-rule')!;
const wrapAllRules = document.getElementById('wrap-all-rules')!;
const chkAllRules = document.getElementById('chk-all-rules') as HTMLInputElement;
const wrapOptimized = document.getElementById('wrap-optimized')!;
const chkOptimized = document.getElementById('chk-optimized') as HTMLInputElement;
const wrapLayout = document.getElementById('wrap-layout')!;
const selLayout = document.getElementById('sel-layout') as HTMLSelectElement;
const wrapHops = document.getElementById('wrap-hops')!;
const selHops = document.getElementById('sel-hops') as HTMLSelectElement;

const btnZoomOut = document.getElementById('btn-zoom-out') as HTMLButtonElement;
const btnZoomIn = document.getElementById('btn-zoom-in') as HTMLButtonElement;
const btnZoomFit = document.getElementById('btn-zoom-fit') as HTMLButtonElement;
const btnZoom100 = document.getElementById('btn-zoom-100') as HTMLButtonElement;
const btnExportSvg = document.getElementById('btn-export-svg') as HTMLButtonElement;
const btnExportDot = document.getElementById('btn-export-dot') as HTMLButtonElement;
const btnExportMmd = document.getElementById('btn-export-mmd') as HTMLButtonElement;

const canvasRailroad = document.getElementById('canvas-railroad')!;
const canvasDependency = document.getElementById('canvas-dependency')!;
const optMetricsEl = document.getElementById('opt-metrics')!;
const optContentEl = document.getElementById('opt-content')!;

let currentTab: VisualizerTab = persisted.tab;
let optPreview: 'after' | 'before' = persisted.optPreview;
let currentOriginSpans: Record<string, SpanPayload> = {};
let lastOptimizer: OptimizerDiffResult | null = null;
let suppressControlEvents = false;

const updateZoomLabel = (scale: number): void => {
  zoomLabelEl.textContent = `${Math.round(scale * 100)}%`;
};

const railroadCanvas = new SvgCanvasController(canvasRailroad, updateZoomLabel);
const dependencyCanvas = new SvgCanvasController(
  canvasDependency,
  updateZoomLabel,
);

function activeCanvas(): SvgCanvasController | null {
  if (currentTab === 'railroad') return railroadCanvas;
  if (currentTab === 'dependency') return dependencyCanvas;
  return null;
}

function updateToolbarVisibility(tab: VisualizerTab): void {
  const isRailroad = tab === 'railroad';
  const isDep = tab === 'dependency';
  const hasCanvas = isRailroad || isDep;

  wrapAllRules.hidden = !isRailroad;
  wrapOptimized.hidden = !isRailroad;
  wrapLayout.hidden = !isDep;
  wrapHops.hidden = !isDep;

  btnZoomOut.disabled = !hasCanvas;
  btnZoomIn.disabled = !hasCanvas;
  btnZoomFit.disabled = !hasCanvas;
  btnZoom100.disabled = !hasCanvas;
  btnExportDot.hidden = !isDep;
  btnExportMmd.hidden = !isDep;

  const canvas = activeCanvas();
  if (canvas) {
    updateZoomLabel(canvas.currentScale);
  }
}

const tabsController = wireAccessibleTabs<VisualizerTab>({
  tablist: document.getElementById('viz-tablist')!,
  tabs: [
    document.getElementById('tab-railroad') as HTMLButtonElement,
    document.getElementById('tab-dependency') as HTMLButtonElement,
    document.getElementById('tab-optimizer') as HTMLButtonElement,
  ],
  panels: new Map<VisualizerTab, HTMLElement>([
    ['railroad', document.getElementById('panel-railroad')!],
    ['dependency', document.getElementById('panel-dependency')!],
    ['optimizer', document.getElementById('panel-optimizer')!],
  ]),
  initialTab: currentTab,
  onSelect: (tab) => {
    const changed = tab !== currentTab;
    currentTab = tab;
    vscode.setState<PersistedVisualizerState>({ tab: currentTab, optPreview });
    updateToolbarVisibility(tab);
    if (changed && !suppressControlEvents) {
      vscode.postMessage({ type: 'setTab', tab });
    }
  },
});

// Zoom & export buttons
btnZoomOut.addEventListener('click', () => activeCanvas()?.zoomBy(1 / 1.2));
btnZoomIn.addEventListener('click', () => activeCanvas()?.zoomBy(1.2));
btnZoomFit.addEventListener('click', () => activeCanvas()?.fit());
btnZoom100.addEventListener('click', () => activeCanvas()?.reset100());
btnExportSvg.addEventListener('click', () =>
  vscode.postMessage({
    type: 'export',
    format: 'svg',
    variant: currentTab === 'optimizer' ? optPreview : undefined,
  }),
);
btnExportDot.addEventListener('click', () =>
  vscode.postMessage({ type: 'export', format: 'dot' }),
);
btnExportMmd.addEventListener('click', () =>
  vscode.postMessage({ type: 'export', format: 'mermaid' }),
);

// Target/option controls
selTarget.addEventListener('change', () => {
  if (suppressControlEvents) return;
  const val = selTarget.value;
  if (val.startsWith('grammar:')) {
    vscode.postMessage({
      type: 'setOptions',
      grammarName: val.slice('grammar:'.length),
      parserName: '',
    });
  } else if (val.startsWith('standalone:')) {
    vscode.postMessage({
      type: 'setOptions',
      parserName: val.slice('standalone:'.length),
      grammarName: '',
    });
  }
});

selRule.addEventListener('change', () => {
  if (suppressControlEvents) return;
  vscode.postMessage({ type: 'setOptions', ruleName: selRule.value });
});

chkAllRules.addEventListener('change', () => {
  if (suppressControlEvents) return;
  vscode.postMessage({ type: 'setOptions', allRules: chkAllRules.checked });
});

chkOptimized.addEventListener('change', () => {
  if (suppressControlEvents) return;
  vscode.postMessage({ type: 'setOptions', optimized: chkOptimized.checked });
});

selLayout.addEventListener('change', () => {
  if (suppressControlEvents) return;
  vscode.postMessage({ type: 'setOptions', layout: selLayout.value });
});

selHops.addEventListener('change', () => {
  if (suppressControlEvents) return;
  vscode.postMessage({ type: 'setOptions', hops: selHops.value });
});

// Delegated SVG click-to-jump for both Railroad and Dependency Graph canvases
function attachSvgNavigation(viewport: HTMLElement): void {
  viewport.addEventListener('click', (e) => {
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
        type: 'jumpToRule',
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
}

attachSvgNavigation(canvasRailroad);
attachSvgNavigation(canvasDependency);

function populateSelectors(
  inspect: InspectGrammarResult | null | undefined,
  state: HostStateSnapshot,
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

    chkAllRules.checked = state.allRules;
    chkOptimized.checked = state.optimized;
    selLayout.value = state.layout;
    selHops.value = state.hops;

    const titleTarget =
      state.parserName ??
      (state.grammarName
        ? state.ruleName && !state.allRules
          ? `${state.grammarName}.${state.ruleName}()`
          : state.grammarName
        : 'Grammar Visualizer');
    headingEl.textContent = `PetitParser Visualizer — ${titleTarget}`;
  } finally {
    suppressControlEvents = false;
  }
}

function renderOptimizerDiff(diff: OptimizerDiffResult): void {
  lastOptimizer = diff;
  optMetricsEl.replaceChildren();

  const metrics: Array<[string, string]> = [
    ['Target', diff.targetName],
    ['Nodes Before', String(diff.beforeNodeCount)],
    ['Nodes After', String(diff.afterNodeCount)],
    [
      'Reduction',
      `${diff.nodesRemoved} (${diff.reductionPercent.toFixed(1)}%)`,
    ],
    ['Rewrites', String(diff.rewrites.length)],
  ];

  for (const [label, value] of metrics) {
    const box = document.createElement('div');
    box.className = 'pp-metric';
    const l = document.createElement('span');
    l.className = 'pp-metric-label';
    l.textContent = label;
    const v = document.createElement('span');
    v.className = 'pp-metric-value pp-mono';
    v.textContent = value;
    box.append(l, v);
    optMetricsEl.appendChild(box);
  }

  optContentEl.replaceChildren();

  // Before / After SVG comparison toggle
  if (diff.beforeSvg || diff.afterSvg) {
    const toggleRow = document.createElement('div');
    toggleRow.className = 'pp-opt-svg-toggle';

    const btnAfter = document.createElement('button');
    btnAfter.type = 'button';
    btnAfter.textContent = 'After Optimization';
    if (optPreview === 'after') btnAfter.classList.add('pp-primary');

    const btnBefore = document.createElement('button');
    btnBefore.type = 'button';
    btnBefore.textContent = 'Before Optimization';
    if (optPreview === 'before') btnBefore.classList.add('pp-primary');

    const svgBox = document.createElement('div');
    svgBox.className = 'pp-opt-svg-box';

    const renderPreview = (): void => {
      svgBox.replaceChildren();
      const raw = optPreview === 'after' ? diff.afterSvg : diff.beforeSvg;
      if (raw) {
        const parsed = parseSafeSvgElement(raw);
        if (parsed) svgBox.appendChild(parsed);
      }
      btnAfter.classList.toggle('pp-primary', optPreview === 'after');
      btnBefore.classList.toggle('pp-primary', optPreview === 'before');
    };

    btnAfter.addEventListener('click', () => {
      optPreview = 'after';
      vscode.setState<PersistedVisualizerState>({ tab: currentTab, optPreview });
      renderPreview();
    });
    btnBefore.addEventListener('click', () => {
      optPreview = 'before';
      vscode.setState<PersistedVisualizerState>({ tab: currentTab, optPreview });
      renderPreview();
    });

    toggleRow.append(btnAfter, btnBefore);
    renderPreview();
    optContentEl.append(toggleRow, svgBox);
  }

  // Rewrites table
  if (diff.rewrites.length === 0) {
    const empty = document.createElement('p');
    empty.className = 'pp-empty';
    empty.textContent = 'No optimization rewrites detected for this target.';
    optContentEl.appendChild(empty);
  } else {
    const table = document.createElement('table');
    table.className = 'pp-table';
    const caption = document.createElement('caption');
    caption.textContent = `Optimizer Rewrites (${diff.rewrites.length})`;
    table.appendChild(caption);

    const thead = document.createElement('thead');
    const headRow = document.createElement('tr');
    for (const col of ['Rewrite', 'Rule', 'Description', 'Source']) {
      const th = document.createElement('th');
      th.scope = 'col';
      th.textContent = col;
      headRow.appendChild(th);
    }
    thead.appendChild(headRow);
    table.appendChild(thead);

    const tbody = document.createElement('tbody');
    for (const rw of diff.rewrites) {
      const tr = document.createElement('tr');

      const tdTitle = document.createElement('td');
      tdTitle.textContent = rw.title;
      if (rw.relatedLintRule) {
        const badge = document.createElement('div');
        badge.className = 'pp-mono';
        badge.style.fontSize = '11px';
        badge.style.color = 'var(--pp-muted-fg)';
        badge.textContent = `lint: ${rw.relatedLintRule}`;
        tdTitle.appendChild(badge);
      }

      const tdRule = document.createElement('td');
      tdRule.className = 'pp-mono';
      tdRule.textContent = rw.owningRule ?? '—';

      const tdDesc = document.createElement('td');
      tdDesc.textContent = rw.description;

      const tdSpan = document.createElement('td');
      if (rw.span) {
        const btn = document.createElement('button');
        btn.type = 'button';
        btn.className = 'pp-link-btn pp-mono';
        btn.textContent =
          rw.span.line !== undefined ? `L${rw.span.line}` : 'Jump';
        const spanCopy = rw.span;
        btn.addEventListener('click', () => {
          vscode.postMessage({ type: 'jumpToSpan', span: spanCopy });
        });
        tdSpan.appendChild(btn);
      } else {
        tdSpan.textContent = '—';
      }

      tr.append(tdTitle, tdRule, tdDesc, tdSpan);
      tbody.appendChild(tr);
    }
    table.appendChild(tbody);
    optContentEl.appendChild(table);
  }

  // Per-rule summary table
  const changedRules = diff.ruleSummaries.filter((r) => r.nodesRemoved > 0);
  if (changedRules.length > 0) {
    const table = document.createElement('table');
    table.className = 'pp-table';
    table.style.marginTop = '14px';
    const caption = document.createElement('caption');
    caption.textContent = `Rules Reduced (${changedRules.length})`;
    table.appendChild(caption);

    const thead = document.createElement('thead');
    const hr = document.createElement('tr');
    for (const col of ['Rule', 'Before', 'After', 'Removed', 'Rewrites']) {
      const th = document.createElement('th');
      th.scope = 'col';
      th.textContent = col;
      hr.appendChild(th);
    }
    thead.appendChild(hr);
    table.appendChild(thead);

    const tbody = document.createElement('tbody');
    for (const rs of changedRules) {
      const tr = document.createElement('tr');
      const tdName = document.createElement('td');
      const btn = document.createElement('button');
      btn.type = 'button';
      btn.className = 'pp-link-btn pp-mono';
      btn.textContent = rs.ruleName;
      btn.addEventListener('click', () => {
        vscode.postMessage({ type: 'jumpToRule', ruleName: rs.ruleName });
      });
      tdName.appendChild(btn);

      for (const val of [
        String(rs.beforeNodeCount),
        String(rs.afterNodeCount),
        `-${rs.nodesRemoved}`,
        String(rs.rewriteCount),
      ]) {
        const td = document.createElement('td');
        td.className = 'pp-mono';
        td.textContent = val;
        tr.appendChild(td);
      }
      tr.prepend(tdName);
      tbody.appendChild(tr);
    }
    table.appendChild(tbody);
    optContentEl.appendChild(table);
  }
}

function highlightActiveRuleInAllRulesSvg(ruleName: string): void {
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
    suppressControlEvents = true;
    tabsController.selectTab(msg.tab, false);
    suppressControlEvents = false;
    statusEl.textContent = 'Rendering...';
    return;
  }

  if (msg.type === 'error') {
    if (msg.inspect) populateSelectors(msg.inspect, msg.state);
    errorEl.textContent = msg.message;
    errorEl.hidden = false;
    statusEl.textContent = 'Error';
    return;
  }

  if (msg.type === 'highlightRule') {
    highlightActiveRuleInAllRulesSvg(msg.ruleName);
    statusEl.textContent = `Highlighted rule ${msg.ruleName}()`;
    return;
  }

  if (msg.type === 'data') {
    errorEl.hidden = true;
    suppressControlEvents = true;
    tabsController.selectTab(msg.tab, false);
    suppressControlEvents = false;
    populateSelectors(msg.inspect, msg.state);

    if (msg.tab === 'railroad' && msg.railroad) {
      currentOriginSpans = msg.railroad.originSpans ?? {};
      const svg = parseSafeSvgElement(msg.railroad.svg);
      railroadCanvas.setSvg(svg, { fit: true });
      if (msg.state.allRules && msg.state.ruleName) {
        highlightActiveRuleInAllRulesSvg(msg.state.ruleName);
      }
      statusEl.textContent = `Railroad SVG (${Math.round(msg.railroad.width)}×${Math.round(msg.railroad.height)})`;
    } else if (msg.tab === 'dependency' && msg.dependency) {
      currentOriginSpans = msg.dependency.originSpans ?? {};
      const svg = msg.dependency.svg
        ? parseSafeSvgElement(msg.dependency.svg)
        : null;
      dependencyCanvas.setSvg(svg, { fit: true });
      const sccCount = msg.dependency.stronglyConnectedComponents.length;
      statusEl.textContent = `${msg.dependency.nodeCount} rules · ${msg.dependency.edgeCount} edges · ${sccCount} cycle SCC(s)`;
    } else if (msg.tab === 'optimizer' && msg.optimizer) {
      renderOptimizerDiff(msg.optimizer);
      statusEl.textContent = `Optimizer: ${msg.optimizer.beforeNodeCount} → ${msg.optimizer.afterNodeCount} nodes (${msg.optimizer.reductionPercent.toFixed(1)}% reduction)`;
    }
  }
});

// Prevent unused variable warning on lastOptimizer kept for state debugging
void lastOptimizer;

updateToolbarVisibility(currentTab);
vscode.postMessage({ type: 'ready' });
