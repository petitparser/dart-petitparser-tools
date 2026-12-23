import type { SpanPayload } from '../types';

export interface FormattedLocation {
  text: string;
  tooltip: string;
}

/**
 * Extracts the file basename from a POSIX or Windows path.
 */
export function extractFileBasename(filePath: string): string {
  const trimmed = filePath.trim();
  if (!trimmed) return '';
  const parts = trimmed.split(/[\\/]/).filter(Boolean);
  return parts[parts.length - 1] ?? trimmed;
}

/**
 * Builds concise, unambiguous display labels for a set of file paths:
 * - Unique basenames render as `filename.dart`.
 * - Colliding basenames (e.g. `lib/sql/grammar.dart` and `lib/expr/grammar.dart`)
 *   include just enough trailing parent directories (`sql/grammar.dart`,
 *   `expr/grammar.dart`) to stay distinguishable across multiple files.
 */
export function buildDisambiguatedFileLabels(
  filePaths: Iterable<string>,
): Map<string, string> {
  const uniquePaths = new Set<string>();
  for (const raw of filePaths) {
    const trimmed = raw.trim();
    if (trimmed) uniquePaths.add(trimmed);
  }

  const segmentsByPath = new Map<string, string[]>();
  for (const p of uniquePaths) {
    const parts = p.split(/[\\/]/).filter(Boolean);
    segmentsByPath.set(p, parts.length > 0 ? parts : [p]);
  }

  const labels = new Map<string, string>();
  const depthByPath = new Map<string, number>();
  for (const p of uniquePaths) {
    depthByPath.set(p, 1);
  }

  for (let round = 0; round < 32; round++) {
    const groups = new Map<string, string[]>();
    for (const p of uniquePaths) {
      const parts = segmentsByPath.get(p)!;
      const depth = Math.min(depthByPath.get(p) ?? 1, parts.length);
      const label = parts.slice(parts.length - depth).join('/');
      labels.set(p, label);
      const list = groups.get(label) ?? [];
      list.push(p);
      groups.set(label, list);
    }

    let expandedAny = false;
    for (const group of groups.values()) {
      if (group.length <= 1) continue;
      for (const p of group) {
        const parts = segmentsByPath.get(p)!;
        const currentDepth = depthByPath.get(p) ?? 1;
        if (currentDepth < parts.length) {
          depthByPath.set(p, currentDepth + 1);
          expandedAny = true;
        }
      }
    }
    if (!expandedAny) break;
  }

  return labels;
}

/**
 * Formats a Dart source [SpanPayload] clearly across multiple files as
 * `filename.dart:line` (or `dir/filename.dart:line` when multiple files share
 * the same basename), with full path and column in the hover tooltip.
 */
export function formatSourceLocation(
  span: SpanPayload,
  disambiguatedFiles?: ReadonlyMap<string, string>,
): FormattedLocation {
  const rawPath = span.filePath?.trim() ?? '';
  const fileName =
    (rawPath ? disambiguatedFiles?.get(rawPath) : undefined) ??
    extractFileBasename(rawPath);
  const hasLine = span.line !== undefined && span.line > 0;
  const hasCol = span.column !== undefined && span.column > 0;

  let text: string;
  if (fileName && hasLine) {
    text = `${fileName}:${span.line}`;
  } else if (fileName) {
    text = fileName;
  } else if (hasLine) {
    text = `line ${span.line}`;
  } else {
    text = 'Go to source';
  }

  const baseTooltip = rawPath || fileName || 'Source';
  const locSuffix = hasLine
    ? hasCol
      ? `:${span.line}:${span.column}`
      : `:${span.line}`
    : '';
  return {
    text,
    tooltip: `${baseTooltip}${locSuffix}`,
  };
}

/**
 * Formats a 1-based input position clearly as `line X, col Y` so it is never
 * confused with Dart source lines or numeric IDs like `#36`.
 */
export function formatInputPosition(
  line: number,
  column: number,
  offset?: number,
): FormattedLocation {
  const safeLine = Math.max(1, line);
  const safeCol = Math.max(1, column);
  const text = `line ${safeLine}, col ${safeCol}`;
  const tooltip =
    offset !== undefined
      ? `Input offset ${offset} (line ${safeLine}, column ${safeCol})`
      : `Input line ${safeLine}, column ${safeCol}`;
  return { text, tooltip };
}

