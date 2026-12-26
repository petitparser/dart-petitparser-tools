import type {
  RunBacktrackHotspotPayload,
  RunDebugStepPayload,
  RunDiagnoseEntryPayload,
  RunHeatmapSegmentPayload,
  RunProfileEntryPayload,
} from '../types';
import { computeHeatmapLevel } from './canvasController';

export interface BacktrackCliffMatch {
  index: number;
  fromPosition: number;
  toPosition: number;
  drop: number;
  fromLabel: string;
  toLabel: string;
  fallbackByVisitCount?: boolean;
}

export interface SynchronizedInputSegment {
  start: number;
  end: number;
  text: string;
  heatLevel: 0 | 1 | 2 | 3 | 4;
  rangeKind: 'none' | 'active' | 'matched' | 'failed';
  cursorBefore: boolean;
}

export interface SynchronizedInputView {
  segments: SynchronizedInputSegment[];
  cursorAtEnd: boolean;
  cursorOffset: number;
  line: number;
  column: number;
}

/**
 * Computes 1-based `(line, column)` for a UTF-16 offset in `input`.
 */
export function offsetToLineColumn(
  input: string,
  offset: number,
): { line: number; column: number } {
  const clamped = Math.max(0, Math.min(offset, input.length));
  let line = 1;
  let column = 1;
  for (let i = 0; i < clamped; i++) {
    const cu = input.charCodeAt(i);
    if (cu === 10) {
      line++;
      column = 1;
    } else if (cu === 13) {
      if (i + 1 >= input.length || input.charCodeAt(i + 1) !== 10) {
        line++;
        column = 1;
      } else {
        column++;
      }
    } else {
      column++;
    }
  }
  return { line, column };
}

/**
 * Finds the best failure step at the farthest input position. If `currentIndex`
 * is already on one of the farthest-failure steps, cycles to the next candidate
 * at that position so repeated clicks inspect every alternative failure stack.
 */
export function findFarthestFailureStepIndex(
  steps: readonly RunDebugStepPayload[],
  currentIndex: number | null,
  farthestFailurePosition?: number,
): number | null {
  if (steps.length === 0) return null;

  let maxFailPos = -1;
  const failIndices: number[] = [];
  for (let i = 0; i < steps.length; i++) {
    const s = steps[i];
    if (s.outcome !== 'failure') continue;
    if (s.position > maxFailPos) {
      maxFailPos = s.position;
      failIndices.length = 0;
      failIndices.push(i);
    } else if (s.position === maxFailPos) {
      failIndices.push(i);
    }
  }

  if (failIndices.length > 0) {
    if (currentIndex !== null) {
      const posInList = failIndices.indexOf(currentIndex);
      if (posInList !== -1) {
        return failIndices[(posInList + 1) % failIndices.length];
      }
    }
    return failIndices[0];
  }

  // Fallback when all tracked rules succeeded (e.g. inner leaf failed inside a
  // recovered choice under `labeledOnly: true`): jump to the step closest to
  // `farthestFailurePosition` if recorded.
  if (farthestFailurePosition !== undefined) {
    let bestIdx = 0;
    let bestDist = Number.POSITIVE_INFINITY;
    for (let i = 0; i < steps.length; i++) {
      const dist = Math.abs(steps[i].position - farthestFailurePosition);
      if (dist < bestDist) {
        bestDist = dist;
        bestIdx = i;
      }
    }
    return bestIdx;
  }

  return null;
}

/**
 * Resolves the interned label string for a debug step.
 */
export function getDebugStepLabel(
  step: RunDebugStepPayload,
  labels: readonly string[],
): string {
  const id = step.labelId;
  if (id >= 0 && id < labels.length) {
    return labels[id];
  }
  return '';
}

/**
 * Resolves the interned rule name for a debug step, if any.
 */
export function getDebugStepRuleName(
  step: RunDebugStepPayload,
  labels: readonly string[],
): string | undefined {
  const id = step.ruleNameId;
  if (id === undefined || id < 0 || id >= labels.length) {
    return undefined;
  }
  return labels[id];
}

export interface DebugCallStackFrame {
  stepIndex: number;
  label: string;
  isRule: boolean;
  spanId?: number;
}

/**
 * Resolves the active top rule name at `stepIndex` by walking `parentIndex`
 * links up to the nearest frame with `isRule === true`.
 */
