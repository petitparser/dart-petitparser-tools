import * as path from 'node:path';

import type { InspectGrammarResult, StandaloneParserPayload } from './types';

export const WORKSPACE_DART_EXCLUDE =
  '{**/.dart_tool/**,**/build/**,**/.git/**,**/node_modules/**,**/test/**}';

const DART_COMMENT_OR_STRING_RE =
  /r?'''[\s\S]*?'''|r?"""[\s\S]*?"""|r?'(?:\\.|[^'\\\n])*'|r?"(?:\\.|[^"\\\n])*"|\/\*[\s\S]*?\*\/|\/\/[^\n]*/g;

const EXCLUDED_SEGMENTS = new Set([
  '.dart_tool',
  'build',
  '.git',
  'node_modules',
  'test',
]);

/**
 * Stricter Level 1 workspace-file probe that strips Dart comments and string
 * literals before matching, so barrel files with doc-comment examples, AST
 * files importing only `Token`, and consumer files taking a `Parser` parameter
 * do not show up in the Parsers tree.
 */
export function looksLikePetitParserDefinitionFile(source: string): boolean {
  const noComments = source.replace(DART_COMMENT_OR_STRING_RE, (m) =>
    m.startsWith('/') ? ' ' : m,
  );
  const codeOnly = source.replace(DART_COMMENT_OR_STRING_RE, (m) =>
    m.startsWith('/') ? ' ' : "''",
  );
  if (
    /\b(?:extends|on)\s+GrammarDefinition\b/.test(codeOnly) ||
    /\bExpressionBuilder\b/.test(codeOnly)
  ) {
    return true;
  }
  const hasImport = /\bimport\s+['"]package:petitparser\//.test(noComments);
  const isPart = /\bpart\s+of\b/.test(codeOnly);
  if (!hasImport && !isPart) {
    return false;
  }
  if (
    /\b(?:Parser|SettableParser|ResolvableParser)(?:<[^;{}()]*>)?\s+(?:get\s+)?[A-Za-z_]\w*\s*(?:[=(]|=>)/.test(
      codeOnly,
    )
  ) {
    return true;
  }
  if (
    /\b(?:char|string|stringIgnoreCase|pattern|range|anyOf|noneOf|any|digit|letter|word|whitespace|epsilon|epsilonWith|undefined|resolve|ref[0-9]?|seq[2-9])\s*(?:<[^>]*>)?\s*\(/.test(
      codeOnly,
    )
  ) {
    return true;
  }
  if (/\.to(?:Parser|ChoiceParser|SequenceParser)\s*\(/.test(codeOnly)) {
    return true;
  }
  return false;
}

export interface WorkspaceFileLabel {
  label: string;
  description: string;
  sortKey: string;
}

/**
 * Returns true when `filePath` contains any excluded directory segment
 * (`.dart_tool`, `build`, `.git`, `node_modules`, `test`) relative to its
 * matching workspace root (or anywhere in the path when outside all roots).
 */
export function isExcludedWorkspaceDartPath(
  filePath: string,
  workspaceRoots: readonly string[],
): boolean {
  const resolved = path.resolve(filePath);
  let relativeTarget = resolved;
  for (const rawRoot of workspaceRoots) {
    const root = path.resolve(rawRoot);
    const rel = path.relative(root, resolved);
    if (!rel.startsWith('..') && !path.isAbsolute(rel)) {
      relativeTarget = rel;
      break;
    }
  }
  const segments = relativeTarget.split(/[\\/]+/).filter(Boolean);
  // Check directory segments only (exclude the file basename itself).
  for (let i = 0; i < segments.length - 1; i++) {
    if (EXCLUDED_SEGMENTS.has(segments[i])) {
      return true;
    }
  }
  return false;
}

/**
 * Formats a workspace file entry as `filename.dart` with dimmed
 * workspace-relative directory description and a deterministic POSIX sort key.
 */
export function formatWorkspaceFileLabel(
  filePath: string,
  workspaceRoots: readonly string[],
): WorkspaceFileLabel {
  const resolved = path.resolve(filePath);
  const label = path.basename(resolved);
  const isMultiRoot = workspaceRoots.length > 1;

  for (const rawRoot of workspaceRoots) {
    const root = path.resolve(rawRoot);
    const rel = path.relative(root, resolved);
    if (!rel.startsWith('..') && !path.isAbsolute(rel)) {
      const posixRel = rel.split(path.sep).join('/');
      const relDir = path.posix.dirname(posixRel);
      const cleanRelDir = relDir === '.' ? '' : relDir;
      const folderName = path.basename(root);

      if (isMultiRoot) {
        return {
          label,
          description: cleanRelDir ? `${folderName}/${cleanRelDir}` : folderName,
          sortKey: `${folderName}/${posixRel}`,
        };
      }
      return {
        label,
        description: cleanRelDir,
        sortKey: posixRel,
      };
    }
  }

  const parentDir = path.basename(path.dirname(resolved));
  return {
    label,
    description: parentDir && parentDir !== '.' ? parentDir : '',
    sortKey: resolved.split(path.sep).join('/'),
  };
}

/**
 * Returns true when an inspected file contains neither grammar definitions nor
 * standalone parser declarations.
 */
export function isEmptyInspectResult(inspect: InspectGrammarResult): boolean {
  return (
    inspect.grammars.length === 0 && inspect.standaloneParsers.length === 0
  );
}

/**
 * Returns deduplicated standalone parser declarations excluding any entries
 * already promoted into an implicit grammar grouping.
 */
export function collectVisibleStandaloneParsers(
  inspect: InspectGrammarResult,
): StandaloneParserPayload[] {
  const seenKeys = new Set<string>();
  for (const g of inspect.grammars) {
    if (!g.isImplicit) continue;
    for (const r of g.rules) {
      if (r.definitionSpan) {
        seenKeys.add(
          `${path.resolve(r.definitionSpan.filePath)}:${r.definitionSpan.offset}`,
        );
      }
    }
  }

  const visible: StandaloneParserPayload[] = [];
  for (const s of inspect.standaloneParsers) {
    const key = `${path.resolve(s.filePath)}:${s.span.offset}`;
    if (seenKeys.has(key)) continue;
    seenKeys.add(key);
    visible.push(s);
  }
  return visible;
}
