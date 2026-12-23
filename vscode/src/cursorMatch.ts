import * as path from 'node:path';

import { InspectGrammarResult, ParserTarget } from './types';

export interface ActiveRuleMatch {
  grammarName: string;
  ruleName: string;
  isParametrized: boolean;
}

/**
 * Pure helper mapping an editor cursor UTF-16 offset in `filePath` to the
 * enclosing or nearest declared parser in `inspect`.
 */
export function findRuleAtPosition(
  inspect: InspectGrammarResult,
  filePath: string,
  cursorOffset: number,
  cursorLineOneBased?: number,
): ActiveRuleMatch | null {
  const normalized = path.resolve(filePath);

  // Compute non-overlapping [grammarStart, grammarEnd) ranges for grammars
  // declared in this file so moving the cursor inside a parser body
  // below a class/declaration still resolves to the enclosing grammar &
  // parser, while top-level standalone parsers or subsequent grammars are
  // never swallowed.
  const fileGrammars = inspect.grammars
    .filter((g) => path.resolve(g.filePath) === normalized && !g.isImplicit)
    .sort((a, b) => a.declarationSpan.offset - b.declarationSpan.offset);
  const topLevelStandaloneOffsets = inspect.standaloneParsers
    .filter(
      (s) => path.resolve(s.filePath) === normalized && !s.enclosingName,
    )
    .map((s) => s.span.offset)
    .sort((a, b) => a - b);
  const topLevelBoundaryOffsets = [
    ...fileGrammars.map((g) => g.declarationSpan.offset),
    ...topLevelStandaloneOffsets,
  ].sort((a, b) => a - b);
  const grammarRangeByName = new Map<string, { start: number; end: number }>();
  for (let i = 0; i < fileGrammars.length; i++) {
    const current = fileGrammars[i];
    const nextGrammarOffset = fileGrammars[i + 1]?.declarationSpan.offset;
    const nextStandaloneOffset = topLevelStandaloneOffsets.find(
      (off) => off > current.declarationSpan.offset,
    );
    const candidatesEnd = [nextGrammarOffset, nextStandaloneOffset].filter(
      (v): v is number => v !== undefined,
    );
    grammarRangeByName.set(current.name, {
      start: current.declarationSpan.offset,
      end:
        candidatesEnd.length > 0
          ? Math.min(...candidatesEnd)
          : Number.MAX_SAFE_INTEGER,
    });
  }

  interface Candidate {
    grammarName: string;
    ruleName: string;
    isParametrized: boolean;
    startOffset: number;
    endOffset: number;
    startLine: number;
    grammarStart: number;
    grammarEnd: number;
  }

  const candidates: Candidate[] = [];
  for (const grammar of inspect.grammars) {
    const range = grammarRangeByName.get(grammar.name);

    for (const rule of grammar.rules) {
      const span = rule.definitionSpan;
      if (!span || path.resolve(span.filePath) !== normalized) continue;
      // For implicit grammars, bound each parser by the next explicit
      // grammar or standalone declaration so it cannot bleed into a class below.
      const nextBoundary = grammar.isImplicit
        ? topLevelBoundaryOffsets.find((off) => off > span.offset)
        : undefined;
      candidates.push({
        grammarName: grammar.name,
        ruleName: rule.name,
        isParametrized: false,
        startOffset: span.offset,
        endOffset: span.offset + span.length,
        startLine: span.line ?? 0,
        grammarStart: grammar.isImplicit ? span.offset : (range?.start ?? 0),
        grammarEnd: grammar.isImplicit
          ? (nextBoundary ?? Number.MAX_SAFE_INTEGER)
          : (range?.end ?? Number.MAX_SAFE_INTEGER),
      });
    }

    for (const paramProd of grammar.parametrizedParsers) {
      const span = paramProd.definitionSpan;
      if (!span || path.resolve(span.filePath) !== normalized) continue;
      candidates.push({
        grammarName: grammar.name,
        ruleName: paramProd.name,
        isParametrized: true,
        startOffset: span.offset,
        endOffset: span.offset + span.length,
        startLine: span.line ?? 0,
        grammarStart: grammar.isImplicit ? span.offset : (range?.start ?? 0),
        grammarEnd: range?.end ?? Number.MAX_SAFE_INTEGER,
      });
    }
  }

  if (candidates.length === 0) return null;

  // 1. Exact span containment (cursor directly on parser name or span).
  for (const c of candidates) {
    if (cursorOffset >= c.startOffset && cursorOffset <= c.endOffset) {
      return {
        grammarName: c.grammarName,
        ruleName: c.ruleName,
        isParametrized: c.isParametrized,
      };
    }
  }

  // 2. Last parser declared at or before the cursor within the enclosing
  //    grammar body (since `definitionSpan` covers the declaration name while
  //    the cursor is inside the body below it).
  const inEnclosingGrammar = candidates
    .filter(
      (c) =>
        cursorOffset >= c.grammarStart &&
        cursorOffset < c.grammarEnd &&
        c.startOffset <= cursorOffset,
    )
    .sort((a, b) => b.startOffset - a.startOffset);

  if (inEnclosingGrammar.length > 0) {
    const best = inEnclosingGrammar[0];
    return {
      grammarName: best.grammarName,
      ruleName: best.ruleName,
      isParametrized: best.isParametrized,
    };
  }

  // 3. Fallback: same line match if line information is provided.
  if (cursorLineOneBased !== undefined) {
    const lineMatch = candidates.find((c) => c.startLine === cursorLineOneBased);
    if (lineMatch) {
      return {
        grammarName: lineMatch.grammarName,
        ruleName: lineMatch.ruleName,
        isParametrized: lineMatch.isParametrized,
      };
    }
  }

  return null;
}