export function getDebugStepTopRule(
  steps: readonly RunDebugStepPayload[],
  stepIndex: number,
  labels: readonly string[],
): string | undefined {
  if (stepIndex < 0 || stepIndex >= steps.length) return undefined;
  let cur: number | undefined = stepIndex;
  while (cur !== undefined && cur >= 0 && cur < steps.length) {
    const frame: RunDebugStepPayload = steps[cur];
    if (frame.isRule) {
      return getDebugStepLabel(frame, labels);
    }
    const next: number | undefined = frame.parentIndex;
    if (next === undefined || next >= cur) break;
    cur = next;
  }
  return undefined;
}

/**
 * Reconstructs the active parser rule stack at `stepIndex` by walking
 * `parentIndex` links from root to leaf and keeping only rule frames.
 */
export function reconstructDebugRuleStack(
  steps: readonly RunDebugStepPayload[],
  stepIndex: number,
  labels: readonly string[],
): string[] {
  if (stepIndex < 0 || stepIndex >= steps.length) return [];
  const step = steps[stepIndex];
  const stack: string[] = [];
  let cur = step.parentIndex;
  while (cur !== undefined && cur >= 0 && cur < steps.length) {
    const parent = steps[cur];
    if (parent.isRule) {
      stack.push(getDebugStepLabel(parent, labels));
    }
    const next = parent.parentIndex;
    if (next === undefined || next >= cur) break;
    cur = next;
  }
  stack.reverse();
  if (step.isRule) {
    stack.push(getDebugStepLabel(step, labels));
  }
  return stack;
}

/**
 * Reconstructs the full tracked call stack at `stepIndex` by walking
 * `parentIndex` links from root to leaf (including non-rule combinators).
 */
export function reconstructDebugCallStack(
  steps: readonly RunDebugStepPayload[],
  stepIndex: number,
  labels: readonly string[],
): DebugCallStackFrame[] {
  if (stepIndex < 0 || stepIndex >= steps.length) return [];
  const step = steps[stepIndex];
  const frames: DebugCallStackFrame[] = [
    {
      stepIndex,
      label: getDebugStepLabel(step, labels),
      isRule: step.isRule,
      spanId: step.spanId,
    },
  ];
  let cur = step.parentIndex;
  while (cur !== undefined && cur >= 0 && cur < steps.length) {
    const parent = steps[cur];
    frames.push({
      stepIndex: cur,
      label: getDebugStepLabel(parent, labels),
      isRule: parent.isRule,
      spanId: parent.spanId,
    });
    const next = parent.parentIndex;
    if (next === undefined || next >= cur) break;
    cur = next;
  }
  frames.reverse();
  return frames;
}

/**
 * Locates the worst backtracking cliff in `steps` — the largest backward cursor
 * drop (`prev.position - curr.position > 0`). If no strict cursor drop exists
 * (e.g. zero-length rule re-entered repeatedly at the same offset), falls back
 * to the highest `visitCount > 1` revisit or hotspot offset.
 */
export function findWorstBacktrackCliff(
  steps: readonly RunDebugStepPayload[],
  labels: readonly string[],
  hotspots?: readonly RunBacktrackHotspotPayload[],
): BacktrackCliffMatch | null {
  if (steps.length === 0) return null;

  let best: BacktrackCliffMatch | null = null;
  for (let i = 1; i < steps.length; i++) {
    const prev = steps[i - 1];
    const curr = steps[i];
    const drop = prev.position - curr.position;
    if (drop > 0 && (best === null || drop > best.drop)) {
      best = {
        index: i,
        fromPosition: prev.position,
        toPosition: curr.position,
        drop,
        fromLabel: getDebugStepLabel(prev, labels),
        toLabel: getDebugStepLabel(curr, labels),
      };
    }
  }
  if (best) return best;

  // Fallback: highest redundant visit count at a single offset.
  let highestVisitIdx = -1;
  let highestVisits = 1;
  for (let i = 0; i < steps.length; i++) {
    if (steps[i].visitCount > highestVisits) {
      highestVisits = steps[i].visitCount;
      highestVisitIdx = i;
    }
  }
  if (highestVisitIdx !== -1) {
    const s = steps[highestVisitIdx];
    const label = getDebugStepLabel(s, labels);
    return {
      index: highestVisitIdx,
      fromPosition: s.startPosition,
      toPosition: s.position,
      drop: 0,
      fromLabel: label,
      toLabel: label,
      fallbackByVisitCount: true,
    };
  }

  if (hotspots && hotspots.length > 0) {
    const worst = hotspots[0];
    for (let i = 0; i < steps.length; i++) {
      const s = steps[i];
      const ruleName = getDebugStepRuleName(s, labels);
      const label = getDebugStepLabel(s, labels);
      if (
        (ruleName === worst.ruleName || label === worst.label) &&
        s.startPosition === worst.worstOffset
      ) {
        return {
          index: i,
          fromPosition: worst.worstOffset,
          toPosition: s.position,
          drop: 0,
          fromLabel: label,
          toLabel: label,
          fallbackByVisitCount: true,
        };
      }
    }
  }

  return null;
}