/**
 * Formats a 1-based input range clearly (`line 1, col 1–5`,
 * `line 1, col 3 – line 2, col 4`, or `line 1, col 3` when zero-width), with
 * exact offsets and character count in the hover tooltip.
 */
export function formatInputRange(
  startLine: number,
  startColumn: number,
  endLine: number,
  endColumn: number,
  startOffset?: number,
  endOffset?: number,
): FormattedLocation {
  const sLine = Math.max(1, startLine);
  const sCol = Math.max(1, startColumn);
  const eLine = Math.max(1, endLine);
  const eCol = Math.max(1, endColumn);

  let text: string;
  if (sLine === eLine && sCol === eCol) {
    text = `line ${sLine}, col ${sCol}`;
  } else if (sLine === eLine) {
    text = `line ${sLine}, col ${sCol}–${eCol}`;
  } else {
    text = `line ${sLine}, col ${sCol} – line ${eLine}, col ${eCol}`;
  }

  let tooltip: string;
  if (startOffset !== undefined && endOffset !== undefined) {
    const spanLen = Math.max(0, endOffset - startOffset);
    tooltip =
      startOffset === endOffset
        ? `Input offset ${startOffset} (line ${sLine}, column ${sCol})`
        : `Input offsets ${startOffset}..${endOffset} (${spanLen} ${spanLen === 1 ? 'char' : 'chars'})`;
  } else {
    tooltip = `Input ${text}`;
  }
  return { text, tooltip };
}

/**
 * Formats a compact 1-based input range as `$line:$col` (when zero-width),
 * `$line:$startCol–$endCol` (same line), or `$startLine:$startCol–$endLine:$endCol`
 * (multi-line), with exact offsets and full line/column details in the tooltip.
 */
export function formatCompactInputRange(
  startLine: number,
  startColumn: number,
  endLine: number,
  endColumn: number,
  startOffset?: number,
  endOffset?: number,
): FormattedLocation {
  const sLine = Math.max(1, startLine);
  const sCol = Math.max(1, startColumn);
  const eLine = Math.max(1, endLine);
  const eCol = Math.max(1, endColumn);

  let text: string;
  if (sLine === eLine && sCol === eCol) {
    text = `${sLine}:${sCol}`;
  } else if (sLine === eLine) {
    text = `${sLine}:${sCol}–${eCol}`;
  } else {
    text = `${sLine}:${sCol}–${eLine}:${eCol}`;
  }

  let tooltip: string;
  if (startOffset !== undefined && endOffset !== undefined) {
    const spanLen = Math.max(0, endOffset - startOffset);
    tooltip =
      startOffset === endOffset
        ? `Input offset ${startOffset} (line ${sLine}, column ${sCol})`
        : `Input offsets ${startOffset}..${endOffset} (${spanLen} ${spanLen === 1 ? 'char' : 'chars'}, line ${sLine}, col ${sCol} – line ${eLine}, col ${eCol})`;
  } else {
    tooltip = `Input ${text}`;
  }
  return { text, tooltip };
}

/**
 * Formats a production call stack for Diagnose tables, middle-ellipsizing
 * stacks with 3 or more entries as `$first → … → $last` while preserving the
 * complete stack in the tooltip.
 */
export function formatProductionStack(
  stack: readonly string[],
): FormattedLocation {
  if (stack.length === 0) {
    return { text: '—', tooltip: '' };
  }
  const full = stack.join(' → ');
  if (stack.length <= 2) {
    return { text: full, tooltip: full };
  }
  return {
    text: `${stack[0]} → … → ${stack[stack.length - 1]}`,
    tooltip: full,
  };
}

/**
 * Formats a microsecond duration for display.
 */
export function formatMicros(us: number): string {
  if (us < 1000) return `${us} µs`;
  if (us < 1_000_000) return `${(us / 1000).toFixed(2)} ms`;
  return `${(us / 1_000_000).toFixed(2)} s`;
}
