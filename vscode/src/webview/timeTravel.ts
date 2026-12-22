import type {
  PlaygroundBacktrackHotspotPayload,
  PlaygroundDebugStepPayload,
  PlaygroundHeatmapSegmentPayload,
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
  steps: readonly PlaygroundDebugStepPayload[],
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
 * Locates the worst backtracking cliff in `steps` — the largest backward cursor
 * drop (`prev.position - curr.position > 0`). If no strict cursor drop exists
 * (e.g. zero-length rule re-entered repeatedly at the same offset), falls back
 * to the highest `visitCount > 1` revisit or hotspot offset.
 */
export function findWorstBacktrackCliff(
  steps: readonly PlaygroundDebugStepPayload[],
  hotspots?: readonly PlaygroundBacktrackHotspotPayload[],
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
        fromLabel: prev.label,
        toLabel: curr.label,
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
    return {
      index: highestVisitIdx,
      fromPosition: s.startPosition,
      toPosition: s.position,
      drop: 0,
      fromLabel: s.label,
      toLabel: s.label,
      fallbackByVisitCount: true,
    };
  }

  if (hotspots && hotspots.length > 0) {
    const worst = hotspots[0];
    for (let i = 0; i < steps.length; i++) {
      if (
        (steps[i].ruleName === worst.ruleName ||
          steps[i].label === worst.label) &&
        steps[i].startPosition === worst.worstOffset
      ) {
        return {
          index: i,
          fromPosition: worst.worstOffset,
          toPosition: steps[i].position,
          drop: 0,
          fromLabel: steps[i].label,
          toLabel: steps[i].label,
          fallbackByVisitCount: true,
        };
      }
    }
  }

  return null;
}

/**
 * Steps forward or backward from `currentIndex` to the next rule breakpoint
 * entry (`phase === 'enter'`) whose `ruleName` or `label` is in
 * `breakpointRules`.
 */
export function findNextBreakpointStepIndex(
  steps: readonly PlaygroundDebugStepPayload[],
  currentIndex: number | null,
  breakpointRules: ReadonlySet<string>,
  direction: 'forward' | 'backward',
): number | null {
  if (steps.length === 0 || breakpointRules.size === 0) return null;

  const matches = (step: PlaygroundDebugStepPayload): boolean => {
    if (step.phase !== 'enter') return false;
    return (
      (step.ruleName !== undefined && breakpointRules.has(step.ruleName)) ||
      breakpointRules.has(step.label)
    );
  };

  if (direction === 'forward') {
    const start = currentIndex === null ? 0 : currentIndex + 1;
    for (let i = Math.max(0, start); i < steps.length; i++) {
      if (matches(steps[i])) return i;
    }
    return null;
  }

  const start = currentIndex === null ? steps.length - 1 : currentIndex - 1;
  for (let i = Math.min(steps.length - 1, start); i >= 0; i--) {
    if (matches(steps[i])) return i;
  }
  return null;
}

/**
 * Finds the chronological debug step corresponding to a Trace tree node `id`
 * (preferring its `exit` event so its full matched/failed range and result are
 * visible immediately, falling back to `enter`).
 */
export function findStepIndexForTraceId(
  steps: readonly PlaygroundDebugStepPayload[],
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
  steps: readonly PlaygroundDebugStepPayload[],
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
 * Combines the sample `input`, backtrack `heatmap`, and current time-travel
 * `activeStep` into lossless, non-overlapping character runs carrying heatmap
 * intensity, matched/failed/active range highlighting, and cursor caret placement.
 */
export function buildSynchronizedInputSegments(
  input: string,
  heatmap: readonly PlaygroundHeatmapSegmentPayload[],
  activeStep: PlaygroundDebugStepPayload,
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