function isOutcomeExitStep(
  step: RunDebugStepPayload,
  outcome: 'success' | 'failure',
): boolean {
  if (step.phase !== 'exit') return false;
  return outcome === 'success'
    ? step.outcome === 'success'
    : step.outcome === 'failure' || step.outcome === 'aborted';
}

/**
 * Finds the previous or next `'exit'` step matching `outcome` strictly before
 * or after `currentIndex`. Treats `'aborted'` steps as failures.
 */
export function findAdjacentOutcomeStepIndex(
  steps: readonly RunDebugStepPayload[],
  currentIndex: number | null,
  outcome: 'success' | 'failure',
  direction: 'prev' | 'next',
): number | null {
  if (steps.length === 0) return null;
  if (direction === 'next') {
    const start = currentIndex === null ? 0 : currentIndex + 1;
    for (let i = Math.max(0, start); i < steps.length; i++) {
      if (isOutcomeExitStep(steps[i], outcome)) return i;
    }
    return null;
  }
  const start = currentIndex === null ? steps.length - 1 : currentIndex - 1;
  for (let i = Math.min(steps.length - 1, start); i >= 0; i--) {
    if (isOutcomeExitStep(steps[i], outcome)) return i;
  }
  return null;
}

/**
 * Finds the first or last `'exit'` step matching `outcome`.
 * Treats `'aborted'` steps as failures.
 */
export function findBoundaryOutcomeStepIndex(
  steps: readonly RunDebugStepPayload[],
  outcome: 'success' | 'failure',
  boundary: 'first' | 'last',
): number | null {
  if (steps.length === 0) return null;
  if (boundary === 'first') {
    for (let i = 0; i < steps.length; i++) {
      if (isOutcomeExitStep(steps[i], outcome)) return i;
    }
    return null;
  }
  for (let i = steps.length - 1; i >= 0; i--) {
    if (isOutcomeExitStep(steps[i], outcome)) return i;
  }
  return null;
}

/**
 * Finds the best debug step corresponding to a Diagnose failure entry.
 */
export function findStepIndexForDiagnose(
  steps: readonly RunDebugStepPayload[],
  labels: readonly string[],
  entry: Pick<RunDiagnoseEntryPayload, 'position' | 'parserLabel' | 'ruleStack'>,
): number | null {
  if (steps.length === 0) return null;
  const topRule =
    entry.ruleStack.length > 0
      ? entry.ruleStack[entry.ruleStack.length - 1]
      : undefined;
  const isFailure = (s: RunDebugStepPayload): boolean =>
    s.outcome === 'failure' || s.outcome === 'aborted';

  // (a) Exit failure/aborted step at exact position matching parserLabel or top rule.
  for (let i = 0; i < steps.length; i++) {
    const s = steps[i];
    const label = getDebugStepLabel(s, labels);
    if (
      s.phase === 'exit' &&
      isFailure(s) &&
      s.position === entry.position &&
      (label === entry.parserLabel || (topRule !== undefined && label === topRule))
    ) {
      return i;
    }
  }
  // (b) Any failure/aborted step at exact position whose active rule stack ends with topRule.
  if (topRule !== undefined) {
    for (let i = 0; i < steps.length; i++) {
      const s = steps[i];
      if (
        isFailure(s) &&
        s.position === entry.position &&
        getDebugStepTopRule(steps, i, labels) === topRule
      ) {
        return i;
      }
    }
  }
  // (c) Any failure/aborted step at exact position.
  for (let i = 0; i < steps.length; i++) {
    const s = steps[i];
    if (isFailure(s) && s.position === entry.position) {
      return i;
    }
  }
  // (d) Nearest step to entry.position.
  let bestIdx = 0;
  let bestDist = Number.POSITIVE_INFINITY;
  for (let i = 0; i < steps.length; i++) {
    const dist = Math.abs(steps[i].position - entry.position);
    if (dist < bestDist) {
      bestDist = dist;
      bestIdx = i;
    }
  }
  return bestIdx;
}

