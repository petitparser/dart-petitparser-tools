import * as path from 'node:path';

export interface ExampleTarget {
  filePath: string;
  grammarName?: string;
  ruleName?: string;
  parserName?: string;
  startRule?: string;
  workspaceRoot?: string;
}

export interface RunExample {
  label: string;
  input: string;
}

export type RunExamplesMap = Record<string, Record<string, string>>;

export interface ExampleTargetKeys {
  canonicalKey: string;
  lookupKeys: string[];
  packageMatchSuffixes: string[];
}

export interface ResolvedExamples {
  key: string;
  examples: RunExample[];
}

export interface UpdatedExamples {
  updated: RunExamplesMap;
  key: string;
  examples: RunExample[];
}

/**
 * Derives a compact, unique default label from an example input string.
 */
export function deriveDefaultExampleLabel(
  input: string,
  existingLabels: readonly string[] = [],
): string {
  const firstLine =
    input
      .split(/\r?\n/)
      .map((line) => line.trim())
      .find((line) => line.length > 0) ?? '';
  const collapsed = firstLine.replace(/\s+/g, ' ');
  const base =
    collapsed.length === 0
      ? 'Whitespace'
      : collapsed.length > 28
        ? `${collapsed.slice(0, 27)}…`
        : collapsed;

  const taken = new Set(existingLabels);
  if (!taken.has(base)) {
    return base;
  }
  let suffix = 2;
  while (taken.has(`${base} (${suffix})`)) {
    suffix += 1;
  }
  return `${base} (${suffix})`;
}

/**
 * Normalizes a `petitparser.run.examples` setting object into a clean
 * target-key -> `{ label: input }` map.
 *
 * Accepts both the canonical `{ [label]: input }` object format and legacy
 * `string[]` (or `{ label, input }[]`) arrays. Example input values are NOT
 * trimmed because leading/trailing whitespace and newlines can be significant
 * parser inputs.
 */
export function sanitizeRunExamples(raw: unknown): RunExamplesMap {
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) {
    return {};
  }
  const clean: RunExamplesMap = {};
  for (const [key, value] of Object.entries(raw as Record<string, unknown>)) {
    const trimmedKey = key.trim();
    if (!trimmedKey || !value || typeof value !== 'object') continue;

    const entries: Record<string, string> = {};
    if (Array.isArray(value)) {
      const seenInputs = new Set<string>();
      const usedLabels: string[] = [];
      for (const item of value) {
        if (typeof item === 'string') {
          if (item.length === 0 || seenInputs.has(item)) continue;
          seenInputs.add(item);
          const label = deriveDefaultExampleLabel(item, usedLabels);
          usedLabels.push(label);
          entries[label] = item;
        } else if (item && typeof item === 'object' && !Array.isArray(item)) {
          const obj = item as Record<string, unknown>;
          const rawLabel = typeof obj.label === 'string' ? obj.label.trim() : '';
          const rawInput = typeof obj.input === 'string' ? obj.input : '';
          if (!rawLabel || rawInput.length === 0) continue;
          if (!Object.prototype.hasOwnProperty.call(entries, rawLabel)) {
            usedLabels.push(rawLabel);
            entries[rawLabel] = rawInput;
          }
        }
      }
    } else {
      for (const [rawLabel, rawInput] of Object.entries(
        value as Record<string, unknown>,
      )) {
        const label = rawLabel.trim();
        if (!label || typeof rawInput !== 'string' || rawInput.length === 0) {
          continue;
        }
        if (!Object.prototype.hasOwnProperty.call(entries, label)) {
          entries[label] = rawInput;
        }
      }
    }

    if (Object.keys(entries).length > 0) {
      clean[trimmedKey] = entries;
    }
  }
  return clean;
}

/**
 * Builds the canonical storage key and ordered fallback lookup keys for a
 * parser target, mirroring `petitparser.live.factories` conventions.
 */
