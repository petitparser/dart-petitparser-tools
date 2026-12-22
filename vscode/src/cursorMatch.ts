import * as path from 'node:path';

import { InspectGrammarResult } from './types';

export interface ActiveRuleMatch {
  grammarName: string;
  ruleName: string;
  isMacro: boolean;
}

/**
 * Pure helper mapping an editor cursor UTF-16 offset in `filePath` to the
 * enclosing or nearest declared rule in `inspect`.
 */
export function findRuleAtPosition(
  inspect: InspectGrammarResult,
  filePath: string,
  cursorOffset: number,
  cursorLineOneBased?: number,
): ActiveRuleMatch | null {
  const normalized = path.resolve(filePath);

  interface Candidate {
    grammarName: string;
    ruleName: string;
    isMacro: boolean;
    startOffset: number;
    endOffset: number;
    startLine: number;
    grammarStart: number;
    grammarEnd: number;
  }

  const candidates: Candidate[] = [];
  for (const grammar of inspect.grammars) {
    const gStart = grammar.declarationSpan.offset;
    const gEnd = gStart + grammar.declarationSpan.length;
    const grammarInFile = path.resolve(grammar.filePath) === normalized;

    for (const rule of grammar.rules) {
      const span = rule.definitionSpan;
      if (!span || path.resolve(span.filePath) !== normalized) continue;
      candidates.push({
        grammarName: grammar.name,
        ruleName: rule.name,
        isMacro: false,
        startOffset: span.offset,
        endOffset: span.offset + span.length,
        startLine: span.line ?? 0,
        grammarStart: grammarInFile ? gStart : 0,
        grammarEnd: grammarInFile ? gEnd : Number.MAX_SAFE_INTEGER,
      });
    }

    for (const macro of grammar.parameterizedMacros) {
      const span = macro.definitionSpan;
      if (!span || path.resolve(span.filePath) !== normalized) continue;
      candidates.push({
        grammarName: grammar.name,
        ruleName: macro.name,
        isMacro: true,
        startOffset: span.offset,
        endOffset: span.offset + span.length,
        startLine: span.line ?? 0,
        grammarStart: grammarInFile ? gStart : 0,
        grammarEnd: grammarInFile ? gEnd : Number.MAX_SAFE_INTEGER,
      });
    }
  }

  if (candidates.length === 0) return null;

  // 1. Exact span containment (cursor directly on method name or declaration).
  for (const c of candidates) {
    if (cursorOffset >= c.startOffset && cursorOffset <= c.endOffset) {
      return {
        grammarName: c.grammarName,
        ruleName: c.ruleName,
        isMacro: c.isMacro,
      };
    }
  }

  // 2. Last rule declared at or before the cursor within the same grammar block
  // (since `definitionSpan` often covers the method name while the cursor is
  // inside the method body below it).
  const inEnclosingGrammar = candidates
    .filter(
      (c) =>
        cursorOffset >= c.grammarStart &&
        cursorOffset <= c.grammarEnd &&
        c.startOffset <= cursorOffset,
    )
    .sort((a, b) => b.startOffset - a.startOffset);

  if (inEnclosingGrammar.length > 0) {
    const best = inEnclosingGrammar[0];
    return {
      grammarName: best.grammarName,
      ruleName: best.ruleName,
      isMacro: best.isMacro,
    };
  }

  // 3. Fallback: same line match if line information is provided.
  if (cursorLineOneBased !== undefined) {
    const lineMatch = candidates.find((c) => c.startLine === cursorLineOneBased);
    if (lineMatch) {
      return {
        grammarName: lineMatch.grammarName,
        ruleName: lineMatch.ruleName,
        isMacro: lineMatch.isMacro,
      };
    }
  }

  return null;
}