/**
 * Finds the best debug step for a Profile production entry.
 */
export function findStepIndexForProduction(
  steps: readonly RunDebugStepPayload[],
  labels: readonly string[],
  entry: Pick<RunProfileEntryPayload, 'label' | 'ruleName' | 'failures'>,
): number | null {
  if (steps.length === 0) return null;
  const matches = (s: RunDebugStepPayload): boolean =>
    Boolean(entry.ruleName && getDebugStepRuleName(s, labels) === entry.ruleName) ||
    getDebugStepLabel(s, labels) === entry.label;

  let firstMatch: number | null = null;
  let firstExit: number | null = null;
  for (let i = 0; i < steps.length; i++) {
    const s = steps[i];
    if (!matches(s)) continue;
    if (firstMatch === null) firstMatch = i;
    if (s.phase === 'exit') {
      if (firstExit === null) firstExit = i;
      if (
        entry.failures > 0 &&
        (s.outcome === 'failure' || s.outcome === 'aborted')
      ) {
        return i;
      }
    }
  }
  return firstExit ?? firstMatch;
}

/**
 * Finds the best debug step for a Backtrack hotspot entry.
 */
export function findStepIndexForBacktrack(
  steps: readonly RunDebugStepPayload[],
  labels: readonly string[],
  entry: Pick<RunBacktrackHotspotPayload, 'label' | 'ruleName' | 'worstOffset'>,
): number | null {
  if (steps.length === 0) return null;
  const matches = (s: RunDebugStepPayload): boolean =>
    Boolean(entry.ruleName && getDebugStepRuleName(s, labels) === entry.ruleName) ||
    getDebugStepLabel(s, labels) === entry.label;

  let bestAtWorst: number | null = null;
  let bestAtWorstVisits = -1;
  let bestAtWorstIsExit = false;

  let bestAny: number | null = null;
  let bestAnyVisits = -1;
  let bestAnyIsExit = false;

  for (let i = 0; i < steps.length; i++) {
    const s = steps[i];
    if (!matches(s)) continue;
    const isExit = s.phase === 'exit';
    if (s.startPosition === entry.worstOffset) {
      if (
        s.visitCount > bestAtWorstVisits ||
        (s.visitCount === bestAtWorstVisits && isExit && !bestAtWorstIsExit)
      ) {
        bestAtWorst = i;
        bestAtWorstVisits = s.visitCount;
        bestAtWorstIsExit = isExit;
      }
    }
    if (
      s.visitCount > bestAnyVisits ||
      (s.visitCount === bestAnyVisits && isExit && !bestAnyIsExit)
    ) {
      bestAny = i;
      bestAnyVisits = s.visitCount;
      bestAnyIsExit = isExit;
    }
  }
  return bestAtWorst ?? bestAny;
}

/**
 * Finds the chronological debug step corresponding to a Trace tree node `id`
 * (preferring its `exit` event so its full matched/failed range and result are
 * visible immediately, falling back to `enter`).
 */
export function findStepIndexForTraceId(
  steps: readonly RunDebugStepPayload[],
  traceId: number,
): number | null {
  let enterFallback: number | null = null;
  for (let i = 0; i < steps.length; i++) {
    if (steps[i].traceId !== traceId) continue;
    if (steps[i].phase === 'exit') return i;
    if (enterFallback === null) enterFallback = i;
  }
  return enterFallback;
}

/**
 * Maps a parser activation step number (e.g. from scrubbing the Progress SVG
 * chart) to the nearest index in `steps` via binary search.
 */
export function findNearestStepIndexForProgressStep(
  steps: readonly RunDebugStepPayload[],
  targetParserStep: number,
): number | null {
  if (steps.length === 0) return null;
  let lo = 0;
  let hi = steps.length - 1;
  while (lo < hi) {
    const mid = (lo + hi) >>> 1;
    if (steps[mid].step < targetParserStep) {
      lo = mid + 1;
    } else {
      hi = mid;
    }
  }
  if (lo > 0) {
    const prevDiff = Math.abs(steps[lo - 1].step - targetParserStep);
    const currDiff = Math.abs(steps[lo].step - targetParserStep);
    if (prevDiff < currDiff) {
      return lo - 1;
    }
  }
  return lo;
}

