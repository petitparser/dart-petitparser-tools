import * as path from 'node:path';

import { RecommendationPayload, SpanPayload } from './types';

export interface ExistingDiagnosticKey {
  code: string;
  line: number;
}

export interface DiagnosticSpec {
  filePath: string;
  code: string;
  message: string;
  severity: 'error' | 'warning' | 'info';
  startLine: number;
  startChar: number;
  endLine: number;
  endChar: number;
  related: Array<{
    filePath: string;
    startLine: number;
    startChar: number;
    endLine: number;
    endChar: number;
    message: string;
  }>;
}

/**
 * Pure helper converting `ParserDiscovery` recommendations into Problems-window
 * diagnostic specs while filtering out Static Mode meta-notices and
 * deduplicating against diagnostics already published by the Dart Analysis
 * Server (`petitparser_analyzer_plugin`).
 */
export function buildRecommendationDiagnosticSpecs(
  recommendations: readonly RecommendationPayload[],
  existingByFile: ReadonlyMap<
    string,
    readonly ExistingDiagnosticKey[]
  > = new Map(),
): DiagnosticSpec[] {
  const specs: DiagnosticSpec[] = [];
  const seen = new Set<string>();

  for (const rec of recommendations) {
    // Skip Static Mode fidelity notices — they are not source problems.
    if (rec.code === 'verify_with_live_mode') continue;
    const span = rec.span;
    if (!span || !span.filePath) continue;

    const normalizedFile = path.resolve(span.filePath);
    const startLine = Math.max(0, (span.line ?? 1) - 1);
    const startChar = Math.max(0, (span.column ?? 1) - 1);
    const endLine = Math.max(startLine, (span.endLine ?? span.line ?? 1) - 1);
    const endChar = Math.max(
      startLine === endLine ? startChar + Math.max(1, span.length) : 0,
      (span.endColumn ?? (span.column ?? 1) + Math.max(1, span.length)) - 1,
    );

    // Deduplicate against diagnostics already emitted by Dart Analysis Server
    // (`petitparser_analyzer_plugin`) at the same file & line with the same code.
    const existing = existingByFile.get(normalizedFile) ?? [];
    const duplicatedByAnalyzer = existing.some(
      (d) =>
        d.line === startLine &&
        (d.code === rec.code ||
          d.code.endsWith(`/${rec.code}`) ||
          d.code === `petitparser_${rec.code}`),
    );
    if (duplicatedByAnalyzer) continue;

    const dedupKey = `${normalizedFile}:${startLine}:${startChar}:${rec.code}:${rec.message}`;
    if (seen.has(dedupKey)) continue;
    seen.add(dedupKey);

    const severity: 'error' | 'warning' | 'info' =
      rec.severity === 'error'
        ? 'error'
        : rec.severity === 'warning'
          ? 'warning'
          : 'info';

    const message = rec.suggestion
      ? `${rec.message} ${rec.suggestion}`
      : rec.message;

    const related = (rec.relatedSpans ?? [])
      .filter((s): s is SpanPayload => Boolean(s && s.filePath))
      .map((s) => {
        const rStartLine = Math.max(0, (s.line ?? 1) - 1);
        const rStartChar = Math.max(0, (s.column ?? 1) - 1);
        const rEndLine = Math.max(rStartLine, (s.endLine ?? s.line ?? 1) - 1);
        const rEndChar = Math.max(
          0,
          (s.endColumn ?? (s.column ?? 1) + Math.max(1, s.length)) - 1,
        );
        return {
          filePath: s.filePath,
          startLine: rStartLine,
          startChar: rStartChar,
          endLine: rEndLine,
          endChar: rEndChar,
          message: s.label ? `Related: ${s.label}` : 'Related location',
        };
      });

    specs.push({
      filePath: normalizedFile,
      code: rec.code,
      message,
      severity,
      startLine,
      startChar,
      endLine,
      endChar,
      related,
    });
  }

  return specs;
}