export function buildExampleTargetKeys(
  target: ExampleTarget,
): ExampleTargetKeys {
  let pathPrefix = '';
  if (target.filePath) {
    if (target.workspaceRoot) {
      const rel = path.relative(target.workspaceRoot, target.filePath);
      if (rel && !rel.startsWith('..') && !path.isAbsolute(rel)) {
        pathPrefix = rel.split(path.sep).join('/');
      } else {
        pathPrefix = path.basename(target.filePath);
      }
    } else {
      pathPrefix = path.basename(target.filePath);
    }
  }

  let canonicalSymbol = '';
  let lookupSymbols: string[] = [];

  if (target.parserName) {
    canonicalSymbol = target.parserName;
    lookupSymbols = [target.parserName];
  } else if (target.grammarName) {
    const isStartRule =
      !target.ruleName ||
      (target.startRule !== undefined && target.ruleName === target.startRule);
    if (isStartRule) {
      canonicalSymbol = target.grammarName;
      lookupSymbols = target.ruleName
        ? [`${target.grammarName}.${target.ruleName}`, target.grammarName]
        : [target.grammarName];
    } else {
      canonicalSymbol = `${target.grammarName}.${target.ruleName}`;
      lookupSymbols = [canonicalSymbol];
    }
  }

  const canonicalKey =
    pathPrefix && canonicalSymbol
      ? `${pathPrefix}#${canonicalSymbol}`
      : canonicalSymbol || pathPrefix;

  const lookupKeys: string[] = [];
  const seen = new Set<string>();
  const pushKey = (key: string): void => {
    if (key && !seen.has(key)) {
      seen.add(key);
      lookupKeys.push(key);
    }
  };

  if (pathPrefix) {
    for (const sym of lookupSymbols) {
      pushKey(`${pathPrefix}#${sym}`);
    }
  }
  for (const sym of lookupSymbols) {
    pushKey(sym);
  }
  if (lookupSymbols.length === 0 && pathPrefix) {
    pushKey(pathPrefix);
  }

  const packageMatchSuffixes: string[] = [];
  if (pathPrefix.startsWith('lib/')) {
    const libRest = pathPrefix.slice(4);
    for (const sym of lookupSymbols) {
      packageMatchSuffixes.push(`/${libRest}#${sym}`);
    }
  }

  return { canonicalKey, lookupKeys, packageMatchSuffixes };
}

function toExampleList(entries: Readonly<Record<string, string>>): RunExample[] {
  return Object.entries(entries).map(([label, input]) => ({ label, input }));
}

/**
 * Resolves the saved labelled examples and matched key for a target. Returns
 * the canonical key with an empty array when no matching entry exists.
 */
export function resolveExamplesForTarget(
  map: Readonly<RunExamplesMap>,
  target: ExampleTarget,
): ResolvedExamples {
  const { canonicalKey, lookupKeys, packageMatchSuffixes } =
    buildExampleTargetKeys(target);

  for (const key of lookupKeys) {
    if (Object.prototype.hasOwnProperty.call(map, key)) {
      return { key, examples: toExampleList(map[key]) };
    }
  }

  if (packageMatchSuffixes.length > 0) {
    const mapKeys = Object.keys(map);
    for (const suffix of packageMatchSuffixes) {
      const match = mapKeys.find(
        (key) => key.startsWith('package:') && key.endsWith(suffix),
      );
      if (match) {
        return { key: match, examples: toExampleList(map[match]) };
      }
    }
  }

  return { key: canonicalKey, examples: [] };
}

/**
 * Saves `input` under `label` for `target`, preserving existing insertion order
 * so the first saved example remains the default. Overwrites the entry if the
 * trimmed `label` already exists on the target.
 */
export function saveExampleForTarget(
  map: Readonly<RunExamplesMap>,
  target: ExampleTarget,
  label: string,
  input: string,
): UpdatedExamples {
  const resolved = resolveExamplesForTarget(map, target);
  const updated: RunExamplesMap = { ...map };
  const trimmedLabel = label.trim();
  if (!resolved.key || !trimmedLabel || input.length === 0) {
    return { updated, key: resolved.key, examples: resolved.examples };
  }
  const existing = map[resolved.key] ?? {};
  const nextEntries: Record<string, string> = {
    ...existing,
    [trimmedLabel]: input,
  };
  updated[resolved.key] = nextEntries;
  return { updated, key: resolved.key, examples: toExampleList(nextEntries) };
}

/**
 * Removes an example matching `match.label` (preferred) or `match.input` from
 * `target`, deleting the target key when its last example is removed.
 */
export function removeExampleForTarget(
  map: Readonly<RunExamplesMap>,
  target: ExampleTarget,
  match: { label?: string; input?: string },
): UpdatedExamples {
  const resolved = resolveExamplesForTarget(map, target);
  const updated: RunExamplesMap = { ...map };
  const existing = map[resolved.key];
  if (!existing) {
    return { updated, key: resolved.key, examples: [] };
  }

  const trimmedLabel = match.label?.trim();
  let labelToDelete: string | undefined;
  if (trimmedLabel && Object.prototype.hasOwnProperty.call(existing, trimmedLabel)) {
    labelToDelete = trimmedLabel;
  } else if (match.input !== undefined) {
    for (const [label, value] of Object.entries(existing)) {
      if (value === match.input) {
        labelToDelete = label;
        break;
      }
    }
  }

  if (labelToDelete === undefined) {
    return { updated, key: resolved.key, examples: resolved.examples };
  }

  const nextEntries: Record<string, string> = { ...existing };
  delete nextEntries[labelToDelete];
  const nextList = toExampleList(nextEntries);
  if (nextList.length === 0) {
    delete updated[resolved.key];
  } else {
    updated[resolved.key] = nextEntries;
  }
  return { updated, key: resolved.key, examples: nextList };
}