/**
 * Converts an SVG X coordinate in Progress SVG viewBox units into a clamped
 * parser step number.
 */
export function mapProgressXToStep(
  svgX: number,
  padLeft: number,
  plotWidth: number,
  maxStep: number,
): number {
  const safePlot = Math.max(1, plotWidth);
  const safeMax = Math.max(1, maxStep);
  const ratio = Math.max(0, Math.min(1, (svgX - padLeft) / safePlot));
  return Math.round(ratio * safeMax);
}

/**
 * Maps a pointer `clientX` inside a Progress SVG bounding box back to viewBox
 * X coordinates, supporting both stretched (`'none'`) and letterboxed
 * (`'meet'`) `preserveAspectRatio` modes.
 */
export function clientXToProgressSvgX(
  clientX: number,
  rect: { left: number; width: number; height: number },
  vbW: number,
  vbH: number,
  preserveAspectRatio: 'none' | 'meet' = 'none',
): number {
  if (rect.width <= 0 || rect.height <= 0 || vbW <= 0 || vbH <= 0) {
    return 0;
  }
  if (preserveAspectRatio === 'none') {
    return ((clientX - rect.left) / rect.width) * vbW;
  }
  const scale = Math.min(rect.width / vbW, rect.height / vbH);
  const renderedWidth = vbW * scale;
  const offsetX = (rect.width - renderedWidth) / 2;
  return (clientX - rect.left - offsetX) / scale;
}

/**
 * Combines the `input`, backtrack `heatmap`, and current time-travel
 * `activeStep` into lossless, non-overlapping character runs carrying heatmap
 * intensity, matched/failed/active range highlighting, and cursor caret placement.
 */
export function buildSynchronizedInputSegments(
  input: string,
  heatmap: readonly RunHeatmapSegmentPayload[],
  activeStep: RunDebugStepPayload,
): SynchronizedInputView {
  const len = input.length;
  const cursorOffset = Math.max(0, Math.min(activeStep.position, len));
  const { line, column } = offsetToLineColumn(input, cursorOffset);

  if (len === 0) {
    return {
      segments: [],
      cursorAtEnd: true,
      cursorOffset: 0,
      line,
      column,
    };
  }

  const heatAt = new Uint8Array(len);
  for (const seg of heatmap) {
    const level = computeHeatmapLevel(seg.intensity);
    const s = Math.max(0, Math.min(seg.start, len));
    const e = Math.max(s, Math.min(seg.end, len));
    for (let i = s; i < e; i++) {
      if (level > heatAt[i]) {
        heatAt[i] = level;
      }
    }
  }

  const startPos = Math.max(0, Math.min(activeStep.startPosition, len));
  const endPos = Math.max(0, Math.min(activeStep.endPosition, len));
  const rangeStart = Math.min(startPos, endPos);
  const rangeEnd = Math.max(startPos, endPos);

  const rangeKindAt = (i: number): 'none' | 'active' | 'matched' | 'failed' => {
    if (activeStep.phase === 'enter') {
      return i === cursorOffset ? 'active' : 'none';
    }
    if (activeStep.outcome === 'success') {
      return i >= rangeStart && i < rangeEnd ? 'matched' : 'none';
    }
    // Failure or aborted: highlight attempted span [rangeStart..rangeEnd) plus
    // the exact failing character at cursorOffset when zero-width.
    if (rangeEnd > rangeStart && i >= rangeStart && i < rangeEnd) {
      return 'failed';
    }
    if (i === cursorOffset) {
      return 'failed';
    }
    return 'none';
  };

  const segments: SynchronizedInputSegment[] = [];
  let i = 0;
  while (i < len) {
    const heat = heatAt[i] as 0 | 1 | 2 | 3 | 4;
    const kind = rangeKindAt(i);
    const cursorBefore = i === cursorOffset;
    const runStart = i;
    i++;
    while (
      i < len &&
      i !== cursorOffset &&
      heatAt[i] === heat &&
      rangeKindAt(i) === kind
    ) {
      i++;
    }
    segments.push({
      start: runStart,
      end: i,
      text: input.slice(runStart, i),
      heatLevel: heat,
      rangeKind: kind,
      cursorBefore,
    });
  }

  return {
    segments,
    cursorAtEnd: cursorOffset === len,
    cursorOffset,
    line,
    column,
  };
}