/**
 * Resolves the explicit `ParserTarget` (parser, grammar declaration, or
 * standalone parser) at `cursorOffset` in `filePath`, returning `null` when
 * the cursor is outside any declaration.
 */
export function findExplicitTargetAtPosition(
  inspect: InspectGrammarResult,
  filePath: string,
  cursorOffset: number,
  cursorLineOneBased?: number,
): ParserTarget | null {
  const normalized = path.resolve(filePath);
  const prod = findRuleAtPosition(
    inspect,
    filePath,
    cursorOffset,
    cursorLineOneBased,
  );
  if (prod) {
    if (!prod.isParametrized) {
      return {
        filePath,
        grammarName: prod.grammarName,
        ruleName: prod.ruleName,
      };
    }
    // Cursor is inside a parametrized parser of a grammar — keep the enclosing
    // grammar selected rather than falling through to an unrelated standalone.
    return {
      filePath,
      grammarName: prod.grammarName,
    };
  }

  // Check if cursor is directly on a grammar class/mixin header line BEFORE
  // falling back to open-ended standalone parser ranges (which may appear above
  // the grammar class in the same file).
  for (const g of inspect.grammars) {
    if (path.resolve(g.filePath) !== normalized) continue;
    if (
      (cursorOffset >= g.declarationSpan.offset &&
        cursorOffset <= g.declarationSpan.offset + g.declarationSpan.length) ||
      (cursorLineOneBased !== undefined &&
        g.declarationSpan.line === cursorLineOneBased)
    ) {
      return { filePath, grammarName: g.name };
    }
  }

  // Collect declaration boundaries from grammars and implicit grammar rules so
  // a standalone parser above a grammar does not swallow offsets inside it.
  const grammarBoundaries: number[] = [];
  for (const g of inspect.grammars) {
    if (path.resolve(g.filePath) === normalized) {
      grammarBoundaries.push(g.declarationSpan.offset);
    }
    if (g.isImplicit) {
      for (const r of g.rules) {
        if (
          r.definitionSpan &&
          path.resolve(r.definitionSpan.filePath) === normalized
        ) {
          grammarBoundaries.push(r.definitionSpan.offset);
        }
      }
    }
  }
  grammarBoundaries.sort((a, b) => a - b);

  // Check if cursor is on or inside a standalone parser declaration.
  const standalones = inspect.standaloneParsers
    .filter((s) => path.resolve(s.filePath) === normalized)
    .sort((a, b) => a.span.offset - b.span.offset);
  for (let i = 0; i < standalones.length; i++) {
    const s = standalones[i];
    const nextStandaloneOffset = standalones[i + 1]?.span.offset;
    const nextGrammarOffset = grammarBoundaries.find(
      (off) => off > s.span.offset,
    );
    const endCandidates = [nextStandaloneOffset, nextGrammarOffset].filter(
      (v): v is number => v !== undefined,
    );
    const end =
      endCandidates.length > 0
        ? Math.min(...endCandidates)
        : Number.MAX_SAFE_INTEGER;
    if (
      (cursorOffset >= s.span.offset && cursorOffset < end) ||
      (cursorLineOneBased !== undefined && s.span.line === cursorLineOneBased)
    ) {
      const qualified = s.enclosingName ? `${s.enclosingName}.${s.name}` : s.name;
      return { filePath, parserName: qualified };
    }
  }

  return null;
}

/**
 * Resolves the active `ParserTarget` (parser, grammar declaration, or
 * standalone parser) at `cursorOffset` in `filePath` for follow-selection
 * visualizers, falling back to the primary grammar's start rule or first
 * standalone parser when outside declarations.
 */
export function findTargetAtPosition(
  inspect: InspectGrammarResult,
  filePath: string,
  cursorOffset: number,
  cursorLineOneBased?: number,
): ParserTarget | null {
  const explicit = findExplicitTargetAtPosition(
    inspect,
    filePath,
    cursorOffset,
    cursorLineOneBased,
  );
  if (explicit) return explicit;

  if (inspect.grammars.length > 0) {
    const primary =
      inspect.grammars.find((g) => !g.isMixin && g.startRule) ??
      inspect.grammars[0];
    return {
      filePath,
      grammarName: primary.name,
      ruleName: primary.startRule ?? primary.rules[0]?.name,
    };
  }
  if (inspect.standaloneParsers.length > 0) {
    const first = inspect.standaloneParsers[0];
    return {
      filePath,
      parserName: first.enclosingName
        ? `${first.enclosingName}.${first.name}`
        : first.name,
    };
  }
  return null;
}
